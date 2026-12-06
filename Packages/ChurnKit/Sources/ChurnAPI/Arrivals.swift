import Foundation

// On its way: what someone asked for on this Apple TV, from the press until
// it can be played. Churn's own lists drop a title once it is requested (it is
// no longer a suggestion) and only show it again once it is in the library,
// so the app keeps its own list, per person, and puts each entry together
// from three sources: what it is doing itself (requesting, finding a copy,
// starting), what Churn is downloading (/api/activity), and the library.

/// A title someone asked for on this Apple TV.
public struct Arrival: Codable, Sendable, Hashable, Identifiable {
    /// The search key, "movie:<tmdb id>" or "series:<tvdb id>".
    public let key: String
    public let kind: SearchResult.Kind
    public let title: String
    public let year: Int?
    public let imageUrl: String?
    public let tmdbId: Int?
    public let tvdbId: Int?
    public var requestedAt: Date
    /// The last try ended without a download starting.
    public var problem: Problem?
    /// When it was first seen in the library.
    public var readyAt: Date?
    /// Opened or played since it became ready.
    public var seen = false

    public enum Problem: Codable, Sendable, Hashable {
        /// Churn searched and found nothing to download.
        case noCopy(String?)
        /// Something went wrong; the message says what.
        case failed(String)
    }

    public var id: String { key }

    public init(_ result: SearchResult, at date: Date) {
        key = result.key
        kind = result.kind
        title = result.title
        year = result.year
        imageUrl = result.imageUrl
        tmdbId = result.tmdbId
        tvdbId = result.tvdbId
        requestedAt = date
    }

    /// The search result it came from, to ask again.
    public var result: SearchResult {
        SearchResult(key: key, kind: kind, title: title, year: year, overview: nil, imageUrl: imageUrl,
                     inLibrary: true, available: false, tmdbId: tmdbId, tvdbId: tvdbId, genres: nil)
    }

    /// Where it has got to.
    /// - Parameters:
    ///   - step: what this app is doing for it right now, if anything.
    ///   - download: Churn's download of it, if one is running.
    ///   - inLibrary: the library has it, so it can play.
    public func status(step: FetchStep?, download: Download?, inLibrary: Bool) -> Status {
        if inLibrary { return .ready }
        if let step { return .fetching(step) }
        if let download {
            switch download.status {
            case .downloading: return .downloading(progress: min(max(download.progress / 100, 0), 1),
                                                    secondsLeft: download.timeLeft.flatMap(Download.seconds(fromClock:)))
            case .queued: return .waiting
            case .importing: return .importing
            case .warning: return .attention
            }
        }
        switch problem {
        case .noCopy(let detail): return .noCopy(detail)
        case .failed(let message): return .failed(message)
        case nil: return kind == .movie ? .starting : .requested
        }
    }

    public enum Status: Sendable, Equatable {
        case fetching(FetchStep)
        /// 0 to 1; time left when the download client can tell.
        case downloading(progress: Double, secondsLeft: Int?)
        /// In the download client's queue.
        case waiting
        /// Downloaded; Churn is moving it into the library.
        case importing
        /// The download client has a problem with it.
        case attention
        /// A download was started but hasn't shown up yet, or has just finished.
        case starting
        /// A show: added to Churn; its seasons are chosen on the web.
        case requested
        case noCopy(String?)
        case failed(String)
        case ready

        /// Worth asking again from the TV.
        public var canRetry: Bool {
            switch self {
            case .noCopy, .failed: true
            default: false
            }
        }
    }
}

/// Everyone's list, per person, kept on this Apple TV.
public struct ArrivalList: Codable, Sendable, Equatable {
    public private(set) var items: [Arrival] = []

    public init(_ items: [Arrival] = []) { self.items = items }

    /// How long a ready title stays on the list unless it is played first.
    public static let keepReady: TimeInterval = 3 * 86_400
    /// How long a title that never arrives stays on the list.
    public static let keepWaiting: TimeInterval = 30 * 86_400

    public subscript(key: String) -> Arrival? { items.first { $0.key == key } }

    /// Asked for (again): to the front, with any old problem cleared.
    public mutating func add(_ result: SearchResult, at date: Date) {
        items.removeAll { $0.key == result.key }
        items.insert(Arrival(result, at: date), at: 0)
    }

    public mutating func update(_ key: String, _ change: (inout Arrival) -> Void) {
        guard let index = items.firstIndex(where: { $0.key == key }) else { return }
        change(&items[index])
    }

    /// Marks what the library now has as ready. Returns those that just became ready.
    @discardableResult
    public mutating func arrived(_ inLibrary: (Arrival) -> Bool, at date: Date) -> [Arrival] {
        var arrived: [Arrival] = []
        for index in items.indices where items[index].readyAt == nil && inLibrary(items[index]) {
            items[index].readyAt = date
            items[index].problem = nil
            arrived.append(items[index])
        }
        return arrived
    }

    /// Drops what has been watched, or waited too long either way.
    public mutating func prune(at date: Date) {
        items.removeAll { item in
            if let readyAt = item.readyAt {
                return item.seen || date.timeIntervalSince(readyAt) > Self.keepReady
            }
            return date.timeIntervalSince(item.requestedAt) > Self.keepWaiting
        }
    }

    /// Ready and not yet opened: what the app's badge counts.
    public var unseenReady: [Arrival] { items.filter { $0.readyAt != nil && !$0.seen } }
}

public extension [LibraryItem] {
    /// The library's copy of something asked for, if it has arrived.
    func item(for arrival: Arrival) -> LibraryItem? {
        switch arrival.kind {
        case .movie: arrival.tmdbId.flatMap { id in first { $0.type == .movie && $0.tmdbId == id } }
        case .series: arrival.tvdbId.flatMap { id in first { $0.type == .series && $0.tvdbId == id } }
        }
    }
}

public extension Download {
    /// Churn's "hh:mm:ss" time left, in seconds.
    static func seconds(fromClock clock: String) -> Int? {
        let parts = clock.split(separator: ":").map { Int($0) }
        guard parts.count == 3, let h = parts[0], let m = parts[1], let s = parts[2] else { return nil }
        return h * 3600 + m * 60 + s
    }
}

public extension Downloads {
    func download(for arrival: Arrival) -> Download? { download(for: arrival.result) }
}
