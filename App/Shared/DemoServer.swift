import ChurnAPI
import Foundation
import Synchronization

/// Where the demo Churn pretends to be (an address that never resolves).
enum Demo {
    static let baseURL = URL(string: "https://churn.demo.invalid")!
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
        var nextId = 100
        var added: [String: Int] = [:]
        /// Where playback stopped, by item, from the player's reports.
        var positions: [String: Int] = ["j1": Ticks.ticks(150)]
        /// Show episodes got, by "sonarrId-season-episode", with when their download started.
        var episodes: [String: Date] = [:]
    }
    private let state = Mutex(State())

    private static var library: [[String: Any]] { [
        ["id": "j1", "name": "Arrival", "type": "Movie", "year": 2016, "tmdbId": 329_865],
        ["id": "j2", "name": "Paddington 2", "type": "Movie", "year": 2017, "tmdbId": 346_648],
        ["id": "j3", "name": "The Bear", "type": "Series", "year": 2022, "tvdbId": 400_001],
    ] }

    private static let catalogue: [(title: String, year: Int, kind: String, id: Int)] = [
        ("Arrival", 2016, "movie", 329_865),
        ("Dune: Part Two", 2024, "movie", 693_134),
        ("Dune", 2021, "movie", 438_631),
        ("Past Lives", 2023, "movie", 666_277),
        ("The Grand Budapest Hotel", 2014, "movie", 120_467),
        ("Severance", 2022, "series", 371_980),
        ("Slow Horses", 2022, "series", 388_401),
        ("Paddington 2", 2017, "movie", 346_648),
        ("Spirited Away", 2001, "movie", 129),
        ("Perfect Days", 2023, "movie", 976_893),
    ]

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
        case ("POST", "tv/pair/start"):
            json = ["code": "DEMO42", "pollToken": "poll", "approvePath": "/pair/DEMO42",
                    "pollIntervalSeconds": 1, "expiresAt": "2099-01-01T00:00:00Z"]
        case (_, "tv/pair/DEMO42"):
            json = ["status": "approved", "token": "demo-token", "user": Self.user]
        case (_, "auth/session"):
            json = ["authenticated": true, "user": Self.user]
        case (_, "library"):
            json = ["state": "ok", "items": Self.library + arrived()]
        case (_, "library/resume"):
            json = ["state": "ok", "items": continueWatching()]
        case let (_, p) where p.hasPrefix("library/shows/jellyfin/"):
            json = Self.show
        case let ("POST", p) where p.hasPrefix("library/shows/sonarr/") && p.hasSuffix("/releases/grab"):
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
            let parts = p.split(separator: "/")
            if let ticks = body["positionTicks"] as? Int, parts.count == 4 {
                state.withLock { $0.positions[String(parts[2])] = ticks }
            }
            json = [:] as [String: Any]
        case let (_, p) where p.hasPrefix("playback/items/"):
            json = ["state": "ok", "item": playback(String(p.split(separator: "/")[2]))]
        case (_, "library/requested"):
            json = ["items": [] as [Any]]
        case (_, "activity"):
            json = ["items": downloads()]
        case (_, "search"):
            json = search(query.first { $0.name == "q" }?.value ?? "")
        // Finding something new: the catalogue in a few rows.
        case (_, "recommendations/movies"):
            json = ["state": "ok", "results": Array(results(movies: true).reversed())]
        case (_, "discover/movies"):
            json = ["state": "ok", "rows": [
                ["id": "trending", "title": "Trending", "results": results(movies: true)],
                ["id": "popular", "title": "Popular", "results": Array(results(movies: true).reversed())],
            ]]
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
            json = ["state": "ok", "cast": [["id": "p1", "name": "Amy Adams", "role": "Louise Banks"],
                                            ["id": "p2", "name": "Jeremy Renner", "role": "Ian Donnelly"]],
                    "crew": [["id": "p3", "name": "Denis Villeneuve", "role": "Director"]]]
        case let (_, p) where p.hasPrefix("person/"):
            let id = String(p.dropFirst("person/".count))
            let people: [String: (String, String)] = ["p1": ("Amy Adams", "An actor in the demo."),
                                                      "p2": ("Jeremy Renner", "An actor in the demo.")]
            let (name, overview) = people[id] ?? ("Denis Villeneuve", "A director in the demo.")
            json = ["person": ["id": id, "name": name, "overview": overview],
                    "library": [Self.library[0]],
                    "more": ["state": "ok", "results": dunes()]]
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
        case let (_, p) where p.hasSuffix("/releases"):
            json = ["state": "ready", "fetchedAt": ISO8601DateFormatter().string(from: .now), "groups": [[
                "tier": 3, "label": "2160p", "releases": [[
                    "id": "r1", "title": "Demo.2160p.WEB-DL.DDP5.1.H.265", "canGrab": true,
                    "seeders": 120, "sizeBytes": 18_000_000_000.0, "protocol": "torrent",
                ]],
            ]]]
        default:
            return try respond(url, status: 404, ["error": ["code": "not_found", "message": "Not in the demo."]])
        }
        return try respond(url, status: 200, json)
    }

    // MARK: Watching

    /// Apple's public sample stream stands in for every title: about ten minutes long.
    private static let stream = "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8"
    private static let runtime = Ticks.ticks(600)
    /// Paddington 2 plays a public 10-second, 30 MB MP4 instead, so a plain file download can be tried too.
    private static let file = "https://test-videos.co.uk/vids/bigbuckbunny/mp4/h264/720/Big_Buck_Bunny_720_10s_30MB.mp4"

    private static let episodes: [(id: String, season: Int, number: Int, title: String)] = [
        ("e101", 1, 1, "System"), ("e102", 1, 2, "Hands"), ("e103", 1, 3, "Brigade"),
        ("e201", 2, 1, "Beef"), ("e202", 2, 2, "Pasta"), ("e203", 2, 3, "Sundae"),
    ]

    private static var show: [String: Any] {
        ["series": ["title": "The Bear", "year": 2022],
         "defaultSeason": 2,
         "seasons": [1, 2].map { ["seasonNumber": $0, "name": "Season \($0)", "episodeCount": 3, "availableCount": 3] },
         "episodes": episodes.map { e in
             ["key": e.id, "seasonNumber": e.season, "episodeNumber": e.number, "title": e.title,
              "runtimeMinutes": 10, "availability": "jellyfin", "jellyfinId": e.id,
              "played": e.season == 1, "overview": "An episode of the demo show."] as [String: Any]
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
            guard let e = Self.episodes.first(where: { $0.id == id }) else { return nil }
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
        if let index = Self.episodes.firstIndex(where: { $0.id == id }) {
            let e = Self.episodes[index]
            item["name"] = e.title
            item["type"] = "Episode"
            item["seriesName"] = "The Bear"
            item["seasonNumber"] = e.season
            item["episodeNumber"] = e.number
            if index + 1 < Self.episodes.count {
                let n = Self.episodes[index + 1]
                item["nextEpisode"] = ["id": n.id, "name": n.title, "seasonNumber": n.season, "episodeNumber": n.number]
            }
        } else {
            item["name"] = Self.library.first { $0["id"] as? String == id }?["name"] ?? "Demo"
        }
        if id == "j2" {
            item["streamUrl"] = Self.file
            item["playbackMethod"] = "direct"
            item["runtimeTicks"] = Ticks.ticks(10)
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

    private static var user: [String: Any] { ["id": "demo", "name": "Sam", "isAdmin": false] }

    /// The two Dune films, a series in the demo.
    private func dunes() -> [[String: Any]] {
        results(movies: true).filter { ($0["title"] as? String ?? "").hasPrefix("Dune") }
    }

    /// The catalogue's movies, or all of it, as Discover's results.
    private func results(movies: Bool) -> [[String: Any]] {
        let added = state.withLock { $0.added }
        return Self.catalogue.filter { ($0.kind == "movie") == movies || !movies }.map { item in
            let owned = Self.library.contains { ($0["name"] as? String) == item.title }
            let wasAdded = added["\(item.kind)-\(item.id)"] != nil
            var result: [String: Any] = ["key": "\(item.kind):\(item.id)", "kind": item.kind, "title": item.title,
                                         "year": item.year, "inLibrary": owned || wasAdded, "available": owned]
            result[item.kind == "movie" ? "tmdbId" : "tvdbId"] = item.id
            return result
        }
    }

    private func search(_ text: String) -> [String: Any] {
        let needle = text.lowercased()
        let added = state.withLock { $0.added }
        let results: [[String: Any]] = Self.catalogue.filter { $0.title.lowercased().contains(needle) }.map { item in
            let owned = Self.library.contains { ($0["name"] as? String) == item.title }
            let wasAdded = added["\(item.kind)-\(item.id)"] != nil
            var result: [String: Any] = ["key": "\(item.kind):\(item.id)", "kind": item.kind, "title": item.title,
                                         "year": item.year, "inLibrary": owned || wasAdded, "available": owned]
            result[item.kind == "movie" ? "tmdbId" : "tvdbId"] = item.id
            return result
        }
        return ["query": text, "results": results, "services": [["id": "radarr", "state": "ok"], ["id": "sonarr", "state": "ok"]]]
    }

    /// How long a demo download takes before it is in the library.
    private static let downloadTime: TimeInterval = 120

    /// Downloads that have finished, now in the library.
    private func arrived() -> [[String: Any]] {
        let (started, added) = state.withLock { ($0.started, $0.added) }
        return started.compactMap { id, date in
            guard Date.now.timeIntervalSince(date) >= Self.downloadTime,
                  let key = added.first(where: { $0.value == id })?.key,
                  let item = Self.catalogue.first(where: { "\($0.kind)-\($0.id)" == key }) else { return nil }
            var entry: [String: Any] = ["id": "d\(id)", "name": item.title, "year": item.year,
                                        "type": item.kind == "movie" ? "Movie" : "Series"]
            entry[item.kind == "movie" ? "tmdbId" : "tvdbId"] = item.id
            return entry
        }
    }

    /// Each download moves along over two minutes, then is in the library.
    private func downloads() -> [[String: Any]] {
        let (started, added) = state.withLock { ($0.started, $0.added) }
        return started.compactMap { id, date in
            guard Date.now.timeIntervalSince(date) < Self.downloadTime,
                  let key = added.first(where: { $0.value == id })?.key,
                  let item = Self.catalogue.first(where: { "\($0.kind)-\($0.id)" == key }) else { return nil }
            let progress = min(5 + Date.now.timeIntervalSince(date) / 1.25, 99)
            let left = Int((100 - progress) * 1.2 * 60)
            return ["key": "d\(id)", "kind": item.kind, "title": item.title, "year": item.year, "tmdbId": item.id,
                    "status": "downloading", "progress": progress,
                    "timeLeft": String(format: "%02d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)]
        }
    }

    // MARK: Getting shows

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
                        episode["download"] = ["status": "downloading", "progress": min(0.05 + elapsed / Self.downloadTime, 0.99)]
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
