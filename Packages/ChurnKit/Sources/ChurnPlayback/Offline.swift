import ChurnAPI
import Foundation

/// A movie or episode saved on the device to watch without a connection.
public struct OfflineTitle: Codable, Sendable, Hashable, Identifiable {
    public enum State: Codable, Sendable, Hashable {
        /// Queued or under way; `progress` runs from 0 to 1.
        case downloading(progress: Double)
        case ready
        case failed(String)
    }

    /// Jellyfin's item id, as for playback.
    public let id: String
    public let name: String
    public let seriesId: String?
    public let seriesName: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let overview: String?
    public let runtimeTicks: Int?
    public let playbackMethod: PlaybackItem.Method
    public let playSessionId: String?
    public let mediaSourceId: String?
    /// Where the intro and credits are, for the skip button. Nil for titles
    /// saved before this was kept.
    public let segments: Segments?
    public let addedAt: Date
    public var state: State
    /// Where the video is, relative to the home directory (Apple's advice for
    /// HLS downloads, whose container moves when the app is reinstalled).
    public var path: String?
    public var bytes: Int64?
    /// Identifies this attempt in the background session across app launches.
    public var downloadID: UUID?
    /// Downloads only on Wi-Fi, waiting for it when there's none.
    public var wifiOnly: Bool?
    /// Keep tracking a cancelled transfer until its final callback releases its file.
    public var removalRequested: Bool?
    /// Where playback stopped on this device.
    public var positionTicks: Int
    /// The position hasn't reached Churn yet: watched offline.
    public var unsent: Bool
    /// Server and viewer that recorded the position. Older downloads
    /// have no verified owner until the next viewing.
    public var positionOwner: String?
    public var positionID: UUID?

    public struct ViewerPosition: Codable, Sendable, Hashable {
        public let positionID: UUID?
        public let ticks: Int
        public let unsent: Bool
    }
    private var otherPositions: [String: ViewerPosition]?

    /// Replacing the file does not start a new viewing.
    public mutating func inheritPositions(from previous: OfflineTitle) {
        guard previous.id == id else { return }
        otherPositions = previous.otherPositions
        if previous.unsent {
            positionOwner = previous.positionOwner
            positionID = previous.positionID
            positionTicks = previous.positionTicks
            unsent = true
        }
    }

    /// Separate viewers' unsent reports before removing shared media.
    public mutating func takeOtherPositions() -> [String: ViewerPosition] {
        defer { otherPositions = nil }
        return otherPositions ?? [:]
    }

    /// The video is shared. Each viewer resumes independently.
    public mutating func useViewer(_ owner: String?) {
        guard positionOwner != owner else { return }
        var others = otherPositions ?? [:]
        if let positionOwner {
            others[positionOwner] = ViewerPosition(positionID: positionID, ticks: positionTicks, unsent: unsent)
        }
        let local = owner.flatMap { others.removeValue(forKey: $0) }
        positionOwner = owner
        positionID = local?.positionID
        positionTicks = local?.ticks ?? 0
        unsent = local?.unsent ?? false
        otherPositions = others
    }

    public init(item: PlaybackItem, seriesId: String?, addedAt: Date) {
        id = item.id
        name = item.name
        self.seriesId = seriesId
        seriesName = item.seriesName
        seasonNumber = item.seasonNumber
        episodeNumber = item.episodeNumber
        overview = item.overview
        runtimeTicks = item.runtimeTicks
        playbackMethod = item.playbackMethod
        playSessionId = item.playSessionId
        mediaSourceId = item.mediaSourceId
        segments = item.segments
        self.addedAt = addedAt
        state = .downloading(progress: 0)
        positionTicks = item.positionTicks ?? 0
        unsent = false
    }

    public var isEpisode: Bool { seriesName != nil }
    public var isReady: Bool { state == .ready }

    /// The report that tells Churn where offline playback stopped.
    public var stopReport: PlaybackReport {
        PlaybackReport(positionTicks: positionTicks, playSessionId: playSessionId, mediaSourceId: mediaSourceId,
                       isPaused: true, playbackMethod: playbackMethod.rawValue)
    }
}

/// Everything saved on the device, and the file that remembers it. Changes are
/// made here and saved at once, so a download that finishes while the app is
/// away is still known on the next launch.
public struct OfflineShelf: Sendable {
    public private(set) var titles: [OfflineTitle] = []
    private let file: URL

    /// - Parameter directory: where the list is kept; the caller owns it (the
    ///   app's Application Support, a temporary directory in tests).
    public init(directory: URL) {
        file = directory.appending(path: "offline.json")
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([OfflineTitle].self, from: data) {
            titles = saved
        }
    }

    public func title(_ id: String) -> OfflineTitle? { titles.first { $0.id == id } }

    /// Movies, newest first.
    public var movies: [OfflineTitle] {
        titles.filter { !$0.isEpisode }.sorted { $0.addedAt > $1.addedAt }
    }

    /// Episodes by show, each show's in order, shows newest first.
    public var shows: [(name: String, episodes: [OfflineTitle])] {
        let grouped = Dictionary(grouping: titles.filter(\.isEpisode)) { $0.seriesName ?? "" }
        return grouped
            .map { name, episodes in
                (name, episodes.sorted { ($0.seasonNumber ?? 0, $0.episodeNumber ?? 0) < ($1.seasonNumber ?? 0, $1.episodeNumber ?? 0) })
            }
            .sorted { ($0.episodes.map(\.addedAt).max() ?? .distantPast) > ($1.episodes.map(\.addedAt).max() ?? .distantPast) }
    }

    public var totalBytes: Int64 { titles.compactMap(\.bytes).reduce(0, +) }

    /// Titles whose offline position hasn't reached Churn.
    public var unsent: [OfflineTitle] { titles.filter(\.unsent) }

    /// Switch every in-memory row before attempting one atomic write. Readers
    /// must see the selected viewer even when the disk is temporarily full.
    public mutating func selectViewer(_ owner: String, migrate: Bool) throws {
        for index in titles.indices where titles[index].positionOwner != owner {
            if titles[index].positionOwner == nil, migrate {
                titles[index].positionOwner = owner
                if titles[index].unsent { titles[index].positionID = UUID() }
            } else {
                titles[index].useViewer(owner)
            }
        }
        try save()
    }

    public mutating func add(_ title: OfflineTitle) throws {
        titles.removeAll { $0.id == title.id }
        titles.append(title)
        try save()
    }

    public mutating func update(_ id: String, _ change: (inout OfflineTitle) -> Void) throws {
        guard let index = titles.firstIndex(where: { $0.id == id }) else { return }
        change(&titles[index])
        try save()
    }

    /// Forgets a title; the caller deletes its file.
    @discardableResult
    public mutating func remove(_ id: String) throws -> OfflineTitle? {
        guard let index = titles.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = titles.remove(at: index)
        try save()
        return removed
    }

    /// Playback on this device moved: remember it, and whether Churn has it.
    public mutating func played(_ id: String, positionTicks: Int, sent: Bool) throws {
        try update(id) {
            $0.positionTicks = positionTicks
            $0.unsent = !sent
        }
    }

    /// A download that was under way when the app last quit, and has no task now, failed.
    public mutating func failInterrupted(running: Set<String>, message: String) throws {
        let stalled = titles.filter {
            if case .downloading = $0.state { !running.contains($0.id) } else { false }
        }
        guard !stalled.isEmpty else { return }
        for title in stalled {
            if let index = titles.firstIndex(where: { $0.id == title.id }) { titles[index].state = .failed(message) }
        }
        try save()
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(titles).write(to: file, options: .atomic)
    }
}

public enum OfflineStart {
    /// Where to start a saved title. Churn knows best when it has heard about
    /// every viewing, including ones on the TV; while this device still owes it
    /// a position, this device's is newer.
    public static func positionTicks(local: OfflineTitle, churn: Int?) -> Int {
        if local.unsent { return local.positionTicks }
        return churn ?? local.positionTicks
    }
}
