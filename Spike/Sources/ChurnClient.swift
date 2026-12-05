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

    func library() async throws -> LibraryResponse { try await get("/api/library") }

    func resume() async throws -> ResumeResponse { try await get("/api/library/resume") }

    func playback(itemId: String, quality: String, client: String?) async throws -> PlaybackItemResponse {
        var path = "/api/playback/items/\(itemId)?quality=\(quality)"
        if let client { path += "&client=\(client)" }
        return try await get(path)
    }

    /// Cookies for Churn's host, to hand to AVURLAsset.
    var cookies: [HTTPCookie] { HTTPCookieStorage.shared.cookies(for: baseURL) ?? [] }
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

struct Segment: Decodable, Hashable {
    let start: Double?
    let end: Double?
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
}

struct PlaybackItemResponse: Decodable {
    let state: String
    let detail: String?
    let item: PlaybackItem?
}
