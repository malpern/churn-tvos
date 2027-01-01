# Churn for Apple TV: plan

Status: **phases 2 to 4 built and on TestFlight (build 8, 2026-12-06); waiting on real-TV
checks.** The spike (phase 0) proved pairing and playback on 2026-12-04, and the server changes
the app needs (phase 1) run on our fork while they wait upstream. The plan itself was written on 2026-11-22 and has not been reviewed.

A native tvOS app that brings Churn to the Apple TV 4K: browse the library, find and request
new things (Recommended, Discover, Learn), and play with Apple's own player. Admin work
(services, release picking, people, the TMDB key) stays on the web dashboard.

Research for this plan was done on 2026-11-22 against Apple's current documentation and
release notes. Anything the research could not confirm from a primary source is marked
**(unverified)** and is something to check on a real device before relying on it.

---

## 1. Why native, and what that commits us to

- **tvOS has no web view.** Unlike Fire TV, where the maintainer's plan wraps the existing
  React dashboard, an Apple TV app cannot show web pages. Every screen is rebuilt in SwiftUI.
- **The win is the couch.** Jellyfin apps (Infuse, Swiftfin) already play the library well.
  Only a Churn app can show Recommended for you, Learn, More like this, cast pages, and
  request a title with one press. That is the reason to build this.
- **Playback should feel like Apple's own apps.** Use `AVPlayerViewController`, not a custom
  player. Plex was criticised in 2025 for replacing the native player, and Swiftfin switched
  its default to AVPlayer in November 2026 (1.7.0) for HDR, Dolby Vision, PiP and power use.
- **It depends on Churn's API**, which today is internal, unversioned and browser-shaped.
  Section 7 lists the server changes this needs, proposed upstream as small PRs.

## 2. Platform baseline (checked 2026-11-22)

| | |
| --- | --- |
| Current tvOS | 27.2.1 (released Nov 13, 2026); tvOS 27.0 shipped Sep 14, 2026 |
| Minimum target | **tvOS 26.** Gives the Liquid Glass design and every API below. tvOS 27 runs on Apple TV 4K 2nd generation and later; the Liquid Glass design is not on the 1st generation. |
| Toolchain | **Xcode 27.2 (installed on the Air), Swift 6.4, tvOS 27 SDK.** App Store/TestFlight currently require building with Xcode 26 or later; a tvOS 27 SDK requirement is likely by spring 2027. |
| Life cycle | SwiftUI `App` (the tvOS 27 SDK refuses to launch apps without the scene life cycle). |
| To install | The tvOS simulator runtime (`xcodebuild -downloadPlatform tvOS`, several GB). |

**Check before starting:** which Apple TV 4K generation is at home. A 1st-generation box
gets tvOS 26 without the new design and no tvOS 27 at all.

## 3. Experience

### Principles

1. **Watching first.** The first screen answers "what do I want to keep watching?" in one click.
2. **Finding is the reason this app exists.** Recommended, Discover and Learn are full
   destinations, not afterthoughts.
3. **No typing.** Sign in by pairing with a phone; pick, don't type; search by dictation.
4. **Native everywhere.** System focus, Liquid Glass, the system player, system profile
   switching. No custom chrome where Apple has a standard.
5. **Ten feet away.** Body text 29 pt, nothing under 23 pt, everything reachable by focus,
   content inside the safe area (60 pt top and bottom, 80 pt left and right).

### First launch

0. **Intro (built 2026-12-06).** The first time, warm light stirs and settles and the letters
   of Churn rise into place, then the wordmark becomes the setup screen's title (about 3.5
   s; any button skips; Reduce Motion fades instead). `Intro.swift`.
1. **Find Churn (built 2026-12-06).** While the intro plays the app tries, in order: the
   address it used before; one built into the app (`ChurnServer` in Info.plist, set by
   `CHURN_SERVER` at build time, empty in this repo); and `http://churn`, which on a tailnet
   reaches Churn's own node and redirects to its HTTPS address. A candidate counts only if
   `/api/v1/meta` says it is a Churn this app can use. Found, it goes straight to the code;
   otherwise it asks for the address, where a bare `churn` also works
   (`ServerDiscovery.swift`). Bonjour on the home network (server PR 9) is still to come.
2. **Pair.** The TV shows a short code and a QR code. Scanning it opens Churn on the phone,
   where the person is already signed in (with a passkey); they press **Approve on Apple TV**.
   The TV receives its own device token. No passwords on the TV. (Server PR 3.)
3. **Who's watching.** Each person pairs the TV once, from their own phone, signed in to
   Churn as themselves, so the TV holds one device token per person (built 2026-12-05; no
   server change, since a device token already belongs to whoever approved it). Later
   launches go straight to the last person; the people tab switches or adds someone.
   With the user-management entitlement the app runs as the current Apple TV user and keeps
   the choice in that user's preferences when `TVUserManager.shouldStorePreferencesForCurrentUser`
   allows; on a shared default user it asks at each launch, as Apple advises.

### Navigation

`TabView` with a tab bar across the top (`.tabViewStyle(.tabBarOnly)`). Menu/Back returns to
the tab bar.

The plan was the sidebar the Apple TV app uses (`.sidebarAdaptable`), and the app was built
with it first. On tvOS 26 that sidebar opens at launch with focus in it, and while it is open
no focus request from the content is honoured (SwiftUI `defaultFocus`, `@FocusState`,
`resetFocus` and UIKit's `UIFocusSystem` were all tried, 2026-12-05). So Resume could not
have the focus at launch. With the top tab bar it does, every time.

| Tab | Purpose |
| --- | --- |
| **Home** | Continue watching and what's new |
| **Movies**, **Shows** | The library as a grid |
| **Discover** | Find something new: Recommended for you, Trending, Popular, Radarr lists |
| **Learn** | The Learn page: a shelf per interest, Popular, Acclaimed, Outside your usual, subjects |
| **Search** | Library first, then things to request |
| *(bottom)* profile, **Settings** | Switch profile; server, playback and subtitle defaults, sign out |

### Screens

**Home**
- A hero at the top: the most recent thing in progress, with its backdrop, title, a line of
  overview and **Resume** focused by default. With nothing in progress, the hero is the newest
  arrival.
- Rows, in order:
  1. **Continue watching**: 16:9 stills with a progress bar.
  2. **Up next**: the next episode of shows in progress.
  3. **On the way**: requested titles still downloading, with live progress (server PR 7).
  4. **Recently added**.
  5. **Recommended for you**.
- Rows follow Apple's media-catalog sample: `ScrollView(.horizontal) { LazyHStack }`,
  `.scrollClipDisabled()` so the focus lift isn't clipped, `.buttonStyle(.borderless)` for
  poster lockups (Liquid Glass lift and parallax on focus), and `containerRelativeFrame` to
  size posters to Apple's grid (6 across: 260 pt wide, 40 pt gaps).

**Movies / Shows**
- A 6-column poster grid with sort (recently added, title, year) and a filter for unwatched.
- Focus remembers its position when you come back.

**Title page (movie or show)**
- A full-bleed backdrop with title, year, runtime, rating and the overview (a long overview
  opens in a `fullScreenCover`).
- Actions: **Play/Resume** (default focus), **Play from beginning**, and **More** (mark
  watched, cancel a download).
- For a show, season tabs and an episode row with stills, progress and what's downloaded.
- Below the episodes:
  - **Cast & crew**: round portraits; selecting one opens the person page.
  - **Part of the … Collection**.
  - **More like this**, with a Request button on titles you don't have.

**Person page**
- Portrait, name, birth facts and a short bio.
- **In your library**, then **More from them** (needs the TMDB key on the server).

**Discover and Learn**
- The web pages' rows. Learn is reached from a banner at the top of Discover rather than a
  tab of its own, so the tab bar stays at seven.
- **Learn** opens with "Explore a subject": two scrolling rows of large tiles, one per Churn
  subject (Science, Space, History…), each in its own colours with an SF Symbol, lifting on
  focus. A subject opens a page with a banner in the same colours, then Churn's shelves.
  The person's interests from the web show as chips under the title. The tiles always show;
  Churn lists only subjects that have titles, and without a TMDB key it lists none and its
  subject pages are empty, so **the TMDB key in Churn's settings is what fills Learn**.
- **Requesting:** select a title you don't have to open a small sheet with **Request**
  (default focus). It uses the household's default quality, as the web does. The card
  then shows Requested → Downloading 42% → Ready to play.
- **Not interested** and **favourite** sit in the card's context menu (press and hold),
  not on the poster.

**Search**
- `.searchable` with `.searchSuggestions` and dictation. Results list library matches first,
  then requestable titles.
- Built 2026-12-05: pressing a title nobody has asked for confirms, then `POST /api/requests`
  (Churn's default quality and folder, in the watcher's name). The card shows Requesting… →
  Requested. Since phase 3 the card follows the download: Waiting → Downloading 42% →
  Adding to the library, polling `/api/activity` every 10 seconds while a page is open.

**Player**
- `AVPlayerViewController`, wrapped for SwiftUI. Liquid Glass controls come with the system.
- **Skip Intro / Skip Recap**: `contextualActions` button, shown while inside the segment Churn
  already returns (IntroDB, plus Jellyfin media segments).
- **Next episode**: `contextualActions` during the credits, and `AVContentProposal` for an Up
  Next card near the end.
- **Episodes** tab: `customInfoViewControllers`.
- **Audio, subtitles, quality**: `transportBarCustomMenuItems`.
- **Title and artwork**: `externalMetadata`.
- **Display matching**: `appliesPreferredDisplayCriteriaAutomatically`, so the TV switches
  to Dolby Vision and the film's frame rate (needs Match Content on in tvOS Settings).
- **Now Playing**: `MPNowPlayingSession` (or WWDC26's new Now Playing framework, if it
  back-deploys to tvOS 26; unverified).
- Picture in picture.
- Generated English subtitles come free on tvOS 27.
- **Progress reporting**: every 10 seconds; immediately on pause, seek and track change; and
  "stopped" on finish, dismiss or the app leaving the foreground, so Continue watching is
  right everywhere. Seek to the resume point before `play()`, and send "start" once that seek
  has landed (lessons from the spike).

**Top Shelf**
- A `TVTopShelfContentProvider` extension with two sectioned rows: Continue watching (16:9) and
  Recently added (posters). Selecting an item deep-links into the title or straight into
  playback.

**Siri** (built 2026-12-06)
- `PlayInChurnIntent`, a `PlayVideoIntent` (tvOS 17.2+), so "Play *The Bear* in Churn" works.
  Siri passes what was said as text; `SpokenTitle` matches it to the library, forgiving case,
  accents, punctuation and a leading "the". A movie plays from where it was left, a show from
  its episode in progress or up next (or opens its page when there is none), and a title not
  in the library opens Search with the words filled in. A request that arrives before anyone
  is signed in waits until someone is.
- Siri isn't in the simulator: a Debug build launched with `CHURN_SPOKEN=<title>` runs the
  same path. **Not yet tried with Siri on the real TV.**

**Getting something, and On its way** (built 2026-12-06)
- Pressing a movie the household doesn't have downloads it. Churn's `POST /api/requests`
  only adds a movie to Radarr, without searching; nothing downloads until someone picks a
  release. So the TV then waits for Churn's own search and starts the release that will
  look best and play directly on Apple TV (`AppleTVPick`): 4K (when the Apple TV is
  sending 4K) if a release plays directly, has 10+ seeders, isn't a disc remux and is at
  most 40 GB; else 1080p, then 720p, on the same terms; then any video with 5+ seeders;
  then anything Churn can send. "Plays directly" reads the release name as Churn's
  `release-compat.ts` does: H.264 or HEVC; DTS or TrueHD audio is fine (the media worker
  converts it), but plain audio comes first; never AV1, Xvid, MPEG-2, VC-1, 10-bit H.264
  or a Dolby Vision disc remux unless nothing else exists. A search older than six hours
  that found nothing is run again. A movie requested earlier and never downloaded can be
  pressed again. A show is only added; its seasons are picked on its page.
- **On its way**, a row on Home, is a view of what Churn is getting, however it was
  started: everything Churn is downloading (`/api/activity`) and everything anyone has
  requested that isn't in the library yet (`/api/library/requested`), plus what was
  pressed on this TV a moment ago. It shows each one from the press until it is watched:
  requesting, finding a copy, starting, 42 % · 12 min left, waiting, adding to the
  library, ready. A movie Churn has but nobody started downloading says so and can be
  pressed to download; so can no copy found, or an error. Titles cancelled on the web
  drop off. "Seen" and "ready" are kept per person on this TV. Churn's suggestion rows
  drop a title once it is requested, which is why it used to vanish.
- The last card in that row, **Find something new**, opens Search with an empty field, so
  getting something starts from Home. With nothing on its way, the row is titled "Get
  something new" and holds only that card. A search box on Home itself was ruled out: on
  tvOS the keyboard takes the whole screen, and Search already shows library and Churn
  results together.
- **Siri:** "Play South Park in Churn" plays (`PlayInChurnIntent`), and "Search Churn",
  "Search in Churn" or "Find something in Churn" (`SearchChurnIntent`, the system search
  schema, with App Shortcut phrases) opens Search; Siri asks what to look for, or takes it
  from the request. Neither can be tried in the simulator.
- When something arrives while the app is open, a banner says so (and VoiceOver announces
  it), and it moves to the front of the row and onto the Top Shelf as **Ready to watch**.
  tvOS apps can't show notification banners (only a badge number), and the app doesn't
  run in the background, so nothing tells you while Churn is closed. That needs Churn to
  send a push, a server change.
- A Debug build launched with `CHURN_DEMO_ARRIVALS=1` fills the row with made-up entries
  in every state and requests nothing.

### Not in the app

The release picker, services and VPN status, managing people, the TMDB key, and the
interests text. These are admin or typing-heavy; they stay on the web, reachable from the
phone during pairing.

### iPhone (started 2026-12-06)

A companion app in the same project (`App/Phone`, scheme `ChurnPhone`, iOS 26), with the TV's
bundle id so App Store Connect's "Churn Home" covers both. It reuses ChurnKit for everything
that talks to Churn, and the TV's `Intro.swift` for the brand and wordmark.

- **Sign in** the way the TV does, with no password in the app: Churn makes a pairing code,
  its own approve page opens in a Safari sheet (`ASWebAuthenticationSession`, sharing
  Safari's cookies and passkeys), and once the person approves, the phone gets its own
  device token (Keychain, this device only). No server change. Finding Churn is
  `ServerDiscovery`, as on the TV.
- **Built:** sign-in; Home (Continue Watching, Movies, Shows), title pages with seasons and
  episodes, and playback in the system player; Search with an App Store-style Get button that
  runs the TV's `MovieFetcher` (the best copy for the household's Apple TV); On its way with
  live progress, from ChurnKit's `ArrivalList`.
- **On the go and at home.** The phone plays straight from Churn wherever it can reach it
  (on a tailnet, anywhere), asking for `medium` quality on cellular and `low` in Low Data
  Mode, `max` on Wi-Fi. At home the player's AirPlay button sends it to the Apple TV, and
  keeps playing with the phone locked. Progress goes to Churn through ChurnPlayback's
  `PlaybackReporter`, as on the TV, so either device resumes where the other stopped.
- **Playback differs from the TV:** iOS has no `contextualActions` or content proposals, so
  Skip Intro, Recap and Credits is the app's own button over the player (`SkipButton`), with
  the TV's rules (`SkipAction`), downloads included. There is no next-episode card yet; an
  episode goes straight on to the next when it ends, or when its credits are skipped.
- **Picture in Picture** carries on over Churn and other apps, and on to a show's next
  episode (`PhonePlayer`). Playing the same title brings it back where it was, another title
  replaces it, and closing the small window or signing out ends playback.
- **Swipes, menus and taps you can feel.** An episode swipes right to get or download it and
  left to stop or remove it; a saved title swipes right to start over and left to remove it.
  Pressing and holding offers the same, and posters On Its Way have a menu too. Rows outside
  a list swipe from iOS 27 and macOS 27 (`swipeableRows`); before that, the menus do. The
  phone taps when a request, sign-in or download finishes or fails, not when it's asked for.
- Streams are requested with `client=tvos`; an iPhone decodes the same formats.
- **Downloads to watch offline.** A movie's page and each episode row have a Download
  button. A stream Churn transcodes (HLS) is saved with `AVAssetDownloadURLSession`; a file
  that plays directly is saved with a background `URLSession`. Both ask for `medium` quality
  (720p, about 2.3 GB an hour) and keep going with the app closed. The Downloads tab lists
  movies, then each show's episodes, with the space used; swipe to delete. The list lives in
  `OfflineShelf` (ChurnKit, tested) as `offline.json`, with paths relative to the app's home
  folder, which changes between installs. A saved title plays from the phone with no
  connection. Progress watched offline is kept until Churn has it, then sent with the
  original play session, so the TV resumes there too; while the phone still owes Churn a
  position, its own position wins (`OfflineStart`). Signing out deletes every download.
- **Without a connection.** `PhoneModel.connection` is the one answer: the system's network,
  then how Churn last answered (`offline` if nothing got through, `churnDown` if it refused or
  failed, `returning` once it answers again and the library is on its way). A Churn that is
  switched off is as silent as Wi-Fi that leads nowhere, so that also reads as offline. Offline, Home says so in one line and puts what's saved first; other titles are
  dimmed, not hidden; Play on one says it needs a connection; Search, Discover and On Its Way
  each say the same. Opening waits 4 seconds for Churn, a title about 12, and the app asks
  again every 4 seconds and whenever the network returns (`WithoutConnection.swift`). The Mac
  saves nothing, so it only says it's offline.
- **Captions.** A Captions On/Off button on each title page and a Captions switch in the
  account menu, remembered on the device (`CaptionStore`, ChurnKit, tested); the system's
  "Closed Captions + SDH" setting decides until the viewer chooses. Churn's HLS streams
  carry their subtitle tracks, so the player's own menu shows them and Churn only applies
  and remembers the choice. A file played as it is, or a download, has none: the app fetches
  Churn's WebVTT track (`/api/playback/items/:id/subtitles/:index`) and draws it on the
  picture itself. Downloads save that track next to the video. A saved stream still lists its
  tracks but usually not their text, so selecting one offline stops the movie: Churn selects
  only a track whose text was saved (`assetCache`), else draws its own saved captions. iOS
  looks for a track by itself too, the foreign lines even with captions off, so the player
  is told to prefer a language no track has (`CaptionsDriver.place`). Picking
  a track in the player's menu turns captions on; Off, or a track of only the foreign lines,
  turns them off, and then the foreign lines show if they were saved. While Churn draws the
  captions the menu already says Off, so choosing it does nothing, and iOS has no way to
  correct or hide it; the paused button below turns those off. One rule decides all of
  this (`SavedCaptions`, ChurnKit, tested for every combination). While the movie is paused a
  Captions On/Off button shows how the drawn ones are (`PausedCaptionsButton`). Drawn captions are part of
  the full-screen player, so don't expect them in Picture in Picture or over AirPlay. A saved movie whose
  captions were never saved has none, online too, since the connection can go at any moment. The track is picked by the
  last chosen language, then the device's languages, then English, preferring SDH/CC and
  never a forced-only track (`CaptionPick`). On Apple TV a Subtitles menu in the player's
  controls does the same for files played as they are.
- **Cellular.** Downloads wait for Wi-Fi unless "Download over Cellular" is on in Settings (off
  by default). Each choice has its own background sessions, so it holds with the app closed; a
  waiting download says so, and starts again over cellular when the switch is turned on.
- **Play on Apple TV**, without AirPlay: the TV app plays the title itself, from Churn, with the
  TV's own sign-in and quality (`PlayOnTV.swift`). While Churn is on screen on an Apple TV it says
  so over Bonjour (`_churn-play._tcp`), and the iPhone shows an Apple TV button on a title's page
  and in an episode's menu. The iPhone signs each request with a key of its own, over a challenge
  the TV makes up each time, so one can't be forged or replayed. The first time, the TV asks
  whether to allow that iPhone, never over something playing; Settings on the TV forgets them.
  What crosses the Wi-Fi (title id, device name) is signed but not encrypted.
- **Churn closed on the TV:** apps can't open an Apple TV app from an iPhone (Apple DTS,
  developer.apple.com/forums/thread/706048), so the button says to open Churn there. Optionally
  the household's Home Assistant opens it: an administrator connects one in Churn's web settings
  and picks the TVs (off by default; the iPhone never sees Home Assistant's address or token).
  Those TVs then show up even while Churn is closed there, and `POST /api/v1/apple-tvs/:id/play`
  has Home Assistant open `churn://play/<id>`. A TV with Churn open is still asked directly. The
  iPhone says "Opening Churn on …", never "Playing", because Home Assistant can't tell. **Not yet
  tried on a real Apple TV**, asleep or awake.
- **Not yet tried against a real Churn:** the pairing sheet and the approve page on a phone,
  real artwork, a real stream over cellular, and a real download. The simulator run used
  `CHURN_DEMO=1`, whose player plays Apple's public sample stream; both download paths were
  tried there (a 600 MB HLS episode and a 30 MB MP4), played with the network off, and
  reported progress back.
- **On TestFlight** since 2026-12-06 (build 1), in the same "Churn Home" record as the TV,
  with iOS added as a platform. `CHURN_PLATFORM=ios Scripts/testflight.sh <build>` uploads
  it, signed with the "Churn iOS App Store" profile. iPhone build numbers are counted apart
  from the TV's. The Mini's weekly re-upload covers only the TV build so far, so the
  iPhone build expires 90 days after each upload.

## 4. Playback: what will and won't play natively

AVPlayer can't open MKV, can't decode DTS or TrueHD, and can't show PGS or ASS subtitles. On
tvOS it accepts only WebVTT subtitles. So Churn has to ask Jellyfin for a stream the Apple TV
can take, through a tvOS device profile (server PR 4):

| Source | What happens | Cost on linux |
| --- | --- | --- |
| MP4/MOV, H.264/HEVC, AAC/AC3/E-AC-3 | Direct play | None |
| MKV with HEVC/H.264 | Remux to HLS fMP4, video copied | Low |
| DTS or TrueHD audio | Audio transcoded to E-AC-3 5.1 (Atmos height channels lost) | Low |
| HDR10, Dolby Vision 5 / 8.1 / 8.4 | Kept, signalled in HLS (`VIDEO-RANGE`, `SUPPLEMENTAL-CODECS`) | None to low |
| Dolby Vision 7 (UHD Blu-ray remux), HDR10+ | Plays as HDR10 | Low |
| SRT / text subtitles | Sent as WebVTT alongside | None |
| PGS / ASS subtitles | Burned in: a full video transcode | **High** (AMD iGPU) |

Known risks, from Swiftfin's November 2026 switch to AVPlayer:
- Server-side HLS subtitles drifting about 10 seconds; mitigate with `copyTimestamps` and
  `addVttTimeMap`, and test with lots of seeking.
- No scrubbing thumbnails unless Jellyfin's HLS includes I-frame playlists (unverified).
- Jellyfin's HLS routes are hidden from its OpenAPI spec, so always use the `TranscodingUrl`
  Jellyfin returns rather than building URLs.

**HDR, Dolby Vision and Atmos can only be checked on the real Apple TV**, not in the
simulator.

## 5. Architecture

- **App:** SwiftUI, Observation (`@Observable`), Swift 6.4 strict concurrency.
- **Packages:**
  - `ChurnAPI`: the client, generated from Churn's OpenAPI with `swift-openapi-generator` once
    server PR 1 lands; until then a small hand-written, versioned client.
  - `ChurnUI`: shelves, cards, focus helpers.
  - `ChurnPlayer`: AVPlayer wrapper, progress reporting, skip and next-episode logic.
- **Targets:** the app and a Top Shelf extension, sharing an App Group for the token and cache.
- **Auth storage:** the household (server address, one token per paired person) as one item
  in the user-independent Keychain (`kSecUseUserIndependentKeychain`,
  `AfterFirstUnlockThisDeviceOnly`), so it pairs once for every Apple TV user. Who is watching
  is kept per user (`WatchingMemory`). Entitlement: `com.apple.developer.user-management` =
  `runs-as-current-user-with-user-independent-keychain`, an ordinary capability that needs no
  request to Apple. Older items (the spike's single token, or one in the user's own Keychain)
  are moved on first launch.
- **Images:** `AsyncImage` with tvOS 27's HTTP caching (`.asyncImageURLSession`), asking the
  server for the size actually drawn (server PR 5). Prefetch the next row.
- **Networking:**
  - On the home network, plain HTTP to Churn and Jellyfin is allowed with
    `NSAllowsLocalNetworking`. tvOS shows no local-network prompt.
  - Over Tailscale, HTTPS to `…ts.net`. The Tailscale tvOS app is a system VPN, so other
    apps can use it, but the Apple TV can drop off when it sleeps.
  - Prefer the home network for 4K: Jellyfin over Tailscale currently goes through a
    user-space proxy on linux.
- **Video goes through Churn (since upstream v0.2.14).** Churn proxies playlists, segments and
  direct-play files from Jellyfin, so the Apple TV never talks to Jellyfin directly, and every
  media request needs the device token. AVPlayer can't reliably set an `Authorization` header,
  so the app also stores the token as the `churn_session` cookie for Churn's host, which Churn
  already accepts in place of the header.
- **Deep links:** `churn://title/…`, `churn://play/…` for Top Shelf and Siri.
- **Tests** follow the cross-project rule: parallel and random order from the first test, no
  real network, no shared state. Fakes for the API, clock and player. UI flows are checked by
  driving the Siri Remote in the simulator (Xcode 27 agents can do this).

### Top Shelf (built 2026-12-05)

When Churn's icon is in the top row and highlighted, the home screen shows **Continue
watching** and **Up next** for the person watching: episode stills and movie backdrops,
with a progress bar. Selecting a tile opens the movie's or show's page; Play resumes it.

- The extension (`ChurnTopShelf`, `com.malpern.churn.TopShelf`) can't sign in to Churn, so
  the app saves a snapshot (`TopShelfSnapshot`) and the artwork into the App Group
  `group.com.malpern.churn` each time it loads Home, then calls
  `topShelfContentDidChange()`. Signing everyone out clears it.
- Tiles open the app with `churn://title/<id>` and `churn://play/<id>` (`DeepLink`). A link
  that arrives before anyone is signed in is opened once someone is.
- The extension runs as the current Apple TV user, like the app, so each person sees their own.
- **For TestFlight it needs portal work the API key can't do:** register the extension's
  bundle id, create the App Group and enable it on both ids, then make an App Store profile
  for the extension ("Churn Top Shelf App Store") and regenerate the app's profile.

### Next episode and Play/Pause (built 2026-12-05)

- As an episode's credits start (Churn's marked outro, or 20 s before the end), the player
  shrinks the video into the corner and offers the next episode: its still, name, a
  10-second countdown, **Play Now** and **Keep Watching**. It uses the player's own content
  proposals; the countdown is the app's, since the player's runs from the end of the
  episode. Keep Watching lets the episode end and return to its page. Skip Credits hides
  while the offer shows.
- Play/Pause on a highlighted poster plays it: a movie from where it was left, a show from
  its episode in progress or up next. The same on Continue watching cards.
- To try the offer in the simulator without touching anyone's watch history, launch a
  Debug build with `CHURN_REHEARSE_NEXT_EPISODE=<seconds>` (e.g. `SIMCTL_CHILD_…` with
  `simctl launch`): playback starts that long before the offer and reports nothing to Churn.

### Background art that follows focus (built 2026-12-05)

- Home's backdrop is one full-screen picture behind the whole page (`FocusedArt.swift`).
  On the hero it is the hero's own backdrop, undimmed. Moving down to a card swaps it, after
  350 ms of rest, for that title's backdrop (a show's for an episode), dimmed behind the rows.
  The old picture stays until the new one has loaded, then crossfades, so it never flashes black.
- Cards opt in with `.showsArtWhenFocused(url)`; a view that already has its own `.focused`
  binding (the hero's Resume button) calls `FocusedArt.show` from its `onChange` instead.

### Chapters, show page, accessibility, fast launch (built 2026-12-05)

- **Chapters:** the player's info panel lists opening, recap, intro, the episode or movie,
  and credits, made from Churn's segments (`ChapterMark`). A file played directly gets a
  still for each from the video; an HLS transcode cannot give stills, so there they have none.
- **Scrub previews are not done.** The system player shows them only for HLS with an
  I-frame playlist, which Jellyfin's transcodes lack, and it takes no pictures from the app.
  With no segments (most movies), the file's own chapters from Jellyfin are listed instead,
  untitled or generic ones numbered "Chapter N" (2026-12-06; Churn's playback API passes
  them on as `chapters`).
- **Show page:** season tabs that change the season as focus moves along them; the episode
  row opens at the episode in progress or the next unwatched one (`ShowEpisode.start`), and
  moving down lands there. Tabs show only when more than one season has episodes to play.
  Play/Pause on an episode card plays it.
- **Accessibility:** cards are read by title, "Season 29, Episode 4" rather than "S29, E4",
  progress as "40 percent watched" or "Up next"; decorative artwork is silent; posters have
  a Play action; the season tabs don't grow under Reduce Motion. Xcode's accessibility audit
  (`performAccessibilityAudit`) found nothing on any tab, a movie page, a show page, Learn or
  People (2026-12-06), apart from two "text clipped" notes in the system search field's own
  keyboard. Not yet listened to with VoiceOver on the real TV.
- **Launch:** each person's library and Continue watching are saved (`HomeCache`, in
  Caches) after every refresh. At launch Home shows them at once and refreshes behind them.
  In the simulator Home was ready about 10 ms after sign-in began, against about 160 ms.

## 6. Distribution

- **TestFlight, internal testing:** works while away from home and needs no App Review.
  - Builds expire after 90 days. Since 2026-12-06 a Sunday job on the mini re-uploads `main`
    once the last upload is 60 days old; every upload, by hand or scheduled, goes through the
    same command there, which keeps the build numbers in order.
  - Requires the App ID (with the User Management capability), a tvOS App Store
    provisioning profile and an App Store Connect app record. The team's API key has the
    Developer role, which can list these but not create them (403), so they are made once
    on the web, signed in as Micah. Uploads then need only the key, from the mini, which
    holds the Apple Distribution certificate.
  - The app icon and Top Shelf images are drawn by `App/Tools/make-icons.swift`.
  - Set up 2026-12-05: App ID `com.malpern.churn` with User Management, profile "Churn tvOS
    App Store", and the App Store Connect record **Churn Home** ("Churn" was taken; the
    home-screen name is still Churn). `Scripts/testflight.sh <build>` archives, signs and
    uploads; build 1 was uploaded that day, build 6 (everything through chapter stills) on 2026-12-06.
  - The Apple TV needs the TestFlight app and Micah's Apple Account.
- **Xcode direct install:** only on the same network (Settings → Remotes and Devices). Good
  for fast iteration at home.
- **App Store:** not planned. If ever, it needs a demo server for review and the usual 4.2 /
  5.2.3 care.

## 7. Churn server PRs (an API both web and tvOS can rely on)

Today's API was built for one client that ships with the server:
- **No contract.** No route declares the shape of what it accepts or returns, and there is no
  OpenAPI description.
- **Types copied by hand.** The web app keeps its own copy of the server's types, and the two
  have already drifted: 68 type definitions on the server, 86 in the web copy.
- **Browser-only sign-in.** It relies on a cookie.
- **Browser-shaped playback.** Formats are chosen for a browser.
- **Updates by polling.** The web app re-asks the server in 12 places to keep views current,
  and there's no caching support.

A second client turns each of these into a maintenance cost.

**How:** open one upstream issue first ("A native Apple TV client, and an API contract to
support it"), linking the maintainer's own TV tickets (`churn-6nfv` pairing, `churn-drxi` TV
mode, `churn-dina` companion keyboard). Then small, independent PRs. Our fork runs them on
linux in the meantime, as it does today.

| # | PR | What it does | Why the tvOS app needs it | Also helps the web |
| --- | --- | --- | --- | --- |
| 1 | **API contract** | Route schemas (TypeBox or Zod with Fastify's type providers), validated requests and responses, `/api/openapi.json` generated from them. Web types generated from it (`openapi-typescript`) instead of copied. | The Swift client is generated, not hand-kept. | Ends the type drift; invalid input rejected consistently. |
| 2 | **Versioning and `/api/meta`** | A `/api/v1` prefix (today's `/api` stays as an alias for the web during the move). Policy: additive changes any time; breaking changes only in a new version, with the old one kept for at least one release. `/api/meta` returns server version, API versions, and features (`tmdb`, `learn`, `pairing`, `events`). | The app checks compatibility at launch and hides what the server lacks. | Clear rules for anyone adding endpoints. |
| 3 | **Device pairing and tokens** | `POST /api/v1/devices/pair` → a code; an approve page in the web app; the device gets a bearer token. Tokens are listed and revocable in Settings, scoped to non-admin use. | Sign in without typing. | The same flow serves Fire TV (`churn-6nfv`). |
| 4 | **Client playback profiles** | The playback route takes a client profile (`web`, `tvos`, later `firetv`). Churn builds the matching Jellyfin device profile and returns the stream URL, the play method, audio and subtitle tracks as WebVTT where possible, segments and next episode. Jellyfin details stay behind Churn. | Correct direct play, remux and transcode decisions for Apple TV. | Keeps the web's browser logic in one tested place. |
| 5 | **Image variants** | Every title carries poster, backdrop and 16:9 still URLs with a size parameter; `Cache-Control` and `ETag` on image routes. | Hero backdrops and Top Shelf need backdrops and stills the web never asked for; right-sized images keep rows fast. | Smaller images on phones. |
| 6 | **Pagination and conditional requests** | Cursor pagination on the library and list routes; `ETag` / `If-None-Match` on lists. | Large libraries scroll smoothly; revisits are free. | Same. |
| 7 | **Server-sent events** | `/api/v1/events` streams download progress, request status and library changes. | Live "Downloading 42%" without polling. | Replaces the 12 polling loops. |
| 8 | **Canonical title ids** | One id per title (for example `movie:tmdb:603`, `series:tvdb:81189`) accepted everywhere, beside today's `jellyfin`/`radarr`/`sonarr` source ids. | Stable deep links, Top Shelf items and Siri entities. | Simpler links between pages. |
| 9 | **Discovery** | Advertise `_churn._tcp` over Bonjour (needs host networking or an mDNS helper beside Docker). | Find the server without typing. | Phones, Fire TV. |

Order: **3 and 4 first**, since the app can't sign in or play without them, then 2, 1 and 5,
then 7, 6, 8 and 9. Each ships with tests in the existing suites and keeps the web working.
Pinning: until PR 1 lands, the app targets one exact server version, and the fork pins it.

## 8. Phases

| Phase | Goal | Done when |
| --- | --- | --- |
| **0. Spike** (2–3 days) — **playback, pairing, seeking, resume, reporting and skip buttons proven 2026-12-04, see [SPIKE-RESULTS](SPIKE-RESULTS.md)** | Prove the two risky parts. | In the simulator: an Xcode project; Jellyfin PlaybackInfo with a tvOS device profile; AVPlayer playing an MKV/HEVC remux and an SRT track; a skip button driven by segments. Pairing mocked. Not yet checked: HDR, Dolby Vision and Atmos, which need the real TV, and PGS subtitles (none in the test library). |
| **1. Server** — **done on the fork 2026-12-04; upstream issue [#10](https://github.com/Git-Monke/churn/issues/10), PRs [#11](https://github.com/Git-Monke/churn/pull/11)–[#14](https://github.com/Git-Monke/churn/pull/14) open** | PRs 3 and 4 on the fork, issue opened upstream. | Pairing works from a phone; `client=tvos` returns correct streams for a test corpus. |
| **2. MVP** — **built 2026-12-05; build 1 uploaded to TestFlight** | Home, library, title page, player, pairing, profiles, search. | Installed via TestFlight on the home Apple TV; daily watching works. |
| **3. Finding** — **built 2026-12-05; on TestFlight since build 6** | Discover, Learn, person pages, requesting with live progress. | Couch discovery matches the web. |
| **4. Polish** — **Top Shelf, Up Next, accessibility audit and Siri built 2026-12-05/06; on TestFlight from build 6 (Siri from build 7)** | Top Shelf, Up Next proposals, Siri, accessibility pass, PRs 1, 2, 5–8. | A week of real use without reaching for the phone. |

**Away from home:** phases 0 and 1 need only the simulator and the Tailscale address. HDR,
Dolby Vision, Atmos and Top Shelf checks wait for TestFlight on the real box.

## 9. Open questions

1. Which Apple TV 4K generation is at home?
2. Is Match Content (range and frame rate) on in tvOS Settings?
3. Does the library have PGS subtitles or Dolby Vision 7 remuxes? (Those need full transcodes
   or fall back to HDR10.)
4. ~~Repository: private or public?~~ Public from the start, under MIT (decided 2026-12-04).
5. App name and icon: a 2–5 layer parallax icon at 800×480 px (Icon Composer doesn't cover
   tvOS).

## Sources

- tvOS 26 and 27 release notes, Xcode 27 release notes, Apple developer release feed.
- Apple's sample "Creating a tvOS media catalog app in SwiftUI".
- AVKit: Customizing the tvOS playback experience, AVPlayerViewController reference.
- HLS Authoring Specification for Apple devices.
- HIG: Layout, Typography, Focus and selection, Tab bars, App icons, Top Shelf, Remotes, Text
  fields, Managing accounts.
- TVServices `TVUserManager`, and the user-management entitlement.
- TN3179 Local network privacy; Tailscale's Apple TV docs.
- TestFlight overview, provisioning profile updates, App Review Guidelines.
- Jellyfin API and codec docs; `DynamicHlsController.cs`.
- Swiftfin 1.7.0 release notes, PR #2046 and `Documentation/players.md`.
- WWDC26 sessions 256 (subtitles) and 312 (Now Playing); WWDC25 302.
