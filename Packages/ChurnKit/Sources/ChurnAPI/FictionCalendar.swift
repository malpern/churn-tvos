import Foundation

public struct FictionEvent: Decodable, Sendable, Identifiable {
    public let id: String
    public let month: Int
    public let day: Int
    public let kind: SearchResult.Kind
    public let title: String
    public let sourceYear: Int?
    public let sourceURL: URL
    public let tvdbId: Int?
    public let note: String?
    public let posterUrl: String?
    public let blurb: String?

    public func match(in results: [SearchResult]) -> SearchResult? {
        let matches = results.filter { result in
            guard result.kind == kind else { return false }
            if kind == .series, let tvdbId { return result.tvdbId == tvdbId }
            guard let sourceYear, result.year == sourceYear else { return false }
            return result.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return matches.count == 1 ? matches.first : nil
    }
}

public struct FictionCalendar: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable {
        case disabled, pending, ready, stale, unavailable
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
