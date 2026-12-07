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
            json = ["state": "ok", "items": Self.library]
        case (_, "library/requested"):
            json = ["items": [] as [Any]]
        case (_, "activity"):
            json = ["items": downloads()]
        case (_, "search"):
            json = search(query.first { $0.name == "q" }?.value ?? "")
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

    private static var user: [String: Any] { ["id": "demo", "name": "Sam", "isAdmin": false] }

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

    /// Each download moves along over about two minutes.
    private func downloads() -> [[String: Any]] {
        let (started, added) = state.withLock { ($0.started, $0.added) }
        return started.compactMap { id, date in
            guard let key = added.first(where: { $0.value == id })?.key,
                  let item = Self.catalogue.first(where: { "\($0.kind)-\($0.id)" == key }) else { return nil }
            let progress = min(5 + Date.now.timeIntervalSince(date) / 1.2, 99)
            let left = Int((100 - progress) * 1.2 * 60)
            return ["key": "d\(id)", "kind": item.kind, "title": item.title, "year": item.year, "tmdbId": item.id,
                    "status": "downloading", "progress": progress,
                    "timeLeft": String(format: "%02d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)]
        }
    }

    private func respond(_ url: URL, status: Int, _ json: Any) throws -> (Data, HTTPURLResponse) {
        (try JSONSerialization.data(withJSONObject: json),
         HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
#endif
