import Foundation

/// Each answer is the person's whole list, newest first, so an app never has to work it out.
private struct WatchLaterResponse: Decodable { let items: [SearchResult] }

private struct SavedTitle: Encodable {
    let title: String
    let year: Int?
    let overview: String?
    let imageUrl: String?
    let tmdbId: Int?
}

public extension ChurnClient {
    /// What this person means to watch, whether or not the household has it.
    /// An older Churn has no such list, and answers with a 404.
    func watchLater() async throws -> [SearchResult] {
        try await send(request(url("watch-later")), as: WatchLaterResponse.self).items
    }

    /// Puts a title on the list, or takes it off. Saving never downloads it.
    func watchLater(_ title: SearchResult, _ save: Bool) async throws -> [SearchResult] {
        let id = title.key.split(separator: ":").last.map(String.init) ?? "0"
        let body = SavedTitle(title: title.title, year: title.year, overview: title.overview,
                              imageUrl: title.imageUrl, tmdbId: title.tmdbId)
        return try await send(request(url("watch-later/\(title.kind.rawValue)/\(id)"), method: save ? "PUT" : "DELETE",
                                      body: save ? body : nil),
                              as: WatchLaterResponse.self).items
    }
}

public extension SearchResult {
    /// Whether it can be saved: Churn knows a movie by TMDB's id and a show by TVDB's.
    var canWatchLater: Bool { key == (kind == .movie ? tmdbId.map { "movie:\($0)" } : tvdbId.map { "series:\($0)" }) }

    /// A library title, as search would show it.
    init(_ item: LibraryItem) {
        let movie = item.type == .movie
        self.init(key: movie ? "movie:\(item.tmdbId ?? 0)" : "series:\(item.tvdbId ?? 0)", kind: movie ? .movie : .series,
                  title: item.name, year: item.year, overview: item.overview, imageUrl: item.imageUrl,
                  inLibrary: true, available: true, tmdbId: item.tmdbId, tvdbId: item.tvdbId, genres: item.genres)
    }
}
