import ChurnAPI
import Foundation
import Synchronization
@testable import Churn

/// A Churn in memory for unit tests. Each test makes its own, then changes
/// what it answers with `answer(_:_:)`. It starts as a Churn with a small
/// library, signed in as Sam; anything not listed answers 404.
final class StubChurn: HTTPTransport {
    struct Answer: Sendable {
        var status: Int
        var body: Data
        var headers: [String:String] = [:]
    }

    private struct State {
        var answers: [String: Answer] = [:]
        var seen: [String] = []
        var queries: [String] = []
        var bodies: [String: Data] = [:]
		var cookieFree = Set<String>()
		var restricted = Set<String>()
		var gates: [String:(AsyncStream<Void>.Continuation,AsyncStream<Void>?,Bool)] = [:]
        var offline = false
        var failure = URLError.Code.notConnectedToInternet
        var limits: [String: TimeInterval] = [:]
        var unreachable: Set<String> = []
        /// Answers to lose on the way back, by route.
        var losing: [String: Int] = [:]
    }

    private let state = Mutex(State())
    static let baseURL = URL(string: "https://churn.test")!

    init() {
        answer("GET meta", ["api": ["versions": [1], "current": 1], "features": ["device-pairing", "playback-client-tvos"]])
        answer("GET auth/session", ["authenticated": true, "user": Self.sam])
        answer("GET library", ["state": "ok", "items": Self.library])
        answer("GET library/resume", ["state": "ok", "items": [] as [Any]])
        answer("GET library/requested", ["items": [] as [Any]])
        answer("GET activity", ["items": [] as [Any]])
        answer("POST live-activity", [:] as [String: Any])
        answer("DELETE live-activity", [:] as [String: Any])
    }

    static var sam: [String: Any] { ["id": "sam", "name": "Sam", "isAdmin": false] }
    static var library: [[String: Any]] { [
        ["id": "j1", "name": "Arrival", "type": "Movie", "year": 2016, "tmdbId": 329_865],
        ["id": "j2", "name": "Paddington 2", "type": "Movie", "year": 2017, "tmdbId": 346_648],
        ["id": "j3", "name": "The Bear", "type": "Series", "year": 2022, "tvdbId": 400_001],
    ] }

    /// Answers `route` ("GET library", "POST tv/pair/start": the method and
    /// the path after /api/v1/) with this JSON from now on.
    func answer(_ route: String, status: Int = 200, _ json: Any, headers: [String:String] = [:]) {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed])) ?? Data()
        state.withLock { $0.answers[route] = Answer(status: status, body: body, headers: headers) }
    }

    /// Answers with these bytes, as something that isn't Churn would.
    func answer(_ route: String, status: Int = 200, body: Data) {
        state.withLock { $0.answers[route] = Answer(status: status, body: body) }
    }

    /// Stops answering `route`: it is a 404 from now on.
    func forget(_ route: String) { state.withLock { $0.answers[route] = nil } }

    /// Unreachable: every request fails as with no network.
    var offline: Bool {
        get { state.withLock { $0.offline } }
        set { state.withLock { $0.offline = newValue } }
    }

    /// How a request fails when `offline` or losing answers.
    var failure: URLError.Code {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    /// How long the last request of each route was ready to wait.
    var limits: [String: TimeInterval] { state.withLock { $0.limits } }

    /// Hosts that don't answer, as if not on this network.
    var unreachableHosts: Set<String> {
        get { state.withLock { $0.unreachable } }
        set { state.withLock { $0.unreachable = newValue } }
    }

    /// Hears `route` this many times without its answer getting back.
    func lose(_ route: String, times: Int = 1) { state.withLock { $0.losing[route] = times } }

    /// Every request so far, as "METHOD path".
    var requests: [String] { state.withLock { $0.seen } }

    /// What followed the "?" in each request.
    var queries: [String] { state.withLock { $0.queries } }

    func requested(_ route: String) -> Bool { requests.contains(route) }

    /// The JSON body last sent to `route`, if any.
    func body(of route: String) -> [String: Any]? {
        guard let data = state.withLock({ $0.bodies[route] }) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

	func cookieFree(_ route: String) -> Bool { state.withLock { $0.cookieFree.contains(route) } }

	func restricted(_ route: String) -> Bool { state.withLock { $0.restricted.contains(route) } }

	func suspend(_ route: String, until release: AsyncStream<Void>? = nil, completed: Bool = false) -> AsyncStream<Void> {
		let pair = AsyncStream<Void>.makeStream()
		state.withLock { $0.gates[route]=(pair.continuation,release,completed) }
		return pair.stream
	}

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let path = url.path.replacingOccurrences(of: "/api/v1/", with: "")
        let route = "\(request.httpMethod ?? "GET") \(path)"
		let (answer, offline, gate) = state.withLock { s in
			let gate = s.gates.removeValue(forKey:route)
            s.seen.append(route)
            s.limits[route] = request.timeoutInterval
			if !request.httpShouldHandleCookies { s.cookieFree.insert(route) } else { s.cookieFree.remove(route) }
			if !request.allowsCellularAccess && !request.allowsExpensiveNetworkAccess && !request.allowsConstrainedNetworkAccess {
				s.restricted.insert(route)
			} else { s.restricted.remove(route) }
            s.queries.append(url.query() ?? "")
            if let body = request.httpBody { s.bodies[route] = body }
            if let left = s.losing[route], left > 0 {
                s.losing[route] = left - 1
				return (nil as Answer?, true, gate)
            }
			return (s.answers[route], s.offline || s.unreachable.contains(url.host() ?? ""), gate)
        }
		if let (gate,release,completed) = gate {
			gate.yield(())
			gate.finish()
			let hold = AsyncStream<Void>.makeStream()
			defer { hold.continuation.finish() }
			let wait = release ?? hold.stream
			for await _ in wait { break }
			if !completed { try Task.checkCancellation() }
		}
        if offline { throw URLError(failure) }
        let found = answer ?? Answer(status: 404, body: Data(#"{"error":{"code":"not_found","message":"Not here."}}"#.utf8))
        return (found.body, HTTPURLResponse(url: url, statusCode: found.status, httpVersion: nil, headerFields: found.headers)!)
    }
}

/// The Keychain's pairing, kept in memory.
final class MemoryPairingStore: PhonePairingStore {
    private(set) var saved: Household?
    private(set) var deletes = 0
	var pairingTemporarilyUnavailable = false
    var failsToSave = false
	var failsToDelete = false

    init(_ household: Household? = nil) { saved = household }

	var damaged = false
	func lookupPairing() throws -> Household? {
		if damaged { throw PairingAccessError.damaged }
		if lockOnce || pairingTemporarilyUnavailable {
			lockOnce = false
			throw PairingAccessError.locked
		}
		return saved
	}
	var lockOnce = false
	func load() -> Household? {
		if lockOnce { lockOnce = false; return nil }
		return pairingTemporarilyUnavailable ? nil : saved
	}

    var onSave: ((Household) -> Void)?
    func save(_ household: Household) throws {
        onSave?(household)
        if failsToSave { throw CocoaError(.fileWriteNoPermission) }
        saved = household
    }

    func delete() {
		if failsToDelete { return }
        saved = nil
        deletes += 1
    }
}

/// Cookies kept in memory.
final class MemoryCookieJar: CookieJar {
    private(set) var all: [HTTPCookie] = []

    func setCookie(_ cookie: HTTPCookie) {
        all.removeAll { $0.name == cookie.name && $0.domain == cookie.domain }
        all.append(cookie)
    }

    func deleteCookie(_ cookie: HTTPCookie) {
        all.removeAll { $0.name == cookie.name && $0.domain == cookie.domain }
    }

    func cookies(for url: URL) -> [HTTPCookie]? {
        all.filter { url.host()?.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) == true }
    }
}

/// Preferences of the test's own, empty at the start.
func freshDefaults() -> UserDefaults {
    let name = "churn.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

/// A new empty folder of the test's own.
func freshFolder() -> URL {
    let folder = URL.temporaryDirectory.appending(path: "churn-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// Someone paired with the stub Churn.
func household(_ people: [(id: String, name: String)] = [("sam", "Sam")], current: String? = "sam") -> Household {
    var household = Household(baseURL: StubChurn.baseURL)
    for person in people { household.add(PairedPerson(userId: person.id, name: person.name, token: "token-\(person.id)")) }
    if let current, let person = household.people.first(where: { $0.userId == current }) { household.choose(person.id) }
    return household
}

/// Waits for work the model starts in the background (its own `Task`s).
@MainActor
func eventually(_ timeout: Duration = .seconds(30), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let end = clock.now + timeout
    while !Task.isCancelled && clock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// Decodes a model from JSON, as Churn would send it.
func decode<T: Decodable>(_ type: T.Type = T.self, _ json: Any) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
}

/// Churn's answers, as JSON, for the routes tests set up.
enum Fixture {
    static let duneKey = "movie:438631"
    static var dune: [String: Any] {
        ["key": duneKey, "kind": "movie", "title": "Dune", "year": 2021, "inLibrary": false, "tmdbId": 438_631]
    }
    static var severance: [String: Any] {
        ["key": "series:371980", "kind": "series", "title": "Severance", "year": 2022, "inLibrary": false, "tvdbId": 371_980]
    }
    static var duneInLibrary: [String: Any] {
        ["id": "j9", "name": "Dune", "type": "Movie", "year": 2021, "tmdbId": 438_631]
    }
    static var added: [String: Any] { ["status": "added", "service": "radarr", "title": "Dune", "id": 42, "searching": true] }
    static var releases: [String: Any] {
        ["state": "ready", "fetchedAt": ISO8601DateFormatter().string(from: .now), "refreshing": false,
         "groups": [["tier": 2, "label": "1080p", "releases": [["id": "r1", "title": "Dune.1080p", "canGrab": true, "seeders": 10]]]]]
    }
    static var noReleases: [String: Any] {
        ["state": "ready", "fetchedAt": ISO8601DateFormatter().string(from: .now), "refreshing": false,
         "groups": [] as [Any], "detail": "Nothing found."]
    }
    static func downloading(progress: Double = 50, status: String = "downloading") -> [String: Any] {
        ["key": "d42", "kind": "movie", "title": "Dune", "year": 2021, "tmdbId": 438_631, "status": status,
         "progress": progress, "timeLeft": "00:10:00", "movieId": 42]
    }
    static func pairing(_ code: String = "ABC123") -> [String: Any] {
        ["code": code, "pollToken": "poll", "approvePath": "/pair/\(code)", "pollIntervalSeconds": 1,
         "expiresAt": "2099-01-01T00:00:00Z"]
    }
    static var approved: [String: Any] { ["status": "approved", "token": "new-token", "user": StubChurn.sam] }
    static func playback(_ id: String = "j1") -> [String: Any] {
        ["state": "ok", "item": ["id": id, "name": "Arrival", "type": "Movie", "streamUrl": "/stream/\(id).mp4",
                                 "playbackMethod": "direct", "quality": "medium", "runtimeTicks": 6_000_000_000,
                                 "subtitles": [] as [Any]]]
    }
    static func resume(_ id: String, series: String? = nil, ticks: Int = 1_000, upNext: Bool = false) -> [String: Any] {
        var item: [String: Any] = ["id": id, "kind": series == nil ? "movie" : "episode", "title": "T",
                                   "positionTicks": ticks, "runtimeTicks": 10_000, "playedPercentage": 10.0,
                                   "upNext": upNext]
        if let series { item["seriesId"] = series }
        return item
    }
}

/// Decodes a model from JSON, with the type taken from where it goes.
func decode<T: Decodable>(_ json: Any) throws -> T {
    try decode(T.self, json)
}
