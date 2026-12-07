# Churn across Apple's devices

What the Churn apps (Apple TV, iPhone, iPad, Mac) can do together, what this branch does, and
what is left. The longer research notes are in the session notes, not in the repo.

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

## Capabilities (enabled 2026-12-07)

The App ID `com.malpern.churn` now has App Groups, iCloud (key-value store), Group Activities
(SharePlay) and Time Sensitive Notifications, and the widget extension
(`com.malpern.churn.LiveActivity`) has the `group.com.malpern.churn` App Group. The four App
Store profiles were regenerated and installed on the mini. The apps claim them (project.yml),
but no code uses them yet:

- **Widgets** (Continue Watching, On Its Way): the iPhone app and the widget extension share
  `group.com.malpern.churn`.
- **iCloud key-value store**, to share the server address and captions choice between a
  person's devices (iPhone, TV, Mac). Not their sign-in (see below).
- **SharePlay** (watch together, iPhone, TV, Mac). Each person still needs their own access to
  the same Churn.
- **Time-sensitive notifications** for "ready to watch" (iPhone, Mac).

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
