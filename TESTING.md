# Testing Churn

This is the test plan for the Churn apps: Apple TV, iPhone, iPad and the Churn web app (the
dashboard in `malpern/churn`). It says what is checked automatically, what a person must check
by hand, and where coverage is still missing.

```bash
Scripts/test.sh          # everything automated in this repo
Scripts/test.sh unit     # ChurnKit unit tests only, in seconds
Scripts/test.sh phone    # iPhone and iPad UI tests
Scripts/test.sh tv       # Apple TV UI tests
```

## Rules for every test

- **Isolated from the first test.** Tests run in parallel and in random order. A test that
  passes only alone or only in order is broken, not flaky.
- **No real machine state and no real server.** Unit tests use a fake transport
  (`FakeTransport`) and their own temporary folders and defaults. UI tests launch a Debug build
  with `CHURN_DEMO=1`, which talks to the demo Churn in memory (`App/Shared/DemoServer.swift`).
  Each launch starts unpaired with a fresh library.
- **A bug fix brings its test.** A regression found by hand gets a test that would have caught
  it (see `testThePhoneTabBarHasFourTabs`).

## 1. Automated

### ChurnKit unit tests: all platforms (`Packages/ChurnKit/Tests`)

189 Swift Testing tests, run with `swift test --parallel` on the Mac. They cover the logic the
apps share:

| Area | Tests |
| --- | --- |
| API client, errors, compatibility check | `ChurnClientTests`, `FetchingTests` |
| Finding the server, pairing | `ServerDiscoveryTests` |
| Search, requests, people | `FindingTests`, `SearchAndPeopleTests` |
| On Its Way, arrivals, ready notices, Live Activity summary and push | `ArrivalTests`, `OnItsWaySummaryTests`, `ReadyNoticeTests`, `LiveActivityPushTests` |
| Shows, seasons, next episode | `ShowBrowsingTests` |
| Home cache, who is watching | `HomeCacheTests`, `WatchingMemoryTests` |
| Top Shelf | `TopShelfTests` |
| Layout for phone, iPad and the Duo, including the fold | `ScreenLayoutTests`, `FoldTests` |
| Siri titles | `SpokenTitleTests` |
| Playback, captions, chapters, offline downloads | `PlaybackTests`, `CaptionsTests`, `FileChapterTests`, `OfflineTests` |

GitHub Actions runs these on every push and pull request (`.github/workflows/tests.yml`).

### iPhone and iPad UI tests (`App/PhoneUITests`)

XCUITest against the demo Churn. They run on an iPhone and an iPad simulator at once, with one
clone per test. Tests for one kind of device skip on the other.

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
| Search finds titles Churn can get | `testSearchFindsTitlesChurnCanGet` | both |

### Apple TV UI tests (`App/TVUITests`)

XCUITest with the Siri Remote (`XCUIRemote`) against the same demo Churn.

| Flow | Test |
| --- | --- |
| Pairing reaches Home, with Resume first | `testPairingShowsHome` |
| The Movies tab shows the library | `testTheMoviesTabShowsTheLibrary` |
| A show page lists its episodes | `testAShowPageListsItsEpisodes` |

### Before every TestFlight upload

Run `Scripts/test.sh` on the branch being merged. Uploads build from `main`
(`churn-tvos-testflight` on the mini), so a red suite must not be merged.

## 2. By hand, before a release

The simulator cannot check these. Use a real device with the TestFlight build, signed in to the
household's Churn.

### Apple TV
- [ ] First launch finds Churn without typing; the QR code and the code both pair.
- [ ] Who's Watching: switching people keeps each person's Continue Watching.
- [ ] Play, Resume, Play from Beginning; the next episode follows; captions on and off.
- [ ] The Top Shelf shows Continue Watching and opens the title.
- [ ] Siri: "Play Arrival in Churn" (PlayIntent).
- [ ] Get something new from Search; it appears in On Its Way, then plays when ready.

### iPhone
- [ ] Sign in from the web approval page; sign out and back in.
- [ ] Play, Picture in Picture, AirPlay to the Apple TV, lock the phone while playing.
- [ ] Download for offline; play it in Airplane Mode; remove it.
- [ ] Get something; the Live Activity appears, updates while the app is closed, and ends
      with "Ready". The Dynamic Island and Lock Screen both show it.
- [ ] The ready notification opens On Its Way.
- [ ] iPhone Duo: folded, half open (tabletop and book) and open.

### iPad
- [ ] Portrait: the floating tab bar; the sidebar toggle shows Library.
- [ ] Landscape: the sidebar; Edit reorders and hides items, and the order is kept after relaunch.
- [ ] Split View and Slide Over at every width: the layout follows the window.
- [ ] Trackpad: every card highlights under the pointer.
- [ ] Keyboard: ⌘R refreshes, ⌘F opens Search; holding ⌘ lists both.
- [ ] The player full screen, in both orientations.
- [ ] Wording says "iPad", for example "Download to iPad".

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

1. **The web app has no browser tests.** Its 612 backend and 70 frontend Vitest tests check
   logic only. No rendered flow is tested, and nothing checks a narrow window. Add Playwright
   in `malpern/churn`, against the backend with Jellyfin and Servarr stubbed, at a phone and a
   desktop viewport. Start with five flows: sign in, open a title and Play, Request, approve a
   pairing (the TV and iPhone apps depend on it), and On Its Way. Run them in
   `dashboard-image.yml`.
2. **The app UI tests run only on a Mac.** GitHub's hosted runners don't have the Xcode this
   project needs, so CI runs ChurnKit alone. Until a runner can build the apps,
   `Scripts/test.sh` is the gate before merging.
3. **The app models are not unit-tested.** `PhoneModel` and `AppModel` hold sign-in, pairing,
   refresh and download state, and are exercised only through the UI tests. Moving their
   decisions into ChurnKit, as with `ServerDiscovery` and `ArrivalList`, would make them
   testable with `swift test`.
4. **Playback is not automated.** The demo streams Apple's public sample, so a UI test could
   start playback and check that time advances. It needs network access, and it isn't written
   yet.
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
