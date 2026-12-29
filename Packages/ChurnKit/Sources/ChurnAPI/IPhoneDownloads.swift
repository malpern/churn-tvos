import Foundation

public struct DownloadPhone: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
}

public struct MovieTransfer: Decodable, Identifiable, Sendable {
    public let id: String
    public let itemId: String
}

/// A complete snapshot after expiry and acknowledgements. No pagination.
/// Only an unsuccessful request leaves the previous snapshot in force.
public struct PhoneInbox: Decodable, Sendable {
    public let phoneId: String
    public let requests: [MovieTransfer]
}

public extension ChurnClient {
    func signOutPhone() async throws {
        guard token != nil else { return }
        let (data, response) = try await transport.send(request(url("auth/logout"), method: "POST"))
        try Self.check(response, data)
    }

    func downloadPhones() async throws -> [DownloadPhone] {
        struct Response: Decodable { let phones: [DownloadPhone] }
        return try await send(request(url("iphone-downloads")), as: Response.self).phones
    }

    func queueMovies(_ itemIds: [String], on phoneId: String) async throws {
        struct Selection: Encodable { let phoneId: String; let itemIds: [String] }
        let req = try request(url("iphone-downloads"), method: "POST",
                              body: Selection(phoneId: phoneId, itemIds: itemIds))
        let (data, response) = try await transport.send(req)
        try Self.check(response, data)
    }

    func phoneInbox(received: [String]) async throws -> PhoneInbox {
        struct Receipt: Encodable { let received: [String] }
        return try await send(request(url("iphone-downloads/inbox"), method: "POST",
                                      body: Receipt(received: received)), as: PhoneInbox.self)
    }
}
