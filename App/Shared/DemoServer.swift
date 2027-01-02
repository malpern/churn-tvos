import ChurnAPI
import Foundation
import Synchronization

/// Where the demo Churn pretends to be (an address that never resolves).
enum Demo {
    static let baseURL = URL(string: "https://churn.demo.invalid")!

    /// Whether this Debug build uses the made-up Churn. In a simulator it
    /// always does, unless launched with CHURN_DEMO=0: iOS can start the app
    /// by itself (for a Live Activity, say) without the settings a test
    /// launched it with, and it would then go looking for a real server.
    static func isOn(_ environment: [String: String] = ProcessInfo.processInfo.environment, simulator: Bool = inSimulator) -> Bool {
        environment["CHURN_DEMO"].map { $0 == "1" } ?? simulator
    }

    static var inSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }
}

#if DEBUG

/// A made-up Churn in memory, for Debug builds launched with CHURN_DEMO=1:
/// it pairs at once, has a small library, answers searches, and pretends to
/// download what is got, so every screen can be seen in the simulator
/// without a real server or a real request.
final class DemoServer: HTTPTransport {
    private struct State {
        /// Radarr ids of movies got, with when their download started.
        var started: [Int: Date] = [:]
		var pendingMovie = ProcessInfo.processInfo.environment["CHURN_DEMO_INBOX"] == "1"
        var downloadQuality = "automatic"
        var nextId = 100
        var added: [String: Int] = [:]
        /// Where playback stopped, by item, from the player's reports.
        var positions: [String: Int] = ["j1": Ticks.ticks(150)]
        /// Show episodes got, by "sonarrId-season-episode", with when their download started.
        var episodes: [String: Date] = [:]
        /// Extras connected, and ones not to suggest again.
        var keys: Set<String> = ["trailers"]
        /// Trailers asked for, and when: they take a moment the first time.
        var trailers: [String: Date] = [:]
        var quiet: Set<String> = []
        var aiOn = false
        var aiLimit = 500
        var askedClaude = false
        /// How often the notes on a movie were looked at since someone asked for them.
        var notesSeen: [Int: Int] = [:]
        /// The same for guides.
        var guidesSeen: [String: Int] = [:]
        /// This person's ratings by "kind/tmdbId"; an empty one was only asked about.
        var yourRatings: [String: String] = [:]
        /// Titles saved for later as "kind-id", newest first.
        var watchLater: [String] = []
    }
    private let state = Mutex(State())
    /// Whether to hand out the titles' real artwork, loaded live from TMDB and
    /// TheTVDB. Off in tests, which never touch the network.
    let artwork: Bool

    /// A UI test's own movie, played and downloaded as Paddington 2 and every episode
    /// (CHURN_DEMO_MOVIE, an address on this machine), so it needs no internet.
    private let movie: String?

    init(artwork: Bool = false, movie: String? = ProcessInfo.processInfo.environment["CHURN_DEMO_MOVIE"]) {
        self.artwork = artwork
        self.movie = movie
        // CHURN_DEMO_POSITION: how many seconds of Paddington 2 were watched before.
        if let seconds = ProcessInfo.processInfo.environment["CHURN_DEMO_POSITION"].flatMap(Double.init) {
            state.withLock { $0.positions["j2"] = Ticks.ticks(seconds) }
        }
        // CHURN_DEMO_SAVED=1: a movie nobody has yet is on the Watch Later list.
        if ProcessInfo.processInfo.environment["CHURN_DEMO_SAVED"] == "1" {
            state.withLock { $0.watchLater = [DemoTitle.named("Perfect Days")!.key] }
        }
    }

    /// The library: its Jellyfin ids and titles.
    private static let owned: [(id: String, title: String)] = [("j1", "Arrival"), ("j2", "Paddington 2"), ("j3", "The Bear")]

    private static var library: [[String: Any]] { owned.map { libraryEntry(id: $0.id, DemoTitle.named($0.title)!) } }

    /// What can be found and got: everything but the show already in the library.
    private static let catalogue = DemoTitle.all.filter { $0.title != "The Bear" }

    private static func libraryEntry(id: String, _ title: DemoTitle) -> [String: Any] {
        var entry: [String: Any] = ["id": id, "name": title.title, "type": title.kind == "movie" ? "Movie" : "Series",
                                    "year": title.year, "overview": title.overview, "rating": title.rating,
                                    "runtimeMinutes": title.runtime]
        entry["genres"] = title.genres
        entry["addedAt"] = id == "j1" ? "2026-01-01T10:00:00.000Z" : "2026-02-01T10:00:00.000Z"
        if id != "j2" { entry["addedBy"] = ["id": "demo", "name": "Sam"] }
        entry["officialRating"] = title.certificate
        entry[title.kind == "movie" ? "tmdbId" : "tvdbId"] = title.id
        // The Bear on TMDB, as Churn would say.
        if title.kind != "movie" { entry["tmdbId"] = 136_315 }
        return entry
    }

    /// The title a library or download id stands for.
    private func title(forItem id: String) -> DemoTitle? {
        if let owned = Self.owned.first(where: { $0.id == id }) { return DemoTitle.named(owned.title) }
        if DemoTitle.episodes.contains(where: { $0.id == id }) { return DemoTitle.named("The Bear") }
        guard id.hasPrefix("d"), let number = Int(id.dropFirst()) else { return nil }
        let added = state.withLock { $0.added }
        guard let key = added.first(where: { $0.value == number })?.key else { return nil }
        return Self.catalogue.first { $0.key == key }
    }

    /// The real picture for a library item, where the apps would ask Churn for one.
    func artworkURL(itemId: String, kind: ChurnClient.ImageKind) -> URL? {
        guard artwork else { return nil }
        if let episode = DemoTitle.episodes.first(where: { $0.id == itemId }) { return URL(string: episode.still) }
        guard let title = title(forItem: itemId) else { return nil }
        return URL(string: kind == .backdrop ? title.backdrop : title.poster)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .milliseconds(250))
        let url = request.url!
        let path = url.path.replacingOccurrences(of: "/api/v1/", with: "")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let json: Any
        switch (request.httpMethod ?? "GET", path) {
        case (_, ""), (_, "/"):
            json = [:] as [String: Any]
        case (_, "meta"):
            json = ["api": ["versions": [1], "current": 1], "features": ["device-pairing", "playback-client-tvos"]]
        // CHURN_DEMO_HOUSE_TV=1: a made-up TV that Churn can open its app on.
        case (_, "apple-tvs"):
            json = ["tvs": PlayOnTV.demoHouseTV ? [["id": "media_player.bedroom", "name": "Bedroom"]] : []]
        case let ("POST", p) where p.hasPrefix("apple-tvs/"):
            try await Task.sleep(for: .seconds(2))
            json = [:] as [String: Any]
        case ("POST", "tv/pair/start"):
            json = ["code": "DEMO42", "pollToken": "poll", "approvePath": "/pair/DEMO42",
                    "pollIntervalSeconds": 1, "expiresAt": "2099-01-01T00:00:00Z"]
        case (_, "tv/pair/DEMO42"):
            json = ["status": "approved", "token": "demo-token", "user": Self.user]
        case (_, "settings/download-quality"):
            json = state.withLock { s in
                if request.httpMethod == "PUT", let value = body["downloadQuality"] as? String {
                    s.downloadQuality = value
                }
                return ["downloadQuality": s.downloadQuality]
            }
        case (_, "auth/session"):
            json = ["authenticated": true, "user": Self.user]
        case (_, "library"):
            json = ["state": "ok", "items": Self.library + arrived()]
        case let (_, p) where p.hasPrefix("library/images/"):
            let id = String(p.dropFirst("library/images/".count))
            let kind = ChurnClient.ImageKind(rawValue: query.first { $0.name == "type" }?.value ?? "") ?? .primary
            guard let real = artworkURL(itemId: id, kind: kind),
                  let (data, response) = try? await URLSession.shared.data(from: real),
                  (response as? HTTPURLResponse)?.statusCode == 200 else {
                return try respond(url, status: 404, ["error": ["code": "not_found", "message": "No picture."]])
            }
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!)
        case (_, "library/resume"):
            json = ["state": "ok", "items": continueWatching()]
        // Paddington 2 has two commentaries, and a track nobody named.
        case let (_, p) where p.hasPrefix("library/movies/jellyfin/"):
            let id = String(p.dropFirst("library/movies/jellyfin/".count))
            var detail: [String: Any] = ["state": "ok", "jellyfinId": id,
                                         "movie": ["title": Self.library.first { $0["id"] as? String == id }?["name"] ?? "Demo"]]
            if id == "j2" {
                // CHURN_DEMO_COMMENTARY=0 leaves only the unnamed track.
                if ProcessInfo.processInfo.environment["CHURN_DEMO_COMMENTARY"] != "0" {
                    detail["commentary"] = [["index": 2, "name": "Director's Commentary"], ["index": 3, "name": "Cast Commentary"]]
                }
                detail["unnamedAudio"] = [["index": 4, "name": "Track 4: English, stereo"]]
            }
            json = detail
		case ("GET", "iphone-downloads"):
			json = ["phones": [["id": "demo", "name": "iPhone"]]]
		case ("POST", "iphone-downloads"):
			json = [:] as [String: Any]
		case ("POST", "iphone-downloads/inbox"):
			let accepted = (body["received"] as? [String])?.contains("demo") == true
			let queued = state.withLock { s in
				if accepted { s.pendingMovie = false }
				return s.pendingMovie
			}
			json = ["phoneId": "demo", "requests": queued ? [["id": "demo", "itemId": "j1"]] : []]
        case let (_, p) where p.hasPrefix("library/shows/jellyfin/"):
			if p == "library/shows/jellyfin/j3", ProcessInfo.processInfo.environment["CHURN_DEMO_MISSING"] != nil {
				var show = Self.show
				show["sonarrId"] = 1
				show["defaultSeason"] = 3
				show["seasons"] = [["seasonNumber": 3, "name": "Season 3", "episodeCount": 5, "availableCount": 0]]
				let got = state.withLock { $0.episodes }
				show["episodes"] = ["Tomorrow", "Next", "Doors", "Violet", "Children"].enumerated().map { index, title in
					let key = "1-3-\(index+1)"
					var ep: [String: Any] = ["key": key, "seasonNumber": 3, "episodeNumber": index+1, "title": title, "availability": "missing", "airDate": "2025-10-16T02:00:00Z"]
					if got[key] != nil { ep["download"] = ["status": "downloading", "progress": 20] }
					return ep
				}
				json = show
			} else { json = Self.show }
        case let ("POST", p) where p.hasPrefix("library/shows/sonarr/") && p.hasSuffix("/releases/grab"):
			if p.hasPrefix("library/shows/sonarr/1/"), ProcessInfo.processInfo.environment["CHURN_DEMO_MISSING"] == "reject" {
				return try respond(url, status: 502, ["error": ["code": "download_unconfirmed",
					"message": "Churn couldn’t confirm this download. Check Downloads before trying another copy."]])
			}
            json = grabEpisodes(sonarrId: Int(p.split(separator: "/")[3]) ?? 0, body)
        case let (_, p) where p.hasPrefix("library/shows/sonarr/") && p.contains("/releases"):
            json = showReleases(query)
        case let ("DELETE", p) where p.hasPrefix("library/shows/sonarr/") && p.hasSuffix("/download"):
            let parts = p.split(separator: "/")
            state.withLock { _ = $0.episodes.removeValue(forKey: "\(parts[3])-\(parts[5])-\(parts[6])") }
            json = [:] as [String: Any]
        case let (_, p) where p.hasPrefix("library/shows/sonarr/"):
            json = sonarrShow(Int(p.split(separator: "/")[3]) ?? 0)
        case _ where url.path.hasPrefix("/api/playback/items/") && url.path.contains("/subtitles/"):
            // Plain text, not JSON: made-up captions for the demo's 10-second file.
            let language = url.path.hasSuffix("/3") ? "es" : "en"
            return (Data(Self.captions(language).utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        case let ("POST", p) where p.hasPrefix("playback/items/"):
            // With a test's movie, only the final report counts, and it is slow
            // to arrive, as over a phone's connection: an app that doesn't
            // wait for it shows the old position.
            if movie != nil {
                guard p.hasSuffix("/stop") else { json = [:] as [String: Any]; break }
                try await Task.sleep(for: .seconds(1.5))
            }
            let parts = p.split(separator: "/")
            if let ticks = body["positionTicks"] as? Int, parts.count == 4 {
                state.withLock { $0.positions[String(parts[2])] = ticks }
            }
            json = [:] as [String: Any]
        case let (_, p) where p.hasPrefix("playback/items/"):
            json = ["state": "ok", "item": playback(String(p.split(separator: "/")[2]))]
        case (_, "library/requested"):
            json = ["items": requestedShows()]
        case (_, "activity"):
            json = ["items": downloads()]
        case (_, "search"):
            json = search(query.first { $0.name == "q" }?.value ?? "")
        // Finding something new: the catalogue in a few rows.
        case (_, "recommendations/movies"):
            json = recommendations()
        case let (method, p) where p.hasPrefix("your-ratings"):
            json = yourRatings(method, p, body)
        case let (method, p) where p.hasPrefix("watch-later"):
            json = watchLater(method, p)
        case (_, "discover/movies"):
            json = ["state": "ok", "rows": [
                ["id": "trending", "title": "Trending", "results": results(movies: true)],
                ["id": "popular", "title": "Popular", "results": Array(results(movies: true).reversed())],
            ]]
        case let (_, p) where p.hasPrefix("ratings/"):
            json = ratings(Int(p.split(separator: "/").last ?? "") ?? 0, extras: state.withLock { $0.keys.contains("mdblist") })
        case let (method, p) where p.hasPrefix("trailers/"):
            json = trailer(p, asking: method == "POST")
        case let (method, p) where p.hasPrefix("film-ideas/"):
            json = filmIdeas(asking: method == "POST")
        case let (method, p) where p.hasPrefix("title-notes/"):
            json = titleNotes(Int(p.split(separator: "/").last ?? "") ?? 0, asking: method == "POST")
        case ("PUT", "settings/connections/claude/options"):
            state.withLock {
                $0.aiOn = body["enabled"] as? Bool ?? false
                $0.aiLimit = body["monthlyLimitCents"] as? Int ?? 500
            }
            json = connections()
        case let (method, p) where p.hasPrefix("settings/connections"):
            let parts = p.split(separator: "/").map(String.init)
            if method == "PUT", body["apiKey"] as? String == "wrong" {
                return try respond(url, status: 400, ["error": ["code": "invalid_key", "message": "That key wasn't accepted."]])
            }
            if parts.count > 2 {
                state.withLock {
                    switch method {
                    case "PUT": $0.keys.insert(parts[2])
                    case "POST" where parts.last == "on": $0.keys.insert(parts[2])
                    case "DELETE": $0.keys.remove(parts[2])
                    default: $0.quiet.insert(parts[2])
                    }
                }
            }
            json = connections()
        case (_, "stories"):
            json = ["stories": [["id": "demo", "title": "Films Worth Staying In For", "kicker": "Demo story",
                                 "subtitle": "A made-up article showing what a story can hold"]]]
        case (_, "stories/demo"):
            json = story()
        case (_, "directors"):
            json = ["directors": directors()]
        case let (_, p) where p.hasPrefix("stories/director-"):
            let id = p.dropFirst("stories/".count)
            let director = Self.directors.first { $0["id"] == String(id) } ?? [:]
            json = story().merging(director) { $1 }.merging(["kicker": "Directors", "director": true]) { $1 }
        case (_, "guides"):
            json = guideCatalogue()
        case let (_, p) where p.hasPrefix("guides/movie/"):
            let id = Int(p.split(separator: "/").last ?? "")
            let isIn = guideFilms().contains { $0["tmdbId"] as? Int == id }
            json = ["guides": isIn ? [readyGuide()] : [],
                    "stories": isIn ? [firstDirector()] : []]
        case let (_, p) where p.hasPrefix("guides/") && p.hasSuffix("/films"):
            json = subjectFilms(String(p.split(separator: "/")[1]))
        case let (method, p) where p.hasPrefix("guides/"):
            json = guide(String(p.dropFirst("guides/".count)), asking: method == "POST")
        case (_, "discover/this-day"):
            json = Self.fictionCalendar
        case let (_, p) where p.hasPrefix("recommendations/similar/"):
            let id = Int(p.split(separator: "/").last ?? "")
            let others: [[String: Any]] = results(movies: true).filter { ($0["tmdbId"] as? Int) != id }
            json = ["state": "ok", "results": others]
        case let (_, p) where p.hasPrefix("recommendations/collection/"):
            if p.hasSuffix("/438631") || p.hasSuffix("/693134") {
                json = ["state": "ok", "collection": ["tmdbId": 726_871, "name": "Dune Collection", "results": dunes()]]
            } else {
                json = ["state": "ok"]
            }
        case ("POST", "recommendations/hidden"), (_, _) where path.hasPrefix("recommendations/favorites/"):
            json = [:] as [String: Any]
        case (_, "learn"):
            json = ["state": "ok", "interests": ["set": true, "topics": ["space", "cooking"]],
                    "subjects": [["id": "space", "label": "Space"], ["id": "food", "label": "Food"], ["id": "music", "label": "Music"]],
                    "rows": [["id": "learn:popular", "title": "Popular documentaries", "results": results(movies: false)]]]
        case let (_, p) where p.hasPrefix("learn/subjects/"):
            let id = String(p.split(separator: "/").last ?? "")
            json = ["state": "ok", "subject": ["id": id, "label": id.capitalized],
                    "rows": [["id": "learn:\(id)", "title": "Worth an evening", "results": results(movies: false)]]]
        case let (_, p) where p.hasPrefix("cast/"):
            let title = title(forItem: String(p.dropFirst("cast/".count)))
            json = ["state": "ok", "cast": (title?.cast ?? []).map(credit), "crew": (title?.crew ?? []).map(credit)]
        case let (_, p) where p.hasPrefix("person/"):
            json = person(String(p.dropFirst("person/".count)))
        case ("POST", "requests"):
            let key = "\(body["kind"] ?? "")-\(body["tmdbId"] ?? body["tvdbId"] ?? "")"
            let id = state.withLock { s -> Int in
                if let id = s.added[key] { return id }
                s.nextId += 1
                s.added[key] = s.nextId
                return s.nextId
            }
            json = ["status": "added", "title": "", "id": id]
        case let ("POST", p) where p.hasSuffix("/releases/grab"):
            let id = Int(p.split(separator: "/")[2]) ?? 0
            state.withLock { $0.started[id] = .now }
            json = [:] as [String: Any]
        case let ("DELETE", p) where p.hasPrefix("library/movies/radarr/") && p.hasSuffix("/download"):
            let id = Int(p.split(separator: "/")[3]) ?? 0
            state.withLock { _ = $0.started.removeValue(forKey: id) }
            json = ["status": "cancelled", "service": "radarr", "queueRemoved": 1]
        case let (_, p) where p.hasSuffix("/releases"):
            // CHURN_DEMO_CINEMA=1: all there is was filmed in a cinema.
            let cinema = ProcessInfo.processInfo.environment["CHURN_DEMO_CINEMA"] == "1"
            json = ["state": "ready", "fetchedAt": ISO8601DateFormatter().string(from: .now), "groups": [[
                "tier": 3, "label": "2160p", "releases": [[
                    "id": "r1", "title": cinema ? "Demo.2160p.HDTS.H.265" : "Demo.2160p.WEB-DL.DDP5.1.H.265", "canGrab": true,
                    "seeders": 120, "sizeBytes": 18_000_000_000.0, "protocol": "torrent", "cam": cinema,
                ]],
            ]]]
        default:
            return try respond(url, status: 404, ["error": ["code": "not_found", "message": "Not in the demo."]])
        }
        if var list = json as? [String: Any], list["groups"] != nil {
            list["downloadQuality"] = state.withLock { $0.downloadQuality }
            return try respond(url, status: 200, list)
        }
        return try respond(url, status: 200, json)
    }

    // MARK: Watching

    /// Apple's public sample stream stands in for every title: about ten minutes long.
    private static let stream = "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"
    private static let runtime = Ticks.ticks(600)
    /// Paddington 2 plays a public 10-second, 30 MB MP4 instead, so a plain file download can be tried too.
    private static let file = "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_30MB.mp4"

    private static var show: [String: Any] {
        let bear = DemoTitle.named("The Bear")!
        return ["series": ["title": bear.title, "year": bear.year, "overview": bear.overview, "network": bear.network ?? "",
                           "rating": bear.rating],
         "defaultSeason": 2,
         "seasons": [1, 2].map { ["seasonNumber": $0, "name": "Season \($0)", "episodeCount": 3, "availableCount": 3] },
         "episodes": DemoTitle.episodes.map { e in
             ["key": e.id, "seasonNumber": e.season, "episodeNumber": e.number, "title": e.title,
              "runtimeMinutes": e.runtime, "availability": "jellyfin", "jellyfinId": e.id,
              "played": e.season == 1, "overview": e.overview] as [String: Any]
         }]
    }

    private func continueWatching() -> [[String: Any]] {
        let positions = state.withLock { $0.positions }
        var items: [[String: Any]] = positions.compactMap { id, ticks in
            guard ticks > 0 else { return nil }
            if let movie = Self.library.first(where: { $0["id"] as? String == id }) {
                return ["id": id, "kind": "movie", "title": movie["name"]!, "positionTicks": ticks,
                        "runtimeTicks": Self.runtime, "playedPercentage": Double(ticks) / Double(Self.runtime) * 100]
            }
            guard let e = DemoTitle.episodes.first(where: { $0.id == id }) else { return nil }
            return ["id": id, "kind": "episode", "title": "The Bear", "episodeTitle": e.title, "seasonNumber": e.season,
                    "episodeNumber": e.number, "seriesId": "j3", "positionTicks": ticks, "runtimeTicks": Self.runtime,
                    "playedPercentage": Double(ticks) / Double(Self.runtime) * 100]
        }
        if !positions.keys.contains(where: { $0.hasPrefix("e") }) {
            items.append(["id": "e202", "kind": "episode", "title": "The Bear", "episodeTitle": "Pasta", "seasonNumber": 2,
                          "episodeNumber": 2, "seriesId": "j3", "positionTicks": 0, "runtimeTicks": Self.runtime,
                          "playedPercentage": 0.0, "upNext": true])
        }
        return items
    }

    private func playback(_ id: String) -> [String: Any] {
        var item: [String: Any] = ["id": id, "type": "Movie", "streamUrl": Self.stream, "playbackMethod": "hls",
                                   "quality": "max", "runtimeTicks": Self.runtime, "subtitles": [] as [Any],
                                   "positionTicks": state.withLock { $0.positions[id] ?? 0 }]
        if let index = DemoTitle.episodes.firstIndex(where: { $0.id == id }) {
            let e = DemoTitle.episodes[index]
            item["name"] = e.title
            item["type"] = "Episode"
            item["seriesId"] = "j3"
            item["seriesName"] = "The Bear"
            item["seasonNumber"] = e.season
            item["episodeNumber"] = e.number
            item["segments"] = ["intro": ["startSec": 3, "endSec": 40], "outro": ["startSec": 560, "endSec": 600]]
            if index + 1 < DemoTitle.episodes.count {
                let n = DemoTitle.episodes[index + 1]
                item["nextEpisode"] = ["id": n.id, "name": n.title, "seasonNumber": n.season, "episodeNumber": n.number]
            }
            if let movie {
                item["streamUrl"] = movie
                item["playbackMethod"] = "direct"
            }
        } else {
            let film = Self.library.first { $0["id"] as? String == id }
            item["name"] = film?["name"] ?? "Demo"
            item["overview"] = film?["overview"]
        }
        if id == "j2" {
            item["streamUrl"] = movie ?? Self.file
            item["playbackMethod"] = "direct"
            item["runtimeTicks"] = movie == nil ? Ticks.ticks(10) : Self.runtime
            // The file has no subtitles of its own, so captions are drawn over it.
            item["subtitles"] = [
                ["index": 2, "title": "English SDH", "language": "eng", "url": "/api/playback/items/j2/subtitles/2"],
                ["index": 3, "title": "Español", "language": "spa", "url": "/api/playback/items/j2/subtitles/3"],
            ]
        }
        return item
    }

    private static func captions(_ language: String) -> String {
        let lines = language == "es"
            ? ["Un conejo grande se despierta.", "[pájaros cantando]", "Hace un día precioso."]
            : ["A big rabbit wakes up.", "[birds singing]", "It's a lovely day."]
        return "WEBVTT\n\n" + lines.enumerated().map { index, line in
            String(format: "00:00:%02d.000 --> 00:00:%02d.500\n%@\n", index * 3 + 1, index * 3 + 3, line)
        }.joined(separator: "\n")
    }

    /// CHURN_DEMO_ADMIN=1: Sam looks after this Churn, and sees its extras.
    private static var user: [String: Any] {
        ["id": "demo", "name": "Sam", "isAdmin": ProcessInfo.processInfo.environment["CHURN_DEMO_ADMIN"] == "1"]
    }

    // MARK: Ratings, suggestions and extras

    /// Made-up scores and reviews. Arrival's audience disagrees; the rest agree.
    private func ratings(_ id: Int, extras: Bool) -> [String: Any] {
        let splits = id == DemoTitle.named("Arrival")?.id
        var answer: [String: Any] = [
            "critics": ["score": splits ? 41 : 92, "fresh": !splits, "count": 128], "metacritic": splits ? 48 : 81,
            "rottenTomatoesUrl": "https://example.com/scores",
            "reviews": [
                ["text": "A made-up review: patient, odd and never dull.", "author": "Robin Vale", "publication": "The Demo Gazette", "url": "https://example.com/1"],
                ["text": "Another made-up one. The fog is very good.", "author": "Jo March", "publication": "Harbour Weekly", "url": "https://example.com/2"],
                ["text": "It asks for your patience, and mostly earns it.", "author": "Lee Stone", "url": "https://example.com/3"],
            ],
            "sources": [["name": "Wikipedia", "url": "https://example.com/wikipedia"]],
        ]
        if splits || extras { answer["audience"] = ["score": splits ? 83 : 90, "fresh": true, "count": 2500] }
        if splits { answer["split"] = "audience" }
        return answer
    }

    private func filmIdeas(asking: Bool) -> [String: Any] {
        let asked = state.withLock { s in
            if asking { s.askedClaude = true }
            return s.askedClaude
        }
        guard asked else { return ["state": "ready", "ideas": [] as [Any]] }
        let reasons = ["The same quiet dread, seen from the other side.", "It borrowed the look, and its patience."]
        return ["state": "ok", "ideas": zip(reasons, results(movies: true).suffix(2)).map { ["reason": $0, "result": $1] }]
    }

    /// Made-up notes, a piece more each time they are looked at.
    private func titleNotes(_ id: Int, asking: Bool) -> [String: Any] {
        let seen: Int? = state.withLock { s in
            if asking { s.notesSeen[id] = s.notesSeen[id] ?? 0 } else if let seen = s.notesSeen[id] { s.notesSeen[id] = seen + 1 }
            return s.notesSeen[id]
        }
        var answer: [String: Any] = ["state": "ready", "notice": [] as [Any], "cameFrom": [] as [Any], "ledTo": [] as [Any]]
        guard let seen else { return answer }
        answer["state"] = seen < 5 ? "writing" : "ok"
        guard seen > 0 else { return answer }
        answer["why"] = "A made-up introduction: a patient film that trusts you to listen, and is stranger and warmer than it first looks."
        answer["notice"] = Array([
            ["heading": "The foghorn", "text": "Listen for how long it takes to answer. The pauses do more than the notes."],
            ["heading": "Doors left open", "text": "Watch the edges of rooms. Someone is nearly always about to leave one."],
            ["heading": "One warm lamp", "text": "Most of the light is cold. Notice who is standing near the exception."],
        ].prefix(seen - 1))
        guard seen >= 5 else { return answer }
        let films = results(movies: true).filter { $0["tmdbId"] as? Int != id }
        answer["cameFrom"] = films.prefix(1).map { ["reason": "Its long silences, borrowed for the opening.", "result": $0] as [String: Any] }
        answer["ledTo"] = films.dropFirst().prefix(1).map { ["reason": "It took the lamp, and the idea of waiting beside it.", "result": $0] as [String: Any] }
        answer["source"] = ["name": "Wikipedia", "url": "https://example.com/wikipedia"]
        return answer
    }

    /// Every title has the same trailer, fetched in a moment the first time.
    private func trailer(_ path: String, asking: Bool) -> [String: Any] {
        let file: String = state.withLock {
            guard $0.keys.contains("trailers") else { return "off" }
            // CHURN_DEMO_TRAILER_WAIT is how many seconds the first time takes.
            let wait = ProcessInfo.processInfo.environment["CHURN_DEMO_TRAILER_WAIT"].flatMap(Double.init) ?? 0
            if let asked = $0.trailers[path] { return Date.now.timeIntervalSince(asked) >= wait ? "ready" : "fetching" }
            guard asking else { return "available" }
            $0.trailers[path] = .now
            return "fetching"
        }
        var answer: [String: Any] = ["state": "ok", "youtubeId": "demodemodem", "file": file]
        if file == "ready" { answer["fileUrl"] = movie ?? Self.file }
        return answer
    }

    private func connections() -> [String: Any] {
        let (keys, ai, limit, quiet) = state.withLock { ($0.keys, $0.aiOn, $0.aiLimit, $0.quiet) }
        func extra(_ id: String, _ name: String, _ adds: String, _ detail: String, _ note: String, suggest: Bool = false) -> [String: Any] {
            let on = keys.contains(id)
            var one: [String: Any] = ["id": id, "name": name, "adds": adds, "detail": detail, "note": note,
                                      "state": on ? "connected" : "off", "suggest": suggest && !on && !quiet.contains(id),
                                      "methods": id == "home-assistant" ? ["web"] : id == "trailers" ? ["switch"] : ["key"], "keyUrl": "https://example.com/key"]
            if on, id == "claude" { one["ai"] = ["enabled": ai, "monthlyLimitCents": limit, "spentCents": 0] }
            return one
        }
        return ["connections": [
            extra("mdblist", "MDBList", "Ratings and reviews", "See what audiences thought too, with more reviews and scores for shows.",
                  "Free. MDBList is told which titles are opened, never by whom.", suggest: true),
            extra("claude", "Claude", "Film notes and guides from Claude", "Short introductions to movies, what to watch after them, and guides to a director or genre.",
                  "The only extra that costs money: a few cents of Claude API credit for each new movie, and about 50 cents for a guide, which includes searching the web. Claude Max plans include some each month. Claude is sent the title or subject and its Wikipedia article, never who asked.", suggest: true),
            extra("tmdb", "TMDB", "Full filmographies", "See everything an actor or director has made, not only what you have.",
                  "Free. TMDB is told which people are looked up, never by whom."),
            extra("trailers", "YouTube", "Trailers", "Play trailers inside Churn on every device. Without it, they open in YouTube.",
                  "Free. Your server gets the trailer from YouTube, which YouTube’s terms don’t allow. It may stop working at times."),
            extra("home-assistant", "Home Assistant", "Open Churn on Apple TV", "Start something from your phone, even when Churn isn’t open on the TV.",
                  "Free. Nothing leaves your home network."),
        ]]
    }

    /// A made-up day with one event, which opens its movie's own page.
    private static var fictionCalendar: [String: Any] {
        let movie = DemoTitle.named("Dune: Part Two")!
        return ["status": "ready", "date": "2026-12-24", "snapshot": [
            "date": "2026-12-24", "fetchedAt": "2026-12-24T08:01:00.000Z", "events": [[
                "id": "demo", "month": 12, "day": 24, "kind": "movie", "title": movie.title,
                "sourceYear": movie.year, "sourceURL": "https://thisdayinfiction.com/",
                "blurb": "A made-up event for the demo.",
            ] as [String: Any]],
        ] as [String: Any]]
    }

    /// A made-up story with each kind of block, one kind the app doesn't know,
    /// and a movie only its text mentions.
    /// Made-up directors, enough to fill a row and wrap the page.
    private static let directors: [[String: String]] = [
        "Ada Example", "Bo Sample", "Cleo Placeholder", "Dev Specimen", "Esme Instance", "Finn Prototype", "Gus Template", "Hana Mockup",
    ].enumerated().map { index, name in
        ["id": "director-\(index + 1)", "title": name,
         "subtitle": ["Lighthouses, and the people who mind them", "Long takes and short tempers", "Every color but green"][index % 3]]
    }

    /// Each with three of the catalogue's films, whoever made them.
    private func directors() -> [[String: Any]] {
        let films = results(movies: true)
        return Self.directors.enumerated().map { index, director in
            let known = (0..<3).map { films[(index * 3 + $0) % films.count] }
            return (director as [String: Any]).merging(["films": known.map {
                ["title": $0["title"] ?? "", "imageUrl": $0["imageUrl"] as? String ?? "/none"]
            }]) { $1 }
        }
    }

    /// As a card outside the directors' own row.
    private func firstDirector() -> [String: Any] {
        directors()[0].merging(["kicker": "Directors"]) { $1 }
    }

    private func story() -> [String: Any] {
        let movies = results(movies: true)
        let key = { (title: String) in movies.first { $0["title"] as? String == title }?["key"] as? String ?? "" }
        let paddington = key("Paddington 2"), oppenheimer = key("Oppenheimer"), arrival = key("Arrival")
        return [
            "id": "demo", "title": "Films Worth Staying In For", "kicker": "Demo story",
            "subtitle": "A made-up article showing what a story can hold", "byline": "By Alex Example",
            "source": ["name": "The Demo Gazette", "url": "https://example.com/", "date": "2026-12-05"],
            "blocks": [
                ["type": "text", "text": "This story is **made up**. It names [Paddington 2](\(paddington)) and [Arrival](\(arrival)).\n\nA second paragraph."],
                ["type": "heading", "text": "A Bear in London"],
                ["type": "text", "text": "**Why it matters:** It is *very* kind."],
                ["type": "titles", "titles": [paddington]],
                ["type": "a-later-kind", "text": "Never shown"],
                ["type": "heading", "text": "A Longer Evening"],
                ["type": "titles", "titles": [oppenheimer]],
            ] as [[String: Any]],
            "titles": movies.filter { [paddington, oppenheimer, arrival].contains($0["key"] as? String ?? "") },
            "mentioned": [arrival], "libraryState": "ok",
        ]
    }

    private static let guideGroups: KeyValuePairs = [
        "Genres": ["Cult films", "Epic films", "Film noir", "Giallo", "Heist films", "Lighthouse noir", "Road movies",
                   "Science fiction films", "Sword-and-sandal", "Time travel in films", "Westerns"],
        "Movements": ["Dogme 95", "French New Wave", "Italian neorealism"],
        "Countries": ["Japanese cinema", "Korean cinema", "Senegalese cinema"],
        "Filmmaking": ["Long takes", "Match cuts", "Unreliable narrator"],
    ]
    private static let guideIdeas = ["Film noir", "Long takes", "French New Wave", "Japanese cinema", "Heist films", "Unreliable narrator"]
    private static let guides = Dictionary(uniqueKeysWithValues: guideGroups.flatMap(\.value).map { (guideID($0), $0) })

    private static func guideID(_ title: String) -> String {
        title.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    private func guideOffer(_ title: String) -> [String: Any] {
        let id = Self.guideID(title)
        let seen = state.withLock { $0.guidesSeen[id] }
        return ["id": id, "title": title, "subtitle": Self.guideLine, "imageUrl": still(for: title),
                "state": id == "lighthouse-noir" ? "ok" : seen.map { $0 < 6 ? "writing" : "ok" } ?? "ready"]
    }

    private static let guideLine = "Everybody has a plan, and it is always raining."

    /// A picture for a subject, always the same one.
    private func still(for title: String) -> String {
        let films = Self.catalogue
        return artwork ? films[title.unicodeScalars.reduce(0) { $0 + Int($1.value) } % films.count].backdrop : "/none"
    }

    /// Films in rows, or, once there is a guide, the ones it doesn't show.
    private func subjectFilms(_ id: String) -> [String: Any] {
        let title = Self.guides[id] ?? id
        let inGuide = Set(guideFilms().compactMap { $0["key"] as? String })
        let all = results(movies: true)
        let others = all.filter { !inGuide.contains($0["key"] as? String ?? "") }
        func keys(_ films: some Sequence<[String: Any]>) -> [String] { films.compactMap { $0["key"] as? String } }
        var films: [String: Any] = ["id": id, "title": title, "titles": all, "mentioned": [] as [Any], "libraryState": "ok",
                                    "watched": keys(all.filter { $0["available"] as? Bool == true })]
        if guideOffer(title)["state"] as? String == "ok" {
            films["blocks"] = [["type": "heading", "text": "More to Watch"], ["type": "titles", "titles": keys(others.prefix(6))]]
        } else {
            films["subtitle"] = Self.guideLine
            films["imageUrl"] = still(for: title)
            films["blocks"] = [["type": "heading", "text": "Start Here"], ["type": "titles", "titles": keys(guideFilms())],
                               ["type": "heading", "text": "Darker Still"], ["type": "titles", "titles": keys(others.prefix(6))]]
        }
        let next = ["Giallo", "French New Wave", "Long takes", "Heist films", "Film noir"].filter { $0 != title }.prefix(4)
        return ["films": films, "related": next.map(guideOffer)]
    }

    /// Recommended by every guide here: one in the library, and two that aren't.
    private func guideFilms() -> [[String: Any]] {
        results(movies: true).filter { ["Paddington 2", "Oppenheimer", "Dune: Part Two"].contains($0["title"] as? String) }
    }

    /// One that comes with Churn.
    private func readyGuide() -> [String: Any] {
        ["id": "lighthouse-noir", "title": "Lighthouse noir", "kicker": "Guide", "subtitle": "Trouble, fog and one bad lamp",
         "imageUrl": still(for: "Lighthouse noir")]
    }

    private func guideCatalogue() -> [String: Any] {
        ["guides": [readyGuide()],
         "ideas": Self.guideIdeas.map(guideOffer).filter { $0["state"] as? String != "ok" },
         "groups": Self.guideGroups.map { ["title": $0.key, "subjects": $0.value.map(guideOffer)] as [String: Any] }]
    }

    /// A made-up guide, there at once or a section at a time after someone asks.
    private func guide(_ id: String, asking: Bool) -> [String: Any] {
        let title = Self.guides[id] ?? id
        let seen: Int? = id == "lighthouse-noir" ? 6 : state.withLock { s in
            if asking { s.guidesSeen[id] = s.guidesSeen[id] ?? 0 } else if let seen = s.guidesSeen[id] { s.guidesSeen[id] = seen + 1 }
            return s.guidesSeen[id]
        }
        guard let seen else { return ["state": "ready", "id": id, "title": title] }
        let isDone = seen >= 6
        var answer: [String: Any] = ["state": isDone ? "ok" : "writing", "id": id, "title": title]
        guard seen > 1 else { return answer }
        let films = guideFilms()
        let sections: [[[String: Any]]] = [
            [["type": "heading", "text": "Trouble After Dark"],
             ["type": "text", "text": "This guide is **made up**. People in these films want one quiet night, and never get it.\n\nMost were made quickly, on a single stretch of coast, with whatever weather turned up."]],
            [["type": "heading", "text": "What to Look For"],
             ["type": "text", "text": "Watch where the lamp is. When it swings, the room seems to swing with it, a trick from [Ada Example](story:director-1).\n\nThen listen for the fog. One critic calls it the best actor in all of them."]],
            [["type": "heading", "text": "Where to Start"],
             ["type": "text", "text": "Begin with the plainest, which is also the best. Save the longest for a wet Sunday."]],
        ]
        var blocks = Array(sections.prefix(seen - 1).joined())
        if isDone {
            blocks.insert(["type": "titles", "titles": films.prefix(1).compactMap { $0["key"] }], at: 2)
            blocks.append(["type": "titles", "titles": films.dropFirst().compactMap { $0["key"] }])
            blocks += [["type": "heading", "text": "Read More"],
                       ["type": "text", "text": "[Why the fog matters](https://example.com/fog), example.com\n\n[A lamp of one’s own](https://example.org/lamp), example.org"]]
        }
        answer["story"] = [
            "id": id, "title": title, "kicker": "Guide", "subtitle": "Trouble, fog and one bad lamp",
            "byline": "Written by Claude. It can be wrong.",
            "source": ["name": "From Wikipedia and the web", "url": "https://example.com/wikipedia"],
            "imageUrl": isDone ? films.first?["imageUrl"] ?? NSNull() : NSNull(),
            "blocks": blocks, "titles": isDone ? films : [], "mentioned": [] as [Any], "libraryState": "ok",
            "stories": [firstDirector()], "watched": films.filter { $0["available"] as? Bool == true }.compactMap { $0["key"] },
        ] as [String: Any]
        return answer
    }

    /// The two Dune films, a series in the demo.
    private func dunes() -> [[String: Any]] {
        results(movies: true).filter { ($0["title"] as? String ?? "").hasPrefix("Dune") }
    }

    /// The catalogue's movies, or all of it, as Discover's results.
    /// The catalogue, and with a film loved, that as the reason for the first ones not here yet.
    private func recommendations() -> [String: Any] {
        let results = Array(results(movies: true).reversed())
        let loved = state.withLock { $0.yourRatings.first { $0.key.hasPrefix("movie/") && $0.value == "loved" }?.key }
        let title = Self.library.first { "movie/\($0["tmdbId"] ?? 0)" == loved }?["name"]
        let because = results.filter { $0["available"] as? Bool != true }.prefix(3).compactMap { result in
            title.map { ["tmdbId": result["tmdbId"]!, "title": $0] }
        }
        return ["state": "ok", "results": results, "because": because]
    }

    private func yourRatings(_ method: String, _ path: String, _ body: [String: Any]) -> [String: Any] {
        let parts = path.split(separator: "/").map(String.init)
        return state.withLock { state in
            if parts.count >= 3 {
                let key = "\(parts[1])/\(parts[2])"
                switch method {
                case "PUT": state.yourRatings[key] = body["verdict"] as? String
                case "DELETE": state.yourRatings[key] = ""
                default: state.yourRatings[key] = state.yourRatings[key] ?? ""
                }
            }
            return ["ratings": state.yourRatings.map { key, verdict in
                let id = key.split(separator: "/")
                var entry: [String: Any] = ["kind": String(id[0]), "tmdbId": Int(id[1]) ?? 0]
                if !verdict.isEmpty { entry["verdict"] = verdict }
                return entry
            }]
        }
    }

    private func watchLater(_ method: String, _ path: String) -> [String: Any] {
        let parts = path.split(separator: "/").map(String.init)
        let (saved, added) = state.withLock { state in
            if parts.count == 3 {
                let key = "\(parts[1])-\(parts[2])"
                state.watchLater.removeAll { $0 == key }
                if method == "PUT" { state.watchLater.insert(key, at: 0) }
            }
            return (state.watchLater, state.added)
        }
        return ["items": saved.compactMap { key in DemoTitle.all.first { $0.key == key } }.map { result($0, added: added) }]
    }

    private func results(movies: Bool) -> [[String: Any]] {
        let added = state.withLock { $0.added }
        return Self.catalogue.filter { ($0.kind == "movie") == movies || !movies }.map { result($0, added: added) }
    }

    private func result(_ item: DemoTitle, added: [String: Int]) -> [String: Any] {
        let owned = Self.owned.contains { $0.title == item.title }
        var result: [String: Any] = ["key": "\(item.kind):\(item.id)", "kind": item.kind, "title": item.title,
                                     "year": item.year, "overview": item.overview, "genres": item.genres,
                                     "inLibrary": owned || added[item.key] != nil, "available": owned]
        result[item.kind == "movie" ? "tmdbId" : "tvdbId"] = item.id
        if artwork { result["imageUrl"] = item.poster }
        return result
    }

    private func credit(_ person: DemoTitle.Person) -> [String: Any] {
        var credit: [String: Any] = ["id": person.id, "name": person.name, "role": person.role]
        if artwork { credit["imageUrl"] = person.photo }
        return credit
    }

    /// Someone in the demo's titles: what of theirs is in the library, and the rest.
    private func person(_ id: String) -> [String: Any] {
        let titles = DemoTitle.all.filter { $0.people.contains { $0.id == id } }
        guard let someone = titles.first?.people.first(where: { $0.id == id }) else {
            return ["person": ["id": id, "name": "Someone"], "library": [] as [Any], "more": ["state": "ok", "results": [] as [Any]]]
        }
        let added = state.withLock { $0.added }
        let library = Self.owned.filter { owned in titles.contains { $0.title == owned.title } }
            .map { Self.libraryEntry(id: $0.id, DemoTitle.named($0.title)!) }
        let more = titles.filter { title in !Self.owned.contains { $0.title == title.title } }.map { result($0, added: added) }
        var details: [String: Any] = ["id": id, "name": someone.name,
                                      "overview": "Known for " + titles.map(\.title).formatted(.list(type: .and)) + "."]
        if artwork { details["imageUrl"] = someone.photo }
        var answer: [String: Any] = ["person": details, "library": library, "more": ["state": "ok", "results": more]]
        if someone.role.contains("Director") {
            answer["story"] = firstDirector().merging(["title": someone.name]) { $1 }
        }
        return answer
    }

    /// Forgiving, and with people, as Churn's is.
    private func search(_ text: String) -> [String: Any] {
        let typed = TitleMatch.words(text)
        let added = state.withLock { $0.added }
        let results = Self.catalogue
            .compactMap { title in TitleMatch.rank(typed, in: TitleMatch.words(title.title)).map { (title, $0) } }
            .sorted { $0.1 < $1.1 }
        var seen: Set<String> = []
        let everyone = DemoTitle.all.flatMap(\.people).filter { seen.insert($0.id).inserted }
        // A whole first or last name finds someone, as on Churn.
        let people = everyone.filter { person in
            let name = TitleMatch.words(person.name).text
            return !typed.isEmpty && typed.text.allSatisfy(name.contains)
        }
        let names = DemoTitle.all.map(\.title) + everyone.map(\.name)
        var answer: [String: Any] = [
            "query": text, "results": results.map { result($0.0, added: added) },
            "people": people.map { person in credit(person).filter { $0.key != "role" } },
            "peopleFirst": !people.isEmpty && results.isEmpty,
            "completions": Array(names.filter { TitleMatch.rank(typed, in: TitleMatch.words($0)) == 1 }.prefix(5)),
            "services": [["id": "radarr", "state": "ok"], ["id": "sonarr", "state": "ok"]],
        ]
        if let title = Self.guides.values.first(where: { TitleMatch.words($0).key == typed.key }) {
            answer["guide"] = guideOffer(title)
        } else if results.isEmpty, people.isEmpty {
            answer["didYouMean"] = names
                .compactMap { name in TitleMatch.slips(typed, from: TitleMatch.words(name)).map { (name, $0) } }
                .min { $0.1 < $1.1 }?.0
        }
        return answer
    }

    /// How long a demo download takes before it is in the library.
    private static let downloadTime: TimeInterval = 120

    /// Downloads that have finished, now in the library.
    private func arrived() -> [[String: Any]] {
        let (started, added) = state.withLock { ($0.started, $0.added) }
        return started.compactMap { id, date in
            guard Date.now.timeIntervalSince(date) >= Self.downloadTime,
                  let key = added.first(where: { $0.value == id })?.key,
                  let item = Self.catalogue.first(where: { $0.key == key }) else { return nil }
            return Self.libraryEntry(id: "d\(id)", item)
        }
    }

    /// Each download moves along over two minutes, then is in the library.
    private func downloads() -> [[String: Any]] {
        let (started, added) = state.withLock { ($0.started, $0.added) }
        return started.compactMap { id, date in
            guard Date.now.timeIntervalSince(date) < Self.downloadTime,
                  let key = added.first(where: { $0.value == id })?.key,
                  let item = Self.catalogue.first(where: { $0.key == key }) else { return nil }
            let progress = min(5 + Date.now.timeIntervalSince(date) / 1.25, 99)
            let left = Int((100 - progress) * 1.2 * 60)
            var download: [String: Any] = ["key": "d\(id)", "kind": item.kind, "title": item.title, "year": item.year,
                                           "tmdbId": item.id, "status": "downloading", "progress": progress,
                                           "timeLeft": String(format: "%02d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)]
            if artwork { download["imageUrl"] = item.poster }
            return download
        }
    }

    // MARK: Getting shows

    /// Shows added by opening their page from search, as Churn lists them until some of it is here.
    private func requestedShows() -> [[String: Any]] {
        let added = state.withLock { $0.added }
        return Self.catalogue.filter { $0.kind == "series" }.compactMap { show in
            guard let id = added[show.key] else { return nil }
            var item: [String: Any] = ["kind": "series", "arrId": id, "title": show.title, "year": show.year,
                                       "tvdbId": show.id, "available": false]
            if artwork { item["imageUrl"] = show.poster }
            return item
        }
    }

    /// A show added from search: three aired seasons of four episodes, and a
    /// fourth still to come. Got episodes download over two minutes, then play.
    private func sonarrShow(_ sonarrId: Int) -> [String: Any] {
        let (added, got) = state.withLock { ($0.added, $0.episodes) }
        let key = added.first { $0.value == sonarrId }?.key
        let title = Self.catalogue.first { "\($0.kind)-\($0.id)" == key }?.title ?? "A Demo Show"
        let titles = ["Pilot", "The Meeting", "Lost and Found", "Homecoming"]
        var episodes: [[String: Any]] = []
        var seasons: [[String: Any]] = []
        for season in 1...4 {
            var available = 0
            var downloading = 0
            for number in 1...4 {
                let id = "\(sonarrId)-\(season)-\(number)"
                var episode: [String: Any] = [
                    "key": id, "seasonNumber": season, "episodeNumber": number, "title": titles[number - 1],
                    "runtimeMinutes": 50, "overview": "An episode of the demo show.",
                    "airDate": season == 4 ? "2027-0\(number + 2)-01" : "202\(season)-0\(number)-01",
                    "availability": season == 4 ? "upcoming" : "missing",
                ]
                if let started = got[id] {
                    let elapsed = Date.now.timeIntervalSince(started)
                    if elapsed >= Self.downloadTime {
                        episode["availability"] = "jellyfin"
                        episode["jellyfinId"] = "x\(id)"
                        available += 1
                    } else {
                        episode["download"] = ["status": "downloading", "progress": min(5 + 100 * elapsed / Self.downloadTime, 99)]
                        downloading += 1
                    }
                }
                episodes.append(episode)
            }
            seasons.append(["seasonNumber": season, "name": "Season \(season)", "episodeCount": 4,
                            "availableCount": available, "downloadingCount": downloading])
        }
        return ["sonarrId": sonarrId, "series": ["title": title, "year": 2022, "overview": "A show from the demo's search."],
                "defaultSeason": 1, "seasons": seasons, "episodes": episodes]
    }

    /// A season's downloads: one holding the whole season, and one per episode.
    private func showReleases(_ query: [URLQueryItem]) -> [String: Any] {
        let season = Int(query.first { $0.name == "season" }?.value ?? "") ?? 1
        let episode = query.first { $0.name == "episode" }?.value.flatMap(Int.init)
        func release(_ id: String, _ title: String, episodes: Int, size: Double) -> [String: Any] {
            ["id": id, "title": title, "canGrab": true, "seeders": 80, "sizeBytes": size, "protocol": "torrent",
             "mappedEpisodeCount": episodes, "multiSeason": false, "searchSeasonNumber": season]
        }
        var releases: [[String: Any]] = []
        if let episode {
            releases.append(release("e\(season)-\(episode)", "Demo.S0\(season)E0\(episode).1080p.WEB-DL.H.264", episodes: 1, size: 2_000_000_000))
        } else if season != 3 {
            // Season 3 has no single download, so its episodes are got one by one.
            releases.append(release("s\(season)", "Demo.S0\(season).1080p.WEB-DL.H.264", episodes: 4, size: 8_000_000_000))
        }
        return ["state": "ready", "fetchedAt": ISO8601DateFormatter().string(from: .now),
                "groups": [["tier": 2, "label": "1080p", "releases": releases]]]
    }

    private func grabEpisodes(sonarrId: Int, _ body: [String: Any]) -> [String: Any] {
        let season = body["seasonNumber"] as? Int ?? 1
        let numbers = (body["episodeNumber"] as? Int).map { [$0] } ?? Array(1...4)
        state.withLock { s in
            for number in numbers { s.episodes["\(sonarrId)-\(season)-\(number)"] = .now }
        }
        return ["status": "grabbed", "title": "Demo"]
    }

    private func respond(_ url: URL, status: Int, _ json: Any) throws -> (Data, HTTPURLResponse) {
        (try JSONSerialization.data(withJSONObject: json),
         HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
#endif
