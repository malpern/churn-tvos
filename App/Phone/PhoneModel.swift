import ChurnAPI
import Observation
import SwiftUI

/// The iPhone app's state: finding Churn, signing in by pairing, the library
/// (to know what the household has), and getting titles. The work itself is
/// ChurnKit's, shared with the Apple TV app.
@MainActor @Observable
final class PhoneModel {
    enum Phase: Equatable {
        case launching
        /// Looking for Churn without anyone typing.
        case finding
        /// Churn wasn't found: ask for its address.
        case address
        /// Churn is at this address; sign in to it.
        case signIn(URL)
        /// Waiting for the approval in Churn's own page.
        case approving(URL)
        case ready
    }

    var phase: Phase = .launching
    var address = UserDefaults.standard.string(forKey: "serverAddress") ?? ""
    var message: String?

    private(set) var client: ChurnClient?
    private(set) var user: AuthUser?
    private(set) var library: [ChurnAPI.LibraryItem] = [] {
        didSet {
            movies = library.filter { $0.type == .movie }
            shows = library.filter { $0.type == .series }
        }
    }
    private(set) var movies: [ChurnAPI.LibraryItem] = []
    private(set) var shows: [ChurnAPI.LibraryItem] = []
    /// Shared with every device through Churn, so a movie started here
    /// resumes on the TV, and the other way round.
    private(set) var continueWatching: [ContinueWatchingItem] = []
    /// What's playing, full screen.
    var playing: PlayRequest?
    /// Counts ⌘F presses; the tabs open Search when it changes.
    var searchRequested = 0
    /// Saved on this iPhone, to watch without a connection.
    let offline: OfflineLibrary
    /// Whether Churn answered the last time the app asked.
    private(set) var reachable = true
    private(set) var arrivals = ArrivalList()
    private(set) var fetchSteps: [String: FetchStep] = [:]
    private(set) var downloads = Downloads()

    @ObservationIgnored private let store = PhoneKeychain()
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let demo: Bool
    @ObservationIgnored private var requested: [RequestedItem]?
    @ObservationIgnored private var downloadsKnown = false
    @ObservationIgnored private var lastLibraryCheck = Date.distantPast
    @ObservationIgnored private var pairingTask: Task<Void, Never>?
    /// Who is signed in, from the saved sign-in, so On Its Way loads and
    /// saves even when Churn can't be asked (offline, or a background launch).
    @ObservationIgnored private var personId: String?

    init() {
        #if DEBUG
        // A Debug build launched with CHURN_DEMO=1 talks to a made-up Churn in
        // memory, so the simulator can show every screen without touching a
        // real server or requesting anything.
        demo = ProcessInfo.processInfo.environment["CHURN_DEMO"] == "1"
        transport = demo ? DemoServer() : URLSessionTransport()
        #else
        demo = false
        transport = URLSessionTransport()
        #endif
        offline = OfflineLibrary(name: demo ? "Offline-demo" : "Offline")
    }

    // MARK: Signing in

    func start() async {
        guard phase == .launching else { return }
        if demo {
            store.delete()
            phase = .signIn(Demo.baseURL)
            return
        }
        if let saved = store.load(), let person = saved.current {
            personId = person.userId
            await open(ChurnClient(baseURL: saved.baseURL, token: person.token, transport: transport), checking: true)
            return
        }
        phase = .finding
        let builtIn = Bundle.main.object(forInfoDictionaryKey: "ChurnServer") as? String
        let candidates = ServerDiscovery.candidates(saved: address.isEmpty ? nil : address,
                                                    builtIn: builtIn?.isEmpty == false ? builtIn : nil)
        if let found = await ServerDiscovery(transport: transport).find(candidates) {
            phase = .signIn(found)
        } else {
            phase = .address
        }
    }

    /// The address someone typed.
    func connect() async {
        message = nil
        let candidates = ServerDiscovery.typed(address)
        guard !candidates.isEmpty else {
            message = ChurnError.invalidAddress.localizedDescription
            return
        }
        phase = .finding
        if let found = await ServerDiscovery(transport: transport).find(candidates) {
            phase = .signIn(found)
        } else {
            message = String(localized: "Couldn't reach a Churn at that address. Check it, and that this \(ThisDevice.name) is on the same network or tailnet.")
            phase = .address
        }
    }

    func changeServer() {
        pairingTask?.cancel()
        message = nil
        phase = .address
    }

    /// Signs in the way an Apple TV does, without a password in the app:
    /// Churn makes a pairing code, its own approve page opens in a Safari
    /// sheet (where a passkey or an existing sign-in works), and once the
    /// person approves, this iPhone gets its own device token.
    func signIn(presenting approval: WebApproval) {
        guard case let .signIn(baseURL) = phase else { return }
        message = nil
        pairingTask?.cancel()
        pairingTask = Task {
            let client = ChurnClient(baseURL: baseURL, transport: transport)
            let showsPage = !demo
            do {
                let start = try await client.startPairing(deviceName: String(localized: "Churn on \(ThisDevice.name)"))
                guard let approveURL = client.approveURL(start) else { throw ChurnError.invalidAddress }
                phase = .approving(baseURL)
                let approved = try await withThrowingTaskGroup(of: (token: String, user: AuthUser?)?.self) { group in
                    group.addTask { try await client.waitForApproval(start) }
                    if showsPage {
                        group.addTask {
                            do {
                                try await approval.present(approveURL)
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                // Closed the sheet: perhaps after approving, so
                                // give the next poll a moment to see it.
                                try await Task.sleep(for: .seconds(max(start.pollIntervalSeconds, 1) * 2 + 1))
                                throw CancellationError()
                            }
                            return nil
                        }
                    }
                    defer { group.cancelAll() }
                    while let next = try await group.next() {
                        if let next { return next }
                    }
                    throw CancellationError()
                }
                let signedIn = client.signedIn(with: approved.token)
                var user = approved.user
                if user == nil { user = try await signedIn.session().user }
                var household = Household(baseURL: baseURL)
                let userId = user?.id ?? UUID().uuidString
                household.add(PairedPerson(userId: userId, name: user?.name ?? "", token: approved.token))
                personId = userId
                if !demo { try store.save(household) }
                UserDefaults.standard.set(baseURL.absoluteString, forKey: "serverAddress")
                self.user = user
                await open(signedIn, checking: false)
            } catch is CancellationError {
                if case .approving = phase { phase = .signIn(baseURL) }
            } catch {
                phase = .signIn(baseURL)
                message = error.localizedDescription
            }
        }
    }

    /// - Parameter checking: ask Churn whether the saved token still works.
    private func open(_ client: ChurnClient, checking: Bool) async {
        if checking {
            do {
                let session = try await client.session()
                guard session.authenticated else { throw ChurnError.http(status: 401, code: nil, message: nil) }
                user = session.user
            } catch let error as ChurnError where error.isUnauthorized {
                store.delete()
                message = String(localized: "This \(ThisDevice.name) was signed out of Churn. Sign in again.")
                phase = .signIn(client.baseURL)
                return
            } catch {
                // Offline: keep the sign-in and show what there is.
            }
        }
        self.client = client
        // Churn updates the Live Activity by push between the app's own looks.
        OnItsWayActivity.shared.tokenChanged = { token in
            let bundleId = Bundle.main.bundleIdentifier ?? "com.malpern.churn"
            _ = try? await client.registerLiveActivity(
                LiveActivityRegistration(token: token, environment: .thisBuild, bundleId: bundleId))
        }
        // Posters come from Churn, which wants the device token; AsyncImage
        // can't send a header, so the token goes as Churn's session cookie.
        if let cookie = client.sessionCookie { HTTPCookieStorage.shared.setCookie(cookie) }
        loadArrivals()
        phase = .ready
        await refresh()
    }

    func signOut() {
        // Churn stops pushing to this device's Live Activity; asked before
        // the sign-in is cleared below.
        if let client {
            Task { try? await client.unregisterLiveActivity() }
        }
        Task { await offline.removeAll() }
        store.delete()
        if let cookie = client?.sessionCookie { HTTPCookieStorage.shared.deleteCookie(cookie) }
        client = nil
        user = nil
        library = []
        continueWatching = []
        playing = nil
        arrivals = ArrivalList()
        ReadyNotifications.shared.clear()
        ReadyNotifications.shared.scheduleCheck(waiting: false)
        Task { await OnItsWayActivity.shared.endAll() }
        downloads = Downloads()
        requested = nil
        downloadsKnown = false
        personId = nil
        phase = demo ? .signIn(Demo.baseURL) : .address
    }

    // MARK: The library and On its way

    func refresh() async {
        guard let client else { return }
        // First, where anything watched offline stopped, so Continue
        // Watching (here and on the TV) includes it.
        await sendOfflinePositions(client)
        async let libraryItems = try? client.library().items
        async let resumeItems = try? client.continueWatching().items
        let items = await libraryItems
        reachable = items != nil
        if let items { library = items }
        if let items = await resumeItems { continueWatching = items }
        // Opened offline or in the background: learn who is signed in once Churn answers.
        if user == nil, items != nil, let session = try? await client.session(), session.authenticated {
            user = session.user
        }
        if let items = try? await client.requested() { requested = items }
        lastLibraryCheck = .now
        syncWithChurn()
        // Until Churn's downloads are known, a title still downloading would
        // look arrived; wait for them.
        let new = downloadsKnown
            ? arrivals.arrived({ library.item(for: $0) != nil && downloads.download(for: $0) == nil }, at: .now)
            : []
        arrivals.prune(at: .now)
        saveArrivals()
        await ReadyNotifications.shared.post(new) { image($0) }
        await updateActivity()
    }

    /// The Lock Screen and Dynamic Island's On Its Way.
    func updateActivity() async {
        let moving = OnItsWaySummary.make(arrivals.items, status: { status(of: $0) }, now: .now)
        await OnItsWayActivity.shared.show(moving, arrived: OnItsWaySummary.arrived(arrivals.items))
    }

    /// A background refresh: signs back in from the saved sign-in if the app
    /// was launched for this, then looks once. Returns whether anything is
    /// still on its way.
    func checkInBackground() async -> Bool {
        if phase == .launching {
            guard !demo, let saved = store.load(), let person = saved.current else { return false }
            personId = person.userId
            await open(ChurnClient(baseURL: saved.baseURL, token: person.token, transport: transport), checking: false)
        }
        guard let client, phase == .ready else { return false }
        if let latest = try? await client.downloads() {
            downloads = latest
            downloadsKnown = true
        }
        await refresh()
        return activeCount > 0
    }

    func refreshDownloads() async {
        guard let client, let latest = try? await client.downloads() else { return }
        let waiting = arrivals.items.filter { $0.readyAt == nil }
        // A download that just finished may be in the library now.
        let finishing = waiting.contains { arrival in
            let now = latest.download(for: arrival)
            return now?.status == .importing || (now == nil && downloads.download(for: arrival) != nil)
        }
        if latest != downloads { downloads = latest }
        // The first answer since launch: what arrived meanwhile can be marked now.
        let first = !downloadsKnown
        downloadsKnown = true
        syncWithChurn()
        let since = Date.now.timeIntervalSince(lastLibraryCheck)
        if !waiting.isEmpty, first || (finishing && since > 20) || since > 120 {
            await refresh()
        } else {
            await updateActivity()
        }
    }

    private func syncWithChurn() {
        guard let requested, downloadsKnown else { return }
        if arrivals.sync(requested: requested, downloads: downloads.items, at: .now,
                         inLibrary: { library.item(for: $0) != nil }) {
            saveArrivals()
        }
    }

    func status(of arrival: Arrival) -> Arrival.Status {
        arrival.status(step: fetchSteps[arrival.key], download: downloads.download(for: arrival),
                       inLibrary: library.item(for: arrival) != nil)
    }

    /// What a search result has got to: asked for here, or downloading in Churn.
    func status(of result: SearchResult) -> Arrival.Status? {
        if let arrival = arrivals[result.key] { return status(of: arrival) }
        guard let download = downloads.download(for: result) else { return nil }
        return Arrival(result, at: .now).status(step: nil, download: download, inLibrary: false)
    }

    /// Nobody has asked for it, or a movie was asked for and never
    /// downloaded, or the last try didn't work.
    func canGet(_ result: SearchResult) -> Bool {
        if let status = status(of: result) { return status.canRetry }
        if result.canRequest { return true }
        return result.kind == .movie && result.inLibrary == true && result.available != true && result.tmdbId != nil
    }

    /// Titles still on their way, for the tab's badge.
    var activeCount: Int { arrivals.items.filter { $0.readyAt == nil }.count }

    /// One tap, as on the TV: a movie is added and the best copy for the
    /// household's Apple TV starts downloading; a show is added, and its
    /// seasons are chosen on the web.
    func get(_ result: SearchResult) async {
        guard let client, fetchSteps[result.key] == nil else { return }
        let key = result.key
        arrivals.add(result, at: .now)
        saveArrivals()
        fetchSteps[key] = .requesting
        // Asked here, where the reason is plain: it will say when this arrives.
        Task { await ReadyNotifications.shared.askIfNeeded() }
        do {
            if result.kind == .series {
                _ = try await client.requestTitle(result)
            } else {
                // The household watches on a 4K Apple TV, not on this phone.
                let fetcher = demo
                    ? MovieFetcher(client: client, sleep: { _ in try await Task.sleep(for: .milliseconds(600)) })
                    : MovieFetcher(client: client)
                let outcome = try await fetcher.fetch(result) { step in await self.setStep(step, for: key) }
                switch outcome {
                case let .started(movieId):
                    arrivals.update(key) {
                        $0.started = true
                        $0.arrId = movieId
                    }
                case let .noCopy(_, detail): arrivals.update(key) { $0.problem = .noCopy(detail) }
                }
            }
        } catch {
            arrivals.update(key) { $0.problem = .failed(error.localizedDescription) }
        }
        fetchSteps[key] = nil
        saveArrivals()
        await refreshDownloads()
        await updateActivity()
    }

    private func setStep(_ step: FetchStep, for key: String) { fetchSteps[key] = step }

    func image(_ path: String?) -> URL? { path.flatMap { client?.resolve($0) } }

    func image(_ itemId: String, _ kind: ChurnClient.ImageKind = .primary, width: Int) -> URL? {
        client?.imageURL(itemId: itemId, kind: kind, maxWidth: width)
    }

    // MARK: Watching

    private func sendOfflinePositions(_ client: ChurnClient) async {
        for title in offline.shelf.unsent {
            guard (try? await client.report(itemId: title.id, .stop, title.stopReport)) != nil else { return }
            offline.played(title.id, positionTicks: title.positionTicks, sent: true)
        }
    }

    /// Saves a movie or episode on this iPhone.
    func download(_ itemId: String, seriesId: String?) {
        guard let client else { return }
        Task { await offline.download(itemId, seriesId: seriesId, client: client) }
    }

    func play(_ request: PlayRequest) { playing = request }

    /// A movie (or episode) part-watched, to offer Resume.
    func resumeItem(for itemId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.id == itemId && $0.upNext != true && $0.positionTicks > 0 }
    }

    /// The episode to offer for a show: the one in progress or up next.
    func resumeItem(forSeries seriesId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.seriesId == seriesId }
    }

    // MARK: Saved per person

    private var arrivalsKey: String? { (personId ?? user?.id).map { "arrivals.\($0)" } }

    private func loadArrivals() {
        guard !demo, let arrivalsKey, let data = UserDefaults.standard.data(forKey: arrivalsKey),
              let saved = try? JSONDecoder().decode(ArrivalList.self, from: data) else { return }
        arrivals = saved
    }

    private func saveArrivals() {
        guard !demo, let arrivalsKey, let data = try? JSONEncoder().encode(arrivals) else { return }
        UserDefaults.standard.set(data, forKey: arrivalsKey)
    }
}
