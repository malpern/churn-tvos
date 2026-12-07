# Churn for Apple TV

A native tvOS app for [Churn](https://github.com/Git-Monke/churn): browse the library, keep
watching, and play with Apple's own player. The plan is [docs/PLAN.md](docs/PLAN.md); the
playback spike that came first is in `Spike/` and [docs/SPIKE-RESULTS.md](docs/SPIKE-RESULTS.md).

It needs a Churn server with API version 1 and the `device-pairing` and `playback-client-tvos`
features (Git-Monke/churn PRs #11–#14).

## Layout

- `Packages/ChurnKit`: `ChurnAPI` (the client for Churn's `/api/v1`) and `ChurnPlayback`
  (resume position, skip buttons, playback reports). No UIKit or AVKit, so the tests run on the Mac.
- `App/`: the apps. `project.yml` generates the Xcode project with XcodeGen: the tvOS app
  (`App/Churn`, scheme `Churn`) and the iPhone app (`App/Phone`, scheme `ChurnPhone`). Both
  have the bundle id `com.malpern.churn`, so they are one App Store app on two platforms.

## Build and test

```bash
cd Packages/ChurnKit && swift test --parallel
cd App && xcodegen && xcodebuild -project Churn.xcodeproj -scheme Churn \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' build
cd App && xcodebuild -project Churn.xcodeproj -scheme ChurnPhone \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
```

A Debug iPhone build launched with `CHURN_DEMO=1` (`SIMCTL_CHILD_CHURN_DEMO=1` with
`simctl launch`) talks to a made-up Churn in memory, so every screen can be tried without a
server and without requesting anything; its player plays Apple's public sample stream, and
its downloads are saved apart from real ones.

## Status (phase 2, started 2026-12-05)

Built: pairing with a code and QR code, Home (Continue watching, Up next, Movies, Shows),
Movies and Shows grids, title pages with seasons and episodes, and the system player with
resume, playback reports and Skip Intro / Skip Credits.

Not yet: Search, Discover, Learn, person pages, requesting, profiles, audio and subtitle menus,
Up Next at the end of an episode, Top Shelf. "Recently added" needs Churn to return when each
title was added; the library currently comes sorted by name.
