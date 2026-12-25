# Churn Home for Apple TV, iPhone, iPad and Mac

Churn Home is an independent set of native apps for [Churn](https://github.com/Git-Monke/churn).
Browse a shared library, request movies, track downloads and pick up playback on another device.
All three apps use the same Swift client, [ChurnKit](Packages/ChurnKit).
See the [app tour](https://malpern.github.io/churn-tvos/) or [try the demo](#try-the-demo)
without a server or TestFlight invitation.

## Server compatibility

| Server | What works |
| --- | --- |
| Built-in demo | All three Debug apps can browse a sample library and simulate requests. Pairing is simulated. |
| [Churn Home fork, deploy/linux-v0.4.1](https://github.com/malpern/churn/tree/deploy/linux-v0.4.1) | Reference server for pairing, library access and playback. The custom deployment branch contains the client API. |
| [Upstream Churn v0.4.3](https://github.com/Git-Monke/churn/tree/v0.4.3) | The stock release lacks the pairing and playback API these builds require. |

To check a server, open `/api/v1/meta` on that server. The [compatibility check](Packages/ChurnKit/Sources/ChurnAPI/ChurnClient.swift)
looks for `1` in `api.versions` and both `device-pairing` and `playback-client-tvos` in `features`.
The playback flag applies to all three apps. Server release numbers alone don't tell you which capabilities are available.

Upstream discussions cover [API discovery](https://github.com/Git-Monke/churn/pull/12),
[device pairing](https://github.com/Git-Monke/churn/pull/13) and
[playback](https://github.com/Git-Monke/churn/pull/14).

## Try the demo

1. With Xcode and XcodeGen installed, run `(cd App && xcodegen)` from the repository root.
   Open `App/Churn.xcodeproj` and choose a scheme and destination.

   | Scheme | Destination |
   | --- | --- |
   | `Churn` | Apple TV simulator |
   | `ChurnPhone` | iPhone or iPad simulator |
   | `ChurnMac` | My Mac |

2. Under **Edit Scheme → Run → Arguments → Environment Variables**, add `CHURN_DEMO=1`
   and `CHURN_DEMO_IMAGES=1`. Run the Debug build.
3. Apple TV pairs automatically. On iPhone, iPad or Mac, choose **Sign In with Passkey**
   to enter the demo. Open *Paddington 2* in the library or search for *Dune* to try a request.
   The [in-memory server](App/Shared/DemoServer.swift) simulates approval and downloads.
   Each launch starts with a fresh demo library.

Real posters load from TMDB and TheTVDB. Playback uses a public sample stream.
For offline UI tests, set `CHURN_DEMO_IMAGES=0`; those that play something serve their own movie.
A Debug build in a simulator uses the demo even without `CHURN_DEMO`. To use your own server
there, set `CHURN_DEMO=0`; on a device or a Mac, remove the demo variables.

## Layout

- `Packages/ChurnKit`: `ChurnAPI` (the client for Churn's `/api/v1`) and `ChurnPlayback`
  (resume position, skip buttons, playback reports). No UIKit or AVKit, so the tests run on the Mac.
- `App/`: the apps. `project.yml` generates the Xcode project with XcodeGen: the tvOS app
  (`App/Churn`, scheme `Churn`), the iPhone and iPad app (`App/Phone`, scheme `ChurnPhone`)
  and the Mac app (`App/Mac`, scheme `ChurnMac`, which reuses the iPhone's model). All have the
  bundle id `com.malpern.churn`, so they are one App Store app on three platforms.
  [ECOSYSTEM.md](ECOSYSTEM.md) covers what the apps do together (Handoff, Siri, Spotlight).
- `site/` contains the app tour. The original Apple TV [plan](docs/PLAN.md) and
  [playback experiment](docs/SPIKE-RESULTS.md) document the early prototype.

## Build and test

Start at the repository root and substitute installed simulator names as needed. See [TESTING.md](TESTING.md) for the full suites.

```bash
(cd Packages/ChurnKit && swift test --parallel)
cd App
xcodegen
xcodebuild -project Churn.xcodeproj -scheme Churn \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)' build
xcodebuild -project Churn.xcodeproj -scheme ChurnPhone \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
xcodebuild -project Churn.xcodeproj -scheme ChurnMac -destination 'platform=macOS' build
```

## App features

TestFlight access is by invitation. See [ECOSYSTEM.md](ECOSYSTEM.md) for cross-device features.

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
