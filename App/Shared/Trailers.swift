import AVKit
import ChurnAPI
import SwiftUI

// A title's trailer, played inside the app. The household's Churn fetches it
// when someone asks. Where that is off, or fails, YouTube opens instead.

/// Getting one trailer and playing it to its end.
@MainActor @Observable
final class TrailerSession: Identifiable {
    enum Stage { case getting, playing(AVPlayer), failed, finished }
    private(set) var stage = Stage.getting
    /// Whether the trailer's picture is moving, or has been.
    private(set) var isMoving = false
    let title: TrailerOf
    /// The title's own picture, for the wait.
    let art: URL?
    @ObservationIgnored private let client: ChurnClient
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var movement: NSKeyValueObservation?
    @ObservationIgnored private var ending: (any NSObjectProtocol)?

    init(_ title: TrailerOf, art: URL? = nil, client: ChurnClient, askingEvery pause: Duration = .milliseconds(700)) {
        self.title = title
        self.art = art
        self.client = client
        self.pause = pause
    }

    var player: AVPlayer? { if case let .playing(player) = stage { player } else { nil } }

    /// Has Churn fetch a trailer while its title's page is read, so it is here
    /// when it's wanted. Not for a page only passed through.
    static func fetchEarly(_ found: Trailer, of title: TrailerOf, client: ChurnClient, after pause: Duration = .seconds(1)) async {
        guard found.file == .available, (try? await Task.sleep(for: pause)) != nil else { return }
        _ = try? await client.fetchTrailerEarly(of: title)
    }

    /// Usually at once, or a few seconds when the page has only just opened.
    func start() async {
        // Churn gives up on its own well before this.
        for _ in 0..<200 {
            guard let answer = try? await client.askForTrailer(of: title) else { return fail() }
            if answer.file == .fetching {
                try? await Task.sleep(for: pause)
                if Task.isCancelled { return }
                continue
            }
            guard !Task.isCancelled else { return }
            guard answer.file == .ready, let url = answer.fileUrl.flatMap({ client.resolve($0) }) else { return fail() }
            return play(url)
        }
        fail()
    }

    func stop() {
        player?.replaceCurrentItem(with: nil)
        status = nil
        movement = nil
        if let ending { NotificationCenter.default.removeObserver(ending) }
        ending = nil
        if case .failed = stage { return }
        stage = .finished
    }

    private func fail() {
        if Task.isCancelled { return }
        stage = .failed
    }

    private func play(_ url: URL) {
        let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) ?? []
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies]))
        #if !os(macOS)
        let name = AVMutableMetadataItem()
        name.identifier = .commonIdentifierTitle
        name.value = title.title as NSString
        name.extendedLanguageTag = "und"
        item.externalMetadata = [name]
        #endif
        status = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.stage = .failed }
        }
        ending = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                        queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stage = .finished }
        }
        let player = AVPlayer.forApp()
        player.replaceCurrentItem(with: item)
        movement = player.observe(\.timeControlStatus) { [weak self] player, _ in
            guard player.timeControlStatus == .playing else { return }
            Task { @MainActor in self?.isMoving = true }
        }
        stage = .playing(player)
        player.play()
    }
}

/// Plays a title's trailer. Nothing at all for a title without one.
struct TrailerButton: View {
    @Environment(\.openURL) private var openURL
    let trailer: Trailer?
    let title: TrailerOf
    /// The title's own picture, to wait with.
    let art: URL?
    let client: ChurnClient?
    /// Quiets whatever else is playing.
    var willPlay: () -> Void = {}
    @State private var session: TrailerSession?
    @State private var wontPlay = false
    @State private var noYouTube = false
    /// Not under another page, whose trailer ⌘T would be.
    @State private var isShowing = false

    var body: some View {
        if let id = trailer?.youtubeId {
            Button("Trailer", systemImage: "movieclapper") { play(id) }
            #if !os(tvOS)
            .onAppear { isShowing = true }
            .onDisappear { isShowing = false }
            .focusedSceneValue(\.playTrailer, isShowing ? PlayTrailer(title: title) { play(id) } : nil)
            #endif
            .playsTrailer($session) { wontPlay = true }
            .alert(Text("This Trailer Won’t Play Here Right Now"), isPresented: $wontPlay) {
                Button("Watch on YouTube") { openYouTube(id) }
                Button("Cancel", role: .cancel) {}
            }
            .alert(Text("Couldn’t Open YouTube"), isPresented: $noYouTube) {
                Button("OK") {}
            } message: {
                Text("Check that the YouTube app is installed.")
            }
        }
    }

    private func play(_ id: String) {
        guard session == nil else { return }
        guard trailer?.file != .off, let client else { return openYouTube(id) }
        willPlay()
        session = TrailerSession(title, art: art, client: client)
    }

    private func openYouTube(_ id: String) {
        guard let url = Self.youTube(id) else { return }
        openURL(url) { opened in if !opened { noYouTube = true } }
    }

    static func youTube(_ id: String) -> URL? {
        #if os(tvOS)
        // A TV has no browser to fall back on, so this is the app's own link.
        URL(string: "youtube://www.youtube.com/watch?v=\(id)")
        #else
        URL(string: "https://www.youtube.com/watch?v=\(id)")
        #endif
    }
}

#if !os(tvOS)
/// The trailer of the title on the screen, for the menu and ⌘T.
struct PlayTrailer: Equatable {
    let title: TrailerOf
    let play: @MainActor () -> Void

    static func == (one: Self, other: Self) -> Bool { one.title == other.title }
}

extension FocusedValues {
    @Entry var playTrailer: PlayTrailer?
}

/// Play Trailer in the Mac's menu bar and the iPad's.
struct PlayTrailerCommand: View {
    @FocusedValue(\.playTrailer) private var trailer

    var body: some View {
        Button("Play Trailer") { trailer?.play() }
            .keyboardShortcut("t")
            .disabled(trailer == nil)
    }
}
#endif

extension View {
    /// Asks Churn whether a title has a trailer. The button appears with a
    /// short fade, after what was there, so nothing moves under a finger.
    /// A new `revision` asks again, as when trailers were just turned on.
    func findsTrailer(of title: TrailerOf, client: ChurnClient?, revision: Int = 0,
                      into trailer: Binding<Trailer?>) -> some View {
        task(id: TrailerSearch(title: title, revision: revision)) {
            trailer.wrappedValue = nil
            // Out of reach, or an older Churn: the page just doesn't mention it.
            guard let client, let found = try? await client.trailer(of: title),
                  !Task.isCancelled, found.youtubeId != nil else { return }
            withAnimation(.easeOut(duration: 0.2)) { trailer.wrappedValue = found }
            await TrailerSession.fetchEarly(found, of: title, client: client)
        }
    }

    /// Shows the player while there is a session, and says when it couldn't play.
    fileprivate func playsTrailer(_ session: Binding<TrailerSession?>, failed: @escaping () -> Void) -> some View {
        modifier(TrailerPresentation(session: session, failed: failed))
    }
}

private struct TrailerSearch: Hashable {
    let title: TrailerOf
    let revision: Int
}

private struct TrailerPresentation: ViewModifier {
    @Binding var session: TrailerSession?
    let failed: () -> Void

    #if os(iOS)
    @State private var presenter = TrailerPresenter()

    func body(content: Content) -> some View {
        content.onChange(of: session?.id) {
            guard let session else { return }
            presenter.present(session) { didFail in
                self.session = nil
                if didFail { failed() }
            }
        }
    }
    #else
    @State private var didFail = false
    /// The one on the screen, to silence once it isn't.
    @State private var showing: TrailerSession?

    func body(content: Content) -> some View {
        presented(content).onChange(of: session?.id) {
            showing?.stop()
            showing = session
        }
    }

    private func presented(_ content: Content) -> some View {
        #if os(tvOS)
        content.fullScreenCover(item: $session, onDismiss: dismissed) { screen($0).ignoresSafeArea() }
        #else
        content.sheet(item: $session, onDismiss: dismissed) { session in
            screen(session)
                .frame(width: 960, height: 540)
                .overlay(alignment: .topLeading) {
                    Button("Close", systemImage: "xmark") { self.session = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                        .padding(12)
                }
        }
        #endif
    }

    /// An alert can appear only once the player has gone.
    private func dismissed() {
        if didFail { failed() }
        didFail = false
    }

    private func screen(_ session: TrailerSession) -> some View {
        ZStack {
            Color.black
            if let player = session.player {
                TrailerSurface(player: player)
            }
            TrailerWait(session: session)
        }
        .task { await session.start() }
        .onChange(of: session.isOver) {
            if case .failed = session.stage { didFail = true }
            self.session = nil
        }
        .onDisappear { session.stop() }
    }
    #endif
}

private extension TrailerSession {
    var isOver: Bool {
        switch stage {
        case .failed, .finished: true
        case .getting, .playing: false
        }
    }
}

#if os(tvOS)
private struct TrailerSurface: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
#elseif os(macOS)
private struct TrailerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
#else
/// The system's player over the app, with its own way to close it. It opens
/// at once, and the trailer starts in it when it's here.
@MainActor
final class TrailerPresenter: NSObject, @MainActor AVPlayerViewControllerDelegate {
    private var session: TrailerSession?
    private var getting: Task<Void, Never>?
    private var closed: (Bool) -> Void = { _ in }

    func present(_ session: TrailerSession, closed: @escaping (_ failed: Bool) -> Void) {
        guard let over = PhonePlayer.topViewController() else { return closed(false) }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        self.session = session
        self.closed = closed
        let controller = AVPlayerViewController()
        controller.delegate = self
        controller.modalPresentationStyle = .fullScreen
        // A trailer is over in two minutes; it doesn't need a window of its own.
        controller.allowsPictureInPicturePlayback = false
        // Play and skip have nothing to do until there is a trailer.
        controller.showsPlaybackControls = false
        over.present(controller, animated: true)
        if let area = controller.contentOverlayView {
            let wait = UIHostingController(rootView: TrailerWait(session: session) { [weak self, weak controller] in
                controller?.dismiss(animated: true) { self?.finish() }
            })
            wait.view.backgroundColor = .clear
            wait.view.frame = area.bounds
            wait.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.addChild(wait)
            area.addSubview(wait.view)
            wait.didMove(toParent: controller)
        }
        follow(session, in: controller)
        getting = Task { await session.start() }
    }

    private func follow(_ session: TrailerSession, in controller: AVPlayerViewController) {
        withObservationTracking { _ = (session.stage, session.isMoving) } onChange: { [weak self, weak controller] in
            Task { @MainActor in
                guard let self, let controller, self.session === session else { return }
                switch session.stage {
                case .getting: break
                case let .playing(player):
                    if controller.player !== player { controller.player = player }
                    if session.isMoving, !controller.showsPlaybackControls {
                        controller.contentOverlayView?.isUserInteractionEnabled = false
                        controller.showsPlaybackControls = true
                    }
                case .failed, .finished:
                    return controller.dismiss(animated: true) { self.finish() }
                }
                self.follow(session, in: controller)
            }
        }
    }

    func playerViewController(_ controller: AVPlayerViewController,
                              willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator) {
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            if !context.isCancelled { self?.finish() }
        }
    }

    private func finish() {
        guard let session else { return }
        self.session = nil
        getting?.cancel()
        var failed = false
        if case .failed = session.stage { failed = true }
        session.stop()
        closed(failed)
    }
}
#endif
