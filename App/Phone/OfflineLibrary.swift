import AVFoundation
import ChurnAPI
import ChurnPlayback
import CryptoKit
import Foundation
import Observation

/// Movies and episodes saved on this iPhone to watch without a connection.
///
/// Churn sends one of two kinds of stream, and each downloads its own way: a
/// file the iPhone can play as it is goes through a background download; a
/// transcoded HLS stream goes through AVAssetDownloadURLSession, Apple's way
/// of saving HLS. Both can run in the background. An ordered HLS retry runs
/// in the app process. OfflineShelf records what's saved and where.
@MainActor @Observable
final class OfflineLibrary {
    /// 720p, about 2.2 GB an hour: plenty for a phone, and kind to its storage.
    static let quality = PlaybackQuality.medium

    private(set) var shelf: OfflineShelf
    // Keep unsent stops separate from Downloads so they survive removing the video.
    private var stops: [OfflineTitle] = []
    private var stopFiles: [URL] = []
    private var unreadableItems: Set<String> = []
    private var nextSequence = 0
    private var historyDirectory: URL { directory.appending(path: "finished") }
    private var needsStopReload = false
    private var historyScanned = false
    private var viewerWritePending = false
    private var recoveryDirectory: URL { directory.appending(path: "pending-playback") }
    private var deliveredPositions: [String: (UUID, Int)] = [:]
    private var completedDownloads: Set<DownloadKey> = []
    private struct DownloadKey: Hashable {
        let id: String
        let attempt: UUID?
        let added: Date
        init(_ title: OfflineTitle) {
            id = title.id
            attempt = title.downloadID
            added = title.addedAt
        }
    }
    #if os(iOS)
    @ObservationIgnored var onlineForPlayback: @Sendable () -> Bool = { NetworkWatch.shared.isOnline }
    #endif
    @ObservationIgnored private var deliveries: [String: (UUID, Task<Bool, Never>)] = [:]
    @ObservationIgnored private var completionOwner: String?

    @ObservationIgnored private var viewer: (person: String, client: ChurnClient)?
    private(set) var playbackGeneration = UUID()

    func selectViewer(client: ChurnClient, person: String, transport: any HTTPTransport, existingSingleViewer: Bool = false,
                      previousPlaybackID: String? = nil) {
        let server = client.baseURL
        let owner = SHA256.hash(data: Data((server.absoluteString + "\0" + (previousPlaybackID ?? person)).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let changed = completionOwner != owner || viewer?.client != client || viewer?.person != person
        guard changed || viewerWritePending else { return }
        if viewerWritePending || shelf.titles.contains(where: { $0.positionOwner != owner }) {
            do {
                try shelf.selectViewer(owner, migrate: existingSingleViewer)
                viewerWritePending = false
            } catch { viewerWritePending = true }
        }
        guard changed else { return }
        let verified = ChurnClient(baseURL: server, token: client.token, transport: PlaybackTransport(base: transport))
        if completionOwner == owner, viewer?.client == client, previousPlaybackID == viewer?.person {
            // The same pairing reconnected while a saved episode was playing.
            viewer = (person, verified)
            return
        }
        invalidatePlayback()
        viewer = (person, verified)
        completionOwner = owner
        stops = []
        stopFiles = []
        unreadableItems = []
        needsStopReload = true
        _ = loadStops()
    }

    private func itemKey(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // One atomic file per stop. A damaged record can be restored without
    // overwriting newer reports or stopping playback tracking for other items.
    private func loadStops(for id: String? = nil) -> Bool {
        guard needsStopReload, let owner = completionOwner else { return true }
        historyScanned = false
        let files: [URL]
        do {
            guard try historyDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return false }
            files = try FileManager.default.contentsOfDirectory(at: historyDirectory, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            guard stops.isEmpty else { return false }
            files = []
        } catch { return false }
        var loaded: [OfflineTitle] = []
        var paths: [URL] = []
        unreadableItems = []
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let parts = url.lastPathComponent.split(separator: "-")
            guard parts.count == 4, parts[0] == owner, let index = Int(parts[1]), (0...Int.max / 2).contains(index) else { continue }
            nextSequence = max(nextSequence, index + 1)
            guard let data = try? Data(contentsOf: url),
                  let stop = try? JSONDecoder().decode(OfflineTitle.self, from: data),
                  stop.positionOwner == owner, itemKey(stop.id) == parts[2] else {
                unreadableItems.insert(String(parts[2]))
                continue
            }
            paths.append(url)
            loaded.append(stop)
        }
        // Stops captured during a directory outage follow every earlier stop.
        // Move them atomically so an interrupted recovery never duplicates one.
        do {
            let waiting = try FileManager.default.contentsOfDirectory(at: recoveryDirectory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(owner + "-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            if !waiting.isEmpty {
                try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
                for url in waiting {
                    let suffix = url.lastPathComponent.split(separator: "-").suffix(2).joined(separator: "-")
                    guard nextSequence <= Int.max / 2 else { return false }
                    let sequence = String(format: "%020lld", Int64(nextSequence))
                    try FileManager.default.moveItem(at: url, to: historyDirectory.appending(path: "\(owner)-\(sequence)-\(suffix)"))
                    nextSequence += 1
                }
                return loadStops(for: id)
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // No recovery directory has been needed yet.
        } catch { return false }
        historyScanned = true
        stops = loaded
        stopFiles = paths
        needsStopReload = !unreadableItems.isEmpty
        if let id { return !unreadableItems.contains(itemKey(id)) }
        return !needsStopReload
    }

    private func appendStop(_ title: OfflineTitle) throws {
        do { try writeStop(title) }
        catch {
            guard historyScanned else { throw error }
            historyScanned = false
            needsStopReload = true
            try writeStop(title)
        }
    }

    private func writeStop(_ title: OfflineTitle, otherViewer: String? = nil) throws {
        guard let owner = otherViewer ?? completionOwner, owner.utf8.count == 64,
              owner.allSatisfy({ $0.isHexDigit }) else { throw CancellationError() }
        if !historyScanned || otherViewer != nil {
            // No sequence can be assigned until the original folder is readable.
            try FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
            let orders = try FileManager.default.contentsOfDirectory(atPath: recoveryDirectory.path).compactMap { name -> Int? in
                let parts = name.split(separator: "-")
                guard parts.count == 4, parts[0] == owner else { return nil }
                guard let order = Int(parts[1]), (0...Int.max / 2).contains(order) else { return nil }
                return order
            }
            guard (orders.max() ?? -1) < Int.max / 2 else { throw CocoaError(.fileWriteOutOfSpace) }
            let order = String(format: "%020lld", Int64((orders.max() ?? -1) + 1))
            let nonce: String
            if otherViewer != nil {
                // A crash can leave the original row and the preserved stop.
                // Identify that exact position across both stages of recovery.
                nonce = itemKey([owner, title.id, String(title.addedAt.timeIntervalSinceReferenceDate.bitPattern),
                                 String(title.positionTicks), title.downloadID?.uuidString ?? ""].joined(separator: "/"))
                for folder in [recoveryDirectory, historyDirectory] {
                    let names: [String]
                    do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
                    catch let error as CocoaError where error.code == .fileReadNoSuchFile { continue }
                    if names.contains(where: { $0.hasPrefix(owner + "-") && $0.hasSuffix("-" + nonce) }) { return }
                }
            } else {
                nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            }
            let file = recoveryDirectory.appending(path: "\(owner)-\(order)-\(itemKey(title.id))-\(nonce)")
            try JSONEncoder().encode(title).write(to: file, options: .atomic)
            needsStopReload = true
            return
        }
        try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
        guard nextSequence <= Int.max / 2 else { throw CocoaError(.fileWriteOutOfSpace) }
        let sequence = String(format: "%020lld", Int64(nextSequence))
        let file = historyDirectory.appending(path: "\(owner)-\(sequence)-\(itemKey(title.id))-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))")
        try JSONEncoder().encode(title).write(to: file, options: .atomic)
        nextSequence += 1
        stopFiles.append(file)
        stops.append(title)
    }

    private func firstStop(_ id: String) -> OfflineTitle? {
        stops.first { $0.id == id }
    }

    /// Downloads Churn wouldn't start, by item, until tried again.
    private(set) var problems: [String: String] = [:]
    private(set) var storagePrompt: OfflineStoragePrompt?
    @ObservationIgnored private let availableBytes: (() -> Int64?)?
    @ObservationIgnored private let deleteItem: (URL) throws -> Void
    @ObservationIgnored private var preparing: [String: UUID] = [:]
    @ObservationIgnored private var removing: Set<String> = []
    @ObservationIgnored private var downloadGeneration = 0
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let events = SessionEvents()
    @ObservationIgnored private var hlsSession: AVAssetDownloadURLSession?
    @ObservationIgnored private var fileSession: URLSession?
    /// The same two for downloads that wait for Wi-Fi. What a session may use
    /// is fixed when it's made, and it holds with the app closed.
    @ObservationIgnored private var wifiHLSSession: AVAssetDownloadURLSession?
    @ObservationIgnored private var wifiFileSession: URLSession?

    private static let cellularKey = "downloadOverCellular"
    @ObservationIgnored private let defaults: UserDefaults?
    /// Whether new downloads may use mobile data. Off until chosen.
    private(set) var allowsCellular: Bool
    /// The device is on cellular or a hotspot: downloads for Wi-Fi are waiting.
    var onCellular = false
    /// Downloads to start again, over cellular, once their old one has stopped.
    @ObservationIgnored private var restarting: [String: ChurnClient] = [:]
    @ObservationIgnored private var nativeHLS: [String: NativeHLS] = [:]
    @ObservationIgnored private var orderedHLS: [String: OrderedAttempt] = [:]

    private struct NativeHLS {
        let taskID: Int
        let manifest: URL
        let client: ChurnClient
    }

    private struct OrderedAttempt {
        let id: UUID
        let task: Task<Void, Never>
    }
    /// Fetches the poster saved with a download. URLSession.shared sends
    /// Churn's session cookie, which signing in set.
    @ObservationIgnored private let artworkTransport: any HTTPTransport

    /// - Parameter name: a separate folder and session names for the demo, so
    ///   it never touches real downloads.
    convenience init(name: String = "Offline") {
        #if os(iOS)
        let capacity: (() -> Int64?)? = OfflineStorage.availableBytes
        #else
        let capacity: (() -> Int64?)? = nil
        #endif
        self.init(directory: URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory),
                  sessions: name, artwork: URLSessionTransport(), availableBytes: capacity, defaults: .standard)
    }

    /// - Parameters:
    ///   - directory: where the list and the files go.
    ///   - sessions: the background sessions' name, or nil for none, as in
    ///     unit tests: then nothing downloads.
    ///   - artwork: how the poster saved with each download is fetched.
    ///   - fileConfiguration: an isolated direct-download session for tests.
    ///   - availableBytes: the iPhone's free space, injected for tests.
    ///   - defaults: where the cellular choice is kept, or nil to forget it.
    init(directory: URL, sessions name: String?, artwork: any HTTPTransport,
         fileConfiguration: URLSessionConfiguration? = nil, availableBytes: (() -> Int64?)? = nil,
         deleteItem: ((URL) throws -> Void)? = nil, defaults: UserDefaults? = nil) {
        self.defaults = defaults
        allowsCellular = defaults?.bool(forKey: Self.cellularKey) ?? false
        self.directory = directory
        self.availableBytes = availableBytes
        self.deleteItem = deleteItem ?? { try FileManager.default.removeItem(at: $0) }
        artworkTransport = artwork
        shelf = OfflineShelf(directory: directory)
        events.library = self
        if let name {
            let id = Bundle.main.bundleIdentifier ?? "churn"
            hlsSession = AVAssetDownloadURLSession(configuration: Self.configuration("\(id).\(name).hls"),
                                                   assetDownloadDelegate: events, delegateQueue: .main)
            fileSession = URLSession(configuration: Self.configuration("\(id).\(name).files"),
                                     delegate: events, delegateQueue: .main)
            wifiHLSSession = AVAssetDownloadURLSession(
                configuration: Self.wifiOnly(Self.configuration("\(id).\(name).hls.wifi")),
                assetDownloadDelegate: events, delegateQueue: .main)
            wifiFileSession = URLSession(configuration: Self.wifiOnly(Self.configuration("\(id).\(name).files.wifi")),
                                         delegate: events, delegateQueue: .main)
            Task { await reconnect() }
        } else if let fileConfiguration {
            fileSession = URLSession(configuration: fileConfiguration, delegate: events, delegateQueue: .main)
            wifiFileSession = URLSession(configuration: Self.wifiOnly(fileConfiguration), delegate: events, delegateQueue: .main)
        }
    }

    deinit {
        // A short-lived foreground session only. Background sessions keep
        // their identity so they can be reattached on the next launch.
        for session in [fileSession, wifiFileSession] where session?.configuration.identifier == nil {
            session?.finishTasksAndInvalidate()
        }
    }

    private var allTasks: [URLSessionTask] {
        get async {
            var tasks: [URLSessionTask] = []
            for session in [hlsSession, fileSession, wifiHLSSession, wifiFileSession] {
                tasks += await session?.allTasks ?? []
            }
            return tasks
        }
    }

    private static func configuration(_ identifier: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // Churn's session cookie, set when the app signs in, opens the stream.
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        // Not in Low Data Mode, whatever the choice about cellular.
        configuration.allowsConstrainedNetworkAccess = false
        configuration.sessionSendsLaunchEvents = true
        return configuration
    }

    /// Keeps a session off mobile data. Expensive networks too: that's a
    /// personal hotspot, and cellular seen through a VPN.
    nonisolated static func wifiOnly(_ base: URLSessionConfiguration) -> URLSessionConfiguration {
        let configuration = base.copy() as! URLSessionConfiguration
        configuration.allowsCellularAccess = false
        configuration.allowsExpensiveNetworkAccess = false
        // Wait for Wi-Fi rather than fail. Background sessions always do.
        configuration.waitsForConnectivity = true
        return configuration
    }

    // MARK: Cellular

    /// Chooses whether downloads may use mobile data. Turned on, any waiting
    /// for Wi-Fi start again; otherwise it counts from the next download.
    func allowCellular(_ allowed: Bool, client: ChurnClient?) async {
        allowsCellular = allowed
        defaults?.set(allowed, forKey: Self.cellularKey)
        guard allowed, let client else { return }
        for title in shelf.titles where isWaitingForWiFi(title) {
            await remove(title.id, thenDownloadWith: client)
        }
    }

    func isWaitingForWiFi(_ title: OfflineTitle) -> Bool {
        guard onCellular, title.wifiOnly == true, title.removalRequested != true,
              case .downloading = title.state else { return false }
        return true
    }

    /// Downloads still running in the background carry on; any that were
    /// under way when the app was stopped, and have no task now, failed.
    private func reconnect() async {
        let saved = shelf.titles
        let running = await allTasks
        for task in running {
            if let id = itemID(for: task.taskDescription), shelf.title(id)?.removalRequested != true { continue }
            task.cancel()
        }
        reconcile(saved, running: Set(running.compactMap(\.taskDescription)))
    }

    func reconcile(_ saved: [OfflineTitle], running: Set<String>) {
        for title in saved {
            guard shelf.title(title.id) == title, !running.contains(Self.taskDescription(for: title)),
                  nativeHLS[title.id] == nil, orderedHLS[title.id] == nil else { continue }
            if title.removalRequested == true {
                completeRemoval(title.id)
            } else if case .downloading = title.state {
                failDownload(title.id, message: String(localized: "The download stopped. Try again."))
            } else if case let .failed(message) = title.state, title.path != nil {
                failDownload(title.id, message: message)
            }
        }
    }

    static func taskDescription(for title: OfflineTitle) -> String {
        title.downloadID.map { "\($0.uuidString)|\(title.id)" } ?? title.id
    }

    func itemID(for taskDescription: String?) -> String? {
        guard let taskDescription else { return nil }
        let components = taskDescription.split(separator: "|", maxSplits: 1)
        let id = components.count == 2 && UUID(uuidString: String(components[0])) != nil
            ? String(components[1]) : taskDescription
        guard let title = shelf.title(id), Self.taskDescription(for: title) == taskDescription else { return nil }
        if case .downloading = title.state { return id }
        return title.removalRequested == true ? id : nil
    }

    // MARK: Asking

    func title(_ id: String) -> OfflineTitle? { shelf.title(id) }

    /// Why a download didn't start or didn't finish.
    func problem(_ id: String) -> String? {
        if case let .failed(message) = shelf.title(id)?.state { return message }
        return problems[id]
    }

    var downloadingCount: Int {
        shelf.titles.count { if case .downloading = $0.state { true } else { false } }
    }

    private var markers: URL { directory.appending(path: "finished-copies") }

    private func marker(_ title: OfflineTitle) -> URL {
        let copy = title.downloadID?.uuidString ?? String(title.addedAt.timeIntervalSinceReferenceDate.bitPattern)
        return markers.appending(path: itemKey([completionOwner ?? "", title.id, copy].joined(separator: "/")))
    }

    /// The saved video, if it's ready to play.
    func playableURL(_ id: String) -> URL? {
        // A crash after recording completion may leave the old ready row on disk.
        // Replays use the stream until that copy is removed or replaced.
        guard let title = shelf.title(id), title.isReady, title.removalRequested != true,
              loadStops(for: id) || !FileManager.default.fileExists(atPath: marker(title).path),
              !stops.contains(where: { $0.isReady && $0.matchesDownload(title) }), let url = fileURL(title.path),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The saved poster or still, shown when there's no connection.
    func artwork(_ id: String) -> URL? {
        let url = directory.appending(path: "art/\(id).jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The captions saved with a download, as WebVTT.
    func captions(_ id: String) -> String? {
        try? String(contentsOf: directory.appending(path: "captions/\(id).vtt"), encoding: .utf8)
    }

    /// The next saved episode of the same show, to go on to offline.
    func next(after id: String) -> NextEpisode? {
        guard let title = shelf.title(id), title.isEpisode,
              let episodes = shelf.shows.first(where: { $0.name == title.seriesName })?.episodes,
              let index = episodes.firstIndex(where: { $0.id == id }) else { return nil }
        guard let next = episodes[(index + 1)...].first(where: \.isReady) else { return nil }
        return NextEpisode(id: next.id, name: next.name, seasonNumber: next.seasonNumber ?? 0,
                           episodeNumber: next.episodeNumber ?? 0)
    }

    // MARK: Downloading

    /// Asks Churn for the stream at download quality and saves it.
    func download(_ itemId: String, seriesId: String?, client: ChurnClient, protecting playingID: String? = nil) async {
        if case .downloading = shelf.title(itemId)?.state { return }
        if shelf.title(itemId) != nil, !loadStops(for: itemId) {
            problems[itemId] = String(localized: "Churn couldn't read your watch history. Try downloading again later.")
            return
        }
        guard !removing.contains(itemId), shelf.title(itemId)?.removalRequested != true,
              playableURL(itemId) == nil, preparing[itemId] == nil else { return }
        let attempt = UUID()
        preparing[itemId] = attempt
        defer { if preparing[itemId] == attempt { preparing[itemId] = nil } }

        let generation = downloadGeneration
        let requestedBy = playbackGeneration
        problems[itemId] = nil
        do {
            if let previous = shelf.title(itemId) {
                try deleteVideo(previous)
                try shelf.update(itemId) {
                    $0.path = nil
                    $0.bytes = nil
                }
            }
            let item = try await client.playback(itemId: itemId, quality: Self.quality)
            guard generation == downloadGeneration, requestedBy == playbackGeneration, preparing[itemId] == attempt else { return }
            guard item.id == itemId, let url = client.resolve(item.streamUrl) else { throw ChurnError.invalidAddress }
            let request = OfflineStoragePrompt.Request(itemID: item.id, title: item.name, seriesID: seriesId,
                                                       runtimeTicks: item.runtimeTicks)
            if let prompt = storageWarning(for: request, protecting: playingID) {
                if let current = storagePrompt {
                    if current.request.itemID != itemId {
                        recordFailure(itemId, message: prompt.failureMessage)
                    }
                } else {
                    storagePrompt = prompt
                }
                return
            }
            var title = OfflineTitle(item: item, seriesId: seriesId, addedAt: .now)
            title.positionOwner = completionOwner
            title.downloadID = attempt
            let wifiOnly = !allowsCellular
            title.wifiOnly = wifiOnly
            if var previous = shelf.title(itemId) {
                if stops.contains(where: { $0.isReady && $0.matchesDownload(previous) }) {
                    previous.unsent = false
                    title.positionTicks = 0
                }
                title.inheritPositions(from: previous)
            }
            var replacement = shelf
            try replacement.add(title)
            shelf = replacement
            let description = Self.taskDescription(for: title)
            switch item.playbackMethod {
            case .hls:
                let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) ?? []
                let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
                let configuration = AVAssetDownloadConfiguration(asset: asset, title: item.name)
                let task = (wifiOnly ? wifiHLSSession : hlsSession)?.makeAssetDownloadTask(downloadConfiguration: configuration)
                if let task {
                    nativeHLS[item.id] = NativeHLS(taskID: task.taskIdentifier, manifest: url, client: client)
                    task.taskDescription = description
                    task.resume()
                }
            case .direct:
                let task = (wifiOnly ? wifiFileSession : fileSession)?.downloadTask(with: url)
                task?.taskDescription = description
                task?.resume()
            }
            await saveArtwork(title, client: client)
            await saveCaptions(item, for: title, client: client)
        } catch {
            guard generation == downloadGeneration, requestedBy == playbackGeneration, preparing[itemId] == attempt else { return }
            recordFailure(itemId, message: OfflineStorage.failureMessage(error))
        }
    }

    private func recordFailure(_ id: String, message: String) {
        if shelf.title(id) == nil {
            problems[id] = message
        } else {
            try? shelf.update(id) { $0.state = .failed(message) }
        }
    }

    func dismissStoragePrompt() { storagePrompt = nil }

    /// Recheck the space and the listed copies when the viewer confirms.
    /// A change in space never authorizes removing additional downloads.
    func makeRoom(_ approved: OfflineStoragePrompt, client: ChurnClient, protecting playingID: String?) async {
        guard storagePrompt?.id == approved.id, !approved.removals.isEmpty else { return }
        let request = approved.request
        if let current = storageWarning(for: request, protecting: playingID) {
            guard !current.removals.isEmpty,
                  current.removals.allSatisfy(approved.removals.contains) else {
                storagePrompt = current
                return
            }
            do {
                for removal in current.removals {
                    guard storageWarning(for: request, protecting: playingID) != nil else { break }
                    guard playableURL(removal.id) != nil else { continue }
                    try deleteDownload(removal.id)
                }
            } catch {
                problems[request.itemID] = OfflineStorage.failureMessage(error)
                storagePrompt = nil
                return
            }
        }
        storagePrompt = nil
        await download(request.itemID, seriesId: request.seriesID, client: client, protecting: playingID)
    }

    private func storageWarning(for request: OfflineStoragePrompt.Request,
                                protecting playingID: String? = nil) -> OfflineStoragePrompt? {
        guard let availableBytes else { return nil }
        let required = OfflineStorage.mediaBytes(runtimeTicks: request.runtimeTicks) + OfflineStorage.reserve
        // The volume already accounts for bytes written by other downloads.
        // Reserve only the estimated bytes those downloads still need.
        let available = availableBytes().map { free in
            shelf.titles.reduce(max(0, free)) { space, title in
                guard title.id != request.itemID, case let .downloading(progress) = title.state else { return space }
                let fraction = 1 - min(max(progress, 0), 1)
                let remaining = Int64(Double(OfflineStorage.mediaBytes(runtimeTicks: title.runtimeTicks)) * fraction)
                return max(0, space - remaining)
            }
        }
        if let available, available >= required { return nil }

        var removals: [OfflineStoragePrompt.Removal] = []
        if let available {
            var shortfall = required - available
            let oldestFirst = shelf.titles.sorted {
                $0.addedAt == $1.addedAt ? $0.id < $1.id : $0.addedAt < $1.addedAt
            }
            for title in oldestFirst where title.id != request.itemID && title.id != playingID && !title.unsent {
                guard let bytes = title.bytes, bytes > 0, playableURL(title.id) != nil else { continue }
                let name = [title.seriesName, title.name].compactMap { $0 }.joined(separator: " – ")
                removals.append(.init(id: title.id, name: name, addedAt: title.addedAt, bytes: bytes))
                shortfall -= bytes
                if shortfall <= 0 { break }
            }
            if shortfall > 0 { removals = [] }
        }
        return OfflineStoragePrompt(request: request, availableBytes: available,
                                    requiredBytes: required, removals: removals)
    }

    /// Stops a download, or deletes a saved title.
    func remove(_ id: String) async {
        await remove(id, thenDownloadWith: nil)
    }

    private func remove(_ id: String, thenDownloadWith client: ChurnClient?) async {
        restarting[id] = client
        guard removing.insert(id).inserted else { return }
        defer { removing.remove(id) }
        preparing[id] = nil
        guard let title = shelf.title(id) else { return }

        // Retain the row and any reported package location until the writer
        // has stopped. AVFoundation can report its URL during cancellation.
        if case .downloading = title.state {
            try? shelf.update(id) { $0.removalRequested = true }
            if let ordered = orderedHLS[id] {
                ordered.task.cancel()
                await ordered.task.value
            }
            let tasks = await allTasks.filter { $0.taskDescription == Self.taskDescription(for: title) }
            if !tasks.isEmpty {
                for task in tasks { task.cancel() }
                return
            }
        }
        completeRemoval(id)
    }

    private func completeRemoval(_ id: String) {
        nativeHLS[id] = nil
        let again = restarting.removeValue(forKey: id)
        let seriesId = shelf.title(id)?.seriesId
        do {
            try deleteDownload(id)
            if let again {
                let generation = downloadGeneration
                Task {
                    guard generation == downloadGeneration else { return }
                    await download(id, seriesId: seriesId, client: again)
                }
            }
        } catch {
            try? shelf.update(id) {
                $0.removalRequested = nil
                $0.state = .failed(String(localized: "Churn couldn't remove the video. Try again."))
            }
        }
    }

    private func deleteDownload(_ id: String) throws {
        guard let original = shelf.title(id) else { return }
        var title = original
        if completionOwner != nil {
            try preserveOtherViewers(&title)
            if title.unsent, title.positionOwner == completionOwner, pendingPositions.contains(original) {
                title.path = nil
                title.bytes = nil
                title.state = .downloading(progress: 0)
                try appendStop(title)
            }
        }
        try deleteVideo(original)
        var remaining = shelf
        try remaining.remove(id)
        shelf = remaining
        removeDownloadDetails(id)
    }

    private func removeDownloadDetails(_ id: String) {
        if let art = artwork(id) { try? FileManager.default.removeItem(at: art) }
        try? FileManager.default.removeItem(at: directory.appending(path: "captions/\(id).vtt"))
        problems[id] = nil
    }

    func invalidatePlayback() {
        playbackGeneration = UUID()
        for (_, task) in deliveries.values { task.cancel() }
        deliveries.removeAll()
        completedDownloads.removeAll()
        deliveredPositions.removeAll()
    }

    /// Signing out takes the household's downloads with it.
    func removeAll() async {
        storagePrompt = nil
        downloadGeneration += 1
        invalidatePlayback()
        viewer = nil
        completionOwner = nil
        needsStopReload = false
        stopFiles = []
        unreadableItems = []
        stops = []
        historyScanned = false
        try? deleteItem(historyDirectory)
        try? deleteItem(recoveryDirectory)
        try? deleteItem(markers)
        for title in shelf.titles { await remove(title.id) }
    }

    var pendingPositions: [OfflineTitle] {
        _ = loadStops()
        return stops + shelf.unsent.filter { title in
            completionOwner != nil && title.positionOwner == completionOwner &&
                !stops.contains(where: { $0.isReady ? $0.matchesDownload(title) : $0.matchesPosition(title) })
        }
    }

    private func preserveOtherViewers(_ title: inout OfflineTitle) throws {
        let others = title.takeOtherPositions()
        for (owner, position) in others where position.unsent {
            var report = title
            report.path = nil
            report.bytes = nil
            report.unsent = true
            report.positionOwner = owner
            report.positionTicks = position.ticks
            report.positionID = position.positionID
            // This is a resume report, never a request to remove a download.
            report.state = .downloading(progress: 0)
            try writeStop(report, otherViewer: owner)
        }
    }

    func finishEpisode(_ played: OfflineTitle, positionTicks: Int) {
        guard completionOwner != nil, loadStops(for: played.id), var title = shelf.title(played.id), title.isReady, title.isEpisode,
              title.positionOwner == completionOwner, played.positionOwner == completionOwner,
              title.matchesDownload(played), title.path == played.path, positionTicks > 0 else { return }
        title.path = nil
        title.bytes = nil
        title.positionTicks = positionTicks
        title.unsent = true
        // Don't discard the only record of an offline viewing if storage is full.
        do {
            try preserveOtherViewers(&title)
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data().write(to: marker(title), options: .atomic)
            try appendStop(title)
        } catch {
            try? FileManager.default.removeItem(at: marker(title))
            return
        }
        completedDownloads.insert(DownloadKey(title))
        // Don't leave a second, older position behind if the file can't be deleted.
        try? shelf.played(title.id, positionTicks: positionTicks, sent: true)
        completeRemoval(title.id)
    }

    /// Keep the server's last position in viewing order even when a refresh,
    /// a live progress event and the final stop all overlap.
    func reportTicket(_ id: String) -> UUID? { deliveries[id]?.0 }

    private func ordered(_ id: String, _ send: @escaping @MainActor () async -> Bool) async -> Bool {
        let generation = playbackGeneration
        let previous = deliveries[id]?.1
        let key = UUID()
        let task = Task {
            _ = await previous?.value
            guard generation == playbackGeneration, !Task.isCancelled else { return false }
            return await send()
        }
        deliveries[id] = (key, task)
        let sent = await task.value
        if deliveries[id]?.0 == key { deliveries[id] = nil }
        return sent
    }

    func retryPosition(_ title: OfflineTitle, client: ChurnClient) async -> Bool {
        await ordered(title.id) { [self] in
            guard pendingPositions.contains(title) else { return true }
            let generation = playbackGeneration
            guard await drain(title.id, client: client) else { return false }
            guard shelf.title(title.id) == title, title.unsent else { return true }
            guard let viewer, viewer.client == client, client.token != nil,
                  let session = try? await viewer.client.session(), session.authenticated,
                  session.user?.id == viewer.person, generation == playbackGeneration,
                  shelf.title(title.id) == title, title.positionOwner == completionOwner,
                  (try? await viewer.client.report(itemId: title.id, .stop, title.stopReport)) != nil,
                  generation == playbackGeneration else { return false }
            acknowledge(title)
            return true
        }
    }

    func deliverCompletion(for id: String, client: ChurnClient) async -> Bool {
        await ordered(id) { [self] in await drain(id, client: client) }
    }

    private func drain(_ id: String, client: ChurnClient) async -> Bool {
        let generation = playbackGeneration
        guard loadStops(for: id) else { return false }
        while let stop = firstStop(id) {
            guard let viewer, viewer.client == client, client.token != nil,
                  !Task.isCancelled, generation == playbackGeneration,
                  let session = try? await viewer.client.session(), session.authenticated,
                  session.user?.id == viewer.person, generation == playbackGeneration else { return false }
            var rejected = false
            do {
                try await viewer.client.report(itemId: id, .stop, stop.stopReport)
            } catch ChurnError.http(let status, _, _) where [400, 404, 410, 422].contains(status) {
                // Keep a rejected record out of the retry queue. Authentication,
                // rate limits and upstream failures remain retryable.
                rejected = true
            } catch { return false }
            guard generation == playbackGeneration else { return false }
            deliveredPositions[id] = (UUID(), stop.isReady ? 0 : stop.positionTicks)
            acknowledge(stop, rejected: rejected)
            guard firstStop(id) != stop else { return false }
        }
        return generation == playbackGeneration
    }

    func pendingReplayPosition(_ id: String) -> Int? {
        _ = loadStops(for: id)
        guard let latest = stops.last(where: { $0.id == id }) else { return nil }
        // Download completions start a fresh viewing. Streamed stops carry the
        // newer replay position, even when the server is still behind.
        return latest.isReady ? 0 : latest.positionTicks
    }

    func prepareStream(_ id: String, client: ChurnClient) async -> Int? {
        let previous = deliveredPositions[id]?.0
        var local = pendingReplayPosition(id)
        _ = await ordered(id) { [self] in
            // A missing video can still have an offline seek. Move that seek
            // into the same delivery order as the upcoming streamed viewing.
            if var saved = shelf.title(id), saved.unsent, saved.positionOwner == completionOwner,
               pendingPositions.contains(saved) {
                local = saved.positionTicks
                saved.path = nil
                saved.bytes = nil
                saved.state = .downloading(progress: 0)
                _ = saved.takeOtherPositions()
                do { try appendStop(saved) } catch { return false }
            }
            local = pendingReplayPosition(id) ?? local
            return await drain(id, client: client)
        }
        if let pending = pendingReplayPosition(id) { return pending }
        if let delivered = deliveredPositions[id], delivered.0 != previous { return delivered.1 }
        return local
    }

    private func activeClient(_ client: ChurnClient, generation: UUID) -> ChurnClient? {
        guard generation == playbackGeneration else { return nil }
        guard let viewer else { return client }
        return viewer.client == client ? viewer.client : nil
    }

    private func liveViewerMatches(_ client: ChurnClient, generation: UUID) async -> Bool {
        guard let viewer else { return generation == playbackGeneration }
        guard generation == playbackGeneration, viewer.client == client, client.token != nil,
              let session = try? await viewer.client.session(), session.authenticated,
              session.user?.id == viewer.person else { return false }
        return generation == playbackGeneration
    }

    func sendStream(_ replay: OfflineTitle, kind: PlaybackReport.Kind, report: PlaybackReport,
                    client: ChurnClient, generation: UUID) async {
        guard let client = activeClient(client, generation: generation) else { return }
        // Persist a replay stop before waiting for older network calls. The
        // request currently in flight can then deliver this stop too.
        if kind == .stop, completionOwner != nil {
            _ = loadStops(for: replay.id)
            var stop = replay
            stop.state = .downloading(progress: 0)
            stop.path = nil
            stop.bytes = nil
            _ = stop.takeOtherPositions()
            stop.positionOwner = completionOwner
            stop.positionTicks = report.positionTicks
            stop.unsent = true
            do {
                try appendStop(stop)
                completedDownloads.insert(DownloadKey(replay))
                _ = await deliverCompletion(for: replay.id, client: client)
                return
            } catch {
                // The shelf may remain writable even if neither queue directory
                // is accessible. Supersede the older seek before allowing retries.
                if let saved = shelf.title(replay.id), saved.positionOwner == completionOwner {
                    played(replay.id, positionTicks: report.positionTicks, sent: false)
                }
            }
        }
        _ = await ordered(replay.id) { [self] in
            guard await drain(replay.id, client: client), !completed(replay) else { return false }
            guard await liveViewerMatches(client, generation: generation) else {
                if kind == .stop, generation == playbackGeneration {
                    var pending = replay
                    pending.positionOwner = completionOwner
                    pending.positionTicks = report.positionTicks
                    pending.unsent = true
                    try? appendStop(pending)
                }
                return false
            }
            guard !completed(replay) else { return false }
            let sent = (try? await client.report(itemId: replay.id, kind, report)) != nil
            if sent, kind == .stop, generation == playbackGeneration, let saved = shelf.title(replay.id),
               saved.positionOwner == completionOwner, saved.unsent, saved.positionTicks == report.positionTicks {
                acknowledge(saved)
            }
            return sent
        }
    }

    private func completed(_ title: OfflineTitle) -> Bool {
        completedDownloads.contains(DownloadKey(title)) || stops.contains { $0.isReady && $0.matchesDownload(title) }
    }

    func sendPlayback(_ title: OfflineTitle, kind: PlaybackReport.Kind, report: PlaybackReport,
                      client: ChurnClient?, generation: UUID) async {
        guard generation == playbackGeneration else { return }
        // Removal can happen either before queueing or during a network wait.
        func saveRemovedStop() -> Bool {
            guard kind == .stop, let completionOwner, title.positionOwner == completionOwner,
                  shelf.title(title.id)?.matchesDownload(title) != true, !completed(title) else { return false }
            var final = title
            final.path = nil
            final.bytes = nil
            final.state = .downloading(progress: 0)
            final.unsent = true
            final.positionID = UUID()
            final.positionTicks = report.positionTicks
            _ = final.takeOtherPositions()
            do {
                try appendStop(final)
                completedDownloads.insert(DownloadKey(title))
                return true
            } catch { return false }
        }
        if saveRemovedStop() {
            if let client { _ = await deliverCompletion(for: title.id, client: client) }
            return
        }
        _ = await ordered(title.id) { [self] in
            var sent = false
            if let client {
                guard let client = activeClient(client, generation: generation) else { return false }
                if completed(title) {
                    if kind == .stop { return await drain(title.id, client: client) }
                    return false
                }
                // The replay can finish while the previous viewing is being sent.
                if await drain(title.id, client: client), !completed(title), await liveViewerMatches(client, generation: generation), !completed(title) {
                    sent = (try? await client.report(itemId: title.id, kind, report)) != nil
                }
            }
            guard generation == playbackGeneration else { return false }
            if !sent || firstStop(title.id) != nil, saveRemovedStop() {
                if sent, let client { return await drain(title.id, client: client) }
                return false
            }
            reported(title, kind: kind, positionTicks: report.positionTicks, sent: sent)
            return sent
        }
    }

    func reported(_ title: OfflineTitle, kind: PlaybackReport.Kind, positionTicks: Int, sent: Bool) {
        if let stop = stops.first(where: { $0.isReady && $0.matchesDownload(title) }) {
            if kind == .stop, sent, positionTicks == stop.positionTicks {
                acknowledge(stop)
            }
            return
        }
        guard let current = shelf.title(title.id), current.isReady, current.matchesDownload(title) else { return }
        played(title.id, positionTicks: positionTicks, sent: sent)
    }

    func acknowledge(_ title: OfflineTitle, rejected: Bool = false) {
        if firstStop(title.id) == title {
            // A crash can interrupt removal after the stop was persisted.
            // Never remove a replacement, even when it has the same item ID.
            if title.isReady, var current = shelf.title(title.id), current.matchesDownload(title) {
                if current.isReady {
                    do { try preserveOtherViewers(&current) } catch { return }
                    completeRemoval(title.id)
                }
                if shelf.title(title.id)?.matchesDownload(title) == true {
                    do { try shelf.played(title.id, positionTicks: title.positionTicks, sent: true) }
                    catch { return }
                }
            }
            if !title.isReady, let current = shelf.title(title.id), current.matchesPosition(title),
               current.unsent, current.positionOwner == completionOwner {
                do { try shelf.played(title.id, positionTicks: title.positionTicks, sent: true) }
                catch { return }
            }
            guard let index = stops.firstIndex(of: title) else { return }
            let file = stopFiles[index]
            do {
                if rejected {
                    try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent()
                        .appending(path: "rejected-" + file.lastPathComponent))
                } else {
                    try FileManager.default.removeItem(at: file)
                }
            } catch { return }
            if title.isReady { try? FileManager.default.removeItem(at: marker(title)) }
            stopFiles.remove(at: index)
            stops.remove(at: index)
        } else if shelf.title(title.id) == title {
            played(title.id, positionTicks: title.positionTicks, sent: true)
        }
    }

    /// Where playback stopped on this iPhone, and whether Churn has it yet.
    func played(_ id: String, positionTicks: Int, sent: Bool) {
        let owner = completionOwner
        try? shelf.update(id) {
            $0.useViewer(owner)
            $0.positionID = UUID()
            $0.positionTicks = positionTicks
            $0.unsent = !sent
            $0.positionOwner = owner
        }
    }

    // MARK: Session events

    func willSave(_ id: String, at location: URL) {
        guard case .downloading = shelf.title(id)?.state else { return }
        try? shelf.update(id) { $0.path = Self.homeRelative(location) }
    }

    func progressed(_ id: String, _ fraction: Double) {
        guard let title = shelf.title(id), case .downloading = title.state, title.removalRequested != true else { return }
        // Saving the list on every tick would be wasteful; whole percents are enough.
        let rounded = (min(max(fraction, 0), 1) * 100).rounded() / 100
        if case let .downloading(current) = shelf.title(id)?.state, current == rounded { return }
        try? shelf.update(id) { $0.state = .downloading(progress: rounded) }
    }

    /// A file download finished: move it before the system deletes it.
    func fileArrived(_ id: String, at location: URL, response: URLResponse?) {
        guard let title = shelf.title(id), case .downloading = title.state, title.removalRequested != true else { return }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            failDownload(id, message: String(localized: "Churn answered \(status)."))
            return
        }
        let ext = response?.suggestedFilename.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 } ?? "mp4"
        let destination = directory.appending(path: "files/\(id).\(ext)")
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            try shelf.update(id) { $0.path = Self.homeRelative(destination) }
        } catch {
            failDownload(id, message: OfflineStorage.failureMessage(error))
        }
    }

    func nativeHLSFinished(_ id: String, taskID: Int, error: (any Error)?) {
        if let request = nativeHLS[id] {
            guard request.taskID == taskID else { return }
            nativeHLS[id] = nil
            finishHLS(id, manifest: request.manifest, client: request.client, error: error)
        } else {
            // A background download can outlive the original app process.
            finished(id, error: error)
        }
    }

    func finishHLS(_ id: String, manifest: URL, client: ChurnClient, error: (any Error)?) {
        guard let title = shelf.title(id), case .downloading = title.state else { return }
        guard title.removalRequested != true, let error, OrderedHLSDownload.isMissingSegment(error),
              OrderedHLSDownload.isJellyfinPlaylist(manifest, itemID: id, server: client.baseURL) else {
            finished(id, error: error)
            return
        }
        guard orderedHLS[id] == nil else { return }
        do {
            try deleteVideo(title)
            try shelf.update(id) {
                $0.path = nil
                $0.bytes = nil
                $0.state = .downloading(progress: 0)
            }
        } catch {
            recordFailure(id, message: String(localized: "Churn couldn't remove the incomplete download. Try again."))
            return
        }

        if let title = shelf.title(id) {
            let request = OfflineStoragePrompt.Request(itemID: id, title: title.name, seriesID: title.seriesId,
                                                       runtimeTicks: title.runtimeTicks)
            if let warning = storageWarning(for: request) {
                recordFailure(id, message: warning.failureMessage)
                return
            }
        }

        let attempt = UUID()
        let destination = directory.appending(path: "files/\(attempt.uuidString).mp4")
        do {
            try shelf.update(id) { $0.path = Self.homeRelative(destination) }
        } catch {
            finished(id, error: error)
            return
        }
        let task = Task { [weak self] in
            do {
                // Start a fresh Jellyfin session rather than reusing the
                // partially deleted transcode from the failed native task.
                let item = try await client.playback(itemId: id, quality: Self.quality)
                guard item.id == id, item.playbackMethod == .hls, let url = client.resolve(item.streamUrl) else {
                    throw ChurnError.invalidAddress
                }
                try await OrderedHLSDownload.save(url, itemID: id, client: client, to: destination,
                                                  wifiOnly: title.wifiOnly == true) { [weak self] in
                    await self?.recordOrderedProgress(id, attempt: attempt, fraction: $0)
                }
                guard let self, self.orderedHLS[id]?.id == attempt else {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                try Task.checkCancellation()
                try self.shelf.update(id) {
                    $0.bytes = Self.size(of: destination)
                    $0.state = .ready
                }
                self.orderedHLS[id] = nil
            } catch {
                guard let self, self.orderedHLS[id]?.id == attempt else { return }
                self.orderedHLS[id] = nil
                self.finished(id, error: error)
            }
        }
        orderedHLS[id] = OrderedAttempt(id: attempt, task: task)
    }

    private func recordOrderedProgress(_ id: String, attempt: UUID, fraction: Double) {
        guard orderedHLS[id]?.id == attempt else { return }
        progressed(id, fraction)
    }

    func finished(_ id: String, error: (any Error)?) {
        guard let title = shelf.title(id) else { return }
        if title.removalRequested == true {
            completeRemoval(id)
            return
        }
        guard case .downloading = title.state else { return }
        if let error {
            failDownload(id, message: OfflineStorage.failureMessage(error))
            return
        }
        guard let url = fileURL(title.path), FileManager.default.fileExists(atPath: url.path) else {
            failDownload(id, message: String(localized: "The download didn't save."))
            return
        }
        let bytes = Self.size(of: url)
        try? shelf.update(id) {
            $0.state = .ready
            $0.bytes = bytes
        }
    }

    // MARK: Files

    private func failDownload(_ id: String, message: String) {
        guard let title = shelf.title(id) else { return }
        do {
            try deleteVideo(title)
            try shelf.update(id) {
                $0.path = nil
                $0.bytes = nil
                $0.state = .failed(message)
            }
        } catch {
            recordFailure(id, message: String(localized: "Churn couldn't remove the incomplete download. Try again."))
        }
    }

    private func deleteVideo(_ title: OfflineTitle) throws {
        guard let url = fileURL(title.path) else { return }
        // The ordered fallback names its partial file after its unique output.
        if url.deletingLastPathComponent().standardizedFileURL.path == directory.appending(path: "files").standardizedFileURL.path,
           url.pathExtension == "mp4", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
            try deleteIfPresent(OrderedHLSDownload.partialURL(for: url))
        }
        try deleteIfPresent(url)
    }

    // A callback from an old background task can surface a path after its
    // row went away. Only remove that exact package, and only after completion.
    func deleteUntrackedPackage(at url: URL) {
        let path = Self.homeRelative(url)
        guard !shelf.titles.contains(where: { $0.path == path }) else { return }
        try? deleteIfPresent(url)
    }

    private func deleteIfPresent(_ url: URL) throws {
        // The system can still be finishing with a cancelled package when it
        // reports the download stopped, and refuses the delete partway through
        // with "Operation not permitted". That passes, so try again shortly.
        for attemptsLeft in (0..<10).reversed() {
            do {
                return try deleteItem(url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                // The system may already have removed a cancelled package.
                return
            } catch {
                if attemptsLeft == 0 { throw error }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    private func fileURL(_ path: String?) -> URL? {
        path.map { $0.hasPrefix("/") ? URL(filePath: $0) : URL.homeDirectory.appending(path: $0) }
    }

    /// A path under the home directory, kept relative so it survives the
    /// container moving. AVAssetDownloadTask can report its location with a
    /// prefix such as "/.nofollow", so the home directory is looked for
    /// anywhere in the path, not only at the start.
    static func homeRelative(_ url: URL) -> String {
        let home = URL.homeDirectory.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        guard let range = path.range(of: home) else { return path }
        return String(path[range.upperBound...])
    }

    private static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        if (try? url.resourceValues(forKeys: keys))?.isDirectory != true {
            return Int64((try? url.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// The track in the viewer's language goes with the download, so captions
    /// can be turned on with no connection, whether or not they're on now.
    private func saveCaptions(_ item: PlaybackItem, for title: OfflineTitle, client: ChurnClient) async {
        guard let track = CaptionPreference.best(item.subtitles),
              let text = try? await client.subtitles(track), matchesSavedTransfer(title) else { return }
        let destination = directory.appending(path: "captions/\(item.id).vtt")
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: destination, options: .atomic)
    }

    private func saveArtwork(_ title: OfflineTitle, client: ChurnClient) async {
        let id = title.id
        let url = client.imageURL(itemId: id, maxWidth: 400)
        guard let (data, response) = try? await artworkTransport.send(URLRequest(url: url)),
              response.statusCode == 200, matchesSavedTransfer(title) else { return }
        let destination = directory.appending(path: "art/\(id).jpg")
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: destination, options: .atomic)
    }

    private func matchesSavedTransfer(_ title: OfflineTitle) -> Bool {
        let current = shelf.title(title.id)
        return current?.downloadID == title.downloadID && current?.removalRequested != true
    }
}

/// The sessions' delegate. Both sessions deliver on the main queue.
private final class SessionEvents: NSObject, AVAssetDownloadDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var library: OfflineLibrary?
    @MainActor private var hlsLocations: [String: URL] = [:]

    /// A task's number is only its own within its session, and there are two.
    private func key(_ session: URLSession, _ task: URLSessionTask) -> String {
        "\(session.configuration.identifier ?? "")#\(task.taskIdentifier)"
    }

    private func on(_ task: URLSessionTask, _ act: @MainActor (OfflineLibrary, String) -> Void) {
        MainActor.assumeIsolated {
            if let library, let id = library.itemID(for: task.taskDescription) { act(library, id) }
        }
    }

    // HLS
    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        remember(assetDownloadTask, in: session, location: location)
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        remember(assetDownloadTask, in: session, location: location)
    }

    private func remember(_ task: AVAssetDownloadTask, in session: URLSession, location: URL) {
        let key = key(session, task)
        MainActor.assumeIsolated {
            hlsLocations[key] = location
            if let library, let id = library.itemID(for: task.taskDescription) {
                library.willSave(id, at: location)
            }
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                    totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        let loaded = loadedTimeRanges.map(\.timeRangeValue.duration.seconds).reduce(0, +)
        let expected = timeRangeExpectedToLoad.duration.seconds
        guard expected > 0 else { return }
        on(assetDownloadTask) { $0.progressed($1, loaded / expected) }
    }

    // Files
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        on(downloadTask) { $0.progressed($1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let response = downloadTask.response
        on(downloadTask) { $0.fileArrived($1, at: location, response: response) }
    }

    // Both
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if task is AVAssetDownloadTask {
            let key = key(session, task)
            MainActor.assumeIsolated {
                let location = hlsLocations.removeValue(forKey: key)
                guard let library else { return }
                if let id = library.itemID(for: task.taskDescription) {
                    library.nativeHLSFinished(id, taskID: task.taskIdentifier, error: error)
                } else if let location {
                    library.deleteUntrackedPackage(at: location)
                }
            }
        } else {
            on(task) { $0.finished($1, error: error) }
        }
    }
}

private extension OfflineTitle {
    func matchesPosition(_ other: OfflineTitle) -> Bool {
        guard id == other.id, positionOwner == other.positionOwner else { return false }
        if let positionID { return positionID == other.positionID }
        return matchesDownload(other) && positionTicks == other.positionTicks
    }

    func matchesDownload(_ other: OfflineTitle) -> Bool {
        id == other.id && downloadID == other.downloadID && addedAt == other.addedAt
    }
}

/// Validate and report a deferred completion with the same pairing, even if
/// the shared media cookie belongs to a different sign-in.
struct PlaybackTransport: HTTPTransport {
    let base: any HTTPTransport

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var bearer = request
        bearer.httpShouldHandleCookies = false
        return try await base.send(bearer)
    }
}
