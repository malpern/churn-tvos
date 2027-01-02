# Testing Churn

This is the test plan for the Churn apps: Apple TV, iPhone, iPad, Mac and the Churn web app (the
dashboard in `malpern/churn`). It says what is checked automatically, what a person must check
by hand, and where coverage is still missing.

```bash
Scripts/lint.sh          # a few rules for real faults, new problems only, in a second
Scripts/test.sh          # everything automated in this repo
Scripts/test.sh unit     # ChurnKit unit tests only, in seconds
Scripts/test.sh apps     # the apps' own unit tests, iPhone, Mac and Apple TV
Scripts/test.sh phone-unit  # the iPhone app's unit tests, in a few minutes
Scripts/test.sh phone    # iPhone and iPad: unit and UI tests
Scripts/test.sh tv       # Apple TV: unit and UI tests
Scripts/test.sh mac      # Mac app tests, including the playback release checks
```

Simulators are chosen by name. If a name is missing on your Mac, override it, for example:

```bash
IPHONE_SIM="iPhone 18 Pro" Scripts/test.sh apps
```

## Rules for every test

- **Isolated from the first test.** Tests run in parallel and in random order. A test that
  passes only alone or only in order is broken, not flaky.
- **No real machine state and no real server.** Unit tests use a fake transport
  (`FakeTransport` in ChurnKit, `StubChurn` in the apps) and their own temporary folders and
  defaults. The app models take everything they reach outside themselves as services
  (`PhoneServices`, `AppServices`), so a test gives them an in-memory Keychain, cookie jar,
  notifications and Live Activity; the app hosting the tests starts nothing. UI tests launch a Debug build
  with `CHURN_DEMO=1`, which talks to the demo Churn in memory (`App/Shared/DemoServer.swift`).
  In a simulator, a Debug build uses the demo even without it, so it can never reach a real Churn by
  accident. To point one at a real server, launch it with `CHURN_DEMO=0`.
  Each launch starts unpaired with a fresh library. The demo's titles are real films and shows
  (`App/Shared/DemoCatalogue.swift`) whose posters, backdrops and cast photos load live from TMDB
  and TheTVDB. For manual checks and screenshots, keep real artwork on
  (`CHURN_DEMO_IMAGES=1`) and check that both movie and TV posters load.
  Reserve `CHURN_DEMO_IMAGES=0` for automated UI tests that must stay offline.
- **A bug fix brings its test.** A regression found by hand gets a test that would have caught
  it (see `testThePhoneTabBarHasFourTabs`).

## Test movies for shared screens

Use a kid-friendly Christmas movie for playback, screenshots and device automation.
Use *The Muppet Christmas Carol* (1992) on Apple TV, iPhone and Mac. Its title also exercises wrapping on narrow cards.
For a live smoke test, check that the movie is already in the library and has no saved
progress to disturb. If it is unavailable, check for another kid-friendly Christmas movie.
Keep preview checks separate from playback and leave the download queue unchanged.

## 1. Automated

### ChurnKit unit tests: all platforms (`Packages/ChurnKit/Tests`)

189 Swift Testing tests, run with `swift test --parallel` on the Mac. They cover the logic the
apps share:

| Area | Tests |
| --- | --- |
| API client, errors, compatibility check | `ChurnClientTests`, `FetchingTests` |
| Finding the server, pairing | `ServerDiscoveryTests` |
| Search, requests, people | `FindingTests`, `SearchAndPeopleTests`, `TitleMatchTests` (the same examples as the server's) |
| On Its Way, arrivals, ready notices, Live Activity summary and push | `ArrivalTests`, `OnItsWaySummaryTests`, `ReadyNoticeTests`, `LiveActivityPushTests` |
| Shows, seasons, next episode | `ShowBrowsingTests` |
| Home cache, who is watching | `HomeCacheTests`, `WatchingMemoryTests` |
| Top Shelf | `TopShelfTests` |
| Layout for phone, iPad and the Duo, including the fold | `ScreenLayoutTests`, `FoldTests` |
| Siri titles | `SpokenTitleTests` |
| Playback, captions, chapters, offline downloads | `PlaybackTests`, `CaptionsTests`, `FileChapterTests`, `OfflineTests` |

GitHub Actions runs these on every push and pull request (`.github/workflows/tests.yml`), on the
mini's own runner (a pull request from a fork gets one of GitHub's). Everything else runs on our own Macs before every merge (below). Simulator tests don't run
on GitHub's Macs: until 2026-12-31 they did, slowly enough to fail tests that pass here.

### App unit tests (`App/PhoneTests`, `App/MacTests`, `App/TVTests`)

Swift Testing, hosted in each app, in parallel and in random order. Shared fakes are in
`App/TestSupport/Fakes.swift`. They run on a Mac with `Scripts/test.sh apps`. The Mac app
shares the iPhone's model, so `ChurnMacTests` runs the iPhone tests on macOS as well as its own
(Live Activity and rendered preview tests run on iOS only).

| App | Area | Tests |
| --- | --- | --- |
| iPhone and iPad | Start-up, finding Churn, typed addresses | `PhoneStartTests`, `PhoneAddressTests` |
| | Signing in by pairing, refusal, expiry, closing the page, signing out | `PhonePairingTests`, `PhoneSignOutTests` |
| | Library, Continue Watching, offline positions, the Live Activity token and one download timer across pages | `PhoneLibraryTests` |
| | Getting movies and shows, On Its Way, ready notices, background checks | `PhoneGettingTests`, `PhoneOnItsWayTests`, `PhoneBackgroundTests` |
| | Preview action contrast in both appearances and wrapped titles at the minimum grid width | `MoviePreviewTests` |
| | Downloads for offline, when to update the Live Activity | `OfflineLibraryTests`, `LiveActivityTests` |
| | Saving a season: order, two at a time, failures, no connection, space, relaunch, signing out | `SeasonSavesTests` |
| | Without a connection: opening, noticing, what still plays, coming back | `WithoutConnectionTests` |
| | The demo Churn | `DemoServerTests` |
| | When Today in Fiction opens a title directly; which Downloads section opens | `TodayInFictionTests` |
| | The look: heading font, readable colors, buttons that stack at large text | `LookTests` |
| | Links, Siri, Spotlight and Handoff: where they go, another Churn's refused | `DestinationTests` |
| Mac | The window's sidebar, pages per section, ⌘1 to ⌘5, Find | `MacNavigatorTests` |
| Mac | Native elapsed time, keyboard focus after seeks, full-screen exit and idle controls | `PlaybackRegressionTests`, `PlayerSeekTests` |
| Apple TV | Start-up, discovery, typed addresses, Home from last time | `TVStartTests` |
| | Pairing, adding people, Who's Watching, signing out, unpairing | `TVPairingTests` |
| | Refresh, Home's rows, the Top Shelf | `TVLibraryTests` |
| | Poster title wrapping and Home backdrop selection as focus changes | `HomePresentationTests` |
| | Deep links, Siri, search, resume | `TVLinksTests` |
| | What each person opened from Search | `RecentSearchesTests` |
| | Getting titles, On Its Way, arrivals, hide and favourite | `TVGettingTests` |
| | Formatting, captions labels, the player's helpers, the QR code | `TVHelpersTests` |

The preview tests render the SwiftUI views offscreen with a fixed type size and no network.
The arrival tests cover a movie requested elsewhere leaving activity between library checks.
They verify immediate refresh, delayed indexing, cancellation, and a single ready notice.
The UI tests below cover navigation.

### Mac playback before TestFlight

Run `Scripts/test.sh mac` to reproduce the Mac release checks. The check before every merge and
`Scripts/testflight.sh` use the same suite. A failed test or missing passing result for
any of the three playback cases stops the Mac archive before distribution signing.
When renaming a case, update the expected identifiers in `Scripts/test-mac.sh`.

Each playback test uses its own offscreen window. Each seek test copies the tiny silent
`PlaybackClock.mp4` fixture into its own temporary directory. Its synthetic black frames
cover the resume position without requiring a video encoder on CI. The tests read
AVKit’s elapsed label immediately after resume, send the four arrow seeks through the player’s
event handler, and verify that Space resumes and pauses with focus on the window.
The full-screen test simulates AppKit’s transition notifications and checks the buttons
at both ends of the animation. Keep the manual display checks below for real Spaces,
screen edges, pointer movement and focus handoff.

### The Mac window (`MacWindowTests`)

The signed-in window against the demo Churn, in a window of its own that is never on screen and
never takes the keyboard from whoever is using the Mac.

| Flow | Test |
| --- | --- |
| ⌘F puts the cursor in the search field, from any section | `findPutsTheCursorInTheSearchField` |
| ⌘F shows a hidden toolbar first | `findShowsAHiddenToolbar` |
| Two active windows share one download check | `activeWindowsShareDownloadUpdates` |
| Pausing a film offers What to Notice, and playing on takes it away | `pausingAFilmOffersWhatToNotice` |

### iPhone and iPad UI tests (`App/PhoneUITests`)

XCUITest against the demo Churn. By default the iPhone and iPad suites run together.
With one simulator slot (`BUILD_SLOT_SIMULATORS=1`), the full suites run
on the named iPhone and then the named iPad. This avoids a stall between destinations and
keeps the iPad keyboard shortcut test on a simulator that receives ⌘T. Tests for one kind of device skip on the other.

A test that runs past three minutes fails by name, with its recording: open that before blaming the
simulator. While a test's movie plays, taps don't wait for the app's animations to end
(`App/UITestSupport/TapsWhilePlaying.swift`): on a busy Mac XCTest can lose track of one and wait a
minute or more before every tap. A test that types a key asks for the same
(`TapsWhilePlaying.dontWaitForTheKeyboard`): on iPad the keyboard's closing is lost the same way.

| Flow | Test | Devices |
| --- | --- | --- |
| Sign in reaches Home with the library | `testSigningInShowsTheLibrary` | both |
| Sign out returns to sign-in | `testSigningOutReturnsToSignIn` | both |
| Every tab opens | `testEveryTabOpens` | both |
| The phone's tab bar has exactly its four tabs | `testThePhoneTabBarHasFourTabs` | iPhone |
| iPad landscape sidebar: Library, Movies, Shows | `testTheIPadSidebarHasTheLibrary` | iPad |
| A movie page offers Play or Resume | `testAMoviePageOffersPlay` | both |
| A show page lists its seasons and episodes | `testAShowPageListsItsEpisodes` | both |
| In two columns, episodes start below the back button | `testAShowPageInLandscapeKeepsItsEpisodesBelowTheBackButton` | iPad |
| Today in Fiction with one event opens its movie with the calendar's blurb, and Back returns to Discover | `testTodayInFictionWithOneEventOpensItsMovie` | both |
| A story shows its text, and its links and rows open their movies | `testAStoryReadsAndOpensItsMovies` | both |
| Search explains previews and opens a movie with Download available | `testSearchFindsTitlesChurnCanGet` | both |
| A misspelt search shows the library's closest title, or offers what was meant | `testAMisspeltSearchStillFindsIt` | both |
| Searching for a person shows them, then what they were in | `testSearchingForSomeoneShowsWhatTheyWereIn` | both |
| Search, get a movie, and see it in On Its Way | `testGettingAMovieShowsItOnItsWay` | both |
| Get a movie, open it from On Its Way and stop its download | `testAMovieOnItsWayCanBeStopped` | both |
| A copy filmed in a cinema is only downloaded once someone says so | `testACinemaCopyIsAskedAboutFirst` (on Apple TV, `testACinemaCopyIsAskedAboutAndItsDownloadStopped`, which also stops it) | both |
| Open a show waiting in On Its Way and find its seasons | `testAShowOnItsWayOpensItsSeasons` (also on Apple TV) | both |
| Play a movie, see its picture, close it, and Resume is offered | `testPlayingAMovieThenGoingOnFromThere` | both |
| Download a movie, stop it partway, and nothing is left | `testStoppingADownloadRemovesIt` | both |
| Download a season from its menu: two at a time, the rest queued, then stop them all | `testASeasonIsDownloadedTwoAtATimeAndStopped` | both |
| Take a saved season off the device, after being asked | `testASavedSeasonIsRemoved` | both |
| Opened with no connection: says so, plays what's saved, and comes back by itself | `OfflineUITests.testOpeningWithNoConnection` | both |
| The connection goes while the app is open: Home, Play, Downloads, Discover and Search | `OfflineUITests.testLosingTheConnection` | both |
| Wi-Fi that answers nothing: the app still opens, Play says why it can't, and shows it is asking again | `OfflineUITests.testWiFiThatGoesNowhere` | both |
| A page opened while Churn is down fills in by itself when it's back | `OfflineUITests.testAPageThatFailedFillsInByItself` | both |
| Started without a test's settings, the app still uses the demo | `testStartedWithoutItsSettingsItStillUsesTheDemo` | both |

`OfflineUITests` uses no demo: it runs `StandIn/StandInChurn.swift`, the demo Churn at a real
address on this machine, and takes its connection away. Each test's sign-in, settings
and saved titles are its own (`App/Phone/TestHome.swift`) and removed after it. `TEST_RUNNER_CHURN_ARTWORK=1` gives its
pictures real posters.

The play and download tests serve their own movie from this Mac (`App/UITestSupport/TestMovie.swift`):
ten minutes of plain green, so a test can see the picture on screen. For the download, the server
sends half and stops, so there is always something to cancel.

### Apple TV UI tests (`App/TVUITests`)

XCUITest with the Siri Remote (`XCUIRemote`) against the same demo Churn.

| Flow | Test |
| --- | --- |
| Pairing reaches Home, with Resume first | `testPairingShowsHome` |
| The Movies tab shows the library | `testTheMoviesTabShowsTheLibrary` |
| A show page lists its episodes | `testAShowPageListsItsEpisodes` |
| Search forgives a slip, finds a person, and offers what was opened before | `testSearchForgivesAndRemembers` |
| A story scrolls with the remote, through its text to its last movie | `testAStoryScrollsWithTheRemoteToItsMovies` |
| Play a movie, see its picture, go back, and Resume is offered | `testPlayingAMovieThenGoingOnFromThere` |

### Offline iPhone resume on Mac and Apple TV

Run `python3 -B Scripts/test-cross-device-resume.py` on a Mac with the iOS and
tvOS simulator runtimes installed. The runner starts one loopback fixture and
uses the bundled holiday clip. The iPhone saves a seek with its transport
disconnected, then submits that seek after reconnecting. The actual Mac and
Apple TV app models each read the same offset into Continue Watching using
their own test device tokens. It runs before every merge.

### Before every merge

Everything runs on the mini, or the MacBook Air for simulators while the mini's don't open apps
(since 2026-12-31, until it restarts), on the exact commit being merged. A red result is not merged:

| Check | Command |
| --- | --- |
| Shared code | `Scripts/test.sh unit` |
| Mac app | `Scripts/test.sh mac` |
| iPhone, unit and UI | `Scripts/test.sh iphone` |
| iPad, unit and UI | `Scripts/test.sh ipad` |
| Apple TV, in the simulator | `Scripts/test.sh tv` |
| Fire TV, on Android 7.1 and 12 | `Scripts/test.sh firetv` |
| Resume across devices | `python3 -B Scripts/test-cross-device-resume.py` |

The release checks run on the named iPhone and iPad in turn. Both must pass.
For local work, `Scripts/test.sh phone` still runs both suites.
Each check that regenerates the Xcode project needs its own checkout.
On the mini, `churn-ship check <pull request>` does that: clean checkouts of the commit, at
once, with the result recorded on the commit as the status **Mini / all tests**. `churn-ship app
<pull request>` then merges, uploads each app that changed and waits until TestFlight has it.
Uploads build from `main`, so nothing red may reach it.

The Mac and cross-device checks used to run on GitHub's Macs as well. They were removed on
2026-12-25: in one day GitHub found no Mac for 8 of them, each cancelled after 15 minutes
unstarted, which marked good changes as failed. They can't run on the mini's own GitHub runner
either, because they open the Mac app and that runner has no login session. Only the
shared code is tested on every push.

Nothing here touches a real Apple TV. The TV app is tested in the simulator only.

## 2. By hand, before a release

The simulator cannot check these. Use a real device with the TestFlight build, signed in to the
household's Churn.

### Apple TV
- [ ] First launch finds Churn without typing; the QR code and the code both pair.
- [ ] Who's Watching: switching people keeps each person's Continue Watching.
- [ ] Check the movie year on both the detail page and the paused player. Focus
      the first Search poster and check both edges and the space above its label.
      Check the gap above Find something new and the Home artwork after playback.
- [ ] Play, Resume, Play from Beginning; the next episode follows; captions on and off.
- [ ] The Top Shelf shows Continue Watching and opens the title.
- [ ] Siri: "Play The Muppet Christmas Carol in Churn" (PlayIntent).
- [ ] Get something new from Search; it appears in On Its Way, then plays when ready.
- [ ] Get a movie and lock the phone at once; on return it is downloading, or carries on by itself.

### iPhone
- [ ] Sign in from the web approval page; sign out and back in.
- [ ] With Wi-Fi off (and through a VPN), start a download: it says Waiting for Wi-Fi and uses no
      data. Turn on Download over Cellular in Settings: it starts. Turn it off, and Wi-Fi back on.
- [ ] With Churn open on the Apple TV, tap Apple TV on a movie: the TV asks to allow the iPhone, then
      plays it. Ask again: it plays at once. Try Don't Allow, Cancel on the iPhone while the TV asks,
      and a new iPhone while something plays (it's told the TV is busy). Close Churn on the TV: the
      button says to open it. Forget Allowed iPhones in the TV's Settings: it asks again.
- [ ] Swipe an episode and a saved download both ways; press and hold them and an On Its Way poster.
- [ ] Feel a tap when a download starts or fails, when sign-in finishes, and on Skip Intro.
- [ ] Play, AirPlay to the Apple TV, lock the phone while playing.
- [ ] Skip Intro and Skip Credits, upright and sideways, and in a download.
- [ ] Picture in Picture: go to the Home Screen while playing, let an episode end there, bring
      it back full screen, and close it. Its position should be in Continue Watching.
- [ ] Download for offline; play it in Airplane Mode; remove it.
- [ ] Get something; the Live Activity appears, updates while the app is closed, and ends
      with "Ready". The Dynamic Island and Lock Screen both show it.
- [ ] The ready notification opens On Its Way.
- [ ] iPhone Duo: folded, half open (tabletop and book) and open.
- [ ] Spotlight finds a library title; "Play The Muppet Christmas Carol in Churn" with Siri; a `churn://title/…`
      link opens the page.

### iPad
- [ ] Portrait: the floating tab bar; the sidebar toggle shows Library.
- [ ] Landscape: the sidebar; Edit reorders and hides items, and the order is kept after relaunch.
- [ ] Split View and Slide Over at every width: the layout follows the window.
- [ ] Trackpad: every card highlights under the pointer.
- [ ] Keyboard: ⌘R refreshes, ⌘F opens Search, ⌘T plays the trailer; holding ⌘ lists them.
- [ ] The player full screen, in both orientations.
- [ ] Wording says "iPad", for example "Download to iPad".

### Mac
- [ ] Sign in from the web approval page. The account at the foot of the sidebar shows who is signed in and opens Settings and Sign Out.
- [ ] Sidebar, ⌘1 to ⌘5, ⌘F, ⌘R, ⌘T and ⇧⌘↑; View ▸ Hide Sidebar.
- [ ] Right-click a poster: Open in New Window. Two windows browse separately.
- [ ] Play in its own window. With the pointer idle over the video, check that the title bar,
      window buttons and playback controls disappear. Move the pointer to reveal the buttons.
- [ ] In both windowed and full-screen playback, pause with Space. Check that Left and Right
      each seek ten seconds and leave playback paused. Hold Shift for thirty seconds.
      Check that the timestamp shows the new position briefly and disappears after the last seek.
      Without clicking Play or pressing Tab, press Space to resume, then Space to pause again.
- [ ] Hold Right, then let go: the film keeps winding on. Press Right again twice for the two
      faster speeds, and Left to turn round. Space plays from there; do it again and press
      Escape, which goes back to where it was without leaving full screen.
- [ ] Resume Arrival in a fresh demo. Leave the pointer still and do not press a key.
      On the first appearance of the controls, the lower-left elapsed clock should start
      near 2:30 and advance with the sample video’s timecode. A correct timeline thumb
      or seek timestamp alone can mask a clock stuck at zero. Pause, scrub, and resume,
      then close and reopen the player and check the initial clock again.
- [ ] Double-click the video to enter and leave full screen. Check Escape, the full-screen
      button and Space. Make sure the timeline and window buttons still respond normally.
      Enter full screen while the window buttons are visible, wait for the controls to hide,
      then press Escape without moving the pointer. The buttons should stay hidden
      throughout the exit animation and reappear on pointer movement. Check all four
      full-screen edges with screen sharing off, including on a display with a camera cutout.
- [ ] Check Picture in Picture and AirPlay.
- [ ] The keyboard's play key and Control Center's Now Playing control the player.
- [ ] Drag a poster to Notes (a `churn://` link); drop it back on Churn to open it.
- [ ] Get something; On Its Way appears in the menu bar and leaves when nothing is coming. The
      ready notification opens On Its Way, also with every window closed.
- [ ] Handoff: a title open on the iPhone shows in the Dock and opens on the Mac, and back.
      Needs both apps signed by the team (not the ad hoc Debug build).
- [ ] Spotlight finds a library title by name and opens it.
- [ ] Shortcuts lists "Play in Churn", "Search Churn" and "Show On Its Way".

### Web (Churn's dashboard)
- [ ] Sign in with a password and with a passkey, at `https://churn.tail9d0bb8.ts.net`.
- [ ] Approve a TV and an iPhone at `/pair/<code>`; refuse one; an expired code says so.
- [ ] Browse, open a movie and a show, play in the browser, captions.
- [ ] Find Something New, Get, and watch it in On Its Way (the tab's badge counts it).
- [ ] Home's Movies and Shows shelves; See all opens the grid; a title's back link returns there.
- [ ] A phone-width window shows the bottom tab bar; a desktop window shows tabs in the header.
- [ ] A show page in two columns on a wide window.
- [ ] Keyboard: `/` and ⌘K open search, R refreshes, neither while typing.

## 3. Gaps, in priority order

1. **The web page is tested in a browser on made-up answers only** (`server/frontend/e2e` in `malpern/churn`,
   at a desktop and a phone width). Nothing runs it against the real backend, and playing a film in the
   browser is still checked by hand.
2. **No test plays a video through the Mac app's own windows.** Its player is tested underneath
   (`PlaybackRegressionTests`), and `MacWindowTests` covers search only.
3. **Platform-specific code.** The Keychain stores, `CaptionPreference` and many SwiftUI views need additional coverage.
4. **Playback beyond the Mac** still needs manual checks. The demo streams Apple's
   public sample, whereas the Mac regression tests use only generated media.
5. **The Live Activity and Top Shelf extensions** are covered only by their ChurnKit logic
   (`OnItsWaySummary`, `TopShelf`) and the manual checks.

## 4. Web UX: what the apps taught us

A review of the dashboard (`malpern/churn`, branch `deploy/linux-v0.3.3`) against the iPhone,
iPad and Apple TV apps. Items 1 to 8 are made on `malpern/churn` branch `ui/app-parity`
(commit `5638871`), not yet merged or deployed.

**High**
1. **Navigation.** The header (`components/AppHeader.tsx`) has Library, Find something new and
   Status. The apps use Home, On Its Way, and Find Something New or Search. Use those names, and
   move Status into the account menu. On a narrow window the header only wraps; under about
   640px, use a bottom tab bar as the iPhone does.
2. **The same words everywhere.**
   - "On the way" becomes "On Its Way" (`features/library/OnTheWay.tsx`).
   - "Continue watching" becomes "Continue Watching".
   - "Find something new" becomes "Find Something New".
   - On search results, "Request", "Requesting…" and "Requested" become "Get"
     (`features/search/SearchResultCard.tsx`).
3. **Pairing names only the TV.** `pages/PairPage.tsx` and the account menu say "Pair a TV",
   but iPhones and iPads pair too. Say "Pair a device", and name the device asking, as the apps
   now say "this iPad".

**Medium**
4. **Show pages in two columns on wide windows,** as on iPad: artwork, facts and Play on the
   left, and seasons and episodes on the right (`pages/ShowPage.tsx`).
5. **Home's structure.** Give Home separate Movies and Shows shelves, with full grids one step
   away, as the iPhone and iPad do, rather than one grid with a toggle
   (`pages/LibraryPage.tsx`).
6. **Keyboard.** Add `/` or ⌘K for Search, and `r` to refresh, to match the apps' ⌘F and ⌘R.
7. **Hover on every card.** On the Way cards, episode rows and search results should lift on
   hover, as posters already do.

**Low**
8. **Posters that grow with the window.** In `LibraryGrid.tsx`, scale the 168px minimum with
   the viewport, as the iPad's posters do.

**What the web does better, for the apps to adopt**
- Reduced motion is honoured throughout, and hover effects apply only where there is a pointer.
- A visible peach focus ring.
- Play shows the resume time inside the button, and in-flight downloads show progress on the
  title page.
- Specific empty states ("No matches for …", with a clear-search action), and explicit handling
  of expired, used and refused pairing codes.
- Empty rows such as Continue Watching are hidden rather than left blank.

### Sign-in notifications

Deploy the server that includes `churnSignIn.userId` before shipping the
account-bound alert buttons. The server route test in
`server/backend/test/sign-in-alerts.test.ts` checks the recipient in the
APNs payload. The phone checks it against both the saved account and a
live session. For notifications delivered before the update, verify that
neither button sends an answer. An active app can offer a fresh request
through its normal in-app confirmation.
