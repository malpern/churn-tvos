# Spike results (2026-12-04)

Run in the tvOS 27.2 simulator (Apple TV 4K, 4th generation) against a real churn
server, v0.3.1 plus the API PRs (contract, `/api/v1`, TV pairing, `client=tvos` playback).
The spike is in `Spike/`.

## What was checked

**Pairing.** The TV asks churn for a code (`POST /api/tv/pair/start`), shows it, and polls.
Someone approves it in the churn dashboard; the TV receives a device token and keeps it.
It then signs in as that person with no password typed on the TV. The token works both as
a Bearer header and as the `churn_session` cookie, so AVPlayer's media requests are
authenticated through `AVURLAssetHTTPCookiesKey` with no extra plumbing.

**Playback.** Three titles were each tried with five variants. The table shows how long the
first frame took after asking churn for playback.

| Title | max · web | max · tvos | high · tvos | medium · tvos | low · web |
| --- | --- | --- | --- | --- | --- |
| TV episode, 4K HEVC source, 2 English subtitle tracks | HLS 4K H.264 transcode, 3.9 s | HLS 4K HEVC + E-AC-3, 1.8 s | HLS 1080p, 4.8 s | HLS 720p, 3.0 s | HLS 720p, 2.5 s |
| 1987 film, H.264 MP4 | direct, 2.2 s | direct, 1.9 s | direct, 1.0 s | direct, 0.9 s | HLS 720p, 1.0 s |
| 2001 film, 4K HEVC source, 33 subtitle tracks | HLS 4K H.264 transcode, 6.8 s | HLS 4K HEVC, 1.1 s | HLS 4K HEVC, 1.7 s | HLS 720p, 1.7 s | HLS 720p, 6.7 s |

All 15 played. With `client=tvos`, churn copies the HEVC video instead of transcoding it, so
the first frame arrives two to six times sooner than with the web profile, at original
quality. When a lower quality would not save anything, churn serves the original instead:
"high" for the 2001 film, and every quality but "low" for the MP4.

With `client=tvos`, subtitles come inside the HLS manifest, so AVPlayer lists them in its
own subtitle menu (all 33 for the 2001 film).

## Seeking, resume, reporting and skip buttons

A second set of runs drove the player through scripted scenarios (launch arguments below).

**Seeking.** Time from asking for a new position to playing again:

| Stream | Seek | Back to playing |
| --- | --- | --- |
| TV episode, max · tvos (HLS, HEVC copied) | to 15:00 | 0.7 s |
| TV episode, max · web (HLS, H.264 transcode) | to 15:00 | 3.8 s |
| 2001 film, max · tvos (HLS, 4K HEVC copied) | to 1:23:20 | 1.8 s |
| 1987 film, direct play MP4 | to 1:06:40 | no pause at all |
| 2001 film, max · web (4K H.264 transcode) | to 1:23:20 | never became ready in two runs |

The 4K web transcode first played in 6.8 s in the first set, but in both seek runs the player
item stayed "loading" for 150 s while churn kept serving segments. That path is the one the
tvOS profile avoids, so it was not chased further.

**Resume.** Starting the TV episode at its saved position (3:18.5) landed at 3:18.0. Two
lessons for the app: seek to the resume point before calling `play()` (otherwise the player
starts at 0 and the jump counts as a stall), and send the "start" report after that seek lands
(the spike sent it at 0).

**Progress reporting.** `start`, three `progress` reports 10 s apart and `stop` were each
accepted (HTTP 204), and churn's resume position moved to where playback stopped. Reports carry
the `playSessionId` and `mediaSourceId` from the playback item.

**Skip buttons.** The playback item's `segments` (from IntroDB) drive a "Skip intro" or "Skip
credits" button while playback is inside a segment. On the TV episode the intro skip jumped from
0:01 to 0:28.8 and was playing again 1.2 s later; the credits skip jumped from 21:38 to 22:14.5,
playing 0.4 s later, and the episode then ended. With a 0.5 s seek tolerance the player lands up
to half a second before the segment end, which is fine.

**Long session.** The whole TV episode (22:15, max · tvos, HLS with HEVC copied) played start to end with no stalls. The simulator shares the Mac's network, so this says the server keeps up, not how a Wi-Fi Apple TV behaves.

## What this did not check

- HDR, Dolby Vision, Atmos and frame-rate matching: these need the real Apple TV.
- Image (PGS) subtitles: every subtitle track in the test library is text (SubRip), so there was
  nothing to test.
- Network changes: the simulator shares the Mac's connection.

## How to rerun it

Launch arguments open the player straight away, without driving the focus engine:

```bash
xcrun simctl launch --terminate-running-process booted com.malpern.churnspike \
  -autoplay <jellyfinItemId> -autoquality max -autoclient tvos
```

Scenario arguments, all optional: `-autoresume YES` (start at the saved position),
`-autoseek <seconds>` (3 s after the first frame), `-autoskip YES` (press skip in every
segment), `-autoreport YES` (send start/progress/stop to churn; this changes the saved
position), `-autostopafter <seconds>`. A scenario run writes a second record with
`"kind":"scenario"`: what happened when, stalls and their total length, and each report's status.

Each run appends one JSON record to `Documents/results.jsonl` in the app's data container
(`xcrun simctl get_app_container booted com.malpern.churnspike data`). The record says
whether playback started, how long it took, the method churn chose, the bitrate and the
error if it failed. Keep the simulator on the app: if tvOS goes back to the home screen the
player never starts and no record is written. Wait for the record before the next launch: relaunching too soon kills
the app before it writes.
