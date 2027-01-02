import AVKit
import ChurnAPI
import ChurnPlayback
import MediaPlayer
import SwiftUI

/// A player window: the system player (AVPlayerView), with its own AirPlay,
/// Picture in Picture, subtitle menu and full screen. Progress goes to Churn
/// as on the TV and iPhone, so it can be resumed on any device; a show goes
/// on to its next episode. Closing the window stops it.
struct MacPlayerWindow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: PlayRequest
    @State private var playback = MacPlayback()
    @State private var problem: String?
    @State private var needsConnection = false
    @State private var controls = PlayerControls()
    @State private var notes = TitleNotesRequest()
    @State private var asking: Task<Void, Never>?
    @State private var reading = false

    /// Which movie is playing; nil for an episode.
    private var tmdbId: Int? {
        playback.current.flatMap { current in model.movies.first { $0.id == current.itemId }?.tmdbId }
    }

    var body: some View {
        PlayerSurface(player: playback.player, scan: playback.scan, showControls: controls.visible) { controls.pointerMoved() }
            .overlay(alignment: .bottom) {
                if let line = playback.caption {
                    Text(verbatim: line)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.black.opacity(0.7), in: .rect(cornerRadius: 6))
                        .padding(.bottom, 60)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if playback.isLoading, problem == nil, !needsConnection { ProgressView().controlSize(.large) }
            }
            .overlay(alignment: .top) {
                if let time = playback.seekTimestamp, !playback.scan.isOn, playback.scan.skipped == nil {
                    Text(verbatim: time)
                        .font(.title2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.black.opacity(0.7), in: .capsule)
                        .padding(.top, 16)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                MacSkipView(scan: playback.scan).padding(.top, 16)
            }
            .overlay(alignment: .top) {
                MacScanView(scan: playback.scan)
                    .padding(.top, 16)
                    .animation(.easeOut(duration: 0.2), value: playback.scan.isOn)
            }
            .overlay(alignment: .bottomLeading) {
                if playback.isPaused, !playback.scan.isOn, notes.isWorthOffering, let tmdbId {
                    Button("What to Notice") {
                        if notes.canAsk, let client = model.client {
                            asking = Task { await notes.ask(tmdbId: tmdbId, client: client) }
                        }
                        reading = true
                    }
                    .buttonStyle(.glass)
                    .popover(isPresented: $reading, arrowEdge: .top) {
                        PlayerNotes(request: notes).padding(20).frame(width: 360, alignment: .leading)
                    }
                    .padding(.leading, 20)
                    // Clear of the player's own bar along the bottom.
                    .padding(.bottom, 76)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: playback.isPaused)
            .onChange(of: playback.isPaused) { _, paused in if !paused { reading = false } }
            .task(id: tmdbId) {
                if let tmdbId, let client = model.client { await notes.follow(tmdbId: tmdbId, client: client) }
            }
            .background(.black)
            .navigationTitle(playback.title ?? request.title)
            .frame(minWidth: 480, minHeight: 270)
            .overlay(alignment: .topTrailing) {
                if controls.visible {
                    Button {
                        NSApp.sendAction(#selector(NSWindow.toggleFullScreen(_:)), to: nil, from: nil)
                    } label: {
                        Label("Toggle Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                            .labelStyle(.iconOnly)
                            .frame(width: 32, height: 28)
                            .background(.black.opacity(0.55), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help("Toggle Full Screen")
                    .padding(.trailing, 8)
                    .padding(.top, 6)
                }
            }
            .ignoresSafeArea()
            // Handoff: pick it up on the iPhone or iPad at the same moment.
            .userActivity(ChurnActivity.watchingType, isActive: playback.current != nil) { activity in
                guard let current = playback.current,
                      let handoff = model.activity(watching: current, at: playback.handoffSeconds) else { return }
                activity.title = current.title
                activity.addUserInfoEntries(from: handoff.userInfo)
                activity.webpageURL = model.client?.baseURL
                activity.isEligibleForHandoff = true
            }
            .alert(Text(verbatim: .cannotPlay((playback.current ?? request).title)), isPresented: .constant(problem != nil)) {
                Button("OK") { dismiss() }
            } message: {
                Text(verbatim: problem ?? "")
            }
            .alert("You're Offline", isPresented: .constant(needsConnection)) {
                Button("OK") { dismiss() }
            } message: {
                let title = (playback.current ?? request).title
                if title.isEmpty { Text("Playing that needs a connection.") }
                else { Text("\(title) needs a connection to play.") }
            }
            .task {
                let session = model.signOuts
                let isOffline = await model.isOfflineNow()
                // Closed, or signed out, while it asked.
                guard !Task.isCancelled, session == model.signOuts else { return }
                // Asked for by voice while offline, it has a name only Churn could have matched.
                guard !isOffline, !request.itemId.isEmpty else { return needsConnection = true }
                playback.ended = { dismiss() }
                playback.asksChurn = model.asksChurn()
                playback.failed = { problem = $0 }
                playback.lostConnection = { lost in
                    // Nothing may start behind the message if the network returns.
                    playback.close()
                    // This window can outlast whoever opened it.
                    if session == model.signOuts { model.lostConnection(playing: playback.current ?? request, at: lost) }
                    needsConnection = true
                }
                playback.watched = { model.ratings.watched($0) }
                await playback.start(request, client: model.client)
            }
            // What was playing was theirs, as on the iPhone. Closed here, so nothing starts before the window goes.
            .onChange(of: model.signOuts) {
                // Nor is whoever comes next asked what they thought of it.
                playback.watched = { _ in }
                playback.close()
                dismiss()
            }
            .onDisappear {
                controls.stop()
                asking?.cancel()
                let report = playback.close()
                Task {
                    // Continue Watching is right only once Churn knows where this stopped.
                    await report?.value
                    await model.refresh()
                    await model.ratings.ask(in: model.library) { false }
                }
            }
    }
}

/// One idle timer per player window, shared by the window buttons and
/// the full-screen toggle. Movement invalidates the previous deadline.
@MainActor @Observable
final class PlayerControls {
    private(set) var visible = false
    @ObservationIgnored private var hide: Task<Void, Never>?

    @discardableResult
    func pointerMoved(sleep: @escaping @MainActor (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }) -> Task<Void, Never> {
        hide?.cancel()
        visible = true
        let task = Task { [weak self] in
            do { try await sleep(.seconds(2)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.visible = false
        }
        hide = task
        return task
    }

    func stop() {
        hide?.cancel()
        hide = nil
        visible = false
    }
}

/// Attach the empty player before loading the first item. If AVKit first
/// sees an already loaded item, the elapsed label can stay at zero until
/// the controls are hidden and shown again.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let scan: FilmScan
    let showControls: Bool
    let pointerMoved: () -> Void

    func makeNSView(context: Context) -> PlayerHost { PlayerHost(player: player, scan: scan) }

    func updateNSView(_ host: PlayerHost, context: Context) {
        host.pointerMoved = pointerMoved
        host.showControls = showControls
    }

    static func dismantleNSView(_ host: PlayerHost, coordinator: ()) {
        host.stopListening()
        host.pointerMoved = nil
    }
}

final class PlayerHost: NSView {
    let video = AVPlayerView()
    private let scan: FilmScan
    private let keys: MacScanKeys
    private let notifications: NotificationCenter
    typealias InstallMonitor = (@escaping (NSEvent) -> NSEvent?) -> Any?
    private let installMonitor: InstallMonitor
    private var monitor: Any?
    var pointerMoved: (() -> Void)?
    var showControls = false {
        didSet { if oldValue != showControls { updateButtons() } }
    }

    init(player: AVPlayer, scan: FilmScan? = nil, notifications: NotificationCenter = .default,
         installMonitor: @escaping InstallMonitor = { handler in
             NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown], handler: handler)
         }) {
        self.scan = scan ?? FilmScan(player: player)
        keys = MacScanKeys(self.scan)
        self.notifications = notifications
        self.installMonitor = installMonitor
        super.init(frame: .zero)
        video.frame = bounds
        video.autoresizingMask = [.width, .height]
        video.controlsStyle = .inline
        // Keep video, captions and timestamps in one window in full screen.
        // AVKit's own button would move just the video to a second window.
        video.showsFullScreenToggleButton = false
        video.allowsPictureInPicturePlayback = true
        video.showsSharingServiceButton = false
        video.updatesNowPlayingInfoCenter = false
        video.player = player
        addSubview(video)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopListening()
        guard let window else { return }
        // Any exposed backing at the edge of the video should match the letterbox.
        window.backgroundColor = .black
        window.titlebarSeparatorStyle = .none
        window.acceptsMouseMovedEvents = true
        // AppKit owns these buttons in full screen. Apply the idle state
        // before the exit animation exposes them, then reconcile after it.
        notifications.addObserver(self, selector: #selector(willExitFullScreen),
                                  name: NSWindow.willExitFullScreenNotification, object: window)
        notifications.addObserver(self, selector: #selector(didExitFullScreen),
                                  name: NSWindow.didExitFullScreenNotification, object: window)
        updateButtons()
        // AVKit handles pointer tracking over its own view and treats arrow
        // keys as one-second steps. Observe events in this player window only.
        monitor = installMonitor { [weak self] event in
            guard let self, let target = event.window, target.isKeyWindow,
                  target === self.window,
                  target.attachedSheet == nil else { return event }
            if event.type == .mouseMoved {
                self.pointerMoved?()
                return event
            }
            if event.type == .leftMouseDown {
                let onVideo = PlayerSeek.isVideoPoint(self.video.convert(event.locationInWindow, from: nil),
                                                      bounds: self.video.bounds, video: self.video.videoBounds)
                // A click on the controls is theirs: Play, or a place on the timeline.
                if self.scan.isOn { self.scan.finish(playing: onVideo) }
                guard event.clickCount == 2, onVideo else { return event }
                target.toggleFullScreen(nil)
                return nil
            }
            let isEditing = target.firstResponder is NSTextView
            if !isEditing, self.keys.handle(event) { return nil }
            if let player = self.video.player, player.currentItem?.status == .readyToPlay,
               PlayerSeek.handleWindowSpace(event, windowHasFocus: target.firstResponder === target, toggle: {
                   player.timeControlStatus == .paused ? player.play() : player.pause()
               }) {
                return nil
            }
            return event
        }
    }

    @objc private func willExitFullScreen(_ notification: Notification) {
        updateButtons(exitingFullScreen: true)
    }

    @objc private func didExitFullScreen(_ notification: Notification) {
        updateButtons()
    }

    func stopListening() {
        keys.stop()
        notifications.removeObserver(self, name: NSWindow.willExitFullScreenNotification, object: nil)
        notifications.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func updateButtons(exitingFullScreen: Bool = false) {
        guard let window, exitingFullScreen || !window.styleMask.contains(.fullScreen) else { return }
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = !showControls
        }
    }
}

extension PlayerSeek {
    // Leave the top window buttons and the bottom transport controls alone.
    static func isVideoPoint(_ point: CGPoint, bounds: CGRect, video: CGRect) -> Bool {
        video.contains(point) && bounds.insetBy(dx: 0, dy: 60).contains(point)
    }

    // A seek can move focus off AVKit's play button and onto the window.
    // Focused controls and text fields must keep their own Space behavior.
    @MainActor static func handleWindowSpace(_ event: NSEvent, windowHasFocus: Bool, toggle: () -> Void) -> Bool {
        guard windowHasFocus, event.charactersIgnoringModifiers == " ",
              event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty else {
            return false
        }
        if !event.isARepeat { toggle() }
        return true
    }

    static func offset(key: NSEvent.SpecialKey?, modifiers: NSEvent.ModifierFlags) -> Double? {
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        let step = modifiers.contains(.shift) ? 30.0 : 10.0
        switch key {
        case .leftArrow: return -step
        case .rightArrow: return step
        default: return nil
        }
    }
}

/// One title at a time in a player window, then the next episode. Streams
/// from Churn (the Mac doesn't keep downloads) and keeps Churn told where
/// playback is, with ChurnPlayback's reporter, as the other apps do.
@MainActor @Observable
final class MacPlayback {
    let player: AVPlayer
    let scan: FilmScan
    private(set) var isLoading = true
    private(set) var current: PlayRequest?
    private(set) var title: String?
    /// Captions drawn over the video when the stream has none of its own.
    private(set) var caption: String?
    /// Where playback is, to the nearest ten seconds: enough for Handoff,
    /// and changing rarely enough not to redraw the window every second.
    private(set) var handoffSeconds = 0.0
    private(set) var seekTimestamp: String?
    /// Paused by someone, rather than loading or still to start.
    private(set) var isPaused = false
    @ObservationIgnored private var hideTimestamp: Task<Void, Never>?

    var ended: () -> Void = {}
    var failed: (String) -> Void = { _ in }
    /// Called instead of `failed` when nothing got through to Churn.
    @ObservationIgnored var lostConnection: ((ContinuousClock.Instant) -> Void)?
    /// How a title that's slow to open asks whether Churn is there.
    @ObservationIgnored var asksChurn: Connection.Ask?
    /// Between those questions. Tests don't wait.
    @ObservationIgnored var connectionPause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    @ObservationIgnored private var client: ChurnClient?
    @ObservationIgnored var reporter: PlaybackReporter?
    @ObservationIgnored private var next: NextEpisode?
    /// Called as each title stops, with what to ask about it, if anything.
    @ObservationIgnored var watched: (RatingQuestion?) -> Void = { _ in }
    @ObservationIgnored private var ask: (Double) -> RatingQuestion? = { _ in nil }
    @ObservationIgnored private var track: CaptionTrack?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastPaused: Bool?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// Asks after the connection while a title opens, and no longer.
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var nowPlaying: NowPlaying? {
        didSet { oldValue?.end() }
    }

    init() {
        player = AVPlayer.forApp()
        scan = FilmScan(player: player)
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var position: Double {
        let seconds = scan.place ?? player.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }
    private var paused: Bool { player.timeControlStatus == .paused }

    func start(_ request: PlayRequest, client: ChurnClient?) async {
        guard !closed else { return }
        self.client = client
        guard let client else {
            return failed(String(localized: "Churn can't be reached."))
        }
        stopObserving()
        isLoading = true
        isPaused = false
        current = request
        title = request.title
        caption = nil
        track = nil
        let watch = lostConnection == nil ? nil : Connection.watch(client, ask: asksChurn, loaded: { [weak self] in
            self?.player.currentItem?.loaded ?? 0
        }, pause: connectionPause, left: { [weak self] in
            guard let self, !closed else { return }
            ended()
        }) { [weak self] asked in
            guard let self, !closed else { return }
            lostConnection?(asked)
        }
        watching = watch
        defer { watch?.cancel() }
        do {
            let stream = try await ChurnStream.open(request.itemId, audio: request.audio, client: client)
            guard !closed else { return }
            let item = stream.item
            let playerItem = stream.playerItem()
            title = item.seriesName.map { "\($0) · \(item.name)" } ?? item.name
            nowPlaying = NowPlaying(item)
            let itemId = item.id
            reporter = PlaybackReporter(item: item) { kind, report in
                try await client.report(itemId: itemId, kind, report)
            }
            next = item.nextEpisode
            ask = { RatingQuestion.after(item, position: $0) }
            player.replaceCurrentItem(with: playerItem)
            scan.showsPicture = item.playbackMethod == .direct
            SharePlay.shared.coordinate(player, playing: request)
            try await resume(playerItem, requested: request.startSeconds, saved: item.positionTicks,
                             runtimeTicks: item.runtimeTicks)
            guard !closed else { return }
            isLoading = false
            nowPlaying?.begin(player, scan: scan)
            observe(player, playerItem)
            await applyCaptions(playerItem, tracks: item.subtitles)
            // Until here: the resume point and captions come from Churn too.
            watch?.cancel()
            guard !closed else { return }
            player.play()
            await reporter?.start(position: position, now: now)
        } catch {
            guard !closed else { return }
            watch?.cancel()
            let cause = await Connection.cause(client, ask: asksChurn, of: error)
            guard !closed else { return }
            switch cause {
            case let .lost(asked) where lostConnection != nil: lostConnection?(asked)
            case .title, .lost: failed(error.localizedDescription)
            // Signed out while the last episode played: the next one never opens.
            case .left: ended()
            }
        }
    }

    /// Called after installing the item, before playback and progress reporting start.
    func resume(_ item: AVPlayerItem, requested: Double?, saved: Int?, runtimeTicks: Int?) async throws {
        try await Self.waitUntilReady(item)
        guard !closed else { return }
        let start = StartPosition.seconds(requested: requested, saved: saved, runtimeTicks: runtimeTicks)
        if start > 0 {
            let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
            await player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                              toleranceBefore: tolerance, toleranceAfter: tolerance)
        }
    }

    /// Stop, and tell Churn where: the task ends once Churn has been told,
    /// for whoever closes it again too.
    @discardableResult
    func close() -> Task<Void, Never>? {
        guard !closed else { return closing }
        closed = true
        watching?.cancel()
        let (reporter, position, now) = (reporter, position, now)
        watched(ask(position))
        scan.stop()
        player.pause()
        stopObserving()
        // Or its controls could still play it, behind a message, with nobody following.
        player.replaceCurrentItem(with: nil)
        nowPlaying = nil
        // They hold the window's state, and so this player: neither would ever go.
        (ended, failed, lostConnection, asksChurn, watched) = ({}, { _ in }, nil, nil, { _ in })
        let task = Task<Void, Never> { await reporter?.stop(position: position, now: now) }
        closing = task
        return task
    }

    private func stopObserving() {
        scan.stop()
        hideTimestamp?.cancel()
        seekTimestamp = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        rateObservation?.invalidate()
        rateObservation = nil
    }

    // MARK: Captions

    /// The stream's own subtitles, chosen as the viewer last did; or Churn's
    /// WebVTT track drawn over the video when the stream has none.
    private func applyCaptions(_ item: AVPlayerItem, tracks: [PlaybackSubtitle]) async {
        let settings = CaptionPreference.current
        if let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
            let options = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
            if !options.isEmpty {
                let chosen = settings.on
                    ? CaptionPick.best(options, wanted: settings.language,
                                       preferredLanguages: Locale.preferredLanguages,
                                       language: { $0.extendedLanguageTag ?? $0.locale?.identifier },
                                       title: { $0.displayName })
                    : nil
                item.select(chosen, in: group)
                return
            }
        }
        guard settings.on, let pick = CaptionPreference.best(tracks), let client else { return }
        if let text = try? await client.subtitles(pick) { track = CaptionTrack(webVTT: text) }
    }

    // MARK: Following playback

    private func observe(_ player: AVPlayer, _ item: AVPlayerItem) {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4),
                                                      queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        rateObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playStateChanged() }
        }
        let center = NotificationCenter.default
        tokens = [
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Winding shows its own time, and Churn hears where it ends.
                    guard self?.scan.isOn != true else { return }
                    // A skip has shown its own already.
                    if self?.scan.skipped == nil, let seconds = self?.player.currentTime().seconds {
                        self?.showSeekTimestamp(at: seconds)
                    }
                    self?.nowPlaying?.update()
                    self?.reportNow()
                }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reachedEnd() }
            },
        ]
    }

    // Observe jumps after the initial resume seek. Read the actual landing
    // time so keyboard, media keys and scrubbing all give the same feedback.
    @discardableResult
    func showSeekTimestamp(at seconds: Double, sleep: @escaping @MainActor (Duration) async throws -> Void = {
        try await Task.sleep(for: $0)
    }) -> Task<Void, Never>? {
        guard let clock = PlayerSeek.clock(seconds) else { return nil }
        hideTimestamp?.cancel()
        seekTimestamp = clock
        hideTimestamp = Task { [weak self] in
            do { try await sleep(.milliseconds(1250)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.seekTimestamp = nil
        }
        return hideTimestamp
    }

    private var lastTick = 0.0

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let text = track?.text(at: seconds)
        if text != caption { caption = text }
        let rounded = (seconds / 10).rounded(.down) * 10
        if rounded != handoffSeconds { handoffSeconds = rounded }
        // Churn hears every second, as from the other apps.
        guard now - lastTick >= 1 else { return }
        lastTick = now
        let (reporter, position, paused, now) = (reporter, position, paused, now)
        Task { await reporter?.tick(position: position, paused: paused, now: now) }
    }

    private func playStateChanged() {
        // Played some other way while winding, as with a media key.
        if scan.isOn, !paused { scan.finish() }
        guard player.timeControlStatus != .waitingToPlayAtSpecifiedRate, paused != lastPaused else { return }
        lastPaused = paused
        isPaused = paused
        nowPlaying?.update()
        reportNow()
    }

    private func reportNow() {
        let (reporter, position, paused, now) = (reporter, position, paused, now)
        Task { await reporter?.changed(position: position, paused: paused, now: now) }
    }

    func reachedEnd() {
        guard let next else {
            // Closing lets go of what the window asked for, this included.
            let ended = ended
            close()
            return ended()
        }
        let (reporter, position, now) = (reporter, position, now)
        watched(ask(position))
        Task { await reporter?.stop(position: position, now: now) }
        stopObserving()
        Task { await start(PlayRequest(itemId: next.id, title: next.name), client: client) }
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
}

/// The title in the Mac's Now Playing (Control Center and the menu bar), and
/// the media keys and AirPods' controls while it plays.
@MainActor
private final class NowPlaying {
    private let info: [String: Any]
    private weak var player: AVPlayer?
    private weak var scan: FilmScan?
    private var targets: [(MPRemoteCommand, Any)] = []

    init(_ item: PlaybackItem) {
        var info: [String: Any] = [MPMediaItemPropertyTitle: item.name,
                                   MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue]
        let subtitle = [item.seriesName, Format.episode(item.seasonNumber, item.episodeNumber)]
            .compactMap { $0 }.joined(separator: " · ")
        if !subtitle.isEmpty { info[MPMediaItemPropertyArtist] = subtitle }
        if let runtime = item.runtimeTicks { info[MPMediaItemPropertyPlaybackDuration] = Ticks.seconds(runtime) }
        self.info = info
    }

    func begin(_ player: AVPlayer, scan: FilmScan) {
        self.player = player
        self.scan = scan
        let commands = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MPRemoteCommandEvent) -> Bool) {
            let target = command.addTarget { event in
                MainActor.assumeIsolated { action(event) ? .success : .commandFailed }
            }
            targets.append((command, target))
        }
        on(commands.playCommand) { [weak player] _ in player?.play(); return player != nil }
        on(commands.pauseCommand) { [weak player] _ in player?.pause(); return player != nil }
        on(commands.togglePlayPauseCommand) { [weak player] _ in
            guard let player else { return false }
            player.timeControlStatus == .paused ? player.play() : player.pause()
            return true
        }
        commands.skipForwardCommand.preferredIntervals = [10]
        commands.skipBackwardCommand.preferredIntervals = [10]
        on(commands.skipForwardCommand) { [weak self] _ in self?.jump(by: 10) ?? false }
        on(commands.skipBackwardCommand) { [weak self] _ in self?.jump(by: -10) ?? false }
        on(commands.changePlaybackPositionCommand) { [weak scan] event in
            guard let scan, let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            scan.go(to: event.positionTime)
            return true
        }
        update()
    }

    private func jump(by seconds: Double) -> Bool {
        scan?.skip(by: seconds) ?? false
    }

    /// Where playback is, and whether it's paused; the system counts on from there.
    func update() {
        guard let player else { return }
        var info = info
        let seconds = player.currentTime().seconds
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = seconds.isFinite ? seconds : 0
        info[MPNowPlayingInfoPropertyPlaybackRate] = Double(player.rate)
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = player.timeControlStatus == .paused ? .paused : .playing
    }

    func end() {
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }
}
