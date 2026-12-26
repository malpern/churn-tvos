import Foundation

/// An optional account Churn can use, for everyone in the household. The
/// server keeps the key and never sends it back.
public struct ServiceConnection: Decodable, Sendable, Identifiable, Equatable {
    public enum State: String, Decodable, Sendable {
        case off, connected
        /// The service stopped accepting the key.
        case refused

        /// One this app doesn't know, from a newer Churn, mustn't hide the other extras.
        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .off
        }
    }

    /// A paid AI service: off until switched on, and never over its limit.
    public struct AI: Decodable, Sendable, Equatable {
        public let enabled: Bool
        public let monthlyLimitCents: Int
        public let spentCents: Double
    }

    public let id: String
    public let name: String
    /// What it adds, in a few words.
    public let adds: String
    public let detail: String
    /// What it costs, and what the service is told.
    public let note: String
    public let state: State
    /// `key`, `code`, `web` or `switch`; a newer server may have more.
    public let methods: [String]
    public let keyUrl: String?
    /// A title page may mention it, in one quiet line.
    public let suggest: Bool
    public let ai: AI?

    public var isOn: Bool { state == .connected && ai?.enabled != false }
    public var takesKey: Bool { methods.contains("key") }
    public var takesCode: Bool { methods.contains("code") }
    /// Needs no account, only turning on.
    public var isSwitch: Bool { methods.contains("switch") }
}

/// A code to approve on the service's own page.
public struct ConnectionCode: Decodable, Sendable, Equatable {
    public let id: String
    public let code: String
    public let url: URL
    public let expiresInSeconds: Int
}

public enum ConnectionCodeState: String, Decodable, Sendable { case waiting, connected, denied, expired }

/// For administrators, on their own phone or computer. Churn refuses a TV.
public extension ChurnClient {
    func connections() async throws -> [ServiceConnection] { try await changed(request(connection())) }

    func connect(_ id: String, apiKey: String) async throws -> [ServiceConnection] {
        try await changed(request(connection(id), method: "PUT", body: ["apiKey": apiKey]))
    }

    /// For an extra that is a switch; `disconnect` turns it off again.
    func turnOn(_ id: String) async throws -> [ServiceConnection] {
        try await changed(request(connection("\(id)/on"), method: "POST"))
    }

    func disconnect(_ id: String) async throws -> [ServiceConnection] {
        try await changed(request(connection(id), method: "DELETE"))
    }

    func setAI(enabled: Bool, monthlyLimitCents: Int) async throws -> [ServiceConnection] {
        struct Body: Encodable { let enabled: Bool; let monthlyLimitCents: Int }
        return try await changed(request(connection("claude/options"), method: "PUT",
                                         body: Body(enabled: enabled, monthlyLimitCents: monthlyLimitCents)))
    }

    /// Never suggests it again, on any device.
    func stopSuggesting(_ id: String) async throws -> [ServiceConnection] {
        try await changed(request(connection("\(id)/quiet"), method: "POST"))
    }

    func startConnectionCode(_ id: String) async throws -> ConnectionCode {
        try await send(request(connection("\(id)/code"), method: "POST"))
    }

    func connectionCodeState(_ id: String, code: String) async throws -> ConnectionCodeState {
        struct Response: Decodable { let state: ConnectionCodeState }
        return try await send(request(connection("\(id)/code/\(code)")), as: Response.self).state
    }

    private func connection(_ path: String? = nil) -> URL {
        url(path.map { "settings/connections/\($0)" } ?? "settings/connections")
    }

    private func changed(_ request: URLRequest) async throws -> [ServiceConnection] {
        struct Response: Decodable { let connections: [ServiceConnection] }
        return try await send(request, as: Response.self).connections
    }
}
