import Foundation

/// Which title a trailer is wanted for.
public struct TrailerOf: Hashable, Sendable {
    public let kind: SearchResult.Kind
    public let title: String
    public let tmdbId: Int?
    /// The library's id, another way to find a show's trailer.
    public let itemId: String?

    public init(kind: SearchResult.Kind, title: String, tmdbId: Int?, itemId: String? = nil) {
        self.kind = kind
        self.title = title
        self.tmdbId = tmdbId
        self.itemId = itemId
    }

    public init(_ item: LibraryItem) {
        self.init(kind: item.type == .movie ? .movie : .series, title: item.name, tmdbId: item.tmdbId, itemId: item.id)
    }

    public init(_ result: SearchResult) {
        self.init(kind: result.kind, title: result.title, tmdbId: result.tmdbId)
    }
}

/// A title's trailer, and how it can be watched.
public struct Trailer: Decodable, Sendable, Equatable {
    public enum File: String, Decodable, Sendable {
        /// Churn doesn't fetch trailers here; YouTube has it.
        case off
        /// Churn will fetch it when asked.
        case available
        case fetching, ready, failed

        /// In a state a newer Churn has, there is still YouTube.
        public init(from decoder: any Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .off
        }
    }

    /// Nil when the title has no trailer.
    public let youtubeId: String?
    public let file: File?
    /// The video, once it's ready.
    public let fileUrl: String?
}

public extension ChurnClient {
    /// Whether there is a trailer. Fetches nothing.
    func trailer(of title: TrailerOf) async throws -> Trailer { try await send(request(trailerURL(title))) }

    /// Has Churn fetch the trailer, and answers when it's here. After a few
    /// seconds, or at once from an older Churn, it may still be `fetching`: ask again.
    func askForTrailer(of title: TrailerOf) async throws -> Trailer {
        try await send(request(trailerURL(title, asking: "wait"), method: "POST"))
    }

    /// Has Churn fetch it before anyone has asked to watch. Answers at once;
    /// Churn may leave it at `available`, so as not to ask YouTube too often.
    func fetchTrailerEarly(of title: TrailerOf) async throws -> Trailer {
        try await send(request(trailerURL(title, asking: "early"), method: "POST"))
    }

    private func trailerURL(_ title: TrailerOf, asking: String? = nil) -> URL {
        // Zero is for a title known only by its place in the library.
        url("trailers/\(title.kind == .movie ? "movie" : "show")/\(title.tmdbId ?? 0)",
            query: (title.itemId.map { [URLQueryItem(name: "itemId", value: $0)] } ?? [])
                + (asking.map { [URLQueryItem(name: $0, value: "1")] } ?? []))
    }
}
