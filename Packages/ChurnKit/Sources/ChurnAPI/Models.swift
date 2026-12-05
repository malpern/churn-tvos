import Foundation

// Response types for the parts of Churn's API the app uses. Field names and
// optionality follow `server/openapi.json` (API version 1). Unknown fields are
// ignored, so a newer server that adds fields still decodes.

/// Jellyfin positions and runtimes are in ticks of 100 nanoseconds.
public enum Ticks {
    public static let perSecond = 10_000_000.0
    public static func seconds(_ ticks: Int) -> Double { Double(ticks) / perSecond }
    public static func ticks(_ seconds: Double) -> Int { Int((seconds * perSecond).rounded()) }
}

public struct Meta: Decodable, Sendable, Hashable {
    public struct API: Decodable, Sendable, Hashable {
        public let versions: [Int]
        public let current: Int
    }
    public let api: API
    public let features: [String]
}

public struct AuthUser: Decodable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let isAdmin: Bool
}

public struct SessionResponse: Decodable, Sendable {
    public let authenticated: Bool
    public let user: AuthUser?
}

public struct PairingStart: Decodable, Sendable, Hashable {
    public let code: String
    public let pollToken: String
    public let approvePath: String
    public let pollIntervalSeconds: Double
    public let expiresAt: String
}

public struct PairingStatus: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable { case pending, approved, denied }
    public let status: Status
    public let token: String?
    public let user: AuthUser?
}

/// `ok`, or why the library could not be read.
public enum ServiceState: String, Decodable, Sendable {
    case ok, setupRequired = "setup_required", unconfigured, unauthorized, unreachable
}

public struct LibraryItem: Decodable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Decodable, Sendable { case movie = "Movie", series = "Series" }
    public let id: String
    public let name: String
    public let type: Kind
    public let year: Int?
    public let overview: String?
    public let rating: Double?
    public let officialRating: String?
    public let runtimeMinutes: Int?
    public let imageUrl: String?
}

public struct LibraryResponse: Decodable, Sendable {
    public let state: ServiceState
    public let detail: String?
    public let items: [LibraryItem]
}

public struct ContinueWatchingItem: Decodable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Decodable, Sendable { case movie, episode }
    public let id: String
    public let kind: Kind
    public let title: String
    public let episodeTitle: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let seriesId: String?
    public let positionTicks: Int
    public let runtimeTicks: Int?
    public let playedPercentage: Double
    /// The next episode of a show in progress, rather than something half-watched.
    public let upNext: Bool?
    public let imageUrl: String?
}

public struct ContinueWatchingResponse: Decodable, Sendable {
    public let state: ServiceState
    public let items: [ContinueWatchingItem]
}

public struct MovieSummary: Decodable, Sendable, Hashable {
    public let title: String
    public let year: Int?
    public let overview: String?
    public let network: String?
    public let rating: Double?
    public let runtimeMinutes: Int?
    public let imageUrl: String?
}

public struct MovieDetail: Decodable, Sendable {
    public let movie: MovieSummary
    /// Set once the movie is in Jellyfin, so it can be played.
    public let jellyfinId: String?
}

public struct SeriesSummary: Decodable, Sendable, Hashable {
    public let title: String
    public let year: Int?
    public let overview: String?
    public let network: String?
    public let rating: Double?
    public let imageUrl: String?
}

public struct ShowSeason: Decodable, Sendable, Hashable, Identifiable {
    public let seasonNumber: Int
    public let name: String
    public let episodeCount: Int
    public let availableCount: Int
    public var id: Int { seasonNumber }
}

public struct ShowEpisode: Decodable, Sendable, Hashable, Identifiable {
    public enum Availability: String, Decodable, Sendable { case jellyfin, missing, upcoming }
    public let key: String
    public let seasonNumber: Int
    public let episodeNumber: Int
    public let title: String
    public let overview: String?
    public let runtimeMinutes: Int?
    public let availability: Availability
    public let jellyfinId: String?
    public let imageUrl: String?
    public let played: Bool?
    public let progressPercent: Double?
    public var id: String { key }
}

public struct ShowDetail: Decodable, Sendable {
    public let series: SeriesSummary
    public let defaultSeason: Int?
    public let seasons: [ShowSeason]
    public let episodes: [ShowEpisode]
}

public enum PlaybackQuality: String, Codable, Sendable, CaseIterable {
    case max, high, medium, low
}

/// One IntroDB range, in seconds from the start of the file.
public struct SegmentRange: Decodable, Sendable, Hashable {
    public let startSec: Double
    public let endSec: Double
    public init(startSec: Double, endSec: Double) {
        self.startSec = startSec
        self.endSec = endSec
    }
    public func contains(_ seconds: Double) -> Bool { seconds >= startSec && seconds < endSec }
}

public struct Segments: Decodable, Sendable, Hashable {
    public let intro: SegmentRange?
    public let recap: SegmentRange?
    public let outro: SegmentRange?
    public init(intro: SegmentRange? = nil, recap: SegmentRange? = nil, outro: SegmentRange? = nil) {
        self.intro = intro
        self.recap = recap
        self.outro = outro
    }
}

public struct PlaybackSubtitle: Decodable, Sendable, Hashable {
    public let index: Int
    public let title: String?
    public let language: String?
    public let url: String
}

public struct NextEpisode: Decodable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let seasonNumber: Int
    public let episodeNumber: Int
}

public struct PlaybackItem: Decodable, Sendable {
    public enum Method: String, Decodable, Sendable { case direct, hls }
    public let id: String
    public let name: String
    public let type: String
    public let seriesName: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let overview: String?
    public let streamUrl: String
    public let playbackMethod: Method
    public let quality: PlaybackQuality
    public let positionTicks: Int?
    public let runtimeTicks: Int?
    public let playSessionId: String?
    public let mediaSourceId: String?
    public let segments: Segments?
    public let nextEpisode: NextEpisode?
    public let subtitles: [PlaybackSubtitle]
}

public struct PlaybackItemResponse: Decodable, Sendable {
    public let state: String
    public let detail: String?
    public let item: PlaybackItem?
}

/// Body of POST /api/v1/playback/items/:id/{start,progress,stop}.
public struct PlaybackReport: Encodable, Sendable, Equatable {
    public enum Kind: String, Sendable { case start, progress, stop }
    public let positionTicks: Int
    public let playSessionId: String?
    public let mediaSourceId: String?
    public let isPaused: Bool
    public let playbackMethod: String

    public init(positionTicks: Int, playSessionId: String?, mediaSourceId: String?,
                isPaused: Bool, playbackMethod: String) {
        self.positionTicks = positionTicks
        self.playSessionId = playSessionId
        self.mediaSourceId = mediaSourceId
        self.isPaused = isPaused
        self.playbackMethod = playbackMethod
    }
}
