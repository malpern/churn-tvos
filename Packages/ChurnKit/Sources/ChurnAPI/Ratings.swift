import Foundation

/// What critics and audiences made of a title.
public struct TitleRatings: Decodable, Sendable, Equatable {
    /// Rotten Tomatoes' share, out of 100, who liked it.
    public struct Score: Decodable, Sendable, Equatable {
        public let score: Int
        /// 60 or more.
        public let fresh: Bool
        /// How many reviews or ratings it's from.
        public let count: Int?
    }

    /// A short quotation, and the review it came from.
    public struct Review: Decodable, Sendable, Hashable, Identifiable {
        public let text: String
        public let author: String?
        public let publication: String?
        public let url: String
        public var id: String { "\(url) \(author ?? "")" }

        /// The review on the web; nil for an address that isn't a web page.
        public var link: URL? { webPage(url) }
        public var byline: String { [author, publication].compactMap { $0 }.joined(separator: ", ") }
    }

    public struct Source: Decodable, Sendable, Hashable {
        public let name: String
        public let url: String
        public var link: URL? { webPage(url) }
    }

    /// Who liked it more, when the two are far apart.
    public enum Split: String, Decodable, Sendable { case audience, critics }

    public let critics: Score?
    public let audience: Score?
    public let split: Split?
    public let metacritic: Int?
    public let rottenTomatoesUrl: String?
    public let reviews: [Review]
    /// Who to credit.
    public let sources: [Source]

    public var hasScores: Bool { critics != nil || audience != nil || metacritic != nil }
    public var isEmpty: Bool { !hasScores && reviews.isEmpty }
    public var rottenTomatoes: URL? { rottenTomatoesUrl.flatMap(webPage) }
}

/// Only addresses a browser should open: the apps hand these to the system.
private func webPage(_ text: String) -> URL? {
    guard let url = URL(string: text), url.scheme == "https" || url.scheme == "http", url.host() != nil else { return nil }
    return url
}

/// What Claude would watch after a movie, and why.
public struct FilmIdeas: Decodable, Sendable {
    public enum State: String, Sendable {
        case ok
        /// Nobody has asked about this movie yet, and asking is allowed.
        case ready
        /// Not connected, or switched off.
        case off
        case limit, refused, unavailable
    }

    public struct Idea: Decodable, Sendable, Identifiable {
        public let reason: String
        public let result: SearchResult
        public var id: String { result.key }
    }

    public let state: State
    public let ideas: [Idea]

    public init(state: State, ideas: [Idea] = []) {
        self.state = state
        self.ideas = ideas
    }

    private enum Key: String, CodingKey { case state, ideas }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        // A state a newer server has: offer nothing rather than fail.
        state = State(rawValue: try values.decode(String.self, forKey: .state)) ?? .off
        ideas = try values.decode([Idea].self, forKey: .ideas)
    }
}

/// A short introduction to a movie, written once for the household when
/// someone asks. While it is being written, only the pieces finished so far.
public struct TitleNotes: Decodable, Sendable {
    public enum State: String, Sendable {
        case ok
        /// Nobody has asked about this movie yet, and asking is allowed.
        case ready
        case writing
        /// Too little has been written about the movie to say anything.
        case unsourced
        /// Not connected, or switched off.
        case off
        case limit, refused, unavailable
    }

    /// Something to look or listen for.
    public struct Note: Decodable, Sendable, Hashable, Identifiable {
        public let heading: String
        public let text: String
        public var id: String { heading }
    }

    public let state: State
    public let why: String?
    public let notice: [Note]
    /// Films it drew on, and films that drew on it, where the source says so.
    public let cameFrom: [FilmIdeas.Idea]
    public let ledTo: [FilmIdeas.Idea]
    public let source: TitleRatings.Source?

    public init(state: State) {
        self.state = state
        why = nil
        notice = []
        cameFrom = []
        ledTo = []
        source = nil
    }

    private enum Key: String, CodingKey { case state, why, notice, cameFrom, ledTo, source }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        // A state a newer server has: offer nothing rather than fail.
        state = State(rawValue: try values.decode(String.self, forKey: .state)) ?? .off
        why = try values.decodeIfPresent(String.self, forKey: .why)
        notice = try values.decode([Note].self, forKey: .notice)
        cameFrom = try values.decode([FilmIdeas.Idea].self, forKey: .cameFrom)
        ledTo = try values.decode([FilmIdeas.Idea].self, forKey: .ledTo)
        source = try values.decodeIfPresent(TitleRatings.Source.self, forKey: .source)
    }
}

public extension ChurnClient {
    /// What is written about a movie so far, or whether Claude can be asked. Costs nothing.
    func titleNotes(tmdbId: Int) async throws -> TitleNotes { try await send(request(url("title-notes/\(tmdbId)"))) }

    /// Has Claude start writing, which costs the household a little, once per
    /// movie. Answers at once; `titleNotes` then shows each piece as it is done.
    func askForTitleNotes(tmdbId: Int) async throws -> TitleNotes {
        try await send(request(url("title-notes/\(tmdbId)"), method: "POST"))
    }

    func ratings(_ kind: SearchResult.Kind, tmdbId: Int) async throws -> TitleRatings {
        try await send(request(url("ratings/\(kind == .movie ? "movie" : "show")/\(tmdbId)")))
    }

    /// What was suggested before, or whether Claude can be asked. Costs nothing.
    func filmIdeas(tmdbId: Int) async throws -> FilmIdeas { try await send(request(url("film-ideas/\(tmdbId)"))) }

    /// Asks Claude, which costs the household a little, once per movie.
    func askForFilmIdeas(tmdbId: Int) async throws -> FilmIdeas {
        var asking = try request(url("film-ideas/\(tmdbId)"), method: "POST")
        asking.timeoutInterval = 150
        return try await send(asking)
    }
}
