import Foundation

/// The parts of Churn's API the spike needs. Sign-in sets the `churn_session`
/// cookie in `HTTPCookieStorage.shared`; every later request, including
/// AVPlayer's media requests, carries it.
struct ChurnClient {
    var baseURL: URL

    struct APIError: LocalizedError {
        let status: Int
        let body: String
        var errorDescription: String? { "HTTP \(status): \(body.prefix(300))" }
    }

    func url(_ path: String) -> URL {
        URL(string: path, relativeTo: baseURL)!.absoluteURL
    }

    func get<T: Decodable>(_ path: String, as: T.Type = T.self) async throws -> T {
        try await send(URLRequest(url: url(path)))
    }

    func post<T: Decodable>(_ path: String, body: [String: String], as: T.Type = T.self) async throws -> T {
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return try await send(request)
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw APIError(status: status, body: String(decoding: data, as: UTF8.self))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func session() async throws -> SessionResponse { try await get("/api/auth/session") }

    func login(username: String, password: String) async throws -> SessionResponse {
        try await post("/api/auth/login", body: ["username": username, "password": password])
    }

    /// Starts pairing: churn returns a code for a person to approve.
    func startPairing(deviceName: String) async throws -> PairingStart {
        try await post("/api/tv/pair/start", body: ["deviceName": deviceName])
    }

    /// Polls a pairing; `approved` carries the device token, exactly once.
    func pairingStatus(code: String, pollToken: String) async throws -> PairingStatus {
        var request = URLRequest(url: url("/api/tv/pair/\(code)"))
        request.setValue(pollToken, forHTTPHeaderField: "x-churn-pair-token")
        return try await send(request)
    }

    /// Stores the device token as churn's session cookie, so every request,
    /// AVPlayer's included, is signed in without an Authorization header.
    func useDeviceToken(_ token: String) {
        guard let host = baseURL.host else { return }
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: "churn_session", .value: token, .domain: host, .path: "/",
            .expires: Date().addingTimeInterval(180 * 86_400),
        ]
        if baseURL.scheme == "https" { properties[.secure] = "TRUE" }
        if let cookie = HTTPCookie(properties: properties) { HTTPCookieStorage.shared.setCookie(cookie) }
    }

    func library() async throws -> LibraryResponse { try await get("/api/library") }

    func resume() async throws -> ResumeResponse { try await get("/api/library/resume") }

    func playback(itemId: String, quality: String, client: String?) async throws -> PlaybackItemResponse {
        var path = "/api/playback/items/\(itemId)?quality=\(quality)"
        if let client { path += "&client=\(client)" }
        return try await get(path)
    }

    /// Reports playback to churn, which passes it to Jellyfin as this person's
    /// watch state. `kind` is start, progress or stop. Returns the HTTP status.
    func report(itemId: String, kind: String, _ body: PlaybackReport) async -> Int {
        var request = URLRequest(url: url("/api/playback/items/\(itemId)/\(kind)"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return 0 }
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    /// Cookies for Churn's host, to hand to AVURLAsset.
    var cookies: [HTTPCookie] { HTTPCookieStorage.shared.cookies(for: baseURL) ?? [] }
}

struct PairingStart: Decodable {
    let code: String
    let pollToken: String
    let approvePath: String
    let pollIntervalSeconds: Double
}

struct PairingStatus: Decodable {
    let status: String
    let token: String?
}

struct SessionResponse: Decodable {
    struct User: Decodable { let name: String?; let isAdmin: Bool? }
    let user: User?
}

struct LibraryItem: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: String
    let year: Int?
}

struct LibraryResponse: Decodable {
    let state: String
    let items: [LibraryItem]
}

struct ResumeItem: Decodable, Identifiable, Hashable {
    let id: String
    let kind: String
    let title: String
    let episodeTitle: String?
}

struct ResumeResponse: Decodable {
    let items: [ResumeItem]?
}

struct PlaybackSubtitle: Decodable, Hashable {
    let index: Int
    let title: String?
    let language: String?
    let url: String
}

/// One IntroDB range, in seconds from the start of the file.
struct SegmentRange: Decodable, Hashable {
    let startSec: Double
    let endSec: Double
    func contains(_ t: Double) -> Bool { t >= startSec && t < endSec }
}

struct Segments: Decodable, Hashable {
    let intro: SegmentRange?
    let recap: SegmentRange?
    let outro: SegmentRange?
}

/// Body of POST /api/playback/items/:id/{start,progress,stop}.
struct PlaybackReport: Encodable {
    let positionTicks: Int
    let playSessionId: String?
    let mediaSourceId: String?
    let isPaused: Bool
    let playbackMethod: String
}

struct PlaybackItem: Decodable {
    let id: String
    let name: String
    let streamUrl: String
    let directPlay: Bool
    let playbackMethod: String
    let quality: String
    let positionTicks: Int?
    let runtimeTicks: Int?
    let subtitles: [PlaybackSubtitle]
    let client: String?
    let playSessionId: String?
    let mediaSourceId: String?
    let segments: Segments?
}

struct PlaybackItemResponse: Decodable {
    let state: String
    let detail: String?
    let item: PlaybackItem?
}
