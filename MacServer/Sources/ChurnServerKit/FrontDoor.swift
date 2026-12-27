import Foundation
import Observation

/// Lets the household's devices in, on behalf of the person who set Churn up.
///
/// This Mac signs in to its own server as a device. With that it can make a
/// pass (the code on the "other screens" page), and answer a phone or TV that
/// found Churn by itself and is waiting to be let in.
@MainActor @Observable
public final class FrontDoor {
    public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// A phone or TV asking to be let in, and the code it shows.
    public struct Guest: Codable, Equatable, Identifiable, Sendable {
        public let code: String
        public let deviceName: String
        public var id: String { code }
    }

    /// A pass for one new device.
    struct Pass: Codable, Equatable, Sendable {
        let id: String
        let path: String
        let expiresAt: String
    }

    /// The first device waiting, if any.
    public private(set) var guest: Guest?
    /// What follows this Churn's address in the code to scan. Nil without a pass.
    public private(set) var passPath: String?
    /// The last device a pass let in.
    public private(set) var welcomed: String?

    @ObservationIgnored private let api: URL
    @ObservationIgnored private let keyFile: URL
    @ObservationIgnored private let send: Send
    @ObservationIgnored private var pass: Pass?
    @ObservationIgnored private var watching: Task<Void, Never>?
    /// Answered here, and perhaps still listed for a moment.
    @ObservationIgnored private var answered: Set<String> = []
    /// Someone is looking at the code, so keep a working pass in it.
    @ObservationIgnored public var showsPass = false
    /// This Mac is signing itself in, which nobody needs to be asked about.
    @ObservationIgnored private var lettingSelfIn = false

    public init(folder: ServerFolder, port: UInt16, send: Send? = nil) {
        api = URL(string: "http://127.0.0.1:\(port)/api/v1/")!
        keyFile = folder.root.appending(path: "door-key")
        if let send { self.send = send } else {
            // Its own cookies, kept nowhere.
            let session = URLSession(configuration: .ephemeral)
            self.send = { try await session.data(for: $0) }
        }
    }

    public var hasKey: Bool { key != nil }
    private var key: String? { try? String(contentsOf: keyFile, encoding: .utf8) }

    /// Once, right after setup, while the password is still at hand: this Mac
    /// gets a key of its own, so the password needn't be kept.
    /// Asks again when Churn didn't hear or wasn't quite up. Not when it said
    /// no: more tries would only use up how often it can be asked.
    public func getKey(name: String, password: String, macName: String,
                       tries: Int = 5, pause: Duration = .seconds(3)) async throws {
        for left in (0..<tries).reversed() {
            do { return try await getKeyOnce(name: name, password: password, macName: macName) }
            catch let error as Refused where error.status < 500 { throw error }
            catch { if left == 0 { throw error } }
            try await Task.sleep(for: pause)
        }
    }

    private func getKeyOnce(name: String, password: String, macName: String) async throws {
        struct Started: Decodable { let code: String, pollToken: String }
        struct Status: Decodable { let token: String? }
        struct SignIn: Encodable { let username: String, password: String }
        struct Start: Encodable { let deviceName: String, deviceKind = "computer" }

        let (_, response) = try await ask("POST", "auth/login", body: SignIn(username: name, password: password))
        let fields = (response.allHeaderFields as? [String: String]) ?? [:]
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: api)
            .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        let (data, _) = try await ask("POST", "tv/pair/start", body: Start(deviceName: macName))
        let started = try JSONDecoder().decode(Started.self, from: data)
        _ = try await ask("POST", "tv/pair/\(started.code)/approve", headers: ["Cookie": cookie])
        let (done, _) = try await ask(
            "GET", "tv/pair/\(started.code)", headers: ["x-churn-pair-token": started.pollToken])
        guard let token = try JSONDecoder().decode(Status.self, from: done).token else {
            throw URLError(.userAuthenticationRequired)
        }
        _ = try? await ask("POST", "auth/logout", headers: ["Cookie": cookie])
        try? FileManager.default.removeItem(at: keyFile)
        guard FileManager.default.createFile(
            atPath: keyFile.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Looks for waiting devices every few seconds while Churn is on. It only
    /// asks this Mac, so it costs next to nothing.
    public func open(every pause: Duration = .seconds(2)) {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: pause)
            }
        }
    }

    public func close() {
        watching?.cancel()
        watching = nil
        (guest, pass, passPath) = (nil, nil, nil)
    }

    /// One look: who is waiting, and whether the pass was used.
    func look() async {
        guard let key else { return }
        struct Waiting: Decodable { let pairings: [Guest] }
        if let (data, _) = try? await ask("GET", "tv/pairings/waiting", key: key),
           let waiting = try? JSONDecoder().decode(Waiting.self, from: data).pairings {
            answered.formIntersection(waiting.map(\.code))
            let next = lettingSelfIn ? nil : waiting.first { !answered.contains($0.code) }
            if next != guest { guest = next }
        }
        if showsPass { await keepPassFresh(key) }
    }

    private func keepPassFresh(_ key: String) async {
        struct Status: Decodable { let status: String, deviceName: String? }
        if let pass {
            do {
                let (data, _) = try await ask("GET", "tv/invites/\(pass.id)", key: key)
                let now = try JSONDecoder().decode(Status.self, from: data)
                guard now.status == "used" else { return }
                welcomed = now.deviceName
            } catch let error as Refused where error.status == 404 {
                // Expired, or Churn restarted: make another.
            } catch { return }
        }
        guard let (data, _) = try? await ask("POST", "tv/invites", key: key),
              let fresh = try? JSONDecoder().decode(Pass.self, from: data) else { return }
        pass = fresh
        passPath = fresh.path
    }

    /// Runs `signIn`, which gets this Mac's own app a sign-in, handing it the
    /// way to approve its code. No panel shows meanwhile.
    public func lettingSelfIn(_ signIn: (@MainActor (String) async -> Void) async -> Bool) async -> Bool {
        lettingSelfIn = true
        defer { lettingSelfIn = false }
        return await signIn { [self] code in
            guard let key else { return }
            answered.insert(code)
            _ = try? await ask("POST", "tv/pair/\(code)/approve", key: key)
        }
    }

    /// Lets the device in, or turns it away.
    public func answer(_ guest: Guest, letIn: Bool) async {
        guard let key else { return }
        answered.insert(guest.code)
        if self.guest == guest { self.guest = nil }
        do {
            _ = try await ask("POST", "tv/pair/\(guest.code)/\(letIn ? "approve" : "deny")", key: key)
            if letIn { welcomed = guest.deviceName }
        } catch let error as Refused where (400..<500).contains(error.status) {
            // Expired, or answered on somebody's phone first.
        } catch {
            // Churn didn't hear: ask again.
            answered.remove(guest.code)
        }
    }

    struct Refused: Error { let status: Int }

    private func ask(_ method: String, _ path: String, key: String? = nil, headers: [String: String] = [:],
                     body: (any Encodable)? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: path, relativeTo: api)!, timeoutInterval: 15)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await send(request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else { throw Refused(status: response.statusCode) }
        return (data, response)
    }
}
