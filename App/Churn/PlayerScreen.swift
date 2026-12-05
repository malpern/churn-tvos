import AVKit
import ChurnAPI
import ChurnPlayback
import SwiftUI

/// Full-screen playback with the system player.
struct PlayerScreen: View {
    @Environment(AppModel.self) private var model
    let request: PlayRequest
    @State private var session: PlayerSession

    init(request: PlayRequest) {
        self.request = request
        _session = State(initialValue: PlayerSession(request: request))
    }

    var body: some View {
        ZStack {
            Color.black
            if let problem = session.problem {
                VStack(spacing: 24) {
                    Text("Can't play \(request.title)").font(.title2)
                    Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Close") { model.playing = nil }
                }
                .frame(maxWidth: 1100)
            } else if session.player != nil {
                PlayerControllerView(session: session)
            } else {
                ProgressView()
            }
        }
        .ignoresSafeArea()
        .task {
            guard let client = model.client else { return }
            await session.load(client: client) { model.imageURL($0, width: 1120) }
        }
        .onChange(of: session.finished) { _, finished in
            if finished { model.playing = nil }
        }
        .onChange(of: session.nextUp) { _, next in
            // A new request gives the player a new identity, so this session
            // closes (telling Churn where it stopped) and the next one loads.
            if let next { model.play(PlayRequest(itemId: next.id, title: next.name)) }
        }
        .onDisappear {
            session.close()
            Task { await model.refresh() }
        }
    }
}

struct PlayerControllerView: UIViewControllerRepresentable {
    let session: PlayerSession

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = session.player
        controller.appliesPreferredDisplayCriteriaAutomatically = true
        controller.delegate = session.nextEpisodeDelegate
        session.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== session.player { controller.player = session.player }
    }
}

/// Loads an item, starts it at the right place, keeps Churn told where
/// playback is, and offers the skip button inside intro and credit segments.
@MainActor @Observable
final class PlayerSession {
    let request: PlayRequest
    private(set) var player: AVPlayer?
    private(set) var problem: String?
    private(set) var finished = false
    /// The episode to go on to: the viewer took the offer, or let it count down.
    private(set) var nextUp: NextEpisode?
    @ObservationIgnored let nextEpisodeDelegate = NextEpisodeDelegate()
    @ObservationIgnored private var declinedNext = false
    /// While the offer shows, Skip Credits would only compete with it.
    @ObservationIgnored private var offerShowing = false
    @ObservationIgnored weak var controller: AVPlayerViewController?

    @ObservationIgnored private var item: PlaybackItem?
    @ObservationIgnored private var reporter: PlaybackReporter?
    @ObservationIgnored private var shownSkip: SkipAction?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var notificationTokens: [any NSObjectProtocol] = []
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var closed = false

    /// Keep this cheap and free of side effects: SwiftUI can make and drop a
    /// PlayerSession each time PlayerScreen is re-created. Work starts in load().
    init(request: PlayRequest) { self.request = request }

    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var position: Double {
        let seconds = player?.currentTime().seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }

    /// - Parameter stillURL: where to fetch an episode's still, for the next-episode offer.
    func load(client: ChurnClient, stillURL: @escaping (String) -> URL?) async {
        do {
            let item = try await client.playback(itemId: request.itemId)
            guard let url = client.resolve(item.streamUrl) else { throw ChurnError.invalidAddress }
            let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) ?? []
            let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
            let playerItem = AVPlayerItem(asset: asset)
            playerItem.externalMetadata = Self.metadata(for: item)
            let player = AVPlayer(playerItem: playerItem)
            self.item = item
            self.player = player
            let itemId = item.id
            reporter = PlaybackReporter(item: item) { kind, report in
                try await client.report(itemId: itemId, kind, report)
            }
            #if DEBUG
            // For trying the next-episode offer in the simulator without touching
            // anyone's watch history: start shortly before it, and report nothing.
            let rehearsal = ProcessInfo.processInfo.environment["CHURN_REHEARSE_NEXT_EPISODE"].flatMap(Double.init)
            if rehearsal != nil { reporter = nil }
            #endif

            try await Self.waitUntilReady(playerItem)
            guard !closed else { return }
            // Seek before play(), so playback starts at the resume point.
            var start = StartPosition.seconds(requested: request.startSeconds, saved: item.positionTicks,
                                              runtimeTicks: item.runtimeTicks)
            #if DEBUG
            if let rehearsal, let at = NextUp.offerAt(runtimeTicks: item.runtimeTicks, segments: item.segments,
                                                      next: item.nextEpisode) {
                start = max(0, at - rehearsal)
            }
            #endif
            if start > 0 {
                let tolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                await player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                                  toleranceBefore: tolerance, toleranceAfter: tolerance)
            }
            guard !closed else { return }
            observe(player, playerItem)
            offerNextEpisode(item, on: playerItem, stillURL: stillURL)
            player.play()
            // "start" once the resume seek has landed.
            await reporter?.start(position: position, now: now)
        } catch {
            problem = error.localizedDescription
        }
    }

    /// The viewer left the player: tell Churn where they stopped.
    func close() {
        guard !closed else { return }
        closed = true
        let (reporter, position, now) = (reporter, position, now)
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        rateObservation?.invalidate()
        Task { await reporter?.stop(position: position, now: now) }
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
        notificationTokens = [
            center.addObserver(forName: AVPlayerItem.timeJumpedNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reportNow() }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reachedEnd() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.player?.pause()
                    self?.reportNow()
                }
            },
        ]
    }

    /// Arms the player's offer of the next episode, to appear as the credits start.
    private func offerNextEpisode(_ item: PlaybackItem, on playerItem: AVPlayerItem, stillURL: (String) -> URL?) {
        guard let next = item.nextEpisode,
              let at = NextUp.offerAt(runtimeTicks: item.runtimeTicks, segments: item.segments, next: next)
        else { return }
        nextEpisodeDelegate.episodeLine = Format.episode(next.seasonNumber, next.episodeNumber)
        nextEpisodeDelegate.presented = { [weak self] in
            self?.offerShowing = true
            self?.updateSkipButton()
        }
        nextEpisodeDelegate.accepted = { [weak self] in
            self?.offerShowing = false
            self?.nextUp = next
        }
        nextEpisodeDelegate.rejected = { [weak self] in
            self?.offerShowing = false
            self?.declinedNext = true
            self?.updateSkipButton()
        }
        func propose(_ image: UIImage?) {
            let proposal = AVContentProposal(contentTimeForTransition: CMTime(seconds: at, preferredTimescale: 600),
                                             title: next.name, previewImage: image)
            playerItem.nextContentProposal = proposal
        }
        propose(nil)
        // The still arrives well before the credits; until then the offer has none.
        guard let url = stillURL(next.id) else { return }
        Task { [weak self] in
            guard let (data, _) = try? await ImageCache.session.data(from: url),
                  let image = UIImage(data: data), self?.closed == false else { return }
            propose(image)
        }
    }

    /// The end: go on to the next episode unless the viewer said to keep watching.
    private func reachedEnd() {
        if let next = item?.nextEpisode, !declinedNext,
           NextUp.offerAt(runtimeTicks: item?.runtimeTicks, segments: item?.segments, next: next) != nil {
            nextUp = next
        } else {
            finished = true
        }
    }

    private var paused: Bool { player?.timeControlStatus == .paused }
    private var lastPaused: Bool?

    private func tick() {
        updateSkipButton()
        let (reporter, position, paused, now) = (reporter, position, paused, now)
        Task { await reporter?.tick(position: position, paused: paused, now: now) }
    }

    private func playStateChanged() {
        // Buffering (waitingToPlay) is neither a pause nor a resume.
        guard player?.timeControlStatus != .waitingToPlayAtSpecifiedRate, paused != lastPaused else { return }
        lastPaused = paused
        reportNow()
    }

    private func reportNow() {
        let (reporter, position, paused, now) = (reporter, position, paused, now)
        Task { await reporter?.changed(position: position, paused: paused, now: now) }
    }

    private func updateSkipButton() {
        var skip = SkipAction.at(position, in: item?.segments)
        if offerShowing, skip?.kind == .credits { skip = nil }
        guard skip != shownSkip else { return }
        shownSkip = skip
        guard let skip else {
            controller?.contextualActions = []
            return
        }
        controller?.contextualActions = [
            UIAction(title: skip.title, image: UIImage(systemName: "forward.end.fill")) { [weak self] _ in
                self?.player?.seek(to: CMTime(seconds: skip.target, preferredTimescale: 600),
                                   toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600))
            },
        ]
    }

    private static func waitUntilReady(_ item: AVPlayerItem) async throws {
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            switch item.status {
            case .readyToPlay: return
            case .failed: throw item.error ?? ChurnError.http(status: 0, code: nil, message: "The video didn't load.")
            default: try await Task.sleep(for: .milliseconds(100))
            }
        }
        throw ChurnError.http(status: 0, code: "timeout", message: "The video took more than a minute to start.")
    }

    private static func metadata(for item: PlaybackItem) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: String?) -> AVMetadataItem? {
            guard let value, !value.isEmpty else { return nil }
            let metadata = AVMutableMetadataItem()
            metadata.identifier = identifier
            metadata.value = value as NSString
            metadata.extendedLanguageTag = "und"
            return metadata.copy() as? AVMetadataItem
        }
        let subtitle = [item.seriesName, Format.episode(item.seasonNumber, item.episodeNumber)]
            .compactMap { $0 }.joined(separator: " · ")
        return [
            entry(.commonIdentifierTitle, item.name),
            entry(.iTunesMetadataTrackSubTitle, subtitle),
            entry(.commonIdentifierDescription, item.overview),
        ].compactMap { $0 }
    }
}
