# Churn across Apple's devices

What the Churn apps (Apple TV, iPhone, iPad, Mac) can do together, what is shipped, and
what is left. The longer research notes are in the session notes, not in the repo.

## Shipped

In TestFlight (Household group) since 2026-12-08, all built from `main` at `8cfb5af`:

| App | Build | New since the 2026-12-07 builds |
| --- | --- | --- |
| iPhone and iPad | 20 | Passkey sign-in in one step; reloads by itself; signing in a waiting Apple TV, with nearby TVs first and an alert when the app is closed |
| Mac | 12 | The same, without the alert; no more Keychain prompts; an AirPlay button in the player |
| Apple TV | 19 | Says on the Wi-Fi which code it shows, so an iPhone or Mac nearby offers to sign it in |

Everything in the ranked plan below marked Done is in these builds. The landing page,
[malpern.github.io/churn-tvos](https://malpern.github.io/churn-tvos/) (`site/`), says what the
apps do and how to get an invitation; it is TestFlight only, never the App Store.

Not yet tried on real devices: signing in a TV from an iPhone or Mac (the prompt, Bonjour and
the alert), the Mac's widgets on screen, and SharePlay between two devices.

## Signing in an Apple TV from an iPhone or Mac

A TV that isn't signed in shows a code. Someone already signed in on an iPhone, iPad or Mac
can sign it in as themselves, without typing anything or scanning the QR code:

- **The app offers it.** While the app is open, it asks Churn which devices are waiting and
  shows "Sign in Living Room TV?" with the code. Sign In asks for Face ID, Touch ID or the
  passcode first; the person checks the TV shows the same code. Don't Allow refuses it, and
  Not Now asks again only if the TV starts over with a new code.
- **Nearby TVs come first.** While it shows its code, the TV says so on the local Wi-Fi
  (Bonjour, `_churn-tv._tcp`, with the code in its TXT record). An iPhone or Mac on the same
  network offers that TV before any other, says "It's on this Wi-Fi", and checks Churn the
  moment it hears one. This is only a hint for which TV is in the room: Churn still decides,
  and the person still checks the code. Each device asks once for local network access.
- **An alert reaches the iPhone with the app closed.** The iPhone gives Churn its push token
  (`POST /api/sign-in-alerts`); when a TV starts signing in, Churn sends "Sign in Living Room
  TV?". Its Sign In and Don't Allow buttons need the phone unlocked, then answer Churn in the
  background. Tapping the alert opens the app's own prompt. Churn sends at most 3 such alerts
  a minute, and the alert says to allow it only if the TV shows that code, because a device
  names itself. A Mac isn't sent these; it relies on Bonjour while open.
- **"Ready to watch." arrives with the app closed**, on iPhone, iPad and Mac. Churn pushes it when a
  title is really in that person's library: one per title, and one for a batch of episodes. An app
  that is running says it itself, with the poster, and tells Churn first
  (`POST /api/ready-alerts/claim`), so nobody hears twice. Tapping it opens the title.

Only a phone or computer can sign in another device; a TV can't. Removing a phone from Churn's
list of devices also signs out the TVs it signed in. These need Churn with device approval and
sign-in alerts (`malpern/churn` #8, #9, #10), shown in `/api/meta` as `device-approval` and
`sign-in-alerts`.

## The Mac app

A native macOS target, `ChurnMac` (`App/Mac`), not Mac Catalyst or "Designed for iPad".
It shares the iPhone's model (`PhoneModel`, `PhoneServices`), the Keychain store, Spotlight and
Siri code, the poster cards and ChurnKit, so sign-in, the library, Get and On Its Way behave
the same and are tested by the same tests. The windows are written for the Mac:

- A sidebar window (Home, On Its Way, Find Something New, Movies, Shows), with search in the
  toolbar, and each section keeping its own pages.
- A Go menu with ⌘1 to ⌘5, ⌘F for Find, ⌘T for the trailer, ⇧⌘↑ back to the top. The library reloads by itself
  when the window comes back to the front, and every five minutes while it is open.
- Title pages with the picture across the window, and the overview beside the poster. Titles
  open in their own window (right-click ▸ Open in New Window). The player is a window of its
  own, with AVKit's controls, full screen, Picture in Picture and an AirPlay button. Its arrow keys
  work as the Apple TV remote does: a press skips ten seconds, holding winds at three speeds.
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

## Next: choosing, watching and learning about films

Agreed 2026-12-25. What is marked done is built (`docs/RATINGS.md`); the rest is not started. Help should match how committed the viewer is: light while
searching, more on a title's page, quiet during the film, and in depth only when asked. In
order; unlike the ranked plan, most of these need the server too.

| # | Feature | Stage | AI |
| --- | --- | --- | --- |
| 1 | **Ratings and review excerpts on the title page**. Done | Deciding | No |
| 1b | **Your rating**, asked for after watching, and used by Recommended for you. Done | Afterwards | No |
| 1c | **AI settings**, and Claude's "Where to go next" on a movie. Done, off by default | Setup | Sets it up |
| 2 | **Title notes**: why watch it, three things to notice without spoilers, and "Came from / led to". Done | Deciding | On request, once per film |
| 3 | **Commentary tracks**: labelled on the film's page, played from there or the player's audio menu. Done | Watching | No |
| 4 | **What to notice** (was "Did you know"): the title notes' things to notice, in the Apple TV player's info panel, and when paused elsewhere. Nothing pops up. Done | Watching | Reuses 2 |
| 4b | **Trailers**: a button on every movie and show, here or not. Done, off by default (below) | Deciding | No |
| 4c | **Watch Later**: save any movie or show, here or not, with a row on Home. A movie leaves once watched, a show once started. Done | Deciding | No |
| 4d | **Directors**: thirty-three of the best known on Discover, modern ones first, each shown by three famous films, as the names mean less, with a story about their style, influences and films. Done | Browsing | Written once, no running cost |
| 5 | **Full film guides** on a director, genre, movement or technique. Every subject opens to films chosen by hand, ten guides are ready-made, and a movie's page leads to the guides it is in. Done | Browsing, search, a movie's page | Ten written once; others on request, then saved |

### Search

Done 2026-12-26, on every app and the web.

- Punctuation, spaces, "the" and numerals don't matter, and words can be in any order.
- When nothing fits, one line offers what was probably meant. The search never changes by itself. A
  title in the library that is a slip away is shown instead, as Closest in your library.
- A person's name finds them, then their films, the library's first.
- On the Apple TV typing is slow, so there is always something to choose under the keyboard: titles
  and people opened from Search before (kept on that Apple TV, for each person), then ways to
  finish what is typed. The other apps don't list recent searches.
- The well-known titles and names come from Wikidata and are part of the server, so what is typed
  goes nowhere new.

### Film guides

Done 2026-12-26, on every app and the web.

- **Every subject opens to films**: 197 genres, movements, countries and techniques each have a picture, a
  line and about fifteen films in themed rows, chosen by hand, with how many are here. That needs no
  Claude and costs nothing. A guide is an extra, offered under the films; only pressing
  Write the Guide writes one. It appears there section by section, then belongs to the whole
  household. The list is `subjects.json` on the server, so changing it needs no new app.
- **Never a dead end**: every subject and guide ends with Keep Exploring, four related subjects. A finished
  guide also has More to Watch, the subject's films it didn't show.
- Search for a subject and it is below the results. A director without a story has no films chosen, so
  there Churn offers to write a guide. The thirty-three directors with a story open that.
- **Ready-made**: ten come with the server (heists, time travel, superheroes, gangsters, plot twists,
  car chases, Pixar, Studio Ghibli, film noir, spaghetti westerns), so they cost nothing and are there
  with Claude off.
- **From a movie**: its page has Guides and Stories, with every finished guide, director and story that
  recommends it, whether or not the movie is here. One only mentioned in passing doesn't count. This
  Day in Fiction opens those pages, so it leads there too.
- **Onwards**: the first mention of a director who has a story links to it; on Apple TV, where text
  can't be followed, the page ends with a Directors Mentioned row. A director's own page has a card for
  their story, matched by who they are on TMDB, not by name. A guide or story says how many of its
  films are here ("You have 7 of these 11 films"), and marks the ones this person has watched.
- **Browse**, at the top of Discover, is five pictures: Genres, Best Picture Winners, Cult Classics, TV Series
  and Today in Fiction. Cult Classics opens the Cult films subject. TV Series has thirty shows in five
  rows, kept in the app. Every one of these pages but Today in Fiction ends with Keep Exploring. A Churn without
  subjects shows symbols for pictures and a short list of cult films.
- **Browsing**: Discover has a Guides row, the finished ones first, then six subjects to try, others
  each day. See All has one finished guide large at the top, another each day, then every subject by
  its picture: genres, movements, countries and filmmaking. Directors without a story are only in
  search, as there are thousands.
- Claude searches the web first (interviews, critics, archives), then writes from what it found
  and the Wikipedia article. A paragraph whose words can't be found in a source is dropped, a
  second pass drops any that its source doesn't bear out, and the pages used are linked at the
  end. With nothing usable from the web, no guide is saved.
- About two minutes and, by estimate, 50 cents each. Most of that is the searching.
- Not built: removing a guide or having it written again.

### Trailers

- Churn's server fetches a trailer and keeps the 40 watched last, so every device plays it in its
  own player and nothing opens or embeds YouTube.
- It is fetched once a title's page has been open for a second, so it is usually there when someone
  presses Trailer. Pressed at once, it takes a few seconds, nearly all of it YouTube's answer, which
  says nothing about how far along it is: so a spinner, after a second, and no progress bar.
- At most 30 an hour are fetched this way, and none for ten minutes after YouTube refuses one.
- **An extra, off until an administrator turns it on** in Settings, Extras: YouTube's terms don't allow it.
- Off, or when YouTube refuses, the button opens YouTube instead.
- The button appears only when there is a trailer. Movies are looked up without a key; shows need
  TMDB's, or a trailer Jellyfin knows.

### Next: a Fire TV app

Agreed 2026-12-26. For people who run their own Churn server (this fork's,
which has code sign-in, ratings and notes) and watch on a Fire TV Stick a few years old.

- A real Android TV app modelled on the Apple TV one, not the web page in a frame. The web's TV
  layout works in the stick's browser today, but it feels like a web page: the focus ring is cut
  off, focus stops at "See all" and scroll buttons on the way to a poster, and a browser can't play
  common soundtracks such as Dolby without converting them.
- **First version:** find the server and approve a code on a phone, Home, film and show pages,
  search, and the stick's own video player with skipping, subtitles and audio. Requests come next.
- **Built for the oldest 4K stick** (Fire TV Stick 4K, 2018): Fire OS 6, which is Android 7.1 (API 25),
  32-bit apps, 1.5 GB of memory. It plays 4K H.264 and HEVC with HDR10 and Dolby Vision, and Dolby
  Digital Plus sound, but not AV1. What runs well there runs on the later ones.
- **Built 2026-12-26** (`FireTV/`): it finds the server, signs in by a code approved on a phone, and
  shows Home and plays from the real library. A film the TV can't show is asked for again, converted.
  Film and show pages, search, subtitles and audio, Skip Intro and the next episode are there as well.
- **Next, before a friend tries it:** a signed app they can install, and a way to update it.
- No stick of our own, so the friend's is the first real one. Until then speed, 4K, HDR and Dolby are
  untested, and the app has to cope by itself with what it finds.
- Build in the Android TV emulator. On Apple silicon the
  TV emulator starts at Android 12, so check Android 7.1 separately.
- Fire OS only. Newer sticks with Vega OS need a separate app from Amazon's store.
- Earlier research is in the server repository, `plans/fire-tv-release.md`. It recommends wrapping
  the web app; this decision replaces that.

### Later: Churn's server as a Mac app

Started 2026-12-26. **It must be trivial to install and run:** drag, open, choose a name and
password, play. The app updates itself with Sparkle. The server inside comes from a signed list of
versions, so it can follow this household's fork now and upstream later without a new app. For someone who isn't technical and has a spare Mac to
leave running. Not for Micah's own setup, which stays on linux.

- **A small Mac app that runs Churn's Linux server, unchanged, in a hidden virtual machine.** Not
  a Mac port: the protection that keeps downloads inside the VPN depends on Linux networking.
  Upstream's own installer and updater do the work, so it stays easy to keep up to date.
- **What someone does:** open the app, choose a name and password, drop a film on the window, and
  scan a code with their iPhone or Apple TV. Films go in Movies/Churn unless they pick a drive.
  Finding new films needs a paid VPN account, so it is a separate, later step.
- Apple silicon only. Downloaded directly, not from the App Store.
- **First step:** run the unmodified installer in a Linux virtual machine on a Mac, and check VPN
  isolation, an external drive, playback, a power cut and an update.
- **Test in the VM lab's Macs:** a clean Mac each time for installing, permissions and first run.
  A Mac that is itself a virtual machine can't run the hidden one (Apple says so), so there the
  server is a stand-in, and the real one is tested on the Mini.
- **Hard parts:** starting again unattended after a power cut (FileVault, login, sleep), converting
  video without the Mac's video hardware, notifications without our private Apple key, and
  finding the server in a home without Tailscale.

Later, if those prove useful: notes tied to scenes (subtitles could give the timing), synced
commentary from podcasts (different cuts drift out of step), and pages that teach one technique.
Double features were dropped on 2026-12-26: "Came from / led to", "Where to go next", guides and
directors already say what to watch next to a film, and why.

### Ratings and reviews

- **One score, not a row of them.** Rotten Tomatoes leads, with its own tomato or splat so it is
  recognized. Metacritic is used when there is no Tomatometer, and otherwise appears only in the
  detail. No score means nothing is shown: no dash, no zero.
- **Very short review excerpts** with the critic and publication, each opening the full review.
- Radarr's film data already carries Rotten Tomatoes and Metacritic scores (seen for the films
  tried); Churn's server passes on only one IMDb or TMDB number.
- That data has no reviews. Wikipedia's reception sections often quote critics and link to the
  source (5 of 7 films tried had linked quotes), so they are the first source to try.
- Rotten Tomatoes says using its data needs a request to it, attribution wherever a score
  appears, and a link to the film's page. Settle this before Churn goes beyond the household.
- Register Churn with MDBList before other people install it, so they approve a code instead of
  finding a key. The sign-in is built, and stays hidden until the server has a client ID
  (`docs/RATINGS.md`). Micah has to do the registering, from their MDBList account.

### Your rating

- Built, in every app and on the web. Churn asks once, after the film ends, or when someone
  leaves as the credits start or after nine tenths of it. Never during the film, never twice (on
  any device), and easy to ignore. It can be changed on the title page.
- A show is rated as a whole, and asked about when a season is finished.
- Three choices: **Not for me**, **Liked it**, **Loved it**. Quick with a TV remote, and clearer
  than stars about what to do next.
- Ratings belong to a person, not the household.
- **Recommendations.** Loved it counts like a favourite and suggests similar films; Liked it counts a
  little more than played; Not for me stops the film counting for its genres, takes a little away,
  and never suggests others. One dislike doesn't bury a genre. Stopping early is not a dislike.
- Say why: "Because you loved Yojimbo".

### AI settings

- In Churn's settings, for the whole household, changed by an admin, and **off by default**. When
  off, no AI feature appears anywhere, not even as an invitation.
- The household's own Claude API key, kept on the server like the TMDB key: never shown again,
  never sent to the apps. Test it when saved, and offer Remove.
- A monthly spending limit, what has been spent so far, and a plain sentence on what is sent to
  Claude (film titles and source text, not what anyone has watched).

### Came from / led to

- **Skip films in the same series.** The title page already has a row for the series, so a sequel,
  prequel or remake inside it is never listed here.
- Show only influences from outside the series that a source supports. If there are none, show
  nothing.

### Commentary

- **Play (done):** a film whose file has a commentary says "Commentary" on its page and plays
  it from there, for that viewing only. The player's own audio menu switches at any moment.
  The media worker keeps the tracks' names where Jellyfin and Apple's players look for them.
- **Identify (done, by name only):** the file's own labels (the "comment" flag, or a title such as "Director's
  commentary"). Finding one by its sound was considered and dropped on 2026-12-26.
- **Tracks without a name (done):** the Commentary button's menu, or "Other Audio" on a film without one, lists them by what is known
  ("Track 2: English, stereo") and plays the one chosen. Churn doesn't guess what they are.
- AI notes are never presented as the director's or anyone else's words.

### Rules for anything written by AI

- **Only when asked**, then saved. No batches made ahead of time, and no AI while typing.
- The voice is a knowledgeable friend. It covers the best films on a subject, and marks the
  ones already in the library.
- Written only from sources it can cite. "Influenced by" needs a source that says so;
  otherwise it is a comparison. A shared actor or a likeness is not influence.
- Every film is checked to exist, and the text is fact-checked before it is saved.
- No spoilers before or during the film.

Ten sample guides (2026-12-25) took 12 to 20 seconds to start and about 30 to finish, plus 7
to 16 for checking, at roughly 9 to 15 cents each at list prices. That is too slow and costly
to make in advance. Title notes take 9 to 26 seconds and about 2 to 5 cents (2026-12-26).

### To settle first

- **TMDB's API terms** bar use in connection with AI applications: ask TMDB in writing before
  any AI feature ships (planned for January 2027). The samples used Wikipedia and Wikidata only.
- The terms for showing Rotten Tomatoes and Metacritic scores, and critics' excerpts.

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
- **Time Sensitive notifications** are reserved for server VPN warnings on iPhone and Mac.
  A Focus can let those through when enabled in Settings. “Ready to watch” notices use
  normal priority and the default sound. VPN recovery notices have no sound.
- **SharePlay**: done (`Shared/WatchTogether.swift`). Watch Together on a title page (iPhone,
  iPad, Mac) starts it in a FaceTime call, or offers to start one. Every device in the call
  opens the title from its own Churn sign-in, and AVKit keeps the players in step; going on to
  the next episode takes everyone along. Apple TV joins when a call is handed to it. Each
  person needs access to the same Churn; in TestFlight, not yet tried between real devices.

The Mac's Debug build is signed ad hoc, and macOS won't launch an ad hoc app that claims
these, so they are only in its Release entitlements (`Mac/Churn.Release.entitlements`).

## Not doing, and why

- **After the film** (what you may have missed, and what to watch next). Dropped 2026-12-26: it
  sounds annoying. The rating question is all Churn asks when a film ends.
- **Syncing sign-ins through iCloud Keychain.** Each device has its own token, so one can be
  removed from Churn's list of paired devices without signing out the rest.
- **Passkeys stored by the app, and universal links.** Both need one domain Apple can check,
  but every household runs Churn at its own address. Signing in with a passkey works through
  Churn's own sign-in page instead.
- **Handoff to and from Apple TV.** tvOS has no Handoff for this.

## Server follow-ups (`malpern/churn`)

1. **A web page per title** (for example `/title/<id>`), so Handoff can fall back to the browser
   on a device without the app.
2. **A relay domain for universal links**, if wanted later: one domain the apps own that
   redirects to each household's Churn.
