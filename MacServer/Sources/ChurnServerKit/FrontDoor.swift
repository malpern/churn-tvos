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

    /// Someone at home, as Churn knows them.
    public struct Person: Codable, Equatable, Hashable, Identifiable, Sendable {
        public let id: String
        public let name: String
    }

    /// Whose device it is.
    public enum Owner: Equatable, Sendable {
        case me, person(Person), someoneNew(String)
    }

    /// A link that signs one device in as someone else.
    public struct Invite: Equatable, Sendable {
        public let person: Person
        /// What follows this Churn's address in the link.
        public let path: String
        /// The device that used it.
        public internal(set) var usedBy: String?
        /// It ran out, or a newer one took its place.
        public internal(set) var isOver = false
        let id: String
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
    /// The last link made for someone else.
    public private(set) var invite: Invite?

    @ObservationIgnored private let api: URL
    @ObservationIgnored private let keyFile: URL
    @ObservationIgnored private let send: Send
    @ObservationIgnored private var pass: Pass?
    @ObservationIgnored private var watching: Task<Void, Never>?
    /// Answered here, and perhaps still listed for a moment.
    @ObservationIgnored private var answered: Set<String> = []
    /// Someone is looking at the code, so keep a working pass in it.
    @ObservationIgnored public var showsPass = false
    /// An answer is on its way to Churn: its question stays put meanwhile.
    @ObservationIgnored private var answering = false
    /// Churn no longer knows this Mac's key: it was signed out in the list of
    /// devices, or away for too long. The key is gone by then.
    @ObservationIgnored public var lostKey: (@MainActor () async -> Void)?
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

    /// Gets this Mac a key of its own, so the password isn't needed again.
    /// Asks again when Churn didn't hear or wasn't quite up. Not when it said
    /// no: more tries would only use up how often it can be asked.
    public func getKey(name: String, password: String, macName: String,
                       tries: Int = 5, pause: Duration = .seconds(3)) async throws {
        // Kept between tries, so that this Mac is one device however many it takes.
        var started: Started?
        for left in (0..<tries).reversed() {
            do { return try await getKeyOnce(name: name, password: password, macName: macName, started: &started) }
            catch let error as Refused where error.status < 500 { throw error }
            catch { if left == 0 { throw error } }
            try await Task.sleep(for: pause)
        }
    }

    private struct Started: Decodable { let code: String, pollToken: String }

    private func getKeyOnce(name: String, password: String, macName: String, started: inout Started?) async throws {
        struct SignIn: Encodable { let username: String, password: String }
        let (_, response) = try await ask("POST", "auth/login", body: SignIn(username: name, password: password))
        let fields = (response.allHeaderFields as? [String: String]) ?? [:]
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: fields, for: api)
            .map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        let token: String
        do { token = try await pair(cookie: cookie, macName: macName, started: &started) } catch {
            _ = try? await ask("POST", "auth/logout", headers: ["Cookie": cookie])
            throw error
        }
        _ = try? await ask("POST", "auth/logout", headers: ["Cookie": cookie])
        try? FileManager.default.removeItem(at: keyFile)
        guard FileManager.default.createFile(
            atPath: keyFile.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
    }

    private func pair(cookie: String, macName: String, started: inout Started?) async throws -> String {
        struct Status: Decodable { let token: String? }
        struct Start: Encodable { let deviceName: String, deviceKind = "computer" }
        let now: Started
        if let started { now = started } else {
            let (data, _) = try await ask("POST", "tv/pair/start", body: Start(deviceName: macName))
            now = try JSONDecoder().decode(Started.self, from: data)
            started = now
        }
        do { _ = try await ask("POST", "tv/pair/\(now.code)/approve", headers: ["Cookie": cookie]) }
        catch let error as Refused where error.status == 409 {}  // approved by the try before
        let (done, _) = try await ask("GET", "tv/pair/\(now.code)", headers: ["x-churn-pair-token": now.pollToken])
        guard let token = try JSONDecoder().decode(Status.self, from: done).token else {
            started = nil
            throw URLError(.userAuthenticationRequired)
        }
        return token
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
        (guest, pass, passPath, invite) = (nil, nil, nil, nil)
    }

    /// One look: who is waiting, and whether the pass was used.
    func look() async {
        guard let key else { return }
        struct Waiting: Decodable { let pairings: [Guest] }
        let heard: Data?
        do { heard = try await ask("GET", "tv/pairings/waiting", key: key).0 }
        catch let error as Refused where error.status == 401 && error.code == "device_not_paired" {
            // Unless there's a newer one by now.
            guard key == self.key else { return }
            try? FileManager.default.removeItem(at: keyFile)
            (guest, pass, passPath, invite) = (nil, nil, nil, nil)
            await lostKey?()
            return
        } catch { heard = nil }
        if let heard, let waiting = try? JSONDecoder().decode(Waiting.self, from: heard).pairings {
            answered.formIntersection(waiting.map(\.code))
            let next = lettingSelfIn ? nil : waiting.first { !answered.contains($0.code) }
            if !answering, next != guest { guest = next }
        }
        if showsPass { await keepPassFresh(key) }
        await followInvite(key)
    }

    private struct InviteStatus: Decodable { let status: String, deviceName: String? }

    private func followInvite(_ key: String) async {
        guard let asked = invite, asked.usedBy == nil, !asked.isOver else { return }
        do {
            let (data, _) = try await ask("GET", "tv/invites/\(asked.id)", key: key)
            let now = try JSONDecoder().decode(InviteStatus.self, from: data)
            if now.status == "used", invite == asked { invite?.usedBy = now.deviceName ?? "Their device" }
        } catch let error as Refused where error.status == 404 {
            if invite == asked { invite?.isOver = true }
        } catch {}
    }

    // MARK: The rest of the household

    /// Everyone else a device can be for. Nil when Churn can't say, or this
    /// Mac isn't whoever set it up.
    public func people() async -> [Person]? {
        struct Household: Decodable { let people: [Person] }
        guard let key, let (data, _) = try? await ask("GET", "tv/people", key: key) else { return nil }
        return try? JSONDecoder().decode(Household.self, from: data).people
    }

    /// Someone by that name: whoever has it already, or a new person.
    private func person(named name: String, key: String) async throws -> Person {
        struct New: Encodable { let name: String }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Refused(status: 400) }
        // Not being told who's here isn't the same as nobody having the name.
        guard let people = await people() else { throw URLError(.cannotParseResponse) }
        if let person = people.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) { return person }
        let (data, _) = try await ask("POST", "tv/people", key: key, body: New(name: name))
        return try JSONDecoder().decode(Person.self, from: data)
    }

    private struct ForPerson: Encodable { let personId: String }

    private func resolve(_ owner: Owner, key: String) async throws -> Person? {
        switch owner {
        case .me: nil
        case .person(let person): person
        case .someoneNew(let name): try await person(named: name, key: key)
        }
    }

    /// Makes a link that signs one device in as `owner`. False if it couldn't.
    /// An earlier link for the same person stops working.
    public func makeInvite(for owner: Owner) async -> Bool {
        guard let key, let person = try? await resolve(owner, key: key),
              let (data, _) = try? await ask("POST", "tv/invites", key: key, body: ForPerson(personId: person.id)),
              let made = try? JSONDecoder().decode(Pass.self, from: data) else { return false }
        invite = Invite(person: person, path: made.path, id: made.id)
        return true
    }

    public func forgetInvite() { invite = nil }

    private func keepPassFresh(_ key: String) async {
        if let pass {
            do {
                let (data, _) = try await ask("GET", "tv/invites/\(pass.id)", key: key)
                let now = try JSONDecoder().decode(InviteStatus.self, from: data)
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

    /// Lets the device in as `owner`, or turns it away. False if nothing
    /// happened and the person can try again.
    @discardableResult
    public func answer(_ guest: Guest, letIn: Bool, for owner: Owner = .me) async -> Bool {
        guard let key, !answering else { return false }
        answering = true
        defer { answering = false }
        var person: Person?
        if letIn {
            do { person = try await resolve(owner, key: key) } catch { return false }
        }
        answered.insert(guest.code)
        do {
            _ = try await ask("POST", "tv/pair/\(guest.code)/\(letIn ? "approve" : "deny")", key: key,
                              body: person.map { ForPerson(personId: $0.id) })
            if letIn { welcomed = guest.deviceName }
        } catch let error as Refused where ["pairing_not_found", "pairing_already_decided"].contains(error.code) {
            // Expired, or answered on somebody's phone first.
        } catch {
            // Churn didn't hear, or wouldn't.
            answered.remove(guest.code)
            return false
        }
        if self.guest == guest { self.guest = nil }
        return true
    }

    struct Refused: Error {
        let status: Int
        var code: String?
    }
    private struct Why: Decodable {
        struct Reason: Decodable { let code: String }
        let error: Reason
    }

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
        guard (200..<300).contains(response.statusCode) else {
            throw Refused(status: response.statusCode, code: try? JSONDecoder().decode(Why.self, from: data).error.code)
        }
        return (data, response)
    }
}
