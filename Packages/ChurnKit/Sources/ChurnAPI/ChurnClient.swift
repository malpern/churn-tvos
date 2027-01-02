import Foundation

/// Sends one HTTP request. The app uses `URLSession`; tests use a fake.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ChurnError.notHTTP }
        return (data, http)
    }
}

public enum ChurnError: Error, Equatable, Sendable, LocalizedError {
    /// The server answered with an error status. `code` comes from Churn's
    /// `{ error: { code, message } }` body when there is one.
    case http(status: Int, code: String?, message: String?)
    /// The server is not a Churn this app can talk to.
    case incompatible(String)
    case invalidAddress
    case notHTTP
    case pairingDenied
    case pairingExpired

    public var errorDescription: String? {
        switch self {
        // What stands in front of Churn says this when Churn itself is down.
        case .http(502...504, nil, nil): String(localized: "Churn isn't answering right now.", bundle: .module)
        case let .http(status, _, message): message ?? String(localized: "The server answered HTTP \(status).", bundle: .module)
        case let .incompatible(reason): reason
        case .invalidAddress: String(localized: "That isn't a web address.", bundle: .module)
        case .notHTTP: String(localized: "The server didn't answer over HTTP.", bundle: .module)
        case .pairingDenied: String(localized: "Pairing was refused.", bundle: .module)
        case .pairingExpired: String(localized: "The code expired. Start again for a new one.", bundle: .module)
        }
    }

    /// The device token no longer signs in: revoked, or the person was removed.
    public var isUnauthorized: Bool {
        if case let .http(status, _, _) = self { return status == 401 }
        return false
    }
}

/// The API version and features this app needs. Checked against `/api/v1/meta`
/// before pairing, so an old server fails clearly instead of halfway through.
public enum Compatibility {
    public static let apiVersion = 1
    public static let requiredFeatures = ["device-pairing", "playback-client-tvos"]

    public static func check(_ meta: Meta) throws {
        guard meta.api.versions.contains(apiVersion) else {
            let versions = meta.api.versions.map(String.init).formatted(.list(type: .and))
            throw ChurnError.incompatible(String(
                localized: "This Churn speaks API versions \(versions), but the app needs version \(apiVersion).",
                bundle: .module))
        }
        let missing = requiredFeatures.filter { !meta.features.contains($0) }
        guard missing.isEmpty else {
            throw ChurnError.incompatible(String(
                localized: "This Churn is missing \(missing.formatted(.list(type: .and))). Update Churn and try again.",
                bundle: .module))
        }
    }
}

/// Churn's API, version 1. Requests carry the device token as a Bearer header;
/// media requests made by AVPlayer use the `churn_session` cookie instead
/// (see `sessionCookie`), which Churn accepts in its place.
public struct ChurnClient: Sendable, Equatable {
    public let baseURL: URL
    public let token: String?
    let transport: any HTTPTransport

    /// Two clients are the same if they reach the same Churn as the same
    /// device. The transport isn't compared: it is how requests are sent, not who sends them.
    public static func == (lhs: ChurnClient, rhs: ChurnClient) -> Bool {
        lhs.baseURL == rhs.baseURL && lhs.token == rhs.token
    }

    public init(baseURL: URL, token: String? = nil, transport: any HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
    }

    public func signedIn(with token: String) -> ChurnClient {
        ChurnClient(baseURL: baseURL, token: token, transport: transport)
    }

    /// Accepts `churn.example.net`, `http://192.168.1.5:4000` and the like.
    /// A bare host gets https; a trailing path is dropped.
    public static func parseAddress(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        if !trimmed.contains("://") { trimmed = "https://" + trimmed }
        guard var parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        parts.scheme = scheme
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    // MARK: URLs

    /// A path under `/api/v1`, e.g. `url("library")`.
    public func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        parts.path = "/api/v\(Compatibility.apiVersion)/" + path
        if !query.isEmpty { parts.queryItems = query }
        return parts.url!
    }

    /// A URL the server returned (`/api/library/images/…`, `/api/playback/…`),
    /// made absolute, with extra query items added.
    public func resolve(_ serverPath: String, adding extra: [URLQueryItem] = []) -> URL? {
        guard let resolved = URL(string: serverPath, relativeTo: baseURL)?.absoluteURL,
              var parts = URLComponents(url: resolved, resolvingAgainstBaseURL: false) else { return nil }
        if !extra.isEmpty {
            let names = Set(extra.map(\.name))
            parts.queryItems = (parts.queryItems ?? []).filter { !names.contains($0.name) } + extra
        }
        return parts.url
    }

    public enum ImageKind: String, Sendable { case primary = "Primary", backdrop = "Backdrop" }

    /// The widest image Churn will serve. It refuses a larger `maxWidth`
    /// with a 400, which left the Mac's 2560-wide backdrops blank.
    public static let largestImageWidth = 2000

    /// A poster, still or backdrop for a Jellyfin item, at the width it is drawn
    /// (no wider than Churn serves).
    public func imageURL(itemId: String, kind: ImageKind = .primary, maxWidth: Int) -> URL {
        let width = min(max(maxWidth, 1), Self.largestImageWidth)
        return url("library/images/\(itemId)", query: [
            URLQueryItem(name: "type", value: kind.rawValue),
            URLQueryItem(name: "maxWidth", value: String(width)),
        ])
    }

    /// The cookie that signs in AVPlayer's media requests.
    public var sessionCookie: HTTPCookie? {
        guard let token, let host = baseURL.host else { return nil }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: "churn_session", .value: token, .domain: host, .path: "/",
            .expires: Date().addingTimeInterval(365 * 86_400),
        ]
        if baseURL.scheme == "https" { properties[.secure] = "TRUE" }
        return HTTPCookie(properties: properties)
    }

    /// Only a single unambiguous cookie from this transport can identify
    /// a local resume point. Never fall back to a different session's jar.
    public var automaticSessionCookie: HTTPCookie? {
        guard token == nil, let transport = transport as? URLSessionTransport else { return nil }
        let config = transport.session.configuration
        guard config.httpShouldSetCookies,
              let matches = config.httpCookieStorage?.cookies?.filter({
                  let domain = $0.domain.lowercased()
                  let host = baseURL.host?.lowercased() ?? ""
                  return $0.name == "churn_session" && !$0.value.isEmpty &&
                      (domain == host || domain == "." + host || (domain.hasPrefix(".") && host.hasSuffix(domain)))
              }), matches.count == 1 else { return nil }
        guard let cookie = matches.first, config.httpCookieStorage?.cookies(for: url("playback/items"))?.contains(where: {
            $0.name == cookie.name && $0.value == cookie.value
        }) == true else { return nil }
        return cookie
    }

    // MARK: Requests

    func request(_ url: URL, method: String = "GET", body: (any Encodable)? = nil) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
		if let token {
			// The media cookie belongs to playback. Delayed API calls must
			// never use a newer sign-in's cookie in preference to this token.
			request.httpShouldHandleCookies = false
			request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
		}
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    func send<T: Decodable>(_ request: URLRequest, as _: T.Type = T.self) async throws -> T {
        let (data, response) = try await transport.send(request)
        try Self.check(response, data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func check(_ response: HTTPURLResponse, _ data: Data) throws {
        guard !(200..<300).contains(response.statusCode) else { return }
        struct Body: Decodable {
            struct Inner: Decodable { let code: String?; let message: String? }
            let error: Inner?
        }
        let inner = (try? JSONDecoder().decode(Body.self, from: data))?.error
        throw ChurnError.http(status: response.statusCode, code: inner?.code, message: inner?.message)
    }

    public func meta() async throws -> Meta { try await send(request(url("meta"))) }
    /// - Parameter limit: how long to wait for any answer, where someone is waiting too.
    public func session(within limit: TimeInterval? = nil) async throws -> SessionResponse {
        var asking = try request(url("auth/session"))
        if let limit { asking.timeoutInterval = limit }
        let (data, response) = try await transport.send(asking)
        try Self.check(response, data)
        var result = try JSONDecoder().decode(SessionResponse.self, from: data)
        result.registrationRequired = result.authenticated &&
            response.value(forHTTPHeaderField: "Churn-Registration-Required") == "true"
        return result
    }
    public func library(within limit: TimeInterval? = nil) async throws -> LibraryResponse {
        var asking = try request(url("library"))
        if let limit { asking.timeoutInterval = limit }
        return try await send(asking)
    }
    public func continueWatching() async throws -> ContinueWatchingResponse {
        try await send(request(url("library/resume")))
    }
    public func movie(jellyfinId: String) async throws -> MovieDetail {
        try await send(request(url("library/movies/jellyfin/\(jellyfinId)")))
    }
    public func show(jellyfinId: String) async throws -> ShowDetail {
        try await send(request(url("library/shows/jellyfin/\(jellyfinId)")))
    }

    /// Titles Sonarr and Radarr know about. Churn counts up to 120 UTF-16 code units after trimming.
    public func search(_ query: String) async throws -> SearchResponse {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(trimmed.utf16.count) else {
            return SearchResponse(query: trimmed, results: [], services: [])
        }
        return try await send(request(url("search", query: [URLQueryItem(name: "q", value: trimmed)])))
    }

    /// Asks Radarr or Sonarr for a title from search, with Churn's default
    /// quality and folder. Churn records who asked.
    public func requestTitle(_ result: SearchResult) async throws -> RequestResult {
        struct Body: Encodable { let kind: String; let tmdbId: Int?; let tvdbId: Int? }
        let body = result.kind == .movie
            ? Body(kind: "movie", tmdbId: result.tmdbId, tvdbId: nil)
            : Body(kind: "series", tmdbId: nil, tvdbId: result.tvdbId)
        return try await send(request(url("requests"), method: "POST", body: body))
    }

    /// How to play an item, with Apple TV formats (`client=tvos`).
    /// - Parameter audio: the `index` of an audio track other than the file's own
    ///   first choice. Churn then converts the film to have just that one, so a
    ///   film played as it is asks without it and switches in the player.
    public func playback(itemId: String, quality: PlaybackQuality = .max, audio: Int? = nil) async throws -> PlaybackItem {
        let response: PlaybackItemResponse = try await send(request(url("playback/items/\(itemId)", query: [
            URLQueryItem(name: "quality", value: quality.rawValue),
            URLQueryItem(name: "client", value: "tvos"),
        ] + (audio.map { [URLQueryItem(name: "audio", value: String($0))] } ?? []))))
        guard let item = response.item else {
            throw ChurnError.http(status: 200, code: response.state, message: response.detail ?? String(localized: "Churn can't play this.", bundle: .module))
        }
        return item
    }

    /// One subtitle track as WebVTT text, from the URL the playback item gave.
    public func subtitles(_ track: PlaybackSubtitle) async throws -> String {
        guard let url = resolve(track.url) else { throw ChurnError.invalidAddress }
        var req = try request(url)
        req.setValue("text/vtt", forHTTPHeaderField: "Accept")
        let (data, response) = try await transport.send(req)
        try Self.check(response, data)
        return String(decoding: data, as: UTF8.self)
    }

    /// The server binds this UUID to the pairing and exact stop. An older
    /// server cannot silently treat a retry as a second, ordinary POST.
    public func complete(itemId: String, viewing: UUID, report: PlaybackReport) async throws {
        let endpoint = url("playback/items/\(itemId)/stop", query: [
            URLQueryItem(name: "viewing", value: viewing.uuidString),
        ])
        let req = try request(endpoint, method: "PUT", body: report)
        let (data, response) = try await transport.send(req)
        try Self.check(response, data)
        guard response.statusCode == 204 else {
            throw ChurnError.http(status: response.statusCode, code: "completion_unconfirmed", message: nil)
        }
    }

    public func report(itemId: String, _ kind: PlaybackReport.Kind, _ report: PlaybackReport,
                       viewing: UUID? = nil, expectedCookie: HTTPCookie? = nil) async throws {
        let query = viewing.map { [URLQueryItem(name: "viewing", value: $0.uuidString)] } ?? []
        let endpoint = url("playback/items/\(itemId)/\(kind.rawValue)", query: query)
        var req = try request(endpoint, method: "POST", body: report)
        // Ordinary reports use URLSession's cookie policy. Replaying a
        // stored position must still match the session that recorded it.
        if token == nil, let expected = expectedCookie, let transport = transport as? URLSessionTransport {
            let jar = transport.session.configuration.httpCookieStorage
            let matches = jar?.cookies(for: endpoint)?.filter { $0.name == "churn_session" } ?? []
            guard automaticSessionCookie?.value == expected.value, matches.count == 1,
                  matches.first?.value == expected.value else { throw URLError(.userAuthenticationRequired) }
            req.httpShouldHandleCookies = false
            req.setValue(HTTPCookie.requestHeaderFields(with: [expected])["Cookie"], forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await transport.send(req)
        try Self.check(response, data)
    }

    // MARK: Pairing

    /// What sort of device is signing in. Only a phone or a computer may
    /// later sign in other devices, such as a TV.
    public enum DeviceKind: String, Sendable { case tv, phone, computer }

    /// - Parameter askPhones: ask the person's phones to sign this device in
    ///   (Churn sends them an alert), as a TV always does. A Churn that
    ///   doesn't know the field ignores it; the phone still finds the device
    ///   waiting when its app is opened.
    public func startPairing(deviceName: String, kind: DeviceKind = .tv, askPhones: Bool = false) async throws -> PairingStart {
        struct Body: Encodable { var deviceName: String; var deviceKind: String; var askPhones: Bool? }
        let body = Body(deviceName: deviceName, deviceKind: kind.rawValue, askPhones: askPhones ? true : nil)
        return try await send(request(url("tv/pair/start"), method: "POST", body: body))
    }

    public func pairingStatus(_ start: PairingStart) async throws -> PairingStatus {
        var req = try request(url("tv/pair/\(start.code)"))
        req.setValue(start.pollToken, forHTTPHeaderField: "x-churn-pair-token")
        req.timeoutInterval = 15  // someone is waiting, and it's asked again
        return try await send(req)
    }

    /// Signs this device in with a pass from Churn's Mac app, which works once.
    /// The next `pairingStatus` then brings the token.
    public func useInvite(_ pass: String, for start: PairingStart) async throws {
        struct Body: Encodable { let pass: String }
        var req = try request(url("tv/pair/\(start.code)/use-invite"), method: "POST", body: Body(pass: pass))
        req.setValue(start.pollToken, forHTTPHeaderField: "x-churn-pair-token")
        req.timeoutInterval = 15
        try await perform(req)
    }

    /// Where a person approves the code: Churn's own page, opened from the QR code.
    public func approveURL(_ start: PairingStart) -> URL? { resolve(start.approvePath) }

    /// Where this device signs itself in: Churn's one-step passkey page, with
    /// the poll token in the fragment (browsers never send it to the server),
    /// or the approve page on a Churn that doesn't have it.
    public func signInURL(_ start: PairingStart) -> URL? {
        guard let path = start.signInPath else { return approveURL(start) }
        var token = CharacterSet.alphanumerics
        token.insert(charactersIn: "-_.~")
        let escaped = start.pollToken.addingPercentEncoding(withAllowedCharacters: token) ?? start.pollToken
        return resolve(path + (path.contains("?") ? "&" : "?") + "token=" + escaped)
    }

    // MARK: Signing in another device

    /// Devices waiting to be signed in (a TV showing its code), which this
    /// signed-in app may approve. An older Churn answers 404.
    public func waitingDevices(within limit: TimeInterval? = nil) async throws -> [WaitingDevice] {
        var asking = try request(url("tv/pairings/waiting"))
        if let limit { asking.timeoutInterval = limit }
        let response: WaitingDevicesResponse = try await send(asking)
        return response.pairings
    }

    /// Signs the waiting device in, as this app's person or as someone else.
    public func approveDevice(_ device: WaitingDevice, for person: DevicePerson? = nil) async throws {
        struct ForPerson: Encodable { let personId: String }
        try await perform(request(url("tv/pair/\(device.code)/approve"), method: "POST",
                                  body: person.map { ForPerson(personId: $0.id) }))
    }

    /// Everyone else a waiting device can be for. Only whoever runs this Churn
    /// may ask; an older Churn answers 404.
    public func devicePeople() async throws -> [DevicePerson] {
        struct Response: Decodable { let people: [DevicePerson] }
        let response: Response = try await send(request(url("tv/people")))
        return response.people
    }

    /// Adds someone to the household, with only a name.
    public func addPerson(named name: String) async throws -> DevicePerson {
        try await send(request(url("tv/people"), method: "POST", body: ["name": name]))
    }

    /// Refuses the waiting device; it is told so.
    public func denyDevice(_ device: WaitingDevice) async throws {
        try await perform(request(url("tv/pair/\(device.code)/deny"), method: "POST"))
    }

    // MARK: Apple TVs, through the household's Home Assistant

    /// Apple TVs Churn can open its app on, even while it's closed there.
    /// Empty unless an administrator set that up; an older Churn answers 404.
    public func houseTVs() async throws -> [HouseTV] {
        struct Response: Decodable { let tvs: [HouseTV] }
        let response: Response = try await send(request(url("apple-tvs")))
        return response.tvs
    }

    /// Has Churn open its app on that TV, at a movie or episode. Returns once
    /// the TV was asked, which may first have to wake; whether the app then
    /// opened, nobody says.
    public func play(_ itemId: String, on tv: HouseTV) async throws {
        try await perform(request(url("apple-tvs/\(tv.id)/play"), method: "POST", body: ["itemId": itemId]))
    }

    private func perform(_ request: URLRequest) async throws {
        let (data, response) = try await transport.send(request)
        try Self.check(response, data)
    }

    /// Polls until someone approves or refuses the code, and returns the device
    /// token. `sleep` is injected so tests don't wait.
    public func waitForApproval(
        _ start: PairingStart,
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> (token: String, user: AuthUser?) {
        let interval = Duration.seconds(max(start.pollIntervalSeconds, 1))
        // Answers lost on the way, in a row: Wi-Fi drops, and the approval may
        // be in already.
        var lost = 0
        while true {
            try await sleep(interval)
            let status: PairingStatus
            do {
                status = try await pairingStatus(start)
                lost = 0
            } catch let error as URLError where error.code != .cancelled && lost < 4 {
                lost += 1
                continue
            } catch let error as ChurnError {
                // An expired or unknown code comes back as 404 or 410.
                if case let .http(code, _, _) = error, code == 404 || code == 410 { throw ChurnError.pairingExpired }
                throw error
            }
            switch status.status {
            case .pending: continue
            case .denied: throw ChurnError.pairingDenied
            case .approved:
                guard let token = status.token else { throw ChurnError.pairingDenied }
                return (token, status.user)
            }
        }
    }
}
