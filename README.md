# Churn for Apple TV

A native tvOS app for [Churn](https://github.com/Git-Monke/churn): browse the library, keep
watching, and play with Apple's own player. The plan is [docs/PLAN.md](docs/PLAN.md); the
playback spike that came first is in `Spike/` and [docs/SPIKE-RESULTS.md](docs/SPIKE-RESULTS.md).

The landing page, with what the apps do and how to get them, is at
[malpern.github.io/churn-tvos](https://malpern.github.io/churn-tvos/). Its source is in `site/`;
a change there that lands on main publishes it.

It needs a Churn server with API version 1 and the `device-pairing` and `playback-client-tvos`
features (Git-Monke/churn PRs #11–#14).

## Layout

- `Packages/ChurnKit`: `ChurnAPI` (the client for Churn's `/api/v1`) and `ChurnPlayback`
  (resume position, skip buttons, playback reports). No UIKit or AVKit, so the tests run on the Mac.
- `App/`: the apps. `project.yml` generates the Xcode project with XcodeGen: the tvOS app
  (`App/Churn`, scheme `Churn`), the iPhone and iPad app (`App/Phone`, scheme `ChurnPhone`)
  and the Mac app (`App/Mac`, scheme `ChurnMac`, which reuses the iPhone's model). All have the
  bundle id `com.malpern.churn`, so they are one App Store app on three platforms.
  [ECOSYSTEM.md](ECOSYSTEM.md) covers what the apps do together (Handoff, Siri, Spotlight).

## Build and test

```bash
cd Packages/ChurnKit && swift test --parallel
cd App && xcodegen && xcodebuild -project Churn.xcodeproj -scheme Churn \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' build
cd App && xcodebuild -project Churn.xcodeproj -scheme ChurnPhone \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
cd App && xcodebuild -project Churn.xcodeproj -scheme ChurnMac -destination 'platform=macOS' build
```

A Debug iPhone or Mac build launched with `CHURN_DEMO=1` (`open -n --env CHURN_DEMO=1 Churn.app` on the Mac) (`SIMCTL_CHILD_CHURN_DEMO=1` with
`simctl launch`) talks to a made-up Churn in memory, so every screen can be tried without a
server and without requesting anything; its player plays Apple's public sample stream, and
its downloads are saved apart from real ones.

## Status (2026-12-08)

All three apps are in TestFlight (invitation only; see [ECOSYSTEM.md](ECOSYSTEM.md) for the
builds and what the apps do together).

- **Apple TV:** pairing with a code or QR code, or from a signed-in iPhone or Mac nearby; Who's watching, with each person paired from
  their own phone; Home (Continue watching, Up next, Movies, Shows); Movies and Shows; Discover,
  with Learn subjects; Search; title pages with seasons and episodes, cast and person pages;
  Get (asking Churn for a new title) and On Its Way; the system player with resume, playback
  reports, Skip Intro and Skip Credits, captions, and Up Next at the end of an episode; Top Shelf.
- **iPhone and iPad:** sign-in with a passkey through Churn's page; signing in a waiting Apple
  TV after Face ID, from the app or from an alert with the app closed; Home, On Its Way, Downloads (saved
  for offline), Search and Get, Movies and Shows; title pages; the player; a Live Activity and
  widgets for On Its Way; "ready to watch" notices.
- **Mac:** the iPhone app's model in a native Mac app: a sidebar window, titles in their own
  windows, the player in its own window with AirPlay, On Its Way in the menu bar, desktop
  widgets, and signing in an Apple TV nearby.
- **Everywhere:** Handoff, Siri and Spotlight (iPhone, iPad, Mac), iCloud settings, SharePlay.

Not yet: "Recently added" needs Churn to return when each title was added (the library comes
sorted by name); "ready to watch" notices only arrive while the app runs, until Churn can push
them; Focus filters.
