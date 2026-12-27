import Foundation

/// The guide to what someone searched for: one already there, or one Claude
/// could write.
public struct GuideOffer: Decodable, Sendable, Hashable, Identifiable {
    public enum State: String, Sendable { case ok, ready, writing }

    public let state: State
    public let id: String
    public let title: String
    public let subtitle: String?
    /// One of Churn's own stories, about a director, rather than Claude's.
    public let isStory: Bool

    public init(state: State, id: String, title: String, subtitle: String? = nil, isStory: Bool = false) {
        self.state = state
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.isStory = isStory
    }

    private enum Key: String, CodingKey { case state, id, title, subtitle, written }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        // A state a newer server has: open the page, which asks for nothing by itself.
        state = State(rawValue: try values.decode(String.self, forKey: .state)) ?? .ok
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        subtitle = try values.decodeIfPresent(String.self, forKey: .subtitle)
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

public extension ChurnClient {
    /// The finished ones, newest first.
    func guides() async throws -> [StorySummary] {
        struct Response: Decodable, Sendable { let guides: [StorySummary] }
        return try await send(request(url("guides")), as: Response.self).guides
    }

    /// A guide, or how far writing it has got. Costs nothing.
    func guide(_ id: String) async throws -> Guide { try await send(request(url("guides/\(id)"))) }

    /// Has Claude start writing, which costs the household a little, once per
    /// guide. Answers at once; `guide` then shows each section as it is done.
    func askForGuide(_ id: String) async throws -> Guide {
        try await send(request(url("guides/\(id)"), method: "POST"))
    }
}
