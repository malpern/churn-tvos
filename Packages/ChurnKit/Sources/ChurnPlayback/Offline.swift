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
	public var automaticWiFi: Bool?
	/// Side files can outlive the app refresh that started the video.
	public var retryExtrasAfter: Date?
	public var pendingArtwork: Bool?
	public var pendingCaptions: Bool?
    /// Keep tracking a cancelled transfer until its final callback releases its file.
    public var removalRequested: Bool?
    public var signedOut: Bool?
    /// Where playback stopped on this device.
    public var positionTicks: Int
    /// The position hasn't reached Churn yet: watched offline.
    public var unsent: Bool
    /// Only this pairing can acknowledge a finished iPhone episode and remove it.
    public var positionPairing: Data?
    /// A pre-pairing resume point, never sent to a signed-in viewer's server.
    public var localResumeTicks: Int?
    public var positionID: UUID?
    /// The earlier stop replaced by this copy even if its file cannot be deleted.
    public var supersededStop: UUID?
    /// Side records superseded by paired playback on this copy.
    public var supersededResumes: Set<UUID>?
    /// A commentary can use a different source and session from the saved file.
    public var pendingStop: PlaybackReport?
    public var finishedViewing: UUID?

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
    /// The last successful write can differ from memory after a storage failure.
    public private(set) var persistedUnsent: [OfflineTitle] = []
    private let file: URL
    public private(set) var unreadable = false
    public private(set) var damaged = false

    /// - Parameter directory: where the list is kept; the caller owns it (the
    ///   app's Application Support, a temporary directory in tests).
    public init(directory: URL) {
        file = directory.appending(path: "offline.json")
        do {
            titles = try JSONDecoder().decode([OfflineTitle].self, from: Data(contentsOf: file))
            persistedUnsent = unsent
        } catch is DecodingError {
            damaged = true
            unreadable = true
        } catch CocoaError.fileReadNoSuchFile {
            // No downloads yet.
        } catch {
            unreadable = true
        }
    }

    public func title(_ id: String) -> OfflineTitle? { titles.first { $0.id == id } }

    /// Movies, newest first.
    public var movies: [OfflineTitle] {
        titles.filter { $0.signedOut != true && !$0.isEpisode }.sorted { $0.addedAt > $1.addedAt }
    }

    /// Episodes by show, each show's in order, shows newest first.
    public var shows: [(name: String, episodes: [OfflineTitle])] {
        let grouped = Dictionary(grouping: titles.filter { $0.signedOut != true && $0.isEpisode }) { $0.seriesName ?? "" }
        return grouped
            .map { name, episodes in
                (name, episodes.sorted { ($0.seasonNumber ?? 0, $0.episodeNumber ?? 0) < ($1.seasonNumber ?? 0, $1.episodeNumber ?? 0) })
            }
            .sorted { ($0.episodes.map(\.addedAt).max() ?? .distantPast) > ($1.episodes.map(\.addedAt).max() ?? .distantPast) }
    }

    public var totalBytes: Int64 { titles.compactMap(\.bytes).reduce(0, +) }

    /// Titles whose offline position hasn't reached Churn.
    public var unsent: [OfflineTitle] { titles.filter { $0.signedOut != true && $0.unsent } }

    public mutating func markSignedOut() throws {
        for i in titles.indices {
            titles[i].signedOut = true
            titles[i].removalRequested = true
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
            $0.pendingStop = nil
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

    /// Retry a failed atomic write before synchronizing with the server.
    public mutating func save() throws {
        guard !unreadable else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(titles).write(to: file, options: .atomic)
        persistedUnsent = unsent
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
