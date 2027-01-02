import AVFoundation
import ChurnAPI
import ChurnPlayback
import Foundation
import CryptoKit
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
    var playbackWarning: String?
    private(set) var problems: [String: String] = [:]
    private(set) var storagePrompt: OfflineStoragePrompt?
    @ObservationIgnored private let availableBytes: (() -> Int64?)?
    @ObservationIgnored private let deleteItem: (URL) throws -> Void
    // A stop can arrive after the playback response was prepared on the server.
    @ObservationIgnored private var preparationSeeds: [UUID: (owner: Data, ticks: Int)] = [:]
    @ObservationIgnored private var preparing: [String: UUID] = [:]
    @ObservationIgnored private var removing: Set<String> = []
    @ObservationIgnored private(set) var downloadGeneration = 0
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let events = SessionEvents()
	@ObservationIgnored private var reconnecting: Task<Void, Never>?

	@ObservationIgnored var onReconnectWait: (() -> Void)?
    /// A download finished, failed or was stopped: another can have its place.
    @ObservationIgnored var onSettled: (() -> Void)?
    /// Someone asked to save one that Churn is still getting ready. Without
    /// this it's saved as it is.
    @ObservationIgnored var onNotReady: ((PlaybackItem, String?) -> Void)?

	func waitForTransfers() async {
		guard let reconnecting else { return }
		onReconnectWait?()
		// Keep shared reconnects alive for foreground use.
		let finished = AsyncStream<Void>.makeStream()
		Task {
			await reconnecting.value
			finished.continuation.finish()
		}
		for await _ in finished.stream {}
	}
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
    @ObservationIgnored private(set) var scheduledRestart: Task<Void, Never>?
    @ObservationIgnored private var restarting: [String: ChurnClient] = [:]
    /// Stopped and about to start again.
    @ObservationIgnored private var restartsDue: Set<String> = []
    /// Background sessions that have told the app everything since it was woken.
    @ObservationIgnored private var delivered: Set<String> = []
    /// The ones that took too long to.
    @ObservationIgnored private var givenUpOn: Set<String> = []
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
	@ObservationIgnored private let startAutomaticTransfer: ((URL, Bool) throws -> Void)?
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
		 startAutomaticTransfer: ((URL, Bool) throws -> Void)? = nil,
         fileConfiguration: URLSessionConfiguration? = nil, availableBytes: (() -> Int64?)? = nil,
		 deleteItem: ((URL) throws -> Void)? = nil, reconnecting: Task<Void, Never>? = nil, defaults: UserDefaults? = nil) {
		self.reconnecting = reconnecting
        self.defaults = defaults
        allowsCellular = defaults?.bool(forKey: Self.cellularKey) ?? false
        self.directory = directory
        self.availableBytes = availableBytes
        self.deleteItem = deleteItem ?? { try FileManager.default.removeItem(at: $0) }
		self.startAutomaticTransfer = startAutomaticTransfer
        artworkTransport = artwork
        shelf = OfflineShelf(directory: directory)
        events.library = self
        if shelf.unreadable {
            // Wait to attach the delegates until they can identify the
            // saved tasks. Otherwise reconnect cancels every transfer.
            pendingSessions = (name, fileConfiguration)
        } else {
            restoreShelf()
            attach(name, fileConfiguration)
        }
    }

    @ObservationIgnored private var pendingSessions: (String?, URLSessionConfiguration?)?

    func retryShelfRead() {
        guard shelf.unreadable, !shelf.damaged else { return }
        shelf = OfflineShelf(directory: directory)
        guard !shelf.unreadable else { return }
        restoreShelf()
        attachPendingSessions()
    }

    private func attachPendingSessions() {
        guard let (name, configuration) = pendingSessions else { return }
        pendingSessions = nil
        attach(name, configuration)
    }

    private func restoreShelf() {
        if defaults?.bool(forKey: "pendingShelfSignOut") == true { prepareSignOut() }
        else {
            // Old releases did not record whose position this was.
            // Never assign it to the first account that signs in.
            for title in shelf.unsent where title.positionPairing == nil {
                try? shelf.update(title.id) {
                    $0.localResumeTicks = $0.positionTicks
                    $0.unsent = false
                }
            }
            recoverPositions()
        }
        // Only a server acknowledgement permits recovery of an interrupted
        // deletion. A missing or evicted video by itself says nothing about sync.
        for title in shelf.unsent where title.isReady {
            if hasReceipt(title) {
                applyAcknowledgement(title)
            }
        }
    }

    private func attach(_ name: String?, _ fileConfiguration: URLSessionConfiguration?) {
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
			self.reconnecting = Task { await reconnect() }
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
		configuration.allowsConstrainedNetworkAccess = false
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
        let generation = downloadGeneration
        for title in shelf.titles where title.automaticWiFi != true && isWaitingForWiFi(title) {
            guard generation == downloadGeneration else { return }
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

    func title(_ id: String) -> OfflineTitle? {
        guard let title = shelf.title(id), title.signedOut != true else { return nil }
        return title
    }

    /// Why a download didn't start or didn't finish.
    func problem(_ id: String) -> String? {
        guard shelf.title(id)?.signedOut != true else { return nil }
        if case let .failed(message) = shelf.title(id)?.state { return message }
        return problems[id]
    }

    var downloadingCount: Int {
        shelf.titles.count { if case .downloading = $0.state, $0.signedOut != true { true } else { false } }
    }

    /// Everything under way, or about to be. One kept for Wi-Fi that the
    /// viewer didn't limit to it isn't using the connection meanwhile.
    var busy: Set<String> {
        var ids = Set(restarting.keys).union(restartsDue)
        ids.formUnion(preparing.keys.filter { shelf.title($0)?.isReady != true })
        for title in shelf.titles where title.signedOut != true {
            guard case .downloading = title.state else { continue }
            if title.automaticWiFi == true, allowsCellular, isWaitingForWiFi(title) { continue }
            ids.insert(title.id)
        }
        return ids
    }

    func eventsDelivered(_ session: String) {
        // Too late for the wake it belongs to, and no news for the next one.
        if givenUpOn.remove(session) == nil { delivered.insert(session) }
    }

    /// What was said while the app was open belongs to no wake: kept, the next
    /// one would stop waiting before hearing which download ended.
    func wentToBackground() {
        delivered = []
        givenUpOn = []
    }

    /// Waits for what a session woke the app to say. The system allows about
    /// 30 seconds in all, so not for ever.
    func waitForEvents(_ session: String, atMost limit: Duration = .seconds(10)) async {
        let clock = ContinuousClock()
        let end = clock.now + limit
        while delivered.remove(session) == nil {
            guard clock.now < end, !Task.isCancelled else {
                givenUpOn.insert(session)
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The saved video, if it's ready to play.
    func playableURL(_ id: String) -> URL? {
        guard let title = shelf.title(id), title.isReady, title.removalRequested != true, let url = fileURL(title.path),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func localFile(_ folder: String, _ id: String, _ ext: String) -> URL? {
        func component(_ value: String) -> Bool {
            !value.isEmpty && value != "." && value != ".." &&
                !value.contains("/") && !value.contains("\\") && !value.utf8.contains(0)
        }
        guard component(id), component(ext) else { return nil }
        let parent = directory.appending(path: folder, directoryHint: .isDirectory)
        let file = parent.appending(component: "\(id).\(ext)")
        let manager = FileManager.default
        guard (try? manager.destinationOfSymbolicLink(atPath: parent.path)) == nil,
              (try? manager.destinationOfSymbolicLink(atPath: file.path)) == nil,
              file.deletingLastPathComponent().standardizedFileURL.path == parent.standardizedFileURL.path else { return nil }
        return file
    }

    /// The saved poster or still, shown when there's no connection.
    func artwork(_ id: String) -> URL? {
        guard title(id) != nil, defaults?.bool(forKey: "pendingShelfSignOut") != true else { return nil }
        guard let url = localFile("art", id, "jpg") else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The captions saved with a download, as WebVTT.
    func captions(_ id: String) -> String? {
        guard title(id) != nil, defaults?.bool(forKey: "pendingShelfSignOut") != true else { return nil }
        guard let file = localFile("captions", id, "vtt") else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    /// The next saved episode of the same show, to go on to offline.
    func next(after id: String) -> NextEpisode? {
        guard let title = shelf.title(id), title.isEpisode,
              let episodes = shelf.shows.first(where: { $0.name == title.seriesName })?.episodes,
              let index = episodes.firstIndex(where: { $0.id == id }) else { return nil }
        let series = title.seriesId ?? ""
        guard let next = episodes[(index + 1)...].first(where: {
                  $0.isReady && ($0.seriesId ?? "") == series && playableURL($0.id) != nil
              }) else { return nil }
        return NextEpisode(id: next.id, name: next.name, seasonNumber: next.seasonNumber ?? 0,
                           episodeNumber: next.episodeNumber ?? 0)
    }

	func hasTransferOrCopy(_ id: String) -> Bool {
		guard let title = shelf.title(id), title.removalRequested != true else { return false }
		if case .downloading = title.state { return true }
		return playableURL(id) != nil
	}

    /// Being prepared or removed for something else, so it can't be asked for yet.
    func isOccupied(_ id: String) -> Bool {
        preparing[id] != nil || removing.contains(id) || shelf.title(id)?.removalRequested == true
    }

	func validationFailed(_ id:String) {
		guard !hasTransferOrCopy(id) else { return }
		problems[id] = String(localized:"Couldn’t reach Churn. Try again.")
	}

    func noLongerInLibrary(_ id: String) {
        guard !hasTransferOrCopy(id) else { return }
        problems[id] = String(localized: "This is no longer in the library.")
    }

    // MARK: Downloading

    /// Asks Churn for the stream at download quality and saves it.
    /// - Parameters:
    ///   - queued: nobody is waiting for the answer. With no connection it
    ///     says nothing, so it can be tried again, and never asks about space.
    ///   - refused: it can't be saved, and `problem` says why. When neither
    ///     this nor `didStart` is called, nothing was decided.
    ///   - notReady: Churn is still getting the file ready, so ask again later.
    ///   - missing: a queued one isn't in the library under this id any more.
	func download(_ itemId: String, seriesId: String?, client: ChurnClient, protecting playingID: String? = nil, automaticWiFi: Bool = false,
				  queued: Bool = false, allowed: () -> Bool = { true }, stillRequested: () -> Bool = { true }, didStart: () -> Void = {}, refused: () -> Void = {},
				  notReady: () -> Void = {}, missing: () -> Void = {}) async {
        if shelf.unreadable {
            problems[itemId] = String(localized:"Open Downloads to check your saved videos.")
            refused()
            return
        }
        if case .downloading = shelf.title(itemId)?.state { return }
        guard selectedPairing == nil || selectedPairing == pairing(client),
              !shelf.unreadable, defaults?.bool(forKey: "pendingShelfSignOut") != true,
              !removing.contains(itemId), shelf.title(itemId)?.removalRequested != true,
              playableURL(itemId) == nil, preparing[itemId] == nil else { return }
		let requiresWiFi = automaticWiFi || shelf.title(itemId)?.automaticWiFi == true
		// Manual Get needs the stream URL to enqueue a waiting Wi-Fi task.
		let client = requiresWiFi ? client.wifiOnly : client
        guard localFile("art", itemId, "jpg") != nil, localFile("captions", itemId, "vtt") != nil else {
            problems[itemId] = OfflineStorage.failureMessage(CocoaError(.fileWriteInvalidFileName))
            refused()
            return
        }
        let attempt = UUID()
        if streaming.contains(itemId), streamAttempts[itemId] == nil, shelf.title(itemId) == nil {
            streamAttempts[itemId] = attempt
        }
        preparing[itemId] = attempt
        defer {
            preparationSeeds[attempt] = nil
            if preparing[itemId] == attempt { preparing[itemId] = nil }
            if !queued { onSettled?() }
        }

        let generation = downloadGeneration
		automaticProblems.remove(itemId)
        if let previous = shelf.title(itemId) {
            guard await syncLocalPositions(client) else { return }
            guard preparing[itemId] == attempt else { return }
            if previous.unsent, previous.positionPairing?.isEmpty == false { _ = await syncPosition(previous, client: client) }
            guard generation == downloadGeneration, preparing[itemId] == attempt else { return }
            if let current = shelf.title(itemId), current.unsent, current.positionPairing?.isEmpty == false,
               current.positionPairing == pairing(client) {
                if queued { return }
                problems[itemId] = String(localized: "This download is waiting for watch history to sync. Try again after reconnecting.")
                return
            }
        }
        problems[itemId] = nil
        let previous = shelf.title(itemId)
        do {
            let initialOwner = client.token == nil ? cookieOwner(client) : nil
            let item = try await client.playback(itemId: itemId, quality: Self.quality)
            if client.token == nil, initialOwner != cookieOwner(client) { throw URLError(.userAuthenticationRequired) }
            guard generation == downloadGeneration, preparing[itemId] == attempt else { return }
            guard previous == shelf.title(itemId) else { return }
            if previous != nil {
                guard !activePlayback.contains(itemId), opening[itemId] == nil else { return }
            }
			if automaticWiFi { try Task.checkCancellation() }
			guard stillRequested() else { return }
            if item.gettingReady == true, item.id == itemId {
                if queued { notReady(); return }
                // Asked for again by itself before long. A movie asked for
                // from elsewhere is known only by this id, which it may lose.
                if automaticWiFi, seriesId != nil { return }
            }
            guard item.id == itemId, let url = client.resolve(item.streamUrl) else { throw ChurnError.invalidAddress }
            let request = OfflineStoragePrompt.Request(itemID: item.id, title: item.name, seriesID: seriesId,
                                                       runtimeTicks: item.runtimeTicks)
            if let prompt = storageWarning(for: request, protecting: playingID) {
				if automaticWiFi || queued {
					if automaticWiFi { automaticProblems.insert(itemId) }
					problems[itemId] = String(localized: "Free up space, then try again.")
					refused()
					return
				}
                if let current = storagePrompt {
                    if current.request.itemID != itemId {
                        recordFailure(itemId, message: prompt.failureMessage)
                    }
                } else {
                    storagePrompt = prompt
                }
                return
            }
            if item.gettingReady == true, !automaticWiFi, let onNotReady {
                onNotReady(item, seriesId)
                return
            }
            var title = OfflineTitle(item: item, seriesId: seriesId, addedAt: .now)
            title.positionPairing = pairing(client) ?? Data()
            if let seed = preparationSeeds[attempt], seed.owner == resumeOwner(client) {
                title.positionTicks = seed.ticks
            }
            let initialTicks = title.positionTicks
            if title.positionPairing?.isEmpty == true { title.positionTicks = 0 }
            title.downloadID = attempt
			title.automaticWiFi = requiresWiFi
			title.pendingArtwork = true
			title.pendingCaptions = CaptionPreference.best(item.subtitles) != nil
			let wifiOnly = requiresWiFi || !allowsCellular
            title.wifiOnly = wifiOnly
            defer {
                if shelf.title(itemId)?.downloadID != attempt, let folder = cookieFolder(title) {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
            if let owner = initialOwner, initialTicks > 0, let file = cookieFile(title, owner: owner) {
                try writeResume(CookieResume(id: UUID(), owner: owner, ticks: initialTicks, synchronized: true), to: file)
            }
            if let previous {
                title.localResumeTicks = previous.localResumeTicks
                if previous.positionPairing?.isEmpty != false, previous.positionTicks > 0 {
                    title.localResumeTicks = previous.positionTicks
                }
                if let file = cookieFile(previous, owner: Data("device".utf8)), let local = savedResume(file) {
                    title.localResumeTicks = local.ticks
                }
                try preserveReports(previous)
                try deleteVideo(previous)
            }
            // A past sign-out can leave side files when storage is read-only.
            try clearDetails(item.id)
            var updated = shelf
            try updated.add(title)
            shelf = updated
            if let previous { clearHistory(previous) }
            let description = Self.taskDescription(for: title)
			if requiresWiFi, let startAutomaticTransfer {
				do { try startAutomaticTransfer(url, wifiOnly) }
				catch {
					if previous == nil { _ = try shelf.remove(itemId) }
					throw error
				}
				didStart()
			} else {
				let task: URLSessionTask?
				switch item.playbackMethod {
				case .hls:
					let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) ?? []
					let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
					let configuration = AVAssetDownloadConfiguration(asset: asset, title: item.name)
					task = (wifiOnly ? wifiHLSSession : hlsSession)?.makeAssetDownloadTask(downloadConfiguration: configuration)
					if let task {
						nativeHLS[item.id] = NativeHLS(taskID: task.taskIdentifier, manifest: url, client: client)
					}
				case .direct:
					task = (wifiOnly ? wifiFileSession : fileSession)?.downloadTask(with: url)
				}
                if let task {
                    task.taskDescription = description
                    task.resume()
					didStart()
				} else if requiresWiFi || fileSession != nil || hlsSession != nil {
					if previous == nil { _ = try shelf.remove(itemId) }
					throw URLError(.cannotCreateFile)
				} else {
					didStart()
				}
            }
			if Task.isCancelled { return }
			try? await saveCaptions(item, for: title, client: wifiOnly ? client.wifiOnly : client)
			if Task.isCancelled || !allowed() || !matchesSavedTransfer(title) { return }
			try? await saveArtwork(title, client: client)
        } catch {
            guard generation == downloadGeneration, preparing[itemId] == attempt else { return }
			if automaticWiFi && !stillRequested() { return }
			if automaticWiFi && (Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled) { return }
			if queued, !stillRequested() || Self.passes(error) { return }
			if queued, case ChurnError.http(404, "playback_item_not_found", _) = error { missing(); return }
			if automaticWiFi, let network = error as? URLError,
			   [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
				.timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(network.code) {
				return
			}
			let message = OfflineStorage.failureMessage(error)
			if automaticWiFi { automaticProblems.insert(itemId); problems[itemId] = message }
			if shelf.title(itemId)?.isReady == true { problems[itemId] = message }
			else { recordFailure(itemId, message: message) }
			refused()
        }
    }

    /// Worth trying again later: nothing got through, or Churn is down.
    private static func passes(_ error: any Error) -> Bool {
        if case ChurnError.http(502...504, _, _) = error { return true }
        // The app's own: the system wouldn't make the download.
        if (error as? URLError)?.code == .cannotCreateFile { return false }
        return error is URLError || error is CancellationError || Connection(after: error) == .offline
    }

    private func recordFailure(_ id: String, message: String) {
        if shelf.title(id) == nil {
            problems[id] = message
        } else {
            try? shelf.update(id) { $0.state = .failed(message) }
        }
    }

	private var automaticProblems = Set<String>()
	func clearAutomaticProblem(_ id: String) {
		if automaticProblems.remove(id) != nil { problems[id] = nil }
	}
	func retryQueuedDownload(_ id: String) {
		automaticProblems.remove(id)
		problems[id] = nil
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

    /// What's free, less what downloads under way still need and some to spare.
    /// Nil when it can't be told.
    func roomForMore() -> Int64? {
        availableBytes?().map { max(0, unclaimed($0) - OfflineStorage.reserve) }
    }

    /// The volume already accounts for bytes written by other downloads, so
    /// only the estimated bytes those downloads still need are taken off.
    private func unclaimed(_ free: Int64, except id: String? = nil) -> Int64 {
        shelf.titles.reduce(max(0, free)) { space, title in
            guard title.id != id, case let .downloading(progress) = title.state else { return space }
            let fraction = 1 - min(max(progress, 0), 1)
            let remaining = Int64(Double(OfflineStorage.mediaBytes(runtimeTicks: title.runtimeTicks)) * fraction)
            return max(0, space - remaining)
        }
    }

    private func storageWarning(for request: OfflineStoragePrompt.Request,
                                protecting playingID: String? = nil) -> OfflineStoragePrompt? {
        guard let availableBytes else { return nil }
        let required = OfflineStorage.mediaBytes(runtimeTicks: request.runtimeTicks) + OfflineStorage.reserve
        let available = availableBytes().map { unclaimed($0, except: request.itemID) }
        if let available, available >= required { return nil }

        var removals: [OfflineStoragePrompt.Removal] = []
        if let available {
            var shortfall = required - available
            let oldestFirst = shelf.titles.sorted {
                $0.addedAt == $1.addedAt ? $0.id < $1.id : $0.addedAt < $1.addedAt
            }
            for title in oldestFirst where title.id != request.itemID && title.id != playingID && !title.unsent && title.localResumeTicks == nil {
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
        // With nothing here there's nothing to start again, and it would keep a place.
        restarting[id] = shelf.title(id) == nil ? nil : client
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
        let signedOut = shelf.title(id)?.signedOut == true
        let seriesId = shelf.title(id)?.seriesId
        defer { if again == nil { onSettled?() } }
        do {
            try deleteDownload(id)
            if let again, !signedOut {
                let generation = downloadGeneration
                restartsDue.insert(id)
                scheduledRestart = Task {
                    restartsDue.remove(id)
                    guard generation == downloadGeneration else { return }
                    await download(id, seriesId: seriesId, client: again)
                }
            }
        } catch {
            if shelf.title(id)?.signedOut == true { return }
            if shelf.title(id)?.isReady == true {
                if shelf.title(id)?.removalRequested == true {
                    try? shelf.update(id) { $0.removalRequested = nil }
                }
                problems[id] = String(localized: "Churn couldn't remove the video. Try again.")
                return
            }
            try? shelf.update(id) {
                $0.removalRequested = nil
                $0.state = .failed(String(localized: "Churn couldn't remove the video. Try again."))
            }
        }
    }

    private func deleteDownload(_ id: String) throws {
        guard let title = shelf.title(id) else { return }
        if title.signedOut != true { try preserveReports(title) }
        try deleteVideo(title)
        var remaining = shelf
        try remaining.remove(id)
        shelf = remaining
        clearHistory(title)
        if !streaming.contains(id) { retireViewing(id) }
        acknowledged[id] = nil
        removeDownloadDetails(id)
    }

    private func clearHistory(_ title: OfflineTitle) {
        if let file = receipt(for: title) { try? FileManager.default.removeItem(at: file) }
        if let folder = cookieFolder(title) {
            pendingWrites = pendingWrites.filter { $0.key.deletingLastPathComponent().path != folder.path }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func clearDetails(_ id: String) throws {
        for file in [localFile("art", id, "jpg"), localFile("captions", id, "vtt")] {
            guard let file else { throw CocoaError(.fileWriteInvalidFileName) }
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile {}
        }
    }

    private func removeDownloadDetails(_ id: String) {
        try? clearDetails(id)
        problems[id] = nil
    }

	// Revoke lookups before awaiting removal.
	func invalidatePreparations() {
		downloadGeneration += 1
		preparing.removeAll()
		storagePrompt = nil
		restarting.removeAll()
		automaticProblems.removeAll()
		problems.removeAll()
	}

    /// Signing out takes the household's downloads with it.
    func prepareSignOut() {
        invalidatePreparations()
        restarting.removeAll()
        defaults?.set(true, forKey: "pendingShelfSignOut")
        do {
            try shelf.markSignedOut()
            try clearResumeFolders(signingOut:true)
            try deleteIfPresent(outbox)
            try deleteIfPresent(retiredAcknowledgements)
            defaults?.removeObject(forKey: "pendingShelfSignOut")
        } catch {
            // In memory the old downloads are already inaccessible.
            // Retry the durable mark at launch before exposing any files.
        }
        storagePrompt = nil
        opening.removeAll()
        acknowledged.removeAll()
        invalidatePairingWork()
        pendingWrites.removeAll()
        pendingRetired.removeAll()
    }

    private func clearResumeFolders(signingOut:Bool = false) throws {
        let fm = FileManager.default
        guard (try? fm.destinationOfSymbolicLink(atPath:directory.path)) == nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        do {
            for name in try fm.contentsOfDirectory(atPath:directory.path) where name.hasPrefix("resume-") || (signingOut && name.hasPrefix("damaged-index-")) {
                try deleteIfPresent(directory.appending(path:name))
            }
        } catch CocoaError.fileReadNoSuchFile {}
    }

    // Never follow paths in an index we cannot decode. Keep pending watch
    // reports separate and leave system-managed packages to iOS.
    func resetDamagedDownloads() throws {
        let fm = FileManager.default
        let index = directory.appending(path:"offline.json")
        guard shelf.damaged, OfflineShelf(directory:directory).damaged,
              (try? fm.destinationOfSymbolicLink(atPath:directory.path)) == nil,
              (try? fm.destinationOfSymbolicLink(atPath:index.path)) == nil else {
            throw CocoaError(.fileReadUnknown)
        }
        try fm.copyItem(at:index,to:directory.appending(path:"damaged-index-"+UUID().uuidString))
        try clearResumeFolders()
        for folder in ["files","art","captions"] {
            try deleteIfPresent(directory.appending(path:folder))
        }
        try Data("[]".utf8).write(to:index,options:.atomic)
        shelf = OfflineShelf(directory:directory)
        if defaults?.bool(forKey:"pendingShelfSignOut") == true { prepareSignOut() }
        guard !shelf.unreadable, defaults?.bool(forKey:"pendingShelfSignOut") != true else {
            throw CocoaError(.fileWriteUnknown)
        }
        recoverPositions()
        attachPendingSessions()
        problems.removeAll()
    }

    func removeAll() async {
        prepareSignOut()
        await finishSignOut()
    }

    func finishSignOut() async {
        for title in shelf.titles where title.signedOut == true {
            if shelf.title(title.id)?.signedOut == true { await remove(title.id) }
        }
    }

    // Only the latest viewing of this exact copy may schedule or confirm removal.
    @ObservationIgnored private var cookieOwners: [UUID: Data] = [:]
    @ObservationIgnored private var owners: [UUID: Data] = [:]
    @ObservationIgnored private var viewings: [String: UUID] = [:]
    @ObservationIgnored private var activePlayback: Set<String> = []
    @ObservationIgnored private var reports: [String: (UUID, Task<Bool, Never>)] = [:]

    @ObservationIgnored private var selectedPairing: Data?

    @ObservationIgnored var pairingWillChange: (() -> Void)?

    func selectPairing(_ client: ChurnClient?) {
        let next = client.flatMap(pairing)
        guard next != selectedPairing else { return }
        pairingWillChange?()
        selectedPairing = next
        invalidatePairingWork()
    }

    private func invalidatePairingWork() {
        playbackWarning = nil
        downloadGeneration += 1
        deferredSync.removeAll()
        legacyStops.removeAll()
        streaming.removeAll()
        streamAttempts.removeAll()
        cookieOwners.removeAll()
        owners.removeAll()
        viewings.removeAll()
        activePlayback.removeAll()
        preparing.removeAll()
        preparationSeeds.removeAll()
        for (_, task) in reports.values { task.cancel() }
        reports.removeAll()
    }

    private func pairing(_ client: ChurnClient) -> Data? {
        guard let token = client.token, !token.isEmpty else { return nil }
        return Data(SHA256.hash(data: Data((client.baseURL.absoluteString + "\0" + token).utf8)))
    }

    #if os(iOS)
    @ObservationIgnored var playbackQuality: @Sendable () -> PlaybackQuality = { NetworkWatch.shared.quality }
    @ObservationIgnored var onlineForPlayback: @Sendable () -> Bool = { NetworkWatch.shared.isOnline }
    #endif
    @ObservationIgnored private var streamAttempts: [String: UUID] = [:]
    @ObservationIgnored private var streaming: Set<String> = []
    func ownsPosition(_ title: OfflineTitle, client: ChurnClient?) -> Bool {
        if let client {
            guard let owner = pairing(client) else { return false }
            return title.positionPairing == owner
        }
        return title.positionPairing?.isEmpty ?? true
    }

    private struct CookieResume: Codable {
        let id: UUID
        let owner: Data
        let ticks: Int
        var report: PlaybackReport?
        var synchronized = false
        var supersedes: UUID?
    }

    private func cookieFolder(_ title: OfflineTitle) -> URL? {
        if let id = title.downloadID { return directory.appending(path: "resume-" + id.uuidString) }
        guard let path = title.path else { return nil }
        let copy = [title.id, path, String(title.addedAt.timeIntervalSinceReferenceDate.bitPattern)].joined(separator: "\0")
        let digest = SHA256.hash(data: Data(copy.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "resume-legacy-" + digest)
    }

    private func cookieFile(_ title: OfflineTitle, owner: Data) -> URL? {
        cookieFolder(title)?.appending(path: owner.map { String(format: "%02x", $0) }.joined())
    }

    @ObservationIgnored var sessionCookie: (ChurnClient) -> HTTPCookie? = { $0.automaticSessionCookie }

    private func cookieOwner(_ client: ChurnClient?) -> Data? {
        guard let client else { return nil }
        return cookieOwner(client, cookie: sessionCookie(client))
    }

    private func cookieOwner(_ client: ChurnClient, cookie: HTTPCookie?) -> Data? {
        guard selectedPairing == nil, let cookie else { return nil }
        return Data(SHA256.hash(data: Data((client.baseURL.absoluteString + "\0" + cookie.value).utf8)))
    }


    private func resumeOwner(_ client: ChurnClient?) -> Data? {
        guard defaults?.bool(forKey: "pendingShelfSignOut") != true else { return nil }
        return reportingOwner(client, cookie: client.flatMap(sessionCookie))
    }

    private func reportingOwner(_ client: ChurnClient?, cookie: HTTPCookie?) -> Data? {
        guard let client else { return Data("device".utf8) }
        guard let owner = pairing(client) else { return cookieOwner(client, cookie: cookie) }
        guard selectedPairing == nil || selectedPairing == owner else { return nil }
        return Data(SHA256.hash(data: Data("paired".utf8) + owner))
    }

    @ObservationIgnored private var pendingWrites: [URL: CookieResume] = [:]

    private func safeResume(_ file: URL) -> Bool {
        let parent = file.deletingLastPathComponent()
        let manager = FileManager.default
        return parent.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path &&
            parent.lastPathComponent.hasPrefix("resume-") &&
            (try? manager.destinationOfSymbolicLink(atPath: parent.path)) == nil &&
            (try? manager.destinationOfSymbolicLink(atPath: file.path)) == nil
    }

    private func writeResume(_ record: CookieResume, to file: URL) throws {
        guard safeResume(file) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
        pendingWrites[file] = nil
    }

    private func savedResume(_ file: URL) -> CookieResume? {
        guard safeResume(file) else { return nil }
        if let pending = pendingWrites[file] { return pending }
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let record = try? JSONDecoder().decode(CookieResume.self, from: data),
              !shelf.titles.contains(where: { $0.supersededResumes?.contains(record.id) == true }) else { return nil }
        return record
    }

    private func confirmResume(_ file: URL, owner: Data, id: UUID) {
        guard var saved = savedResume(file), saved.owner == owner, saved.id == id else { return }
        saved.synchronized = true
        do { try writeResume(saved, to: file) }
        catch { pendingWrites[file] = saved }
    }

    @discardableResult func syncLocalPositions(_ client: ChurnClient) async -> Bool {
        let pinned = sessionCookie(client)
        guard !shelf.unreadable, defaults?.bool(forKey: "pendingShelfSignOut") != true,
              let owner = reportingOwner(client, cookie: pinned) else { return true }
        let generation = downloadGeneration
        for (file, record) in pendingWrites where record.owner == owner { try? writeResume(record, to: file) }
        guard await syncRetired(client, owner: owner, generation: generation, pinned: pinned) else { return false }
        var authorized = true
        guard generation == downloadGeneration, resumeOwner(client) == owner else { return true }
        for title in shelf.titles where title.signedOut != true {
            guard let file = cookieFile(title, owner: owner),
                  let saved = savedResume(file), saved.owner == owner, !saved.synchronized,
                  let report = saved.report else { continue }
            _ = await ordered(title.id) { [self] in
                guard generation == downloadGeneration, sameCopy(title), owner == resumeOwner(client),
                      !activePlayback.contains(title.id), opening[title.id] == nil,
                      pendingWrites[file] == nil, let current = savedResume(file), current.id == saved.id, !current.synchronized else { return false }
                do { try await client.report(itemId: title.id, .stop, report, viewing: saved.id, expectedCookie: pinned) }
                catch ChurnError.http(401,_,_) { authorized = false; return false }
                catch { return false }
                guard generation == downloadGeneration, sameCopy(title) else { return false }
                confirmResume(file, owner: owner, id: saved.id)
                return true
            }
            if !authorized { return false }
        }
        return true
    }

    func hasUnsentPosition(_ id: String, client: ChurnClient?) -> Bool {
        if retiredPosition(id, client: client) != nil { return true }
        guard let title = title(id) else { return false }
        if title.unsent { return true }
        guard let owner = resumeOwner(client), let file = cookieFile(title, owner: owner) else { return false }
        return savedResume(file)?.synchronized == false
    }

    func localResume(_ title: OfflineTitle, client: ChurnClient?, server: Int? = nil) -> Int? {
        if let owner = resumeOwner(client), let file = cookieFile(title, owner: owner),
           let saved = savedResume(file), saved.owner == owner {
            return saved.synchronized ? (server ?? saved.ticks) : saved.ticks
        }
        guard client == nil else { return nil }
        return title.localResumeTicks
    }

    private func protectedPosition(_ id: String, owner: Data?) -> Bool {
        guard let current = shelf.title(id), current.unsent, let original = current.positionPairing else { return false }
        return !original.isEmpty && original != owner
    }

    @ObservationIgnored private var legacyStops: [String: OfflineTitle] = [:]
    @ObservationIgnored private var deferredSync: [String: (OfflineTitle, ChurnClient, Int)] = [:]
    @ObservationIgnored private var acknowledged: [String: OfflineTitle] = [:]
    private struct Opening {
        let key: UUID
        let client: ChurnClient?
        let cookie: Data?
        let pairing: Data?
    }

    @ObservationIgnored private var opening: [String: Opening] = [:]

    func openingChangedAccount(_ id: String, key: UUID) -> Bool {
        opening[id]?.key == key && !isOpening(id, key: key)
    }

    func isOpening(_ id: String, key: UUID) -> Bool {
        guard let pending = opening[id], pending.key == key else { return false }
        guard pending.pairing == selectedPairing else { return false }
        if let client = pending.client, let bearer = pairing(client), let selectedPairing {
            return bearer == selectedPairing
        }
        return pending.cookie == cookieOwner(pending.client)
    }

    func openingDownload(_ id: String, key: UUID, client: ChurnClient? = nil) {
        opening[id] = Opening(key: key, client: client, cookie: cookieOwner(client), pairing: selectedPairing)
    }

    @discardableResult
    func finishedOpening(_ id: String, key: UUID) -> Task<Void, Never>? {
        guard opening[id]?.key == key else { return nil }
        opening[id] = nil
        return resolveDeferredWork(id)
    }

    @discardableResult
    private func resolveDeferredWork(_ id: String) -> Task<Void, Never>? {
        guard opening[id] == nil, !activePlayback.contains(id) else { return nil }
        let retry = deferredSync.removeValue(forKey: id)
        if let old = legacyStops.removeValue(forKey: id), shelf.title(id) == old {
            _ = applyLegacyStop(old)
            return nil
        }
        if let accepted = acknowledged.removeValue(forKey: id), shelf.title(id) == accepted {
            applyAcknowledgement(accepted)
        } else if let (title, client, generation) = retry {
            return Task {
                guard generation == downloadGeneration else { return }
                _ = await syncPosition(title, client: client)
            }
        }
        return nil
    }

    @discardableResult
    func beginViewing(_ id: String, key: UUID = UUID(), stream: Bool = false, client: ChurnClient? = nil) -> UUID {
        // Cancel a replacement being prepared, never the current copy’s side files.
        if let copy = shelf.title(id), copy.isReady, copy.downloadID != preparing[id] { preparing[id] = nil }
        retireViewing(id)
        if stream {
            streaming.insert(id)
            streamAttempts[id] = shelf.title(id)?.downloadID ?? preparing[id]
        }
        viewings[id] = key
        owners[key] = client.flatMap(pairing)
        if let client, client.token == nil { cookieOwners[key] = cookieOwner(client) ?? Data() }
        activePlayback.insert(id)
        return key
    }

    private func retireViewing(_ id: String) {
        streaming.remove(id)
        streamAttempts[id] = nil
        if let old = viewings.removeValue(forKey: id) {
            owners[old] = nil
            cookieOwners[old] = nil
        }
        activePlayback.remove(id)
    }

    private func matches(_ title: OfflineTitle, viewing: UUID) -> Bool {
        guard viewings[title.id] == viewing else { return false }
        if let attempt = streamAttempts[title.id], title.downloadID == attempt,
           shelf.title(title.id)?.downloadID == attempt, shelf.title(title.id)?.signedOut != true { return true }
        return sameCopy(title)
    }

    func sameCopy(_ title: OfflineTitle) -> Bool {
        guard let copy = shelf.title(title.id) else { return false }
        return copy.signedOut != true && copy.isReady && copy.downloadID == title.downloadID &&
            copy.addedAt == title.addedAt && copy.path == title.path
    }

    func finishEpisode(_ title: OfflineTitle, viewing: UUID, ticks: Int, client: ChurnClient, awaitingClose: Bool = false) {
        guard title.isEpisode, ticks > 0, matches(title, viewing: viewing), let owner = pairing(client) else { return }
        guard selectedPairing == nil || selectedPairing == owner,
              owners[viewing] == nil || owners[viewing] == owner, !protectedPosition(title.id, owner: owner) else { return }
        let previous = shelf.title(title.id).flatMap { receipt(for: $0) }
        let supersedes = resumeOwner(client).flatMap { retiredStop(title.id, $0, includingSource: true)?.resume.id }
        let side = resumeOwner(client).flatMap { cookieFile(title, owner: $0) }.flatMap(savedResume)?.id
        var completed = shelf
        do {
            try completed.update(title.id) {
                $0.positionTicks = ticks
                $0.pendingStop = nil
                $0.unsent = true
                $0.positionPairing = owner
                $0.finishedViewing = viewing
                if let supersedes { $0.supersededStop = supersedes }
                if let side { $0.supersededResumes = ($0.supersededResumes ?? []).union([side]) }
            }
        } catch {
            // Keep the file and let the normal stop path report this viewing.
            return
        }
        shelf = completed
        if let previous, previous != shelf.title(title.id).flatMap({ receipt(for: $0) }) {
            try? FileManager.default.removeItem(at: previous)
        }
        if !awaitingClose { activePlayback.remove(title.id) }
    }

    func reportTicket(_ id: String) -> UUID? { reports[id]?.0 }

    // A late progress request must never arrive after the final stop.
    private func ordered(_ id: String, send: @escaping @MainActor () async -> Bool) async -> Bool {
        let previous = reports[id]?.1
        let key = UUID()
        let task = Task {
            _ = await previous?.value
            guard !Task.isCancelled else { return false }
            return await send()
        }
        reports[id] = (key, task)
        let sent = await task.value
        if reports[id]?.0 == key { reports[id] = nil }
        return sent
    }

    private func canReport(_ title: OfflineTitle, viewing: UUID) -> Bool {
        // Commentary is a separate stream. Its session outlives the saved
        // file, but only the original download can receive local writes.
        matches(title, viewing: viewing) || (viewings[title.id] == viewing && streaming.contains(title.id))
    }

    func reportStream(_ id: String, viewing: UUID, kind: PlaybackReport.Kind, report: PlaybackReport, client: ChurnClient,
                      online: Bool = true, outlivedCopy: Bool = false,
                      replayFailed: @MainActor () -> Void = {}) async {
        if !outlivedCopy, let attempt = streamAttempts[id], let copy = title(id),
           copy.downloadID == attempt, copy.isReady || (client.token != nil && kind != .start) {
            await reportPlayback(copy, viewing: viewing, kind: kind, report: report, client: client, online: online, replayFailed: replayFailed)
            return
        }
        // A preceding commentary stop can still be in flight after the file is gone.
        guard viewings[id] == viewing, activePlayback.contains(id) else { return }
        if kind == .stop { activePlayback.remove(id) }
        defer {
            if kind == .stop, viewings[id] == viewing {
                retireViewing(id)
                resolveDeferredWork(id)
            }
        }
        let generation = downloadGeneration
        let identity = cookieOwners[viewing]
        let pinned = sessionCookie(client)
        guard let owner = reportingOwner(client, cookie: pinned),
              client.token != nil || identity == owner else { return }
        // Publish synchronously. A newer viewing can supersede this stop
        // while the network waits for earlier requests in the same session.
        let file = retiredFile(id, owner)
        var saved: Data?
        // ItemSession waits for movement before starting a replay of a pending stop.
        let replay = kind == .start && retiredStop(id, owner) != nil
        if kind != .start || replay, defaults?.bool(forKey: "pendingShelfSignOut") != true,
           kind == .stop || outlivedCopy || streamAttempts[id] != nil || pendingRetired[file] != nil || FileManager.default.fileExists(atPath: file.path) {
            let resume = CookieResume(id: viewing, owner: owner, ticks: report.positionTicks, report: stopped(report))
            do { saved = try retire(id, resume) }
            catch {
                // Keep the durable stop until the replacement commits.
                let canSend = online && kind == .stop && !shelf.unreadable && safeOutbox &&
                    !FileManager.default.fileExists(atPath:file.path) && shelf.title(id) == nil
                // A rejected replay has not started. Keep the previous
                // viewing in memory as well as on disk.
                if kind != .start { pendingRetired[file] = RetiredStop(item:id, resume:resume) }
                problems[id] = OfflineStorage.failureMessage(error)
                if !canSend { replayFailed(); return }
            }
        }
        let sent = await ordered(id) { [self] in
            guard generation == downloadGeneration, owner == reportingOwner(client, cookie: sessionCookie(client)) else { return false }
            if kind != .stop, let saved, (try? Data(contentsOf: file)) != saved {
                // Progress or stop can already have persisted a more recent
                // position for the very same stream while start was queued.
                guard kind == .start, retiredStop(id,owner)?.resume.id == viewing || shelf.title(id)?.supersededStop == viewing else { return false }
            }
            guard kind != .progress || (viewings[id] == viewing && activePlayback.contains(id)) else { return true }
            guard online, (try? await client.report(itemId: id, kind, report, viewing: kind == .stop ? viewing : nil,
                                            expectedCookie: pinned)) != nil else { return false }
            if kind == .stop, pendingRetired[file]?.resume.id == viewing {
                pendingRetired[file] = nil
            }
            if kind == .stop, let saved, generation == downloadGeneration, (try? Data(contentsOf: file)) == saved,
               let stop = try? JSONDecoder().decode(RetiredStop.self, from: saved) {
                if shelf.unreadable {
                    var confirmed = stop.resume
                    confirmed.synchronized = true
                    return (try? retire(id,confirmed)) != nil
                }
                return acknowledgeRetired(stop, file: file, client: client)
            }
            return true
        }
        if !sent, kind == .stop, saved == nil, pendingRetired[file]?.resume.id == viewing {
            replayFailed()
        }
    }

    private func stopped(_ report: PlaybackReport) -> PlaybackReport {
        PlaybackReport(positionTicks: report.positionTicks, playSessionId: report.playSessionId,
                       mediaSourceId: report.mediaSourceId, isPaused: true,
                       playbackMethod: report.playbackMethod)
    }

    func reportPlayback(_ title: OfflineTitle, viewing: UUID, kind: PlaybackReport.Kind,
                        report: PlaybackReport, client: ChurnClient?, online: Bool = true,
                        replayFailed: @MainActor () -> Void = {}) async {
        defer {
            if kind == .stop, viewings[title.id] == viewing {
                retireViewing(title.id)
                resolveDeferredWork(title.id)
            }
        }
        guard canReport(title, viewing: viewing) else { return }
        if let client, pairing(client) == nil, owners[viewing] != nil { return }
        if let owner = client.flatMap(pairing) {
            guard selectedPairing == nil || selectedPairing == owner,
                  owners[viewing] == nil || owners[viewing] == owner else { return }
            owners[viewing] = owner
        }
        // Only an actual replay start can replace a pending completion.
        // Only unsent cookie positions override the server for this same session.
        let cookieOnly = client.map { pairing($0) == nil } ?? false
        let pinned = client.flatMap(sessionCookie)
        let identity = defaults?.bool(forKey: "pendingShelfSignOut") == true ? nil : reportingOwner(client, cookie: pinned)
        if cookieOnly {
            guard let identity else {
                playbackWarning = String(localized:"Churn couldn’t save your position. Sign in again to save watch history.")
                return
            }
            if let original = cookieOwners[viewing], original != identity { return }
        }
        // Commentary continues as a stream after the saved copy disappears.
        if !matches(title, viewing: viewing), let client {
            await reportStream(title.id, viewing: viewing, kind: kind, report: report, client: client, online: online, outlivedCopy: true, replayFailed: replayFailed)
            return
        }
        let preserve = cookieOnly || protectedPosition(title.id, owner: owners[viewing])
        let cookiePosition = UUID()
        if preserve, client != nil || report.positionTicks > 0, activePlayback.contains(title.id), matches(title, viewing: viewing),
           let owner = identity, let file = cookieFile(title, owner: owner) {
            let record = CookieResume(id: cookiePosition, owner: owner, ticks: report.positionTicks, report: client == nil ? nil : stopped(report), synchronized: client == nil,
                                      supersedes: retiredStop(title.id, owner, includingSource: true)?.resume.id)
            do {
                try writeResume(record, to: file)
                discardRetired(title.id,owner:owner)
            }
            catch {
                pendingWrites[file] = record
                problems[title.id] = OfflineStorage.failureMessage(error)
                replayFailed()
                return
            }
        }
        let replay = !preserve && kind == .start && activePlayback.contains(title.id) && shelf.title(title.id)?.finishedViewing != nil
        // A very short replay can finish before its first progress sample.
        // Its completion is already durable. Report the start without replacing it.
        if kind == .start, shelf.title(title.id)?.finishedViewing == viewing, matches(title, viewing: viewing) {
            guard online, let client, pairing(client) == owners[viewing] else { return }
            let generation = downloadGeneration
            _ = await ordered(title.id) { [self] in
                guard generation == downloadGeneration, matches(title, viewing: viewing) else { return false }
                return (try? await client.report(itemId: title.id, .start, report)) != nil
            }
            return
        }
        if !preserve, !replay, let current = shelf.title(title.id), let finished = current.finishedViewing, matches(title, viewing: viewing) {
            if kind == .stop {
                activePlayback.remove(title.id)
                if finished == viewing, online, let client { _ = await syncPosition(current, client: client) }
            }
            return
        }
        guard activePlayback.contains(title.id) else { return }
        if kind == .stop { activePlayback.remove(title.id) }
        // Save before waiting on an earlier request, even if the network seems up.
        // A replay start is emitted only after the player has moved.
        let position = UUID()
        var storageFailure: Error?
        if !preserve, matches(title, viewing: viewing) {
            // Empty data marks an unknown pairing, distinct from legacy shelf rows.
            let owner = owners[viewing] ?? Data()
            let oldReceipt = shelf.title(title.id).flatMap { receipt(for: $0) }
            let supersedes = identity.flatMap { retiredStop(title.id, $0, includingSource: true)?.resume.id }
            let side = identity.flatMap { cookieFile(title, owner: $0) }.flatMap(savedResume)?.id
            var updated = shelf
            do {
                try updated.update(title.id) {
                    if $0.positionPairing?.isEmpty != false, $0.positionTicks > 0, !owner.isEmpty {
                        $0.localResumeTicks = $0.positionTicks
                    }
                    if owner.isEmpty { $0.localResumeTicks = nil }
                    $0.finishedViewing = nil
                    $0.positionTicks = report.positionTicks
                    $0.positionPairing = owner
                    $0.positionID = position
                    if let supersedes { $0.supersededStop = supersedes }
                    if let side { $0.supersededResumes = ($0.supersededResumes ?? []).union([side]) }
                    $0.pendingStop = stopped(report)
                    $0.unsent = true
                }
                shelf = updated
                if let owner = identity, let file = cookieFile(title, owner: owner) {
                    pendingWrites[file] = nil
                    discardRetired(title.id,owner:owner)
                    if safeResume(file) { try? FileManager.default.removeItem(at: file) }
                }
                if let oldReceipt { try? FileManager.default.removeItem(at: oldReceipt) }
            } catch {
                // The persisted completion still permits removal. Do not let
                // the replay continue or publish a start that cannot survive relaunch.
                if replay {
                    retireViewing(title.id)
                    resolveDeferredWork(title.id)
                    replayFailed()
                    return
                }
                // Playback can continue online unless a previously saved
                // stop could overwrite its newer position after a relaunch.
                storageFailure = error
                let safeToSend = supersedes == nil && side == nil && !shelf.persistedUnsent.contains { $0.id == title.id }
                shelf = updated
                if !safeToSend || !online || client == nil {
                    problems[title.id] = OfflineStorage.failureMessage(error)
                    if let current = shelf.title(title.id), let identity,
                       let previous = shelf.persistedUnsent.first(where: { $0.id == title.id }),
                       let key = previous.positionID, previous.positionPairing == current.positionPairing {
                        let stop = CookieResume(id: position, owner: identity, ticks: report.positionTicks, report: stopped(report))
                        do {
                            guard safeOutbox else { throw CocoaError(.fileWriteInvalidFileName) }
                            try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
                            try JSONEncoder().encode(stop).write(to: recoveryFile(key), options: .atomic)
                        } catch { problems[title.id] = OfflineStorage.failureMessage(error) }
                    }
                    replayFailed()
                    return
                }
            }
        }
        guard online, let client, pairing(client) == owners[viewing] else { return }
        // A cookie-only session can report its own live viewing. It cannot
        // acknowledge any paired stop or removal.
        if client.token == nil, selectedPairing != nil { return }
        let stream = streaming.contains(title.id)
        let generation = downloadGeneration
        let delivered = await ordered(title.id) { [self] in
            // A replay can supersede the viewing while its terminal request
            // waits. Close that session in order, without changing the replay.
            guard generation == downloadGeneration else { return false }
            if cookieOnly, cookieOwner(client) != identity { return false }
            if kind == .stop || kind == .start {
                guard stream || sameCopy(title) else { return true }
            } else {
                guard canReport(title, viewing: viewing),
                      shelf.title(title.id)?.finishedViewing != viewing else { return true }
            }
            let key = kind == .stop ? (preserve ? cookiePosition : position) : nil
            guard (try? await client.report(itemId: title.id, kind, report, viewing: key, expectedCookie: pinned)) != nil else { return false }
            if preserve, generation == downloadGeneration, let owner = identity, let file = cookieFile(title, owner: owner) {
                confirmResume(file, owner: owner, id: cookiePosition)
            }
            if matches(title, viewing: viewing), let current = shelf.title(title.id),
               current.positionID == position, current.finishedViewing == nil {
                applyAcknowledgement(current)
            }
            return true
        }
        if !delivered, let storageFailure, generation == downloadGeneration,
           shelf.title(title.id)?.positionID == position {
            problems[title.id] = OfflineStorage.failureMessage(storageFailure)
            replayFailed()
        }
    }

    func syncPosition(_ title: OfflineTitle, client: ChurnClient, continueOnStorageError: Bool = false) async -> Bool {
        guard selectedPairing == nil || selectedPairing == pairing(client) else { return false }
        guard !activePlayback.contains(title.id) else { return true }
        let generation = downloadGeneration
        return await ordered(title.id) { [self] in
            guard generation == downloadGeneration else { return false }
            return await sendPosition(title, client: client, generation: generation, continueOnStorageError: continueOnStorageError)
        }
    }

    private func sendPosition(_ title: OfflineTitle, client: ChurnClient, generation: Int, continueOnStorageError: Bool) async -> Bool {
        // Refresh converts an unsent position to a stop only after playback closes.
        guard !activePlayback.contains(title.id), title.unsent, shelf.title(title.id) == title else { return true }
        // An older shelf has no trustworthy indication of who watched.
        // Keep its resume point local until an actual new viewing replaces it.
        guard let owner = title.positionPairing, owner == pairing(client) else { return true }
        if acknowledged[title.id] == title {
            resolveDeferredWork(title.id)
            return true
        }
        if hasReceipt(title) {
            if opening[title.id] == nil { applyAcknowledgement(title) }
            else { acknowledged[title.id] = title }
            return true
        }
        if opening[title.id] != nil {
            deferredSync[title.id] = (title, client, generation)
            return true
        }
        // An earlier write may have failed. Never deliver a newer position
        // while an older one could return after the next launch.
        if !shelf.persistedUnsent.contains(title) {
            do { try shelf.save() } catch { return continueOnStorageError }
        }
        // Reserve and flush the byte before issuing the stop. Keep its file
        // open across the request, including if the directory becomes unavailable.
        let reservation: FileHandle?
        do { reservation = try reserveReceipt(title) } catch { return continueOnStorageError }
        defer { try? reservation?.close() }
        do {
            if let viewing = title.finishedViewing {
                try await client.complete(itemId: title.id, viewing: viewing, report: title.stopReport)
            } else {
                try await client.report(itemId: title.id, .stop, title.pendingStop ?? title.stopReport, viewing: title.positionID)
            }
        } catch let ChurnError.http(status, _, _) {
            if let viewing = title.finishedViewing, status == 404 || status == 405,
               generation == downloadGeneration, shelf.title(title.id) == title,
               opening[title.id] == nil, !activePlayback.contains(title.id) {
                // Older servers can record progress but cannot authorize cleanup.
                do { try await client.report(itemId: title.id, .stop, title.stopReport, viewing: viewing) }
                catch ChurnError.http(401,_,_) { return false }
                catch { return continueOnStorageError }
                guard generation == downloadGeneration, shelf.title(title.id) == title else { return true }
                if opening[title.id] != nil || activePlayback.contains(title.id) {
                    legacyStops[title.id] = title
                    return true
                }
                return applyLegacyStop(title) || continueOnStorageError
            }
            // A rejected episode or unsupported endpoint must not starve
            // ordinary stops. Authentication failures affect the entire queue.
            return status != 401 && continueOnStorageError
        } catch { return false }
        guard generation == downloadGeneration else { return false }
        guard shelf.title(title.id) == title else { return true }
        if let reservation {
            do {
                try reservation.write(contentsOf: Data([1]))
                try reservation.synchronize()
            } catch {
                acknowledged[title.id] = title
                return true
            }
        }
        acknowledged[title.id] = title
        resolveDeferredWork(title.id)
        return true
    }

    private func applyLegacyStop(_ title: OfflineTitle) -> Bool {
        var updated = shelf
        do {
            try updated.update(title.id) {
                $0.finishedViewing = nil
                $0.unsent = false
                $0.positionTicks = 0
                $0.pendingStop = nil
            }
        } catch { return false }
        shelf = updated
        if let file = receipt(for: title) { try? FileManager.default.removeItem(at: file) }
        return true
    }

    private func receipt(for title: OfflineTitle) -> URL? {
        (title.finishedViewing ?? title.positionID).map { directory.appending(path: "ack-" + $0.uuidString) }
    }

    private func regularReceipt(_ file: URL) -> Bool {
        let manager = FileManager.default
        let parent = file.deletingLastPathComponent()
        guard (try? manager.destinationOfSymbolicLink(atPath:parent.path)) == nil,
              (try? manager.destinationOfSymbolicLink(atPath:file.path)) == nil,
              (try? manager.attributesOfItem(atPath:file.path)[.type] as? FileAttributeType) == .typeRegular else { return false }
        return (try? Data(contentsOf:file)) == Data([1])
    }

    private func hasReceipt(_ title: OfflineTitle) -> Bool {
        guard let file = receipt(for: title) else { return false }
        return regularReceipt(file)
    }

    private func reserveReceipt(_ title: OfflineTitle) throws -> FileHandle? {
        guard let file = receipt(for: title) else { return nil }
        // A reservation alone never authorizes removal.
        // Always recreate a pending reservation. Even an interrupted prepare
        // can safely retry with the same persistent viewing identity.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath:file.path)) != nil {
            try FileManager.default.removeItem(at:file)
        }
        if let existing = try? Data(contentsOf: file), !existing.isEmpty, existing != Data([0]) {
            let quarantine = directory.appending(path:"damaged-receipt-" + UUID().uuidString)
            try FileManager.default.moveItem(at:file,to:quarantine)
        }
        try Data([0]).write(to: file, options: .atomic)
        let handle = try FileHandle(forWritingTo: file)
        try handle.synchronize()
        return handle
    }

    // Recover only the exact shelf revision superseded by a failed write.
    // A later successful save changes its UUID and invalidates this record.
    private func recoveryFile(_ position: UUID) -> URL {
        outbox.appending(path: "recover-" + position.uuidString)
    }

    private func recoverPositions() {
        guard !shelf.unreadable, safeOutbox else { return }
        for title in shelf.unsent {
            guard let key = title.positionID, title.finishedViewing == nil,
                  let pairing = title.positionPairing, !pairing.isEmpty,
                  let data = try? Data(contentsOf: recoveryFile(key)),
                  let stop = try? JSONDecoder().decode(CookieResume.self, from: data),
                  stop.owner == Data(SHA256.hash(data: Data("paired".utf8) + pairing)) else { continue }
            // update retains the new in-memory value if the disk is still full.
            try? shelf.update(title.id) {
                $0.positionID = stop.id
                $0.positionTicks = stop.ticks
                $0.pendingStop = stop.report
            }
        }
        // Streaming can continue while the index is inaccessible. A stop
        // from that interval supersedes the recovered viewer's older copy.
        for file in (try? FileManager.default.contentsOfDirectory(at:outbox,includingPropertiesForKeys:nil)) ?? [] {
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath:file.path)) == nil,
                  let data = try? Data(contentsOf:file),
                  let stop = try? JSONDecoder().decode(RetiredStop.self,from:data), stop.unindexed == true,
                  file.path == retiredFile(stop.item,stop.resume.owner).path else { continue }
            let resume = stop.resume
            guard let copy = title(stop.item) else {
                if resume.synchronized { try? FileManager.default.removeItem(at:file) }
                continue
            }
            guard !stillOnShelf(stop), replacement(for:stop) == nil else { continue }
            do {
                if let token = copy.positionPairing, resume.owner == Data(SHA256.hash(data:Data("paired".utf8)+token)) {
                    try shelf.update(copy.id) {
                        $0.finishedViewing = nil
                        $0.positionID = resume.id
                        $0.positionTicks = resume.ticks
                        $0.unsent = !resume.synchronized
                        $0.pendingStop = resume.synchronized ? nil : resume.report
                        $0.supersededStop = resume.id
                    }
                } else if let side = cookieFile(copy,owner:resume.owner) {
                    do { try writeResume(resume,to:side) }
                    catch { pendingWrites[side] = resume; continue }
                } else { continue }
                try FileManager.default.removeItem(at:file)
            } catch { problems[copy.id] = OfflineStorage.failureMessage(error) }
        }
        let needed = Set(shelf.persistedUnsent.compactMap { $0.positionID.map { recoveryFile($0).lastPathComponent } })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: outbox.path)) ?? []
            where name.hasPrefix("recover-") && !needed.contains(name) {
            try? FileManager.default.removeItem(at: outbox.appending(path: name))
        }
    }

    private struct RetiredStop: Codable {
        let item: String
        let resume: CookieResume
        var completed: Bool?
        var unindexed: Bool?
        var source: String?
    }

    // An outbox copy made before removal is redundant while the original
    // download is still on the shelf, even if its viewing has since changed.
    private var retiredAcknowledgements: URL { directory.appending(path: "stop-receipts") }

    private func acknowledgement(_ stop: RetiredStop) -> URL {
        retiredAcknowledgements.appending(path: stop.resume.id.uuidString)
    }

    private func stillOnShelf(_ stop: RetiredStop) -> Bool {
        guard let current = shelf.title(stop.item) else { return false }
        if current.supersededStop == stop.resume.id { return true }
        guard let source = stop.source else { return false }
        return source == cookieFolder(current)?.lastPathComponent
    }

    @ObservationIgnored private var pendingRetired: [URL: RetiredStop] = [:]

    private var outbox: URL { directory.appending(path: "pending-stops") }
    private var safeOutbox: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath:outbox.path)) == nil
    }
    private func discardRetired(_ item: String, owner: Data) {
        let file = retiredFile(item,owner)
        pendingRetired[file] = nil
        if safeOutbox { try? FileManager.default.removeItem(at:file) }
    }

    private func retiredStop(_ id: String, _ owner: Data, includingSource: Bool = false) -> RetiredStop? {
        if let pending = pendingRetired[retiredFile(id,owner)] { return pending }
        guard safeOutbox, let data = try? Data(contentsOf: retiredFile(id,owner)),
              let stop = try? JSONDecoder().decode(RetiredStop.self, from: data),
              stop.item == id, stop.resume.owner == owner, includingSource || !stillOnShelf(stop),
              !regularReceipt(acknowledgement(stop)) else { return nil }
        return stop
    }

    private func replacement(for stop: RetiredStop) -> URL? {
        let owner = stop.resume.owner
        guard let copy = title(stop.item), let file = cookieFile(copy, owner: owner),
              let saved = savedResume(file), saved.owner == owner, saved.supersedes == stop.resume.id else { return nil }
        return file
    }

    func retiredPosition(_ id: String, client: ChurnClient?) -> Int? {
        guard !shelf.unreadable, let client, let owner = resumeOwner(client),
              let stop = retiredStop(id, owner), replacement(for: stop) == nil else { return nil }
        return stop.completed == true ? 0 : stop.resume.ticks
    }

    private func retiredFile(_ item: String, _ owner: Data) -> URL {
        let key = SHA256.hash(data: owner + Data(item.utf8)).map { String(format: "%02x", $0) }.joined()
        return outbox.appending(path: key)
    }

    @discardableResult
    private func retire(_ item: String, _ resume: CookieResume, completed: Bool = false, source: OfflineTitle? = nil) throws -> Data {
        guard safeOutbox else { throw CocoaError(.fileWriteInvalidFileName) }
        let data = try JSONEncoder().encode(RetiredStop(item: item, resume: resume, completed: completed, unindexed:shelf.unreadable,
                                                       source: source.flatMap(cookieFolder)?.lastPathComponent))
        try FileManager.default.createDirectory(at: outbox, withIntermediateDirectories: true)
        let file = retiredFile(item, resume.owner)
        try data.write(to: file, options: .atomic)
        pendingRetired[file] = nil
        return data
    }

    // Keep each viewer's latest stop independently of an evicted or completed
    // video. Only the credential that wrote it can send it.
    private func markObsolete(_ obsolete: UUID?) throws {
        if let obsolete {
            // Supersession must outlive the row when the old file resisted deletion.
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath:retiredAcknowledgements.path)) == nil else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            try FileManager.default.createDirectory(at: retiredAcknowledgements, withIntermediateDirectories: true)
            try Data([1]).write(to: retiredAcknowledgements.appending(path: obsolete.uuidString), options: .atomic)
        }
    }

    private func preserveReports(_ title: OfflineTitle) throws {
        if hasReceipt(title) || acknowledged[title.id] == title { try invalidateDuplicate(title) }
        try markObsolete(title.supersededStop)
        if title.unsent, acknowledged[title.id] != title, !hasReceipt(title),
           let pairing = title.positionPairing, !pairing.isEmpty {
            let owner = Data(SHA256.hash(data: Data("paired".utf8) + pairing))
            let id = title.finishedViewing ?? title.positionID ?? UUID()
            try retire(title.id, CookieResume(id: id, owner: owner, ticks: title.positionTicks,
                                             report: title.pendingStop ?? title.stopReport), completed: title.finishedViewing != nil, source: title)
        }
        guard let folder = cookieFolder(title) else { return }
        let manager = FileManager.default
        guard (try? manager.destinationOfSymbolicLink(atPath:folder.path)) == nil else { return }
        for (file, record) in pendingWrites where file.deletingLastPathComponent().path == folder.path {
            try writeResume(record, to: file)
        }
        let files: [URL]
        do { files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return }
        for file in files where safeResume(file) && file.deletingLastPathComponent().path == folder.path {
            let record: CookieResume
            do { record = try JSONDecoder().decode(CookieResume.self, from: Data(contentsOf: file)) }
            catch is DecodingError {
                // Keep damaged bytes isolated until sign-out. A read error,
                // unlike malformed JSON, can still be temporary and must retry.
                let quarantine = outbox.appending(path:"quarantine")
                guard safeOutbox, (try? manager.destinationOfSymbolicLink(atPath:quarantine.path)) == nil else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
                try manager.createDirectory(at:quarantine, withIntermediateDirectories:true)
                try manager.moveItem(at:file, to:quarantine.appending(path:UUID().uuidString))
                continue
            }
            try markObsolete(record.supersedes)
            guard !record.synchronized, title.supersededResumes?.contains(record.id) != true else { continue }
            try retire(title.id, record, source: title)
        }
    }

    private func syncRetired(_ client: ChurnClient, owner: Data, generation: Int, pinned: HTTPCookie?) async -> Bool {
        var authorized = true
        let manager = FileManager.default
        for stop in pendingRetired.values where stop.resume.owner == owner {
            try? retire(stop.item, stop.resume)
        }
        guard safeOutbox, let files = try? manager.contentsOfDirectory(at: outbox, includingPropertiesForKeys: nil) else { return true }
        for file in files {
            guard safeOutbox, (try? manager.destinationOfSymbolicLink(atPath:file.path)) == nil, let data = try? Data(contentsOf: file),
                  let stop = try? JSONDecoder().decode(RetiredStop.self, from: data),
                  stop.resume.owner == owner, let report = stop.resume.report else { continue }
            let id = stop.item
            _ = await ordered(id) { [self] in
                guard safeOutbox, generation == downloadGeneration, resumeOwner(client) == owner, pendingRetired[file] == nil,
                      !activePlayback.contains(id), opening[id] == nil,
                      (try? Data(contentsOf: file)) == data else { return false }
                let receipt = acknowledgement(stop)
                if stop.resume.synchronized {
                    // Acknowledged while the index was unavailable.
                    // Never send it again, even if local cleanup failed.
                    return acknowledgeRetired(stop,file:file,client:client)
                }
                if regularReceipt(receipt) {
                    do {
                        try manager.removeItem(at: file)
                        try manager.removeItem(at: receipt)
                    } catch { return false }
                    return true
                }
                if stillOnShelf(stop) {
                    try? manager.removeItem(at: file)
                    return false
                }
                if let newer = replacement(for: stop) {
                    // Never send the old stop while its replacement is waiting on disk.
                    if pendingWrites[newer] == nil { try? manager.removeItem(at: file) }
                    return false
                }
                if let current = shelf.title(id),
                   current.positionID == stop.resume.id || current.finishedViewing == stop.resume.id ||
                   cookieFile(current, owner: owner).flatMap(savedResume)?.id == stop.resume.id {
                    // The replacement failed before retiring the original copy.
                    try? manager.removeItem(at: file)
                    return false
                }
                do {
                    if stop.completed == true {
                        guard client.token != nil else { return false }
                        do { try await client.complete(itemId: id, viewing: stop.resume.id, report: report) }
                        catch let ChurnError.http(status, _, _) where status == 404 || status == 405 {
                            guard generation == downloadGeneration, resumeOwner(client) == owner,
                                  (try? Data(contentsOf: file)) == data else { return false }
                            try await client.report(itemId: id, .stop, report, viewing: stop.resume.id)
                        }
                    } else {
                        try await client.report(itemId: id, .stop, report, viewing: stop.resume.id, expectedCookie: pinned)
                    }
                } catch ChurnError.http(401,_,_) { authorized = false; return false }
                catch { return false }
                guard generation == downloadGeneration, (try? Data(contentsOf: file)) == data else { return false }
                return acknowledgeRetired(stop, file: file, client: client)
            }
            if !authorized { return false }
        }
        return true
    }

    private func acknowledgeRetired(_ stop: RetiredStop, file: URL, client: ChurnClient) -> Bool {
        let id = stop.item, owner = stop.resume.owner
        guard resumeOwner(client) == owner, let report = stop.resume.report else { return false }
        // Opening might be abandoned without recording a new position.
        guard !activePlayback.contains(id), opening[id] == nil else { return false }
        // A replacement can have a server seed older than this
        // stop. Only update that seed, never a newer local viewing.
        let ticks = stop.completed == true ? 0 : stop.resume.ticks
        if let attempt = preparing[id] { preparationSeeds[attempt] = (owner, ticks) }
        if let copy = title(id), let destination = cookieFile(copy, owner: owner) {
            if client.token != nil && copy.positionPairing == pairing(client) {
                if !copy.unsent && copy.positionID == nil && copy.finishedViewing == nil {
                    do { try shelf.update(id) { $0.positionTicks = ticks } }
                    catch { return false }
                }
            } else if savedResume(destination)?.report == nil || savedResume(destination)?.synchronized == true {
                let acknowledged = CookieResume(id: stop.resume.id, owner: owner, ticks: ticks,
                                                report: report, synchronized: true)
                do { try writeResume(acknowledged, to: destination) }
                catch { return false }
            }
        }
        do { try FileManager.default.removeItem(at: file) }
        catch {
            do {
                try markObsolete(stop.resume.id)
            } catch {
                problems[id] = OfflineStorage.failureMessage(error)
                return false
            }
        }
        return true
    }

    // A failed manual deletion may already have copied this exact report.
    private func invalidateDuplicate(_ title: OfflineTitle) throws {
        guard let pairing = title.positionPairing, let id = title.finishedViewing ?? title.positionID else { return }
        let owner = Data(SHA256.hash(data: Data("paired".utf8) + pairing))
        guard safeOutbox else { throw CocoaError(.fileWriteInvalidFileName) }
        let file = retiredFile(title.id, owner)
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return }
        if (try? JSONDecoder().decode(RetiredStop.self, from: data))?.resume.id == id {
            try markObsolete(id)
        }
    }

    private func applyAcknowledgement(_ title: OfflineTitle) {
        guard shelf.title(title.id) == title else { return }
        do { try invalidateDuplicate(title) }
        catch { acknowledged[title.id] = title; return }
        if title.finishedViewing != nil, let receipt = receipt(for: title), title.positionPairing != nil && title.isEpisode && title.isReady {
            // An atomic shelf write can fail even after the video is gone.
            // Keep the receipt until the removal itself has reached disk.
            if !hasReceipt(title) {
                do { try Data([1]).write(to: receipt, options: .atomic) }
                catch {
                    // Retry the receipt locally while storage is unavailable.
                    acknowledged[title.id] = title
                    return
                }
            }
            // Unlike manual removal, leave the completed copy and its receipt
            // intact on failure. A refresh or relaunch retries just the deletion.
            do { try deleteDownload(title.id) } catch { return }
        } else {
            played(title.id, positionTicks: title.positionTicks, sent: true)
            if shelf.title(title.id) == title, title.unsent {
                // Persist the acknowledgement against this exact position, never
                // the download ID. A normal stop cannot authorize deletion.
                if let file = receipt(for: title), !hasReceipt(title) {
                    try? Data([1]).write(to: file, options: .atomic)
                }
                acknowledged[title.id] = title
            } else if let file = receipt(for: title) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Where playback stopped on this iPhone, and whether Churn has it yet.
    func played(_ id: String, positionTicks: Int, sent: Bool) {
        var updated = shelf
        do {
            try updated.update(id) {
                $0.positionTicks = positionTicks
                $0.unsent = !sent
                $0.pendingStop = nil
                if !sent {
                    $0.positionPairing = selectedPairing
                    $0.positionID = UUID()
                }
            }
            shelf = updated
        } catch {
            // Acknowledgements count only after the persisted unsent flag clears.
            if !sent || !shelf.persistedUnsent.contains(where: { $0.id == id }) { shelf = updated }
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
        do {
            guard let destination = localFile("files", id, ext) else { throw CocoaError(.fileWriteInvalidFileName) }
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
            onSettled?()
            return
        }

        if let title = shelf.title(id) {
            let request = OfflineStoragePrompt.Request(itemID: id, title: title.name, seriesID: title.seriesId,
                                                       runtimeTicks: title.runtimeTicks)
            if let warning = storageWarning(for: request) {
                recordFailure(id, message: warning.failureMessage)
                onSettled?()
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
                self.onSettled?()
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
        onSettled?()
    }

    // MARK: Files

    private func failDownload(_ id: String, message: String) {
        guard let title = shelf.title(id) else { return }
        defer { onSettled?() }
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
	private func saveCaptions(_ item: PlaybackItem, for title: OfflineTitle, client: ChurnClient, retry: Int? = nil) async throws {
		guard let track = CaptionPreference.best(item.subtitles) else {
			if title.pendingCaptions == true, matchesSavedTransfer(title, retry: retry) {
				try shelf.update(title.id) { $0.pendingCaptions = nil }
			}
			return
		}
		let text = try await client.subtitles(track)
		guard matchesSavedTransfer(title, retry: retry) else { return }
        guard let destination = localFile("captions", item.id, "vtt") else { return }
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
		if (try? Data(text.utf8).write(to: destination, options: .atomic)) != nil, title.pendingCaptions == true {
			try? shelf.update(item.id) { $0.pendingCaptions = nil }
		}
    }

	private func saveArtwork(_ title: OfflineTitle, client: ChurnClient, retry: Int? = nil) async throws {
        let id = title.id
        let url = client.imageURL(itemId: id, maxWidth: 400)
		let source: any HTTPTransport = title.wifiOnly == true || title.automaticWiFi == true ? WiFiTransport(base: artworkTransport) : artworkTransport
		let (data, response) = try await source.send(URLRequest(url: url))
		guard response.statusCode == 200, matchesSavedTransfer(title, retry: retry) else { return }
        guard let destination = localFile("art", id, "jpg") else { return }
        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
		if (try? data.write(to: destination, options: .atomic)) != nil, title.pendingArtwork == true {
			try? shelf.update(id) { $0.pendingArtwork = nil }
		}
	}

	func resumeExtras(_ client: ChurnClient, now: Date = .now, automatic:@MainActor ()->Bool = {true}, allowed: @MainActor () -> Bool) async {
		let retry = downloadGeneration
		guard selectedPairing == nil || pairing(client) == selectedPairing else { return }
		let pending = shelf.titles.filter {
			($0.automaticWiFi != true || automatic()) && ($0.pendingArtwork == true || $0.pendingCaptions == true) &&
				($0.retryExtrasAfter ?? .distantPast) <= now && hasTransferOrCopy($0.id) && preparing[$0.id] == nil
		}.sorted {
			($0.retryExtrasAfter ?? .distantPast) < ($1.retryExtrasAfter ?? .distantPast)
		}
		func interrupted(_ error: URLError) -> Bool {
			[.cancelled, .notConnectedToInternet, .networkConnectionLost,
			 .dataNotAllowed, .internationalRoamingOff].contains(error.code)
		}
		for title in pending.prefix(3) {
			func eligible() -> Bool { !Task.isCancelled && allowed() && (title.automaticWiFi != true || automatic()) && matchesSavedTransfer(title, retry: retry) }
			guard eligible() else { return }
			// Resume interrupted transfers after untouched titles.
			try? shelf.update(title.id) { $0.retryExtrasAfter = now }
			if title.pendingCaptions == true {
				do {
					let item = try await client.playback(itemId: title.id, quality: Self.quality)
					if item.id == title.id, eligible() {
						try await saveCaptions(item, for: title, client: client, retry: retry)
					}
				} catch is CancellationError { return }
				catch let error as URLError where interrupted(error) { return }
				catch { /* A completed server error can wait. Try the artwork too. */ }
			}
			guard eligible() else { return }
			if title.pendingArtwork == true {
				do { try await saveArtwork(title, client: client, retry: retry) }
				catch is CancellationError { return }
				catch let error as URLError where interrupted(error) { return }
				catch { /* Retry unavailable artwork later. */ }
			}
			guard eligible(), let current = shelf.title(title.id) else { return }
			if current.pendingCaptions == true || current.pendingArtwork == true {
				try? shelf.update(title.id) { $0.retryExtrasAfter = now.addingTimeInterval(3600) }
			}
		}
    }

    private func matchesSavedTransfer(_ title: OfflineTitle, retry: Int? = nil) -> Bool {
        guard let current = shelf.title(title.id), current.downloadID == title.downloadID,
              current.removalRequested != true, current.signedOut != true else { return false }
        // A later captions/artwork retry runs after preparation has finished.
        if let retry {
            return retry == downloadGeneration && preparing[title.id] == nil && hasTransferOrCopy(title.id)
        }
        return preparing[title.id] == title.downloadID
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
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        guard let identifier = session.configuration.identifier else { return }
        MainActor.assumeIsolated { library?.eventsDelivered(identifier) }
    }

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
