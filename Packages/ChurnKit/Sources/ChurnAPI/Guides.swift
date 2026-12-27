import Foundation

/// The guide to what someone searched for: one already there, or one Claude
/// could write.
public struct GuideOffer: Decodable, Sendable, Hashable, Identifiable {
    public enum State: String, Sendable { case ok, ready, writing }

    public let state: State
    public let id: String
    public let title: String
    public let subtitle: String?
    /// Only a subject with films to see has one, and opening it asks Claude for
    /// nothing. Nil from an older server.
    public let imageUrl: String?
    /// One of Churn's own stories, about a director, rather than Claude's.
    public let isStory: Bool

    public init(state: State, id: String, title: String, subtitle: String? = nil, imageUrl: String? = nil, isStory: Bool = false) {
        self.state = state
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.imageUrl = imageUrl
        self.isStory = isStory
    }

    private enum Key: String, CodingKey { case state, id, title, subtitle, imageUrl, written }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        // A state a newer server has: open the page, which asks for nothing by itself.
        state = State(rawValue: try values.decode(String.self, forKey: .state)) ?? .ok
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        subtitle = try values.decodeIfPresent(String.self, forKey: .subtitle)
        imageUrl = try values.decodeIfPresent(String.self, forKey: .imageUrl)
        isStory = try values.decodeIfPresent(Bool.self, forKey: .written) ?? false
    }
}

/// A guide to a director, a kind of film, a movement or a technique, written
/// once for the household when someone asks. While it is being written, only
/// the sections finished so far.
public struct Guide: Decodable, Sendable {
    public let state: TitleNotes.State
    public let title: String
    public let story: Story?

    private enum Key: String, CodingKey { case state, title, story }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        state = TitleNotes.State(rawValue: try values.decode(String.self, forKey: .state)) ?? .off
        title = try values.decode(String.self, forKey: .title)
        story = try values.decodeIfPresent(Story.self, forKey: .story)
    }
}

/// A subject's films, chosen by hand, and where to go next. Costs nothing.
public struct GuideFilms: Decodable, Sendable {
    /// With a picture and a line about the subject, or, after a finished guide,
    /// only the films it doesn't show. Nil when there are none.
    public let films: Story?
    public let related: [GuideOffer]
}

/// The guides there are, and the subjects there could be one to.
public struct GuideCatalogue: Decodable, Sendable {
    public struct Group: Decodable, Sendable, Identifiable {
        public let title: String
        public let subjects: [GuideOffer]
        public var id: String { title }
    }

    /// The finished ones: Churn's own, then the household's, newest first.
    public let guides: [StorySummary]
    /// A few that nobody has had written yet, others each day.
    public let ideas: [GuideOffer]
    /// Every subject but directors, to browse.
    public let groups: [Group]

    public var isEmpty: Bool { guides.isEmpty && ideas.isEmpty && groups.isEmpty }

    private enum Key: String, CodingKey { case guides, ideas, groups }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        guides = try values.decode([StorySummary].self, forKey: .guides)
        // An older server lists only the finished ones.
        ideas = try values.decodeIfPresent([GuideOffer].self, forKey: .ideas) ?? []
        groups = try values.decodeIfPresent([Group].self, forKey: .groups) ?? []
    }
}

/// What there is to read that recommends a movie.
public struct MovieReading: Decodable, Sendable {
    public let guides: [StorySummary]
    /// Directors' first.
    public let stories: [StorySummary]
}

public extension ChurnClient {
    /// Costs nothing.
    func guides() async throws -> GuideCatalogue { try await send(request(url("guides"))) }

    /// The finished guides, and the stories, that recommend a movie. Costs nothing.
    func reading(recommending tmdbId: Int) async throws -> MovieReading {
        try await send(request(url("guides/movie/\(tmdbId)")))
    }

    /// A guide, or how far writing it has got. Costs nothing.
    func guide(_ id: String) async throws -> Guide { try await send(request(url("guides/\(id)"))) }

    /// A subject's films. Fails on an older server, which has none.
    func guideFilms(_ id: String) async throws -> GuideFilms { try await send(request(url("guides/\(id)/films"))) }

    /// Has Claude start writing, which costs the household a little, once per
    /// guide. Answers at once; `guide` then shows each section as it is done.
    func askForGuide(_ id: String) async throws -> Guide {
        try await send(request(url("guides/\(id)"), method: "POST"))
    }
}
