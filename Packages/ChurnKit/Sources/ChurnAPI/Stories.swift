import Foundation

/// A long read someone in the household added: text with pictures, links and movies.
public struct StorySummary: Decodable, Sendable, Hashable, Identifiable {
    public struct Film: Decodable, Sendable, Hashable {
        public let title: String
        public let imageUrl: String
    }

    public let id: String
    public let title: String
    public let kicker: String?
    public let subtitle: String?
    public let imageUrl: String?
    /// The best known of a director or a guide's subject, three at most. Nil
    /// from an older server, and for a story about anything else.
    public let films: [Film]?

    public init(id: String, title: String, kicker: String? = nil, subtitle: String? = nil, imageUrl: String? = nil,
                films: [Film]? = nil) {
        self.id = id
        self.title = title
        self.kicker = kicker
        self.subtitle = subtitle
        self.imageUrl = imageUrl
        self.films = films
    }
}

public struct Story: Decodable, Sendable {
    public struct Source: Decodable, Sendable {
        public let name: String
        public let url: URL?
        /// `YYYY-MM-DD`.
        public let date: String?
    }

    public enum Block: Decodable, Sendable, Equatable {
        case heading(String)
        /// Markdown: bold, italic and links, where `movie:<TMDB id>` is a title's key.
        case text(String)
        case image(path: String, caption: String?, credit: String?)
        /// Keys of the story's `titles`.
        case titles([String])
        /// A kind a newer server has, or one that can't be read; nothing to show.
        case unknown

        private enum Key: String, CodingKey { case type, text, imageUrl, caption, credit, titles }

        /// Never throws: one part the app can't read shouldn't cost the whole story.
        public init(from decoder: Decoder) {
            self = (try? Self.read(decoder)) ?? .unknown
        }

        private static func read(_ decoder: Decoder) throws -> Block {
            let values = try decoder.container(keyedBy: Key.self)
            return switch try values.decode(String.self, forKey: .type) {
            case "heading": .heading(try values.decode(String.self, forKey: .text))
            case "text": .text(try values.decode(String.self, forKey: .text))
            case "image":
                .image(path: try values.decode(String.self, forKey: .imageUrl),
                       caption: try values.decodeIfPresent(String.self, forKey: .caption),
                       credit: try values.decodeIfPresent(String.self, forKey: .credit))
            case "titles": .titles(try values.decode([String].self, forKey: .titles))
            default: .unknown
            }
        }
    }

    public let id: String
    public let title: String
    public let kicker: String?
    public let subtitle: String?
    public let byline: String?
    public let source: Source?
    public let imageUrl: String?
    public let imageCaption: String?
    public let blocks: [Block]
    /// Every movie the story shows or links to.
    public let titles: [SearchResult]
    /// Keys of movies the text links to that no block shows.
    public let mentioned: [String]

    public struct Part: Sendable, Identifiable {
        public let id: String
        public let block: Block
    }

    /// The blocks, each named by its section, so that a name stays with its
    /// text when films arrive between blocks already on screen.
    public var parts: [Part] {
        var section = ""
        var seen: [String: Int] = [:]
        return blocks.map { block in
            let kind = switch block {
            case .heading(let text): "heading \(text)"
            case .text: "text"
            case .image: "image"
            case .titles: "titles"
            case .unknown: "unknown"
            }
            if case .heading(let text) = block { section = text }
            let name = "\(section)/\(kind)"
            seen[name, default: 0] += 1
            return Part(id: "\(name)/\(seen[name] ?? 0)", block: block)
        }
    }

    /// The titles for some keys, in their order.
    public func titles(for keys: [String]) -> [SearchResult] {
        keys.compactMap { key in titles.first { $0.key == key } }
    }

    /// One paragraph of a text block, styled, with only the links that lead
    /// somewhere: the web, or a movie this story knows.
    public func styled(_ paragraph: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var text = try? AttributedString(markdown: paragraph, options: options) else {
            return AttributedString(paragraph)
        }
        for run in text.runs {
            guard let link = run.link, link.scheme != "https", title(at: link) == nil else { continue }
            text[run.range].link = nil
        }
        return text
    }

    /// The movie a `movie:` link in the text opens.
    public func title(at link: URL) -> SearchResult? {
        guard link.scheme == "movie" else { return nil }
        return titles.first { $0.key == link.absoluteString }
    }

    public static func paragraphs(_ text: String) -> [String] {
        text.split(separator: /\n\s*\n/).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

public extension ChurnClient {
    func stories() async throws -> [StorySummary] {
        struct Response: Decodable, Sendable { let stories: [StorySummary] }
        return try await send(request(url("stories")), as: Response.self).stories
    }

    /// Directors with a story, in the order to show them; `title` is the name
    /// and `imageUrl` a portrait.
    func directors() async throws -> [StorySummary] {
        struct Response: Decodable, Sendable { let directors: [StorySummary] }
        return try await send(request(url("directors")), as: Response.self).directors
    }

    func story(_ id: String) async throws -> Story { try await send(request(url("stories/\(id)"))) }
}
