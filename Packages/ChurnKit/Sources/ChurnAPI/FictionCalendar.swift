import Foundation

public struct FictionEvent: Decodable, Sendable, Identifiable {
    public let id: String
    public let month: Int
    public let day: Int
    public let kind: SearchResult.Kind
    public let title: String
    public let sourceYear: Int?
    public let sourceURL: URL
}

public struct FictionCalendar: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable {
        case disabled, pending, ready, stale
    }

    public struct Snapshot: Decodable, Sendable {
        public let date: String
        public let fetchedAt: String
        public let events: [FictionEvent]
    }

    public let status: Status
    public let date: String?
    public let snapshot: Snapshot?
}

public extension ChurnClient {
    func fictionCalendar() async throws -> FictionCalendar {
        try await send(request(url("discover/this-day")))
    }
}
