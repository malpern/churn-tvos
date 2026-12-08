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
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismiss) private var dismiss
    let request: PlayRequest
    @State private var playback = MacPlayback()
    @State private var problem: String?

    var body: some View {
        PlayerSurface(player: playback.player)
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
                if playback.player == nil, problem == nil { ProgressView().controlSize(.large) }
            }
            .background(.black)
            .navigationTitle(playback.title ?? request.title)
            .frame(minWidth: 480, minHeight: 270)
            // AirPlay, always in reach: the floating controls show it only
            // while the pointer is over the video.
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    AirPlayButton(player: playback.player)
                        .frame(width: 28, height: 22)
                        .help("AirPlay")
                }
            }
            // Handoff: pick it up on the iPhone or iPad at the same moment.
            .userActivity(ChurnActivity.watchingType, isActive: playback.current != nil) { activity in
                guard let current = playback.current,
                      let handoff = model.activity(watching: current, at: playback.handoffSeconds) else { return }
                activity.title = current.title
                activity.addUserInfoEntries(from: handoff.userInfo)
                activity.webpageURL = model.client?.baseURL
                activity.isEligibleForHandoff = true
            }
            .alert(Text("Can't play \(request.title)"), isPresented: .constant(problem != nil)) {
                Button("OK") { dismiss() }
            } message: {
                Text(verbatim: problem ?? "")
            }
            .task {
                playback.ended = { dismiss() }
                playback.failed = { problem = $0 }
                await playback.start(request, client: model.client)
            }
            .onDisappear {
                playback.close()
                Task { await model.refresh() }
            }
    }
}

/// AVPlayerView in SwiftUI: the Mac's own controls, floating over the video.
private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.showsSharingServiceButton = false
        // Now Playing and the media keys are MacPlayback's, which knows the title.
        view.updatesNowPlayingInfoCenter = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// The system AirPlay picker, sending this player's video to an Apple TV
/// or other AirPlay receiver.
private struct AirPlayButton: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.setAccessibilityLabel(String(localized: "AirPlay"))
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// One title at a time in a player window, then the next episode. Streams
/// from Churn (the Mac doesn't keep downloads) and keeps Churn told where
/// playback is, with ChurnPlayback's reporter, as the other apps do.
@MainActor @Observable
final class MacPlayback {
    private(set) var player: AVPlayer?
    private(set) var current: PlayRequest?
    private(set) var title: String?
    /// Captions drawn over the video when the stream has none of its own.
    private(set) var caption: String?
    /// Where playback is, to the nearest ten seconds: enough for Handoff,
    /// and changing rarely enough not to redraw the window every second.
    private(set) var handoffSeconds = 0.0

    var ended: () -> Void = {}
    var failed: (String) -> Void = { _ in }

    @ObservationIgnored private var client: ChurnClient?
    @ObservationIgnored private var reporter: PlaybackReporter?
    @ObservationIgnored private var next: NextEpisode?
    @ObservationIgnored private var track: CaptionTrack?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var tokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastPaused: Bool?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var nowPlaying: NowPlaying? {
        didSet { oldValue?.end() }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var position: Double {
        let seconds = player?.currentTime().seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }
    private var paused: Bool { player?.timeControlStatus == .paused }

    func start(_ request: PlayRequest, client: ChurnClient?) async {
        self.client = client
        guard let client else {
            return failed(String(localized: "Churn can't be reached."))
        }
        stopObserving()
        current = request
        title = request.title
        caption = nil
        track = nil
        do {
            let item = try await client.playback(itemId: request.itemId, quality: .max)
            guard !closed, let url = client.resolve(item.streamUrl) else {
                if !closed { failed(ChurnError.invalidAddress.localizedDescription) }
                return
            }
            let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) ?? []
            let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
            let playerItem = AVPlayerItem(asset: asset)
            title = item.seriesName.map { "\($0) · \(item.name)" } ?? item.name
            nowPlaying = NowPlaying(item)
            let itemId = item.id
            reporter = PlaybackReporter(item: item) { kind, report in
                try await client.report(itemId: itemId, kind, report)
            }
            next = item.nextEpisode
            let player = self.player ?? AVPlayer()
            player.replaceCurrentItem(with: playerItem)
            self.player = player
            SharePlay.shared.coordinate(player, playing: request)
            try await Self.waitUntilReady(playerItem)
            guard !closed else { return }
            let start = StartPosition.seconds(requested: request.startSeconds, saved: item.positionTicks,
                                              runtimeTicks: item.runtimeTicks)
            if start > 0 {
                let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                await player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                                  toleranceBefore: tolerance, toleranceAfter: tolerance)
            }
            guard !closed else { return }
            nowPlaying?.begin(player)
            observe(player, playerItem)
            await applyCaptions(playerItem, tracks: item.subtitles)
            player.play()
            await reporter?.start(position: position, now: now)
        } catch {
            guard !closed else { return }
            failed(error.localizedDescription)
        }
    }

    /// Stop, and tell Churn where.
    func close() {
        guard !closed else { return }
        closed = true
        let (reporter, position, now) = (reporter, position, now)
        player?.pause()
        stopObserving()
        nowPlaying = nil
        Task { await reporter?.stop(position: position, now: now) }
    }

    private func stopObserving() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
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
                    self?.nowPlaying?.update()
                    self?.reportNow()
                }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reachedEnd() }
            },
        ]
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
        guard player?.timeControlStatus != .waitingToPlayAtSpecifiedRate, paused != lastPaused else { return }
        lastPaused = paused
        nowPlaying?.update()
        reportNow()
    }

    private func reportNow() {
        let (reporter, position, paused, now) = (reporter, position, paused, now)
        Task { await reporter?.changed(position: position, paused: paused, now: now) }
    }

    private func reachedEnd() {
        let (reporter, position, now) = (reporter, position, now)
        Task { await reporter?.stop(position: position, now: now) }
        stopObserving()
        if let next {
            Task { await start(PlayRequest(itemId: next.id, title: next.name), client: client) }
        } else {
            // Nothing follows: let go of Now Playing and the media keys here,
            // since close() does nothing once closed is set.
            player?.pause()
            nowPlaying = nil
            closed = true
            ended()
        }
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

    func begin(_ player: AVPlayer) {
        self.player = player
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
        on(commands.changePlaybackPositionCommand) { [weak player] event in
            guard let player, let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            player.seek(to: CMTime(seconds: event.positionTime, preferredTimescale: 600))
            return true
        }
        update()
    }

    private func jump(by seconds: Double) -> Bool {
        guard let player else { return false }
        let to = max(player.currentTime().seconds + seconds, 0)
        player.seek(to: CMTime(seconds: to, preferredTimescale: 600))
        return true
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
