import AVFoundation
import ChurnAPI
import ChurnPlayback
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
    /// Downloads Churn wouldn't start, by item, until tried again.
    private(set) var problems: [String: String] = [:]
    private(set) var storagePrompt: OfflineStoragePrompt?
    @ObservationIgnored private let availableBytes: (() -> Int64?)?
    @ObservationIgnored private var preparing: Set<String> = []
    @ObservationIgnored private var downloadGeneration = 0
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let events = SessionEvents()
    @ObservationIgnored private var hlsSession: AVAssetDownloadURLSession?
    @ObservationIgnored private var fileSession: URLSession?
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
                  sessions: name, artwork: URLSessionTransport(), availableBytes: capacity)
    }

    /// - Parameters:
    ///   - directory: where the list and the files go.
    ///   - sessions: the background sessions' name, or nil for none, as in
    ///     unit tests: then nothing downloads.
    ///   - artwork: how the poster saved with each download is fetched.
    ///   - fileConfiguration: an isolated direct-download session for tests.
    ///   - availableBytes: the iPhone's free space, injected for tests.
    init(directory: URL, sessions name: String?, artwork: any HTTPTransport,
         fileConfiguration: URLSessionConfiguration? = nil, availableBytes: (() -> Int64?)? = nil) {
        self.directory = directory
        self.availableBytes = availableBytes
        artworkTransport = artwork
        shelf = OfflineShelf(directory: directory)
        events.library = self
        if let name {
            let id = Bundle.main.bundleIdentifier ?? "churn"
            hlsSession = AVAssetDownloadURLSession(configuration: Self.configuration("\(id).\(name).hls"),
                                                   assetDownloadDelegate: events, delegateQueue: .main)
            fileSession = URLSession(configuration: Self.configuration("\(id).\(name).files"),
                                     delegate: events, delegateQueue: .main)
            Task { await reconnect() }
        } else if let fileConfiguration {
            fileSession = URLSession(configuration: fileConfiguration, delegate: events, delegateQueue: .main)
        }
    }

    deinit {
        // A short-lived foreground session only. Background sessions keep
        // their identity so they can be reattached on the next launch.
        if fileSession?.configuration.identifier == nil {
            fileSession?.finishTasksAndInvalidate()
        }
    }

    private var allTasks: [URLSessionTask] {
        get async { (await hlsSession?.allTasks ?? []) + (await fileSession?.allTasks ?? []) }
    }

    private static func configuration(_ identifier: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        // Churn's session cookie, set when the app signs in, opens the stream.
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        // Not in Low Data Mode; cellular is fine at this quality.
        configuration.allowsConstrainedNetworkAccess = false
        configuration.sessionSendsLaunchEvents = true
        return configuration
    }

    /// Downloads still running in the background carry on; any that were
    /// under way when the app was stopped, and have no task now, failed.
    private func reconnect() async {
        let running = await allTasks
        let known = Set(running.compactMap(\.taskDescription)).union(nativeHLS.keys).union(orderedHLS.keys)
        try? shelf.failInterrupted(running: known,
                                   message: String(localized: "The download stopped. Try again."))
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

    /// The saved video, if it's ready to play.
    func playableURL(_ id: String) -> URL? {
        guard let title = shelf.title(id), title.isReady, let url = fileURL(title.path),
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
        guard playableURL(itemId) == nil, preparing.insert(itemId).inserted else { return }
        defer { preparing.remove(itemId) }

        let generation = downloadGeneration
        problems[itemId] = nil
        do {
            let item = try await client.playback(itemId: itemId, quality: Self.quality)
            guard generation == downloadGeneration else { return }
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
            try shelf.add(OfflineTitle(item: item, seriesId: seriesId, addedAt: .now))
            switch item.playbackMethod {
            case .hls:
                let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) ?? []
                let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
                let configuration = AVAssetDownloadConfiguration(asset: asset, title: item.name)
                let task = hlsSession?.makeAssetDownloadTask(downloadConfiguration: configuration)
                if let task {
                    nativeHLS[item.id] = NativeHLS(taskID: task.taskIdentifier, manifest: url, client: client)
                    task.taskDescription = item.id
                    task.resume()
                }
            case .direct:
                let task = fileSession?.downloadTask(with: url)
                task?.taskDescription = item.id
                task?.resume()
            }
            await saveArtwork(itemId, client: client)
            await saveCaptions(item, client: client)
        } catch {
            guard generation == downloadGeneration else { return }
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
                    guard let file = playableURL(removal.id) else { continue }
                    try FileManager.default.removeItem(at: file)
                    try shelf.remove(removal.id)
                    removeDownloadDetails(removal.id)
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
        nativeHLS[id] = nil
        orderedHLS.removeValue(forKey: id)?.task.cancel()
        for task in await allTasks where task.taskDescription == id {
            task.cancel()
        }
        if let removed = try? shelf.remove(id), let url = fileURL(removed.path) {
            try? FileManager.default.removeItem(at: url)
        }
        removeDownloadDetails(id)
    }

    private func removeDownloadDetails(_ id: String) {
        if let art = artwork(id) { try? FileManager.default.removeItem(at: art) }
        try? FileManager.default.removeItem(at: directory.appending(path: "captions/\(id).vtt"))
        problems[id] = nil
    }

    /// Signing out takes the household's downloads with it.
    func removeAll() async {
        storagePrompt = nil
        downloadGeneration += 1
        for title in shelf.titles { await remove(title.id) }
    }

    /// Where playback stopped on this iPhone, and whether Churn has it yet.
    func played(_ id: String, positionTicks: Int, sent: Bool) {
        try? shelf.played(id, positionTicks: positionTicks, sent: sent)
    }

    // MARK: Session events

    func willSave(_ id: String, at location: URL) {
        try? shelf.update(id) { $0.path = Self.homeRelative(location) }
    }

    func progressed(_ id: String, _ fraction: Double) {
        guard case .downloading = shelf.title(id)?.state else { return }
        // Saving the list on every tick would be wasteful; whole percents are enough.
        let rounded = (min(max(fraction, 0), 1) * 100).rounded() / 100
        if case let .downloading(current) = shelf.title(id)?.state, current == rounded { return }
        try? shelf.update(id) { $0.state = .downloading(progress: rounded) }
    }

    /// A file download finished: move it before the system deletes it.
    func fileArrived(_ id: String, at location: URL, response: URLResponse?) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            try? shelf.update(id) { $0.state = .failed(String(localized: "Churn answered \(status).")) }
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
            try? shelf.update(id) { $0.state = .failed(OfflineStorage.failureMessage(error)) }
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
        guard case .downloading = shelf.title(id)?.state else { return }
        guard let error, OrderedHLSDownload.isMissingSegment(error),
              OrderedHLSDownload.isJellyfinPlaylist(manifest, itemID: id, server: client.baseURL) else {
            finished(id, error: error)
            return
        }
        guard orderedHLS[id] == nil else { return }
        do {
            if let incomplete = fileURL(shelf.title(id)?.path) {
                try? FileManager.default.removeItem(at: incomplete)
            }
            try shelf.update(id) {
                $0.path = nil
                $0.bytes = nil
                $0.state = .downloading(progress: 0)
            }
        } catch {
            finished(id, error: error)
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
        let task = Task { [weak self] in
            do {
                // Start a fresh Jellyfin session rather than reusing the
                // partially deleted transcode from the failed native task.
                let item = try await client.playback(itemId: id, quality: Self.quality)
                guard item.id == id, item.playbackMethod == .hls, let url = client.resolve(item.streamUrl) else {
                    throw ChurnError.invalidAddress
                }
                try await OrderedHLSDownload.save(url, itemID: id, client: client, to: destination) { [weak self] in
                    await self?.recordOrderedProgress(id, attempt: attempt, fraction: $0)
                }
                guard let self, self.orderedHLS[id]?.id == attempt else {
                    try? FileManager.default.removeItem(at: destination)
                    return
                }
                try self.shelf.update(id) {
                    $0.path = Self.homeRelative(destination)
                    $0.bytes = Self.size(of: destination)
                    $0.state = .ready
                }
                self.orderedHLS[id] = nil
            } catch {
                try? FileManager.default.removeItem(at: destination)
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
        if let error {
            // Cancelled because it was removed: nothing to record.
            if (error as? URLError)?.code == .cancelled { return }
            try? shelf.update(id) { $0.state = .failed(OfflineStorage.failureMessage(error)) }
            return
        }
        if case .failed = title.state { return }
        guard let url = fileURL(title.path) else {
            try? shelf.update(id) { $0.state = .failed(String(localized: "The download didn't save.")) }
            return
        }
        let bytes = Self.size(of: url)
        try? shelf.update(id) {
            $0.state = .ready
            $0.bytes = bytes
        }
    }

    // MARK: Files

    private func fileURL(_ path: String?) -> URL? {
        path.map { URL.homeDirectory.appending(path: $0) }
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
    private func saveCaptions(_ item: PlaybackItem, client: ChurnClient) async {
        guard let track = CaptionPreference.best(item.subtitles),
              let text = try? await client.subtitles(track) else { return }
        let destination = directory.appending(path: "captions/\(item.id).vtt")
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: destination, options: .atomic)
    }

    private func saveArtwork(_ id: String, client: ChurnClient) async {
        let url = client.imageURL(itemId: id, maxWidth: 400)
        guard let (data, response) = try? await artworkTransport.send(URLRequest(url: url)),
              response.statusCode == 200 else { return }
        let destination = directory.appending(path: "art/\(id).jpg")
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: destination, options: .atomic)
    }
}

/// The sessions' delegate. Both sessions deliver on the main queue.
private final class SessionEvents: NSObject, AVAssetDownloadDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var library: OfflineLibrary?

    private func on(_ task: URLSessionTask, _ act: @MainActor (OfflineLibrary, String) -> Void) {
        guard let id = task.taskDescription else { return }
        MainActor.assumeIsolated {
            if let library { act(library, id) }
        }
    }

    // HLS
    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        on(assetDownloadTask) { $0.willSave($1, at: location) }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        on(assetDownloadTask) { $0.willSave($1, at: location) }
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
        on(task) { library, id in
            if task is AVAssetDownloadTask {
                library.nativeHLSFinished(id, taskID: task.taskIdentifier, error: error)
            } else {
                library.finished(id, error: error)
            }
        }
    }
}
