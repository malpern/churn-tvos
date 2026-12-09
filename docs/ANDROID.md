# Churn for Android: spec

Status: research only, 2026-12-08. Not being built for now: Micah doesn't want to pay Google.
None of the paths below needs a payment. Play's $25 is optional, since a direct APK install or the
free limited-distribution account (20 devices) cost nothing, and Firebase Cloud Messaging is
free.

## Verdict

**Moderate.** The core app — sign in, browse, play, Get, On Its Way, downloads — is a
straightforward port. The server already does the hard parts, and Android's player handles
more formats than Apple's does. The Apple-specific extras (Siri, Spotlight, Handoff, SharePlay,
iCloud settings) mostly have no Android equivalent and should be dropped, not imitated. Two
things are real work: push notifications, which need Firebase and a new sender on the server,
and getting the app onto phones without TestFlight.

Rough size: a phone app at parity with the iPhone app's core is about 4–6 weeks of focused work
for one developer. Android TV is a separate phase of about the same size again.

## Why it isn't harder

- **The client logic is small and well specified.** `ChurnKit/ChurnAPI` is about 2,400 lines of
  plain Foundation code, with no UIKit or AVKit, and `ChurnPlayback` is about 600. It has 21 test
  files that read as a behavioural spec (folding, arrivals, On Its Way summaries, server memory,
  resume and skip rules). Porting it to Kotlin is mechanical, with the tests ported alongside.
- **The server publishes its API as OpenAPI** (`server/openapi.json`, generated from
  `api-contract.ts`). A Kotlin client can be generated from it rather than written by hand.
- **Sign-in is web-based.** The iPhone signs in through Churn's page in a browser sheet, with
  passkeys stored in the browser, and polls the pairing until it is approved. On Android the same
  page opens in a Custom Tab, and Chrome and Google Password Manager handle the passkey there.
  This avoids native Credential Manager, which would need `assetlinks.json` fetched by Google from
  a public host; `churn.tail9d0bb8.ts.net` is reachable only on the tailnet. The
  `churn://signed-in` return becomes an intent filter.
- **Playback is easier than on Apple.** Media3/ExoPlayer plays MKV, H.264, HEVC (on most current
  phones), VP9, AV1 (on newer phones), AAC, Opus and FLAC, and reads SRT/ASS/VTT subtitles.
  Far less needs transcoding than for AVPlayer.
- **Networking matches.** The Tailscale app exists for Android, and the server address works
  unchanged. Bonjour (for finding a waiting Apple TV nearby) is NSD on Android, with the same
  `_churn-tv._tcp` service type.

## Server changes (malpern/churn)

1. **An `android` playback profile** in `playback-clients.ts`, plus `android` in the `client`
   enum in `api-contract.ts` and a `playback-client-android` feature flag. Draft profile:
   - direct play: containers `mkv, mp4, m4v, webm, mov`; video `h264, hevc, vp9, av1`; audio
     `aac, mp3, opus, flac, vorbis`
   - HLS: video `h264` (HEVC is not universal on phones), audio `aac`, stereo, `fmp4` segments,
     `copyAtMax: true`, subtitles in the manifest
   - E-AC-3, AC-3 and DTS vary by device. Leave them out of the phone profile and convert to AAC,
     as `web` does. A TV profile can add them later for passthrough to a receiver.

   About 40 lines plus tests, in the place that already exists for this.
2. **Push through Firebase Cloud Messaging**, only if Live Updates and "ready to watch" should
   arrive while the app is closed. This needs a Firebase project, a service-account key in sops
   and on linux, a token-registration route like `POST /api/v1/live-activity`, and an FCM HTTP v1
   sender alongside the APNs one. Without it, the app shows progress only while it runs, which is
   how "ready to watch" already works on the iPhone.

## The Android app

**Stack:** Kotlin, Jetpack Compose with Material 3 (dynamic colour off, using Churn's peach-on-warm-dark
brand), Media3 ExoPlayer with a MediaSession, Ktor or OkHttp with kotlinx.serialization, Coil
for posters, DataStore for settings, EncryptedSharedPreferences or Keystore for the device
token, WorkManager for downloads, Glance for widgets. Minimum Android 10 (API 29); Live Updates
need Android 16.

**Why not share code:**
- **Swift SDK for Android:** official since Swift 6.3 (March 2026), but tooling (Gradle,
  debugging) is still early. It would share only the 3,000 lines of ChurnKit, the UI would still
  be Kotlin, and it would bring a JNI bridge for every model type. Not worth it at this size.
- **Kotlin Multiplatform:** the Apple apps are already Swift, so moving ChurnKit would mean
  rewriting working, tested code.

**Screens, in build order:**

| # | Feature | iPhone today | Android | Notes |
|---|---|---|---|---|
| 1 | Server discovery, sign-in | `ServerDiscovery`, `WebApproval` | Custom Tab + pairing poll | Same server flow |
| 2 | Home, Movies, Shows, title pages, seasons, cast | SwiftUI | Compose | Port `Fold`, `ShowBrowsing`, `HomeCache` |
| 3 | Player: resume, reports, Skip Intro/Credits, captions, Up Next | AVPlayerViewController | Media3 + custom controls | Port `ChurnPlayback`; picture-in-picture is built in |
| 4 | Search and Get, On Its Way | SwiftUI | Compose | Port `Finding`, `OnItsWaySummary` |
| 5 | Downloads for offline | `OfflineLibrary` | Media3 `DownloadManager` | Shows as a system notification |
| 6 | Sign in a waiting Apple TV | `NearbyTVs` + Face ID | NSD + `BiometricPrompt` | |
| 7 | On Its Way progress | Live Activity (APNs) | Live Update (`ProgressStyle`) | Local while running; push needs FCM |
| 8 | Widgets | WidgetKit | Glance | Continue Watching, On Its Way |
| 9 | Cast to a TV | AirPlay | Media3 Cast (Chromecast) | Optional |

**Dropped:** Siri and App Intents (App Actions are too limited to be worth it), Spotlight,
Handoff, SharePlay, iCloud key-value settings and Top Shelf on the phone. Android TV can show
Watch Next rows in phase 2, in place of Top Shelf.

**Demo mode:** port `DemoServer` so every screen can be tried without a server, as
`CHURN_DEMO=1` does now.

**Tests:** the same rules as the Apple apps. JUnit 5, run in parallel; port the ChurnKit tests
first, then fake the server through an interface (`StubChurn` becomes a MockWebServer or an
in-memory client). No real network, storage or Keystore in tests.

## Distribution

Churn stays private, as it is on TestFlight now. The options:
- **Google Play internal testing:** the closest match to TestFlight. A one-time $25 account and
  identity verification; up to 100 testers by email, updates through the Play Store.
- **Direct install of an APK** (from a Churn server route, or a GitHub release): no store at all.
  Google's developer verification applies to sideloaded apps on certified phones from 2027 in
  most regions (September 2026 in Brazil, Indonesia, Singapore and Thailand). A free
  "limited distribution" account covers up to 20 devices for personal use, which fits a
  household. Installing with `adb` is exempt.

Recommendation, given no payment to Google: direct APK installs under the free
limited-distribution account, with the app checking a Churn server route for updates. If the
$25 becomes acceptable, Play internal testing adds automatic updates, and a scheduled job like
`churn-tvos-testflight` can upload with a service account.

## Phases

1. **Phone core (items 1–5), demo mode and tests.** Server: the `android` profile. This is the
   point where it's worth deciding whether to continue.
2. **Extras (6–8).** Server: FCM, if wanted.
3. **Android TV / Google TV:** Compose for TV, D-pad focus, pairing with a code or QR code (the
   server already supports it), Watch Next rows, and a TV playback profile with passthrough audio.

## Open questions

- Who in the household uses Android, and on which devices? That decides whether to do the phone
  or the TV app first, and the minimum Android version.
- Is push worth a Firebase dependency? Without Google Play services (some Android TV boxes,
  de-Googled phones), FCM doesn't work at all.
- Play Store or direct APK?
