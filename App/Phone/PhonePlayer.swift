import AVKit
import ChurnAPI
import ChurnPlayback
import Network
import Synchronization
import SwiftUI

/// Whether the iPhone is on a network to go easy on: cellular, a personal
/// hotspot, or Low Data Mode. Read when a title starts, to pick its quality.
final class NetworkWatch: Sendable {
    static let shared = NetworkWatch()
    private let monitor = NWPathMonitor()
    private static let state = Mutex((online: true, expensive: false, constrained: false))

    private init() {
        monitor.pathUpdateHandler = { path in
            Self.state.withLock { $0 = (path.status == .satisfied, path.isExpensive, path.isConstrained) }
        }
        monitor.start(queue: DispatchQueue(label: "churn.network-watch"))
    }

    var isOnline: Bool { Self.state.withLock { $0.online } }

    /// Churn's best on Wi-Fi; lighter on cellular, and lightest in Low Data Mode.
    var quality: PlaybackQuality {
        let now = Self.state.withLock { $0 }
        if now.constrained { return .low }
        if now.expensive { return .medium }
        return .max
    }
}

/// The system player, full screen, over the app. It has AirPlay built in, so
/// at home a title can go to the Apple TV; progress goes to Churn either way,
/// so it can be resumed on any device. A show goes on to its next episode.
///
/// In Picture in Picture the system closes the full-screen player and keeps
/// the video in a small window, over Churn or any other app. This holds on to
/// the player until the viewer brings it back, closes the window, or plays
/// something else.
@MainActor
final class PhonePlayer: NSObject, @MainActor AVPlayerViewControllerDelegate {
    /// Called once the viewer has closed the player.
    var closed: () -> Void = {}
    /// Called, once the player is out of the way, when a title couldn't start
    /// because nothing gets through to Churn, with when that was.
    var lostConnection: (PlayRequest, ContinuousClock.Instant) -> Void = { _, _ in }
    /// How a title that's slow to open asks whether Churn is there.
    var asksChurn: Connection.Ask?
    /// Called as each title stops, with what to ask about it, if anything.
    var watched: (RatingQuestion?) -> Void = { _ in }
    private(set) var controller: AVPlayerViewController?
    private(set) var session: ItemSession?
    /// Telling Churn where the last title stopped. Wait for it before asking
    /// Churn what to continue watching, or the answer can be the old one.
    private(set) var lastReport: Task<Void, Never>?
    private(set) var inPictureInPicture = false {
        didSet { session?.inPictureInPicture = inPictureInPicture }
    }
    /// The viewer asked for full screen again, so Picture in Picture ending
    /// isn't the end of playback.
    private var restoring = false
    private let presenter: @MainActor () -> UIViewController?
    private var client: ChurnClient?
    private var offline: OfflineLibrary?
    private var churnPosition: (String) -> Int? = { _ in nil }
    private var tmdbId: (String) -> Int? = { _ in nil }

    /// - Parameter presenter: what to show the player over.
    private let coordinate: @MainActor (AVPlayer, PlayRequest) -> Void

    init(presenter: @escaping @MainActor () -> UIViewController? = PhonePlayer.topViewController,
         coordinate: @escaping @MainActor (AVPlayer, PlayRequest) -> Void = {
             SharePlay.shared.coordinate($0, playing: $1)
         }) {
        self.coordinate = coordinate
        self.presenter = presenter
    }

    /// Plays a title full screen. With one already playing, in Picture in
    /// Picture or for a SharePlay group, this one takes its place.
    ///
    /// - Parameters:
    ///   - client: The signed-in client even offline. Pass nil for device-only viewing.
    ///   - churnPosition: where Churn says an item stopped, from Continue Watching.
    ///   - tmdbId: which movie an item is, for what to notice in it.
    func present(_ request: PlayRequest, client: ChurnClient?, offline: OfflineLibrary,
                 churnPosition: @escaping (String) -> Int?, tmdbId: @escaping (String) -> Int? = { _ in nil }) {
        self.client = client
        self.offline = offline
        offline.pairingWillChange = { [weak self, weak offline] in
            guard let offline, self?.offline === offline else { return }
            self?.session?.saveBeforeSwitch()
            self?.closeSession(ask: false)
            self?.stop()
        }
        self.churnPosition = churnPosition
        self.tmdbId = tmdbId
        if controller != nil, !inPictureInPicture {
            if session?.request.itemId != request.itemId { load(request) }
            return
        }
        var request = request
        if inPictureInPicture {
            // The same title comes back where it is; Churn's position is older.
            if let session, session.request.itemId == request.itemId, session.position > 0,
               request.startSeconds == nil || request.bringsBack == true {
                request.startSeconds = session.position
            }
            leavePictureInPicture()
        }
        guard let presenter = presenter() else {
            closed()
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        let controller = AVPlayerViewController()
        controller.delegate = self
        controller.modalPresentationStyle = .fullScreen
        controller.allowsPictureInPicturePlayback = true
        self.controller = controller
        presenter.present(controller, animated: true)
        load(request)
    }

    /// Stops whatever is playing, as when signing out.
    func stop() { dismiss() }

    private func load(_ request: PlayRequest) {
        guard let controller, let offline else { return }
        closeSession()
        let session = ItemSession(request: request, client: client, offline: offline,
                                  churnPosition: churnPosition(request.itemId), tmdbId: tmdbId(request.itemId), coordinate: coordinate)
        session.ended = { [weak self, weak session] next in
            guard let session, self?.session === session else { return }
            if let next {
                self?.load(PlayRequest(itemId: next.id, title: next.name))
            } else {
                self?.dismiss()
            }
        }
        session.failed = { [weak self, weak session] message in
            guard let session, self?.session === session else { return }
            self?.show(problem: message, title: request.title, session: session)
        }
        session.lostConnection = { [weak self, weak session] lost in
            guard let self, let session, self.session === session else { return }
            // Said over the page it was played from, not over a black player.
            dismiss { [lostConnection] in lostConnection(request, lost) }
        }
        session.asksChurn = asksChurn
        session.inPictureInPicture = inPictureInPicture
        self.session = session
        Task { await session.start(in: controller) }
    }

    private func show(problem: String, title: String, session: ItemSession) {
        let alert = UIAlertController(title: String(localized: "Can't play \(title)"), message: problem, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { [weak self, weak session] _ in
            guard let session, self?.session === session else { return }
            self?.dismiss()
        })
        // In Picture in Picture the player itself isn't on screen.
        let shower = inPictureInPicture ? presenter() : controller
        shower?.present(alert, animated: true)
    }

    private func dismiss(then: (@MainActor () -> Void)? = nil) {
        guard let controller else { return }
        if inPictureInPicture {
            leavePictureInPicture()
            closed()
            then?()
        } else {
            let presenter = controller.presentingViewController
            presenter?.dismiss(animated: true) { then?() }
            finish()
            if presenter == nil { then?() }
        }
    }

    private func closeSession(ask: Bool = true) {
        if let session {
            lastReport = session.close() ?? session.closingReport
            if ask { watched(session.question) }
        }
        session = nil
    }

    private func finish() {
        guard controller != nil else { return }
        closeSession()
        controller = nil
        inPictureInPicture = false
        restoring = false
        closed()
    }

    /// Closes the small window from here. A player view controller has no call
    /// for that; taking its player away does it.
    private func leavePictureInPicture() {
        let old = controller
        closeSession()
        controller = nil
        inPictureInPicture = false
        restoring = false
        old?.player = nil
    }

    // MARK: Picture in Picture

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        guard controller === playerViewController else { return }
        restoring = false
        inPictureInPicture = true
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              failedToStartPictureInPictureWithError error: any Error) {
        guard controller === playerViewController else { return }
        inPictureInPicture = false
        if UIApplication.shared.applicationState == .background { session?.leftTheApp() }
    }

    /// The viewer tapped the small window's full-screen button.
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        guard controller === playerViewController else { return completionHandler(false) }
        guard playerViewController.presentingViewController == nil else {
            restoring = true
            return completionHandler(true)
        }
        guard let presenter = presenter() else { return completionHandler(false) }
        restoring = true
        presenter.present(playerViewController, animated: true) { completionHandler(true) }
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        guard controller === playerViewController else { return }
        inPictureInPicture = false
        // Closed from the small window: that was the end of it.
        if !restoring { finish() }
        restoring = false
    }

    // The viewer tapped Close (or swiped the player away).
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { context in
            guard !context.isCancelled else { return }
            // Going into Picture in Picture closes the full screen too.
            guard self.controller === playerViewController, !self.inPictureInPicture else { return }
            self.finish()
        }
    }

    static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

/// One title in the player: the copy saved on this iPhone if there is one,
/// otherwise Churn's stream. It starts where the viewer left off, and keeps
/// Churn told where playback is (ChurnPlayback, as on the TV); with no
/// connection, the position waits on the iPhone until Churn can have it.
@MainActor
final class ItemSession {
    let request: PlayRequest
    private let client: ChurnClient?
    private let offline: OfflineLibrary
    private let churnPosition: Int?
    private let tmdbId: Int?
    private let coordinate: @MainActor (AVPlayer, PlayRequest) -> Void
    /// The title ended: with the next episode to go on to, or nil to close.
    var ended: (NextEpisode?) -> Void = { _ in }
    var failed: (String) -> Void = { _ in }
    /// Called instead of `failed` when nothing got through to Churn.
    var lostConnection: ((ContinuousClock.Instant) -> Void)?
    var asksChurn: Connection.Ask?
    var seek: @MainActor (AVPlayer, Double) async -> Void = { player, start in
        let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
        await player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                          toleranceBefore: tolerance, toleranceAfter: tolerance)
    }
    var connectionPause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private var player: AVPlayer?
    struct ReplayStart {
        var previous: Double
        var started = ContinuousClock.now
        var wasInactive = false

        mutating func timedOut(at now: ContinuousClock.Instant, status: AVPlayer.TimeControlStatus) -> Bool {
            let inactive = status != .playing
            defer { wasInactive = inactive }
            // Exclude pauses and buffering. The app can be
            // suspended for the entire interval between two observations.
            if inactive || wasInactive { started = now }
            return now >= started + .seconds(30)
        }

        mutating func advanced(to position: Double, playing: Bool) -> Bool {
            defer { previous = position }
            return playing && position > previous
        }
    }

    private var savedTitle: OfflineTitle?
    private var waitingForMovement = false
    private var endedDuringStartup = false
    private let viewing = UUID()
    private let generation: Int
    private var next: NextEpisode?
    private var segments: Segments?
    /// Once closed: what to ask this person about, if they watched most of it.
    private(set) var question: RatingQuestion?
    private var ask: (Double) -> RatingQuestion? = { _ in nil }
    private(set) var skipButton: SkipButton?
    private(set) var noticeButton: NoticeButton?
    private(set) var captionsButton: PausedCaptionsButton?
    /// Playing in the small window, which carries on outside the app.
    var inPictureInPicture = false {
        didSet {
            // Leaving the app can pause it just before the small window starts.
            if inPictureInPicture, pausedByLeaving { player?.play() }
        }
    }
    private var pausedByLeaving = false
    private var streamItem: PlaybackItem?
    private var reporter: PlaybackReporter?

    // Commit locally on this actor before selectPairing invalidates the viewing.
    func saveBeforeSwitch() {
        guard !closed, let client else { return }
        let ticks = Ticks.ticks(max(0,position))
        Task.immediate { @MainActor [self] in
            if var title = savedTitle {
                title.positionTicks = ticks
                await offline.reportPlayback(title,viewing:viewing,kind:.stop,report:title.stopReport,client:client,online:false)
            } else if let item = streamItem {
                let stop = PlaybackReport(positionTicks:ticks,playSessionId:item.playSessionId,mediaSourceId:item.mediaSourceId,
                                          isPaused:true,playbackMethod:item.playbackMethod.rawValue)
                if let title = offline.title(item.id), title.isReady {
                    await offline.reportPlayback(title,viewing:viewing,kind:.stop,report:stop,client:client,online:false)
                } else {
                    await offline.reportStream(item.id,viewing:viewing,kind:.stop,report:stop,client:client,online:false)
                }
            }
        }
    }
    private var captions: CaptionsDriver?
    private var timeObserver: Any?
    private var tokens: [any NSObjectProtocol] = []
    private var rateObservation: NSKeyValueObservation?
    private var lastPaused: Bool?
    private(set) var closingReport: Task<Void, Never>?
    private var closed = false
    var captionPreference = CaptionPreference.Access()
    /// Asks after the connection while this opens, and no longer.
    private var watching: Task<Void, Never>?

    init(request: PlayRequest, client: ChurnClient?, offline: OfflineLibrary, churnPosition: Int?, tmdbId: Int? = nil,
         coordinate: @escaping @MainActor (AVPlayer, PlayRequest) -> Void = {
             SharePlay.shared.coordinate($0, playing: $1)
         }) {
        self.request = request
        self.client = client
        self.offline = offline
        generation = offline.downloadGeneration
        self.churnPosition = churnPosition
        self.tmdbId = tmdbId
        self.coordinate = coordinate
    }

    /// What to play, from either source.
    private struct Source {
        let item: AVPlayerItem
        let metadata: [AVMetadataItem]
        let positionTicks: Int?
        let runtimeTicks: Int?
        let next: NextEpisode?
        let segments: Segments?
        let reporter: PlaybackReporter
        /// What to ask about it when it stops at a position.
        let ask: (Double) -> RatingQuestion?
        /// Churn's subtitle tracks and how to fetch one; a download has its saved captions instead.
        var tracks: [PlaybackSubtitle] = []
        var loadCaptions: ((PlaybackSubtitle) async throws -> String)?
        var savedCaptions: String?
    }

    private var saveWarningSent = false
    private func replaySaveFailed() {
        guard !saveWarningSent else { return }
        saveWarningSent = true
        guard generation == offline.downloadGeneration else { return }
        let warning = String(localized: "Churn couldn’t save your new position. Check the available storage and try again.")
        if closed { offline.playbackWarning = warning }
        else { close() }
        failed(warning)
    }

    func resumePosition(_ download: OfflineTitle?, server: Int?) -> Int? {
        if let retired = offline.retiredPosition(request.itemId, client: client) { return retired }
        guard let download else { return server }
        if let local = offline.localResume(download, client: client, server: server) { return local }
        guard download.isReady || download.unsent, offline.ownsPosition(download, client: client) else { return server }
        if download.finishedViewing != nil { return 0 }
        return OfflineStart.positionTicks(local: download, churn: server)
    }

    private func saved() -> Source? {
        let id = request.itemId
        guard let url = offline.playableURL(id), let title = offline.title(id) else { return nil }
        savedTitle = title
        let online = offline.onlineForPlayback
        let (client, offline, viewing) = (client, offline, viewing)
        let reporter = PlaybackReporter(playSessionId: title.playSessionId, mediaSourceId: title.mediaSourceId,
                                        playbackMethod: title.playbackMethod.rawValue) { [weak self] kind, report in
            await offline.reportPlayback(title, viewing: viewing, kind: kind, report: report,
                                         client: client, online: online()) { self?.replaySaveFailed() }
        }
        return Source(item: AVPlayerItem(asset: AVURLAsset(url: url)),
                      metadata: Self.metadata(name: title.name, series: title.seriesName, season: title.seasonNumber,
                                              episode: title.episodeNumber, overview: title.overview),
                      positionTicks: resumePosition(title, server: churnPosition),
                      runtimeTicks: title.runtimeTicks, next: offline.next(after: id),
                      segments: title.segments, reporter: reporter,
                      ask: { RatingQuestion.after(title, position: $0) },
                      savedCaptions: offline.captions(id))
    }

    private func streamed() async throws -> Source {
        guard let client else { throw ChurnError.http(status: 0, code: "offline", message: String(localized: "Churn can't be reached, and this isn't downloaded.")) }
        let stream = try await ChurnStream.open(request.itemId, quality: offline.playbackQuality(),
                                                audio: request.audio, client: client)
        let item = stream.item
        streamItem = item
        let itemId = item.id
        let (offline, viewing) = (offline, viewing)
        // Cookie commentary shares only its own local resume record.
        let download = offline.title(itemId)
        let reporter = PlaybackReporter(item: item) { [weak self] kind, report in
            if let download, download.isReady {
                await offline.reportPlayback(download, viewing: viewing, kind: kind, report: report, client: client) {
                    self?.replaySaveFailed()
                }
            } else {
                await offline.reportStream(itemId, viewing: viewing, kind: kind, report: report, client: client) {
                    self?.replaySaveFailed()
                }
            }
        }
        return Source(item: stream.playerItem(),
                      metadata: Self.metadata(name: item.name, series: item.seriesName, season: item.seasonNumber,
                                              episode: item.episodeNumber, overview: item.overview),
                      positionTicks: resumePosition(download, server: item.positionTicks), runtimeTicks: item.runtimeTicks,
                      next: item.nextEpisode, segments: item.segments, reporter: reporter,
                      ask: { RatingQuestion.after(item, position: $0) },
                      tracks: item.subtitles, loadCaptions: { try await client.subtitles($0) })
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var position: Double {
        let seconds = player?.currentTime().seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }
    private var paused: Bool { player?.timeControlStatus == .paused }

    func start(in controller: AVPlayerViewController, play: @MainActor (AVPlayer) -> Void = { $0.play() }) async {
        // An episode ending in the small window, or over AirPlay with the
        // iPhone locked, leaves nothing playing while the next one loads.
        let time = BackgroundTime()
        defer {
            watching?.cancel()
            time.end()
        }
        do {
            guard !closed, generation == offline.downloadGeneration else { return }
            offline.openingDownload(request.itemId, key: viewing, client: client)
            defer {
                if !closed, offline.openingChangedAccount(request.itemId, key: viewing) {
                    reporter = nil
                    close()
                    failed(String(localized: "Your sign-in changed. Open this title again."))
                }
                offline.finishedOpening(request.itemId, key: viewing)
            }
            let source: Source
            // A download may hold only the film's own sound.
            let wantsCommentary = request.audio != nil && client != nil && offline.onlineForPlayback()
            if !wantsCommentary, let saved = saved() {
                source = saved
                await CaptionsDriver.leaveOutUnsaved(source.item)
            } else {
                watching = watchConnection()
                source = try await streamed()
            }
            guard !closed, offline.isOpening(request.itemId, key: viewing) else { return }
            let playerItem = source.item
            playerItem.externalMetadata = source.metadata
            // One player for the whole run: a new one would end Picture in
            // Picture between episodes.
            let player = controller.player ?? AVPlayer.forApp()
            // See leaveOutUnsaved. Off before a saved stream arrives, and on
            // again only once anything else has taken its place. It covers
            // sound too, but a saved stream has one sound track.
            let package = CaptionsDriver.isPackage(playerItem)
            if package { player.appliesMediaSelectionCriteriaAutomatically = false }
            player.replaceCurrentItem(with: playerItem)
            if !package { player.appliesMediaSelectionCriteriaAutomatically = true }
            var registered = false
            defer {
                // Sign-out can invalidate the opening during preparation, seek
                // or the first frame. Leave a successor's item alone.
                if !registered, !closed, player.currentItem === playerItem {
                    if !offline.isOpening(request.itemId, key: viewing),
                       !offline.openingChangedAccount(request.itemId, key: viewing) { close() }
                    player.replaceCurrentItem(with: nil)
                }
            }
            next = source.next
            segments = source.segments
            ask = source.ask
            reporter = source.reporter
            self.player = player
            if controller.player !== player { controller.player = player }
            coordinate(player, request)

            try await Self.waitUntilReady(playerItem)
            guard !closed, offline.isOpening(request.itemId, key: viewing) else { return }
            // Seek before play(), so playback starts at the resume point.
            let start = StartPosition.seconds(requested: request.startSeconds, saved: source.positionTicks,
                                              runtimeTicks: source.runtimeTicks)
            if start > 0 {
                await seek(player, start)
            }
            // Until here: the resume point has to come from Churn too.
            watching?.cancel()
            guard !closed, offline.isOpening(request.itemId, key: viewing) else { return }
            observe(player, playerItem)
            skipButton = SkipButton(in: controller.view) { [weak self] in self?.skip($0) }
            if let client, let tmdbId { noticeButton = NoticeButton(in: controller, tmdbId: tmdbId, client: client) }
            let captions = CaptionsDriver(player: player, item: playerItem, controller: controller,
                                          tracks: source.tracks, saved: source.savedCaptions,
                                          preference: captionPreference,
                                          load: source.loadCaptions)
            self.captions = captions
            Task {
                await captions.start()
                guard !closed, captions.drawsSaved else { return }
                let button = PausedCaptionsButton(in: controller.view, above: noticeButton?.button ?? skipButton?.button, preference: captionPreference)
                captionsButton = button
                button.setPaused(player.timeControlStatus == .paused)
            }
            var replay = ReplayStart(previous: position)
            play(player)
            // Ready to play doesn't guarantee that the first frame decodes.
            // Protect a pending completion until the replay actually moves.
            if offline.hasUnsentPosition(request.itemId, client: client) {
                waitingForMovement = true
                defer { waitingForMovement = false }
                while !closed && offline.isOpening(request.itemId, key: viewing) && !replay.advanced(to: position, playing: player.timeControlStatus == .playing) {
                    if playerItem.status == .failed { throw playerItem.error ?? ChurnError.invalidAddress }
                    guard !replay.timedOut(at: .now, status: player.timeControlStatus) else {
                        throw ChurnError.http(status: 0, code: "timeout", message: String(localized: "The video didn't load."))
                    }
                    try await Task.sleep(for: .milliseconds(player.timeControlStatus == .playing ? 50 : 250))
                }
                guard !closed, offline.isOpening(request.itemId, key: viewing) else { return }
            }
            if let savedTitle, !offline.sameCopy(savedTitle) {
                player.pause()
                close()
                ended(nil)
                return
            }
            guard !closed, offline.isOpening(request.itemId, key: viewing) else { return }
            offline.beginViewing(request.itemId, key: viewing, stream: savedTitle == nil, client: client)
            registered = true
            offline.finishedOpening(request.itemId, key: viewing)
            await reporter?.start(position: position, now: now)
        } catch {
            guard !closed, generation == offline.downloadGeneration else { return }
            reporter = nil
            close()
            guard let lostConnection, savedTitle == nil else { return failed(error.localizedDescription) }
            switch await Connection.cause(client, ask: asksChurn, of: error) {
            case .title: failed(error.localizedDescription)
            case let .lost(asked): lostConnection(asked)
            case .left: break
            }
        }
    }

    /// Opening a film can rightly take a while; not hearing from Churn at all can't.
    private func watchConnection() -> Task<Void, Never>? {
        guard let client, lostConnection != nil else { return nil }
        return Connection.watch(client, ask: asksChurn, loaded: { [weak self] in self?.player?.currentItem?.loaded ?? 0 }, pause: connectionPause) { [weak self] asked in
            guard let self, !closed, generation == offline.downloadGeneration else { return }
            reporter = nil
            close()
            lostConnection?(asked)
        }
    }

    /// Stop, and tell Churn where: the task ends once Churn has been told.
    @discardableResult
    func close() -> Task<Void, Never>? {
        guard !closed else { return nil }
        closed = true
        watching?.cancel()
        let (reporter, position, now) = (reporter, position, now)
        question = ask(position)
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        captions?.stop()
        skipButton?.remove()
        noticeButton?.remove()
        captionsButton?.remove()
        tokens.forEach(NotificationCenter.default.removeObserver)
        rateObservation?.invalidate()
        // Read now: the player goes on to the next episode.
        let (stopped, time) = (position, now)
        let needsStart = endedDuringStartup
        closingReport = Task { [reporter] in
            defer { withExtendedLifetime(self) {} }
            if needsStart { await reporter?.start(position: stopped, now: time) }
            await reporter?.stop(position: stopped, now: time)
        }
        return closingReport
    }

    private func observe(_ player: AVPlayer, _ playerItem: AVPlayerItem) {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600),
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        rateObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playStateChanged() }
        }
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateSkipButton()
                    self?.reportNow()
                }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reachedEnd() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.leftTheApp() }
            },
        ]
    }

    /// Playing on the Apple TV over AirPlay carries on with the iPhone locked,
    /// and Picture in Picture carries on over other apps; anything else pauses.
    func leftTheApp() {
        if let player, !player.isExternalPlaybackActive, !inPictureInPicture, player.timeControlStatus != .paused {
            pausedByLeaving = true
            player.pause()
        }
        reportNow()
    }

    private func reachedEnd() {
        guard !closed else { return }
        // An end notification or Skip Credits can beat the first replay sample.
        if waitingForMovement, offline.isOpening(request.itemId, key: viewing), savedTitle.map(offline.sameCopy) ?? true {
            endedDuringStartup = true
            offline.beginViewing(request.itemId, key: viewing, stream: savedTitle == nil, client: client)
            offline.finishedOpening(request.itemId, key: viewing)
        }
        let destination = savedTitle == nil ? next : savedTitle.flatMap { offline.next(after: $0.id) }
        if UIDevice.current.userInterfaceIdiom == .phone, let savedTitle, let client, let destination,
           savedTitle.seriesId?.isEmpty == false, destination.id != savedTitle.id {
            offline.finishEpisode(savedTitle, viewing: viewing, ticks: Ticks.ticks(max(0, position)), client: client, awaitingClose: true)
        }
        close()
        ended(destination)
    }

    private func updateSkipButton() {
        guard !closed else { return }
        skipButton?.show(SkipAction.at(position, in: segments))
    }

    private func skip(_ action: SkipAction) {
        guard let player, let item = player.currentItem else { return }
        let end = item.duration.seconds
        // Credits that run to the end: the player doesn't always say it
        // reached the end when it's sent there, so go on from here.
        let atEnd = end.isFinite && action.target >= end - 1
        Task {
            let landed = await player.seek(to: CMTime(seconds: atEnd ? end : action.target, preferredTimescale: 600),
                                           toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600))
            guard landed, !closed else { return }
            if atEnd { reachedEnd() } else { updateSkipButton() }
        }
    }

    private func tick() {
        updateSkipButton()
        let (reporter, position, paused, now) = (reporter, position, paused, now)
        Task { await reporter?.tick(position: position, paused: paused, now: now) }
    }

    private func playStateChanged() {
        // Buffering is neither a pause nor a resume.
        guard player?.timeControlStatus != .waitingToPlayAtSpecifiedRate, paused != lastPaused else { return }
        lastPaused = paused
        if !paused { pausedByLeaving = false }
        noticeButton?.setPaused(paused)
        captionsButton?.setPaused(paused)
        reportNow()
    }

    private func reportNow() {
        let (reporter, position, paused, now) = (reporter, position, paused, now)
        Task { await reporter?.changed(position: position, paused: paused, now: now) }
    }

    private static func waitUntilReady(_ item: AVPlayerItem) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            switch item.status {
            case .readyToPlay: return
            case .failed: throw item.error ?? ChurnError.http(status: 0, code: nil, message: String(localized: "The video didn't load."))
            default: try await Task.sleep(for: .milliseconds(100))
            }
        }
        throw ChurnError.http(status: 0, code: "timeout", message: String(localized: "The video took more than a minute to start."))
    }

    /// The title and episode shown in the player, and on the TV over AirPlay.
    private static func metadata(name: String, series: String?, season: Int?, episode: Int?,
                                 overview: String?) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: String?) -> AVMetadataItem? {
            guard let value, !value.isEmpty else { return nil }
            let metadata = AVMutableMetadataItem()
            metadata.identifier = identifier
            metadata.value = value as NSString
            metadata.extendedLanguageTag = "und"
            return metadata.copy() as? AVMetadataItem
        }
        let subtitle = [series, Format.episode(season, episode)].compactMap { $0 }.joined(separator: " · ")
        return [
            entry(.commonIdentifierTitle, name),
            entry(.iTunesMetadataTrackSubTitle, subtitle),
            entry(.commonIdentifierDescription, overview),
        ].compactMap { $0 }
    }
}

/// Time to finish loading a title with the app in the background.
@MainActor
private final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid

    init() {
        task = UIApplication.shared.beginBackgroundTask(withName: "Load the next title") { [weak self] in self?.end() }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
