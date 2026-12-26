import Foundation

/// What the signed-in person thought of a title, or that Churn asked and they
/// didn't say.
public struct YourRating: Decodable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case movie, show }
    public enum Verdict: String, Codable, Sendable, CaseIterable { case disliked, liked, loved }

    public let kind: Kind
    public let tmdbId: Int
    /// Nil when they were asked and went on without answering.
    public let verdict: Verdict?

    public init(kind: Kind, tmdbId: Int, verdict: Verdict?) {
        self.kind = kind
        self.tmdbId = tmdbId
        self.verdict = verdict
    }

    public func isFor(_ item: LibraryItem) -> Bool { tmdbId == item.tmdbId && kind == Kind(item.type) }
}

extension YourRating.Kind {
    init(_ type: LibraryItem.Kind) { self = type == .movie ? .movie : .show }
}

/// Each answer is the person's whole list, so an app never has to work it out.
private struct YourRatingsResponse: Decodable { let ratings: [YourRating] }

public extension ChurnClient {
    /// Everything this person rated or was asked about. An older Churn has no
    /// such list, and answers with a 404.
    func yourRatings() async throws -> [YourRating] {
        try await send(request(url("your-ratings")), as: YourRatingsResponse.self).ratings
    }

    /// Rates a library title, or with nil takes the rating back.
    func rate(_ item: LibraryItem, _ verdict: YourRating.Verdict?) async throws -> [YourRating] {
        let body = verdict.map { RatedTitle(item, $0) }
        return try await send(request(path(item), method: body == nil ? "DELETE" : "PUT", body: body),
                              as: YourRatingsResponse.self).ratings
    }

    /// Remembers that this person was asked, so no device asks again.
    func askedAbout(_ item: LibraryItem) async throws {
        _ = try await send(request(path(item, "/asked"), method: "POST", body: RatedTitle(item, nil)),
                           as: YourRatingsResponse.self)
    }

    private func path(_ item: LibraryItem, _ more: String = "") -> URL {
        url("your-ratings/\(YourRating.Kind(item.type).rawValue)/\(item.tmdbId ?? 0)\(more)")
    }
}

private struct RatedTitle: Encodable {
    let title: String
    let year: Int?
    let genres: [String]?
    let verdict: YourRating.Verdict?

    init(_ item: LibraryItem, _ verdict: YourRating.Verdict?) {
        title = item.name
        year = item.year
        genres = item.genres
        self.verdict = verdict
    }
}
