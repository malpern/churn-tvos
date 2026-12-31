# Getting shows by season and episode: design

Status: built. A show waiting in On Its Way says "Choose seasons" and opens its page.

## The problem

Getting a movie takes one tap: the app adds it to Radarr, picks the best copy for the Apple TV
(`AppleTVPick`) and starts the download. A show doesn't work that way. **Request** adds the
series to Sonarr with every season unmonitored and no search (`addSeriesRequest`,
`monitor: "none"`), so nothing downloads. The apps said "seasons are chosen on the web", but
nothing in the app tells you that, so the button looks finished.

It should work like the iTunes Store: a show's page lists its seasons and episodes, with a
**Get** button on a whole season and on each episode.

## What Churn already does

The server already has everything needed. Only the apps are missing it.

| Need | Churn today |
|---|---|
| Seasons and episodes of a show that isn't downloaded | `GET /api/library/shows/sonarr/:id`: seasons with `episodeCount`, `availableCount`, `downloadingCount`; each episode with `availability` (`jellyfin`, `missing`, `upcoming`) and `download` (progress) |
| Downloads available for a whole season | `GET /api/library/shows/sonarr/:id/releases?season=N`. Whole-season releases carry `mappedEpisodeCount` and `multiSeason`, plus `tier`, `sizeBytes`, `seeders`, `canGrab`, and Churn's own `recommended` |
| Downloads for one episode | the same route with `&episode=M` |
| Starting one | `POST …/releases/grab` with `seasonNumber`, `episodeNumber?`, `releaseId` |
| Speed | adding a show starts searching for every season (`warmSeries`), so the lists are usually ready when the page opens |
| Progress | `GET …/downloads`, and On Its Way (`/api/activity`) already lists show downloads, including whole-season ones (`seasonPack`) |

## The design

### One show page for every show

A show from search or Discover opens the **same page** as a show already in the library. The
page lists what's downloaded, what's downloading and what can be got. There's no separate
Request button.

- **Opening a show that Sonarr doesn't have** adds it, unmonitored and without searching,
  which is what Request does today. Nothing downloads, so this is safe. Then the page loads from
  `shows/sonarr/:id`. Adding is what gets Sonarr to fetch the episode list from TheTVDB, and
  that takes a moment, so the page shows the seasons right away and the episodes as they arrive.
- **The catch:** every show someone merely looks at ends up in Sonarr. That's harmless because
  nothing downloads, but the list grows. Churn could later remove shows that were added more
  than a week ago and never had anything downloaded. An alternative is to add only on the first
  Get. That leaves the page with no episode list until then, so I'd go with adding on open.

### Get a season

Each season has a **Get Season N** button showing its size once known: "Get Season 2 · 14 GB".

1. Fetch that season's downloads.
2. Pick the best **whole-season** download for an Apple TV. That's one that covers every episode
   (`mappedEpisodeCount == episodeCount`, `!multiSeason`), using the same rules as `AppleTVPick`:
   4K that plays directly on a 4K TV, then 1080p, then 720p, with healthy seeding, and at most
   about 40 GB for 4K.
3. **If there's no whole-season download**, get the missing episodes one at a time, the same
   way Get Episode does, with the button showing "Getting 3 of 10". A season that's partly
   downloaded or partly downloading only fetches the rest.
4. If an episode has no download at all, it says so in its row ("Not found yet"), and the
   rest still download.

### Get an episode

Each episode row ends in a button that changes with its state, like iTunes:

| State | Button |
|---|---|
| Can be got | **Get** (down arrow) |
| Picking and starting | a spinner |
| Downloading | a progress ring; tap to cancel (`DELETE …/episodes/:s/:e/download`, which exists) |
| Downloaded | **Play** |
| Not aired yet | the air date, greyed out |
| No download found | "Not found", with a retry |

### Get the whole show

**Get All Seasons** goes in the page's menu, not next to Play, and asks first: "Get all 9
seasons? About 120 GB." It prefers one download that covers every season (`multiSeason`, when
it's sensible). Otherwise it gets the seasons one after another, as above. It's never the
default, because one tap shouldn't fill the disk.

### Keep up with new episodes (phase 2)

For a show still airing: **Get New Episodes** switches on Sonarr monitoring for future episodes,
with automatic search. This **needs a server change**, a route to set a series' monitoring,
because Churn has none today. Until then, new episodes are got by hand like any other.

### On each platform

- **iPhone and iPad:** the existing show page (`TitlePage`) gets the season button in the
  season picker's header and the state button at the end of each episode row. A long press on
  an episode offers Get, Play, Cancel.
- **Apple TV:** a **Get Season** button next to the season tabs. Each episode gets a Get button
  next to its row, and pressing an episode that can't play offers Get.
- **Mac:** the same, plus selecting several episodes (⌘-click or Shift-click) for a **Get N
  Episodes** button, and a right-click menu.
- **Search and Discover rows** for shows change their button from **Request** to **View**, or
  to the show's state ("3 of 9 seasons"), since choosing happens on the page.

### Shared code (ChurnKit)

- `ShowReleases` and `grabShowRelease` in `ChurnClient`, matching the server routes.
- `AppleTVPick` generalised so it can pick from a season's or episode's list as well as a
  movie's, with the whole-season rule.
- A `ShowFetcher`, like `MovieFetcher`, that reports its steps (finding, starting, "3 of 10")
  and returns what started and what wasn't found.
- `ShowEpisode` gains `download` (progress), and `ShowSeason` gains `downloadingCount`. Both are
  already in Churn's responses.
- Tests first, with the server faked: a whole-season download chosen, a fallback to episodes, a
  partly downloaded season, no download found, a 4K TV versus not, and a cancel.

## Order of work

1. ChurnKit: client routes, the pick, `ShowFetcher`, with tests.
2. iPhone and iPad show page, then the Mac and Apple TV.
3. Search and Discover open the show page instead of Request.
4. Server: the monitoring route, then Get New Episodes (phase 2).

## Open questions

- Add a show on open, or only on its first Get? (Recommended: on open.)
- Who may get a whole show? Churn's disk shares (`quota`) already limit grabs per person. Should
  Get All Seasons also ask an admin?
- Specials (season 0): hide them, or list them last? (Recommended: last, collapsed.)
