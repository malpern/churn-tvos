# Churn across Apple's devices

What the Churn apps (Apple TV, iPhone, iPad, Mac) can do together, what is shipped, and
what is left. The longer research notes are in the session notes, not in the repo.

## Shipped

In TestFlight (Household group) since 2026-12-07, all built from `main` at `88ab18c`:

| App | Build | New in it |
| --- | --- | --- |
| iPhone and iPad | 14 | Widgets, iCloud settings, time-sensitive notices, SharePlay, the tall title page |
| Mac | 3 | Widgets on the desktop, iCloud settings, time-sensitive notices, SharePlay |
| Apple TV | 15 | iCloud settings, joining SharePlay |

Everything in the ranked plan below marked Done is in these builds. The landing page,
[malpern.github.io/churn-tvos](https://malpern.github.io/churn-tvos/) (`site/`), says what the
apps do and how to get an invitation; it is TestFlight only, never the App Store.

Not yet tried on real devices: the Mac's widgets on screen, SharePlay between two devices, and
the tall title page with real artwork. Check these in the builds above.

## The Mac app

A native macOS target, `ChurnMac` (`App/Mac`), not Mac Catalyst or "Designed for iPad".
It shares the iPhone's model (`PhoneModel`, `PhoneServices`), the Keychain store, Spotlight and
Siri code, the poster cards and ChurnKit, so sign-in, the library, Get and On Its Way behave
the same and are tested by the same tests. The windows are written for the Mac:

- A sidebar window (Home, On Its Way, Find Something New, Movies, Shows), with search in the
  toolbar, and each section keeping its own pages.
- A Go menu with ⌘1 to ⌘5, ⌘F for Find, ⌘R to refresh, ⇧⌘↑ back to the top.
- Titles open in their own window (right-click ▸ Open in New Window). The player is a window of
  its own, with AVKit's controls, full screen and Picture in Picture.
- The account at the foot of the sidebar: who is signed in, to which Churn, with Settings and Sign Out.
- Churn ▸ Settings (⌘,): the account, signing out, captions, the menu bar item.
- On Its Way in the menu bar while something is coming. Ready notifications open it.
- Drag a poster out as a `churn://` link; drop a link or text on the window to open or search.
- The play key, Control Center and AirPlay control the player (Now Playing).
- Pointer hover on every card.

Same bundle id (`com.malpern.churn`), so it is one App Store app with the iPhone and TV apps.
It is sandboxed with network access only. Debug builds are signed ad hoc. Release builds
go to TestFlight like the iPhone and TV apps (`CHURN_PLATFORM=macos Scripts/testflight.sh`,
or `churn-tvos-testflight` on the mini), as an installer package signed with the team's Mac
Installer Distribution certificate.

## Ranked plan

Ranked by value for a household, then by cost. None needs a change to Churn's server.

| # | Feature | Where | Status |
| --- | --- | --- | --- |
| 1 | Now Playing and AirPlay | Mac | Done. iPhone and TV already had it through AVKit |
| 2 | Siri, Shortcuts and Spotlight (App Intents) | iPhone, iPad, Mac | Done: "Play … in Churn", "Search Churn", "Show On Its Way"; library titles in Spotlight |
| 3 | A real Mac app | Mac | Done (above) |
| 4 | Handoff between iPhone, iPad and Mac | all three | Done: the title page open (all three); what is playing and where (from the Mac). Needs team-signed builds to test |
| 5 | `churn://play` and `churn://title` links | iPhone, iPad, Mac | Done (the TV had them) |
| 6 | Live Activity on the Mac | Mac | Free: macOS 26 shows the iPhone's in the menu bar |
| 7 | Ready notifications on the Mac | Mac | Done (local, while the app runs) |
| 8 | Focus filters | iPhone, Mac | Not done. Low value |
| 9 | Widgets | iPhone, iPad, Mac | Done (below) |

## Widgets

Two widgets on the iPhone and iPad's Home Screen and the Mac's desktop
(`App/LiveActivity/HomeWidgets.swift`; on iPhone and iPad in the Live Activity extension, on
the Mac in `ChurnMacWidgets`, which has the same universal App ID):

- **Continue Watching** (small, medium, large): what you're watching, what's next and what has
  just arrived, with artwork. Each tile opens that title.
- **On Its Way** (small, medium, and on iPhone the Lock Screen's three sizes): what's
  downloading and when it will be ready. Opens On Its Way.

A widget can't sign in to Churn, so the app saves what to show, and up to four pictures, to
the `Widgets` folder of `group.com.malpern.churn` (`TopShelfStore`, the same files the TV's
Top Shelf uses) and asks WidgetKit to redraw only when that changes. Offline, the widgets keep
what they last showed; signing out empties them. The Mac's Debug build is signed ad hoc and
can't claim the App Group, so its widgets stay empty; only TestFlight builds show them.

## Capabilities (enabled 2026-12-07)

The App ID `com.malpern.churn` now has App Groups, iCloud (key-value store), Group Activities
(SharePlay) and Time Sensitive Notifications, and the widget extension
(`com.malpern.churn.LiveActivity`) has the `group.com.malpern.churn` App Group. The App Store
profiles were regenerated and installed on the mini (five, with the Mac widgets'). All four
are in use:

- **Widgets** (Continue Watching, On Its Way): done, above. The iPhone app and the widget
  extension share `group.com.malpern.churn`.
- **iCloud key-value store**: done. The server address and the captions choice follow a
  person between their devices (iPhone, iPad, TV, Mac; `CloudValues.swift`,
  `Shared/CloudSettings.swift`). A new device starts with the address another one used, so it
  finds Churn without typing; a device's own address comes first. The latest captions choice
  on any device wins. Not their sign-in (see below). Without iCloud (a Mac Debug build, or
  iCloud off) each device keeps its own.
- **Time-sensitive notifications**: done. "Ready to watch" notices are time-sensitive, so a
  Focus that allows them lets them through (iPhone, Mac). People can turn that off in Settings.
- **SharePlay**: done (`Shared/WatchTogether.swift`). Watch Together on a title page (iPhone,
  iPad, Mac) starts it in a FaceTime call, or offers to start one. Every device in the call
  opens the title from its own Churn sign-in, and AVKit keeps the players in step; going on to
  the next episode takes everyone along. Apple TV joins when a call is handed to it. Each
  person needs access to the same Churn; in TestFlight, not yet tried between real devices.

The Mac's Debug build is signed ad hoc, and macOS won't launch an ad hoc app that claims
these, so they are only in its Release entitlements (`Mac/Churn.Release.entitlements`).

## Not doing, and why

- **Syncing sign-ins through iCloud Keychain.** Each device has its own token, so one can be
  removed from Churn's list of paired devices without signing out the rest.
- **Passkeys and universal links.** Both need one domain Apple can check, but every household
  runs Churn at its own address.
- **Handoff to and from Apple TV.** tvOS has no Handoff for this.

## Server follow-ups (`malpern/churn`)

1. **A web page per title** (for example `/title/<id>`), so Handoff can fall back to the browser
   on a device without the app.
2. **A relay domain for universal links**, if wanted later: one domain the apps own that
   redirects to each household's Churn.
3. **A push for "ready to watch"**, so the notice arrives with the app closed (the Live
   Activity already gets pushes).
