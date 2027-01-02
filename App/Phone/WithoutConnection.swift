import AVFoundation
import ChurnAPI
import ChurnPlayback
import Network
import SwiftUI

// What the app does on a plane, or on Wi-Fi that goes nowhere: says so once,
// quietly; puts what's saved first; dims what can't play; and comes back by
// itself when Churn does.

/// How Churn answered the last time the app asked.
enum Connection {
    case good
    /// Nothing got through.
    case offline
    /// Churn answers again, and the library is on its way: everything plays.
    case returning
    /// This device is online, but Churn refused, or answered with an error.
    case churnDown

    init(after error: any Error) {
        if Self.isSomethingElse(error) { self = .offline; return }
        // A player wraps what went wrong underneath in an error of its own.
        let cause = error as? URLError ?? (error as NSError).underlyingErrors.lazy.compactMap { $0 as? URLError }.first
        switch cause?.code {
        case .notConnectedToInternet?, .networkConnectionLost?, .cannotFindHost?, .dnsLookupFailed?, .timedOut?,
             .dataNotAllowed?, .internationalRoamingOff?: self = .offline
        default: self = .churnDown
        }
    }

    /// Something other than Churn answered at its address, as the sign-in page
    /// of a hotel's or plane's Wi-Fi does: with a page of its own, by sending
    /// the app elsewhere, or by refusing without Churn's own error code. A 401
    /// always means signed out.
    static func isSomethingElse(_ error: any Error) -> Bool {
        switch error {
        case DecodingError.dataCorrupted: true
        case let ChurnError.http(status, code, _): code == nil && status != 401 && ((300..<500).contains(status) || status == 511) && status != 429
        case let error as URLError: [.appTransportSecurityRequiresSecureConnection, .httpTooManyRedirects].contains(error.code)
        default: false
        }
    }

    /// Whether a failure says something about the connection or who is signed
    /// in, rather than only about what was asked for.
    static func isInDoubt(after error: any Error) -> Bool {
        error is URLError || isSomethingElse(error) || (error as? ChurnError)?.isUnauthorized == true
    }

    /// Asks whether Churn is there, acting on an answer that ends the session.
    /// Throws `CancellationError` once whoever wanted to know has left.
    typealias Ask = @MainActor () async throws -> Void

    /// While a title opens, which can rightly take a while, asks now and then
    /// whether Churn is still there. `lost` is called once if it isn't, with
    /// when the last question was asked: twice
    /// running, on a link the title itself isn't getting through either, so
    /// about 12 seconds in at the soonest.
    /// - Parameter loaded: how much of the title has arrived.
    /// - Parameter left: whoever wanted the title has been signed out.
    @MainActor
    static func watch(_ client: ChurnClient, ask: Ask? = nil,
                      loaded: @escaping @MainActor () -> Double = { 0 },
                      pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                      left: @escaping @MainActor () -> Void = {},
                      lost: @escaping @MainActor (ContinuousClock.Instant) -> Void) -> Task<Void, Never> {
        Task {
            var misses = 0
            var before = loaded()
            var asked = ContinuousClock.now
            while misses < 2 {
                do { try await pause(.seconds(misses == 0 ? 3 : 1)) } catch { return }
                asked = .now
                do {
                    try await askAgainIfDropped { if let ask { try await ask() } else { _ = try await client.session(within: 4) } }
                    misses = 0
                } catch is CancellationError {
                    if !Task.isCancelled { left() }
                    return
                } catch {
                    misses = Connection(after: error) == .offline ? misses + 1 : 0
                }
                if Task.isCancelled { return }
                let now = loaded()
                if now != before { (before, misses) = (now, 0) }
            }
            lost(asked)
        }
    }

    /// Why a title failed.
    enum Cause: Equatable {
        /// The title itself: Churn answers.
        case title
        /// Nothing gets through, as of when that was asked.
        case lost(ContinuousClock.Instant)
        /// Whoever wanted it has been signed out: there's nobody to tell.
        case left
    }

    /// Whether a title failed because nothing gets through. One request can
    /// time out or drop while Churn answers everything else.
    @MainActor
    static func cause(_ client: ChurnClient?, ask: Ask? = nil, of error: any Error) async -> Cause {
        // Refused: what that says about the session counts as well.
        let refused = (error as? ChurnError)?.isUnauthorized == true
        guard let client, refused || Connection(after: error) == .offline else { return .title }
        let asked = ContinuousClock.now
        do {
            try await askAgainIfDropped { if let ask { try await ask() } else { _ = try await client.session(within: 4) } }
        } catch is CancellationError {
            return .left
        } catch {
            return Connection(after: error) == .offline ? .lost(asked) : .title
        }
        return .title
    }

    /// For a moment after the app comes back, or between networks, a kept
    /// connection can be dead or the new one not up yet. That's worth one more
    /// try, not "You're offline", when someone is waiting.
    @MainActor
    static func askAgainIfDropped<T: Sendable>(_ waiting: Bool = true, _ ask: () async throws -> T) async throws -> T {
        do { return try await ask() }
        catch let error as URLError where [.networkConnectionLost, .notConnectedToInternet].contains(error.code) && waiting && !Task.isCancelled {
            return try await ask()
        }
    }
}

extension AVPlayerItem {
    /// Seconds ready to play, and bytes that arrived: either growing means it's getting through.
    var loaded: Double {
        loadedTimeRanges.reduce(0) { $0 + $1.timeRangeValue.duration.seconds }
            + Double(accessLog()?.events.reduce(0) { $0 + max(0, $1.numberOfBytesTransferred) } ?? 0)
    }
}

extension TitleSearch {
    /// Asked again when the connection comes back.
    struct Question: Hashable { let text: String, online: Bool }

    func search(_ text: String, using model: PhoneModel) async {
        // Offline, the library on this device is all there is to search.
        guard !model.isOffline else { return await search("", client: nil) }
        await model.watchingConnection {
            await search(text, client: model.client)
            return text.isEmpty || isAnswered(text)
        }
    }
}

/// What a page loads, and for whom. One opened offline loads again when the
/// connection comes back.
struct Loading<Title: Hashable>: Hashable {
    let title: Title, online: Bool, session: Int

    @MainActor
    init(_ title: Title, _ model: PhoneModel) { (self.title, online, session) = (title, !model.isOffline, model.signOuts) }
}

/// Loads a page, and again by itself when Churn is back if it couldn't. A page
/// that has what it needs is left alone.
private struct LoadsPage<Title: Hashable>: ViewModifier {
    private struct Attempt: Hashable { let page: Loading<Title>, count: Int }
    private struct Trouble: Hashable { let attempt: Attempt, failed: Bool }

    @Environment(PhoneModel.self) private var model
    let title: Title, failed: Bool
    let load: @MainActor () async -> Void
    @State private var count = 0

    func body(content: Content) -> some View {
        let attempt = Attempt(page: Loading(title, model), count: count)
        content
            .task(id: attempt) { await load() }
            // Only asks for another load: loading can clear `failed`, which ends this.
            .task(id: Trouble(attempt: attempt, failed: failed)) {
                if failed, await model.churnCameBack() { count += 1 }
            }
    }
}

extension View {
    /// - Parameter failed: the page is missing what it asked Churn for.
    func loads(_ title: some Hashable, failed: Bool, _ load: @escaping @MainActor () async -> Void) -> some View {
        modifier(LoadsPage(title: title, failed: failed, load: load))
    }
}

/// An empty page whose contents only Churn knows, until it answers.
struct WaitingForChurn: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        if model.connection == .returning { ProgressView() }
        else {
            ContentUnavailableView("Can't Reach Churn", systemImage: "wifi.slash",
                                   description: Text("This appears as soon as Churn answers."))
        }
    }
}

extension EnvironmentValues {
    /// Opens the list of what's saved on this device, where there is one.
    @Entry var seeSaved: (@MainActor () -> Void)?
}

/// One quiet line at the top of a page, only while Churn can't be reached.
struct ConnectionLine: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        if model.isOffline || model.connection == .churnDown {
            Label(model.isOffline ? "You're offline" : "Can't reach Churn", systemImage: "wifi.slash")
                .font(.subheadline)
                .foregroundStyle(Brand.quiet)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Why part of a page is missing: in the app's own words when it's the connection.
struct ProblemLabel: View {
    @Environment(PhoneModel.self) private var model
    let problem: String

    init(_ problem: String) { self.problem = problem }

    var body: some View {
        if model.isOffline { Label("You're offline, so some of this page is missing.", systemImage: "wifi.slash") }
        else { Label(problem, systemImage: "exclamationmark.triangle") }
    }
}

extension PhoneModel {
    /// Gets a show's seasons for its page, unless nothing gets through now:
    /// what's here stays, and the page asks again when the connection returns.
    func load(_ getting: ShowGetting?) async {
        guard let getting, !isOffline else { return }
        await watchingConnection {
            await getting.load()
            return getting.detail != nil && getting.problem == nil
        }
    }

    /// What a show's page says in place of its seasons, for `ProblemLabel`.
    func problem(with getting: ShowGetting?) -> String? {
        guard let getting else { return nil }
        return getting.problem ?? (isOffline && getting.detail == nil ? "" : nil)
    }
}

/// A whole page that needs Churn, while nothing gets through.
struct NeedsConnection: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.seeSaved) private var seeSaved
    let why: LocalizedStringKey

    init(_ why: LocalizedStringKey) { self.why = why }

    var body: some View {
        let offersSaved = seeSaved != nil && !model.savedTitles.isEmpty
        ContentUnavailableView {
            Label("You're Offline", systemImage: "wifi.slash")
        } description: {
            Text(why)
            if offersSaved { Text("What's on this \(ThisDevice.name) still plays.") }
        } actions: {
            if offersSaved, let seeSaved {
                Button("See What's on This \(ThisDevice.name)", action: seeSaved)
                    .buttonStyle(.glassProminent)
                    .tint(Brand.accent)
                    .foregroundStyle(Brand.onAccent)
            }
        }
    }
}

private struct Dimmed: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let isDimmed: Bool

    func body(content: Content) -> some View {
        content
            .opacity(!isDimmed ? 1 : contrast == .increased ? 0.6 : 0.38)
            .accessibilityHint(isDimmed ? Text("Needs a connection") : Text(verbatim: ""), isEnabled: isDimmed)
    }
}

extension View {
    /// Can't play without a connection: still there, but out of the way.
    func dimmed(_ isDimmed: Bool) -> some View { modifier(Dimmed(isDimmed: isDimmed)) }

    #if os(iOS)
    /// Over a picture with no play symbol of its own: Play was heard, and
    /// whether this can play is being found out.
    func showsFindingOut(_ itemId: String?) -> some View { modifier(FindingOutOverlay(itemId: itemId)) }

    /// Says why something didn't play offline, and offers what would.
    func saysWhatNeedsAConnection(seeSaved: @escaping @MainActor () -> Void) -> some View {
        modifier(NeedsConnectionAlert(seeSaved: seeSaved))
    }
    #endif

    /// Follows the system's network, and while Churn can't be reached keeps
    /// asking, so the app comes back by itself. For the app's outermost view.
    func followsConnection(active: Bool) -> some View { modifier(ConnectionFollower(active: active)) }
}

#if os(iOS)
/// The play symbol, or a small spinner in its place while whether the title
/// can play is being found out.
struct PlaySymbol: View {
    @Environment(PhoneModel.self) private var model
    let itemId: String
    /// As the symbol itself: a spinner takes the button's tint, and would vanish into it.
    var color = Brand.text

    var body: some View {
        let isFindingOut = model.findingOut == itemId
        // Hidden, not gone: nothing beside it moves.
        Image(systemName: "play.fill")
            .foregroundStyle(color)
            .opacity(isFindingOut ? 0 : 1)
            .overlay { if isFindingOut { FindingOutSpinner(color: color) } }
    }
}

private struct FindingOutSpinner: View {
    var color = Brand.text

    var body: some View {
        ProgressView().controlSize(.small).tint(color).accessibilityLabel(Text("Checking the connection"))
    }
}

private struct FindingOutOverlay: ViewModifier {
    @Environment(PhoneModel.self) private var model
    let itemId: String?

    func body(content: Content) -> some View {
        content.overlay {
            if let itemId, model.findingOut == itemId {
                FindingOutSpinner().padding(14).glassEffect(.regular, in: .circle)
            }
        }
    }
}

private struct NeedsConnectionAlert: ViewModifier {
    @Environment(PhoneModel.self) private var model
    let seeSaved: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.alert("You're Offline", isPresented: Binding(get: { model.needsConnection != nil },
                                                             set: { if !$0 { model.needsConnection = nil } }),
                      presenting: model.needsConnection) { _ in
            if !model.savedTitles.isEmpty {
                Button("See What's on This \(ThisDevice.name)", action: seeSaved)
                    .keyboardShortcut(.defaultAction)
            }
            Button("OK", role: .cancel) {}
        } message: { request in
            if model.offline.title(request.itemId)?.isReady == true {
                // Only the film's own sound is saved with it.
                Text("The commentary on \(request.title) needs a connection.")
            } else if request.title.isEmpty {
                Text("Playing that needs a connection.")
            } else {
                Text("\(request.title) isn't saved on this \(ThisDevice.name), so it needs a connection.")
            }
        }
    }
}
#endif

private struct ConnectionFollower: ViewModifier {
    @Environment(PhoneModel.self) private var model
    let active: Bool

    func body(content: Content) -> some View {
        content
            .task {
                guard !UnitTests.running else { return }
                var losing: Task<Void, Never>?
                defer { losing?.cancel() }
                for await path in NWPathMonitor() {
                    losing?.cancel()
                    // A VPN that connects on demand still "requires a connection".
                    if path.status != .unsatisfied { model.networkChanged(available: true); continue }
                    losing = model.losingNetwork()
                }
            }
            .task(id: active && model.phase == .ready && !model.reachable) {
                guard !UnitTests.running, active, model.phase == .ready else { return }
                var patient = false
                while !model.reachable, !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    // In turn: soon back on a good link, and on a slow one at all.
                    await model.checkConnection(patient: patient || !model.isOffline)
                    patient.toggle()
                }
            }
    }
}

#if os(iOS)
/// The top of Home while Churn can't be reached: why, then what still plays.
struct WithoutConnection: View {
    @Environment(\.screenLayout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ConnectionLine().padding(.horizontal, layout.margin)
            SavedShelves()
        }
    }
}

/// What's saved and ready. A tap plays it.
private struct SavedShelves: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout

    var body: some View {
        let saved = model.savedTitles
        let movies = saved.filter { !$0.isEpisode }, episodes = saved.filter(\.isEpisode)
        if !saved.isEmpty {
            VStack(alignment: .leading, spacing: 20) {
                Shelf("On This \(ThisDevice.name)", isSaved: true) {
                    if movies.isEmpty { ForEach(episodes) { SavedStill(title: $0) } }
                    else { ForEach(movies) { SavedPoster(title: $0) } }
                }
                if !movies.isEmpty, !episodes.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 14) { ForEach(episodes) { SavedStill(title: $0) } }
                            .scrollTargetLayout()
                            .padding(.horizontal, layout.margin)
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                }
            }
        }
    }
}

private struct SavedPoster: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let title: OfflineTitle

    var body: some View {
        SavedCardButton(title: title) {
            VStack(alignment: .leading, spacing: 6) {
                SavedArt(url: model.offline.artwork(title.id), symbol: "film").artworkShape()
                Text(verbatim: title.name).font(.footnote).lineLimit(1)
            }
            .frame(width: layout.homePosterWidth, alignment: .leading)
        }
    }
}

private struct SavedStill: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let title: OfflineTitle

    var body: some View {
        SavedCardButton(title: title) {
            VStack(alignment: .leading, spacing: 6) {
                SavedArt(url: model.offline.artwork(title.id), symbol: "tv").artworkShape()
                Text(verbatim: title.seriesName ?? title.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(verbatim: [Format.episode(title.seasonNumber, title.episodeNumber), title.name]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(Brand.quiet).lineLimit(1)
            }
            .frame(width: layout.continueCardWidth, alignment: .leading)
        }
    }
}

private struct SavedCardButton<Card: View>: View {
    @Environment(PhoneModel.self) private var model
    let title: OfflineTitle
    @ViewBuilder let card: Card

    var body: some View {
        Button { model.play(PlayRequest(itemId: title.id, title: title.name)) } label: { card }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Plays"))
            .contextMenu {
                Button("Play", systemImage: "play.fill") { model.play(PlayRequest(itemId: title.id, title: title.name)) }
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                    model.play(PlayRequest(itemId: title.id, title: title.name, startSeconds: 0))
                }
            }
    }
}
#endif
