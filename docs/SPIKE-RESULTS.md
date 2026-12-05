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

## What this did not check

- HDR, Dolby Vision, Atmos and frame-rate matching: these need the real Apple TV.
- MKV with image (PGS) subtitles, and skip buttons driven by intro and credit segments.
- Seeking, resume position and playback reporting back to churn.
- Long sessions and network changes: each probe stopped at the first frame.

## How to rerun it

Launch arguments open the player straight away, without driving the focus engine:

```bash
xcrun simctl launch --terminate-running-process booted com.malpern.churnspike \
  -autoplay <jellyfinItemId> -autoquality max -autoclient tvos
```

Each run appends one JSON record to `Documents/results.jsonl` in the app's data container
(`xcrun simctl get_app_container booted com.malpern.churnspike data`). The record says
whether playback started, how long it took, the method churn chose, the bitrate and the
error if it failed. Wait for the record before the next launch: relaunching too soon kills
the app before it writes.
