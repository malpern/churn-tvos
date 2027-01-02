import ChurnAPI
import Foundation
import Observation
import SwiftUI
import TVServices
import UIKit

/// What to play, and from where: `startSeconds` nil resumes, 0 starts over.
struct PlayRequest: Identifiable, Hashable {
    let itemId: String
    let title: String
    var startSeconds: Double?
    /// A commentary to hear instead of the film's own sound, this once.
    var audio: Int?
    var id: String { itemId }
}

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case launching
        case connect
        case pairing(code: String, approveURL: URL?)
        /// Several people are paired and nobody is chosen yet.
        case choosing
        case ready
    }

    var phase: Phase = .launching
    var address: String
    var message: String?
    /// Looking for Churn on its own, before anyone types an address.
    private(set) var discovering = false
    private(set) var client: ChurnClient?
    private(set) var user: AuthUser?
    /// This Churn can get new titles. One that can't says so.
    private(set) var canDownload = true

    // The filtered lists are stored, not computed, so views that show them
    // don't refilter the library each time they redraw.
    var library: [LibraryItem] = [] {
        didSet {
            movies = library.filter { $0.type == .movie }
            shows = library.filter { $0.type == .series }
        }
    }
    private(set) var movies: [LibraryItem] = []
    private(set) var shows: [LibraryItem] = []

    var continueWatching: [ContinueWatchingItem] = [] {
        didSet {
            inProgress = continueWatching.filter { $0.upNext != true }
            upNext = continueWatching.filter { $0.upNext == true }
        }
    }
    private(set) var inProgress: [ContinueWatchingItem] = []
    private(set) var upNext: [ContinueWatchingItem] = []
    /// The QR code for the approval page, made once when pairing starts.
    private(set) var pairingQR: UIImage?
    var libraryProblem: String?
    var playing: PlayRequest?
    /// Home's Resume takes focus once, at launch; later visits to Home leave
    /// focus where the viewer put it.
    @ObservationIgnored var launchFocusGiven = false

    private let store: any PairingStore
    private let homeCache: HomeCache
    /// How the app reaches Churn: the network, or in a Debug build launched
    /// with CHURN_DEMO=1, a made-up Churn in memory that pairs at once, so
    /// the UI tests and the simulator need no real server.
    private let transport: any HTTPTransport
    private let defaults: UserDefaults
    private let cookies: any CookieJar
    private let topShelf: TopShelfStore?
    private let reloadTopShelf: () -> Void
    private let builtInAddress: String?
    /// The address found or typed, here and on the person's other devices.
    @ObservationIgnored private let server: ServerMemory
    private let screen4K: () -> Bool
    private let demo: Bool
    /// How long to wait between asks whether a pairing was approved.
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let nearby: any NearbyAnnouncing
    @ObservationIgnored private let home: any HomeFinding
    @ObservationIgnored private let phoneHearing: any PlayHearing
    /// iPhones allowed to play here, and one waiting to be.
    let phones: PhoneRequests
    /// What the person watching thought of things.
    let ratings = YourRatings()
    let watchLater = WatchLater()
    /// What the person watching opened from Search on this Apple TV.
    let recentSearches: RecentSearches

    init(services: AppServices = .live()) {
        store = services.store
        homeCache = services.homeCache
        transport = services.transport
        defaults = services.defaults
        cookies = services.cookies
        topShelf = services.topShelf
        reloadTopShelf = services.reloadTopShelf
        builtInAddress = services.builtInServer
        screen4K = services.screen4K
        demo = services.demo
        wait = services.wait
        nearby = services.nearby
        home = services.home
        phoneHearing = services.phones
        phones = PhoneRequests(defaults: services.defaults)
        recentSearches = RecentSearches(defaults: services.defaults)
        demoArrivals = services.demoArrivals
        server = ServerMemory(defaults: services.defaults, cloud: services.cloud)
        address = server.saved ?? ""
        home.found = { [weak self] address in self?.foundAtHome(address) }
        phoneHearing.answer = { [weak self] ask, asking in
            await self?.answer(ask, asking: asking) ?? .unavailable
        }
        phoneHearing.left = { [phones] in phones.left($0) }
        #if DEBUG
        // Launch the demo with CHURN_DEMO_PHONE=1 to see the question.
        if demo, ProcessInfo.processInfo.environment["CHURN_DEMO_PHONE"] == "1" { demoPhoneAsks() }
        #endif
    }
    private var pairingTask: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?

    // MARK: Signing in

    /// Everyone paired on this Apple TV. Nil until someone pairs.
    private(set) var household: Household?
    /// The tab showing. Choosing someone else to watch goes back to Home.
    var tab: AppTab = .home

    /// Who is watching, if anyone is chosen.
    var watching: PairedPerson? { household?.current }

    func start() async {
        if demo {
            // Every demo launch starts unpaired and pairs with the demo Churn,
            // once: a re-run of the root task must not wipe a paired demo.
            guard phase == .launching else { return }
            store.delete()
            homeCache.clear()
            startPairing(Demo.baseURL)
            return
        }
        guard let saved = store.load(), !saved.people.isEmpty else {
            phase = .connect
            discover()
            return
        }
        household = saved
        guard let person = saved.current else {
            phase = .choosing
            return
        }
        await signIn(as: person)
    }

    /// Who's watching: sign in as someone already paired on this Apple TV.
    func choose(_ person: PairedPerson) async {
        guard var household else { return }
        household.choose(person.id)
        self.household = household
        try? store.save(household)
        clearSession()
        tab = .home
        phase = .launching
        await signIn(as: person)
    }

    /// Finds Churn without typing: the address used before, the one built
    /// in, then `churn` on the tailnet. Found, it goes straight to the code.
    private func discover() {
        let candidates = ServerDiscovery.candidates(saved: server.saved,
                                                    builtIn: builtInAddress)
        search(candidates, quietly: true)
    }

    /// Stops looking, so the address can be typed.
    func stopDiscovering() {
        discoveryTask?.cancel()
        discoveryTask = nil
        discovering = false
        home.stop()
    }

    /// Checks the address is a Churn this app can use, then shows a code to
    /// approve. A bare name such as `churn` is tried over https and http.
    func connect() {
        message = nil
        let candidates = ServerDiscovery.typed(address)
        guard !candidates.isEmpty else {
            message = ChurnError.invalidAddress.localizedDescription
            return
        }
        search(candidates, quietly: false)
    }

    private func search(_ candidates: [URL], quietly: Bool, fromHome: Bool = false) {
        discoveryTask?.cancel()
        discovering = true
        discoveryTask = Task {
            let found = await ServerDiscovery(transport: transport).find(candidates, stayingPut: fromHome)
            guard !Task.isCancelled else { return }
            guard let found else {
                if quietly {
                    if fromHome {
                        // It says it's here but doesn't answer. Looking again
                        // at once would find it again at once, for ever.
                        discovering = false
                        try? await wait(.seconds(15))
                        guard !Task.isCancelled, phase == .connect else { return }
                    }
                    // Perhaps a Mac at home runs Churn. It keeps looking while
                    // the address can be typed: tvOS may ask the person first.
                    home.start()
                    try? await wait(.seconds(3))
                }
                guard !Task.isCancelled else { return }
                discovering = false
                // Typed: pair with it anyway, so the error says what went wrong.
                if !quietly, let first = candidates.first { startPairing(first) }
                return
            }
            discovering = false
            home.stop()
            address = found.absoluteString
            server.remember(address)
            #if DEBUG
            // The intro preview shows what it found and pairs nothing.
            if IntroPlayer.preview { return }
            #endif
            startPairing(found)
        }
    }

    /// A Mac at home says it runs Churn: show it a code, unless this Apple TV
    /// has an address already or someone is typing one.
    private func foundAtHome(_ found: URL) {
        guard phase == .connect, address.isEmpty else { return }
        home.stop()
        search([found], quietly: true, fromHome: true)
    }

    /// Someone else pairs this Apple TV from their own phone, as themselves.
    func addPerson() {
        guard let household else { return }
        message = nil
        startPairing(household.baseURL)
    }

    func cancelPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        nearby.stop()
        pairingQR = nil
        phase = restingPhase
    }

    /// Takes whoever is watching off this Apple TV.
    func signOut() {
        guard let person = watching else { return forgetEveryone(saying: nil) }
        unpair(person.id, saying: nil)
    }

    /// Where to go when pairing stops: back to Churn if someone is signed in,
    /// to Who's watching if people are paired, else to the address.
    private var restingPhase: Phase {
        if client != nil { return .ready }
        return household?.people.isEmpty == false ? .choosing : .connect
    }

    private func startPairing(_ baseURL: URL) {
        pairingTask?.cancel()
        pairingTask = Task {
            let client = ChurnClient(baseURL: baseURL, transport: transport)
            do {
                try Compatibility.check(try await client.meta())
                let start = try await client.startPairing(deviceName: UIDevice.current.name, kind: .tv)
                let approveURL = client.approveURL(start)
                pairingQR = approveURL.flatMap { QRCode.image(for: $0.absoluteString) }
                phase = .pairing(code: start.code, approveURL: approveURL)
                // An iPhone or Mac in the room offers to sign it in first.
                nearby.announce(code: start.code, name: UIDevice.current.name)
                let approved = try await client.waitForApproval(start, sleep: wait)
                nearby.stop()
                let signedIn = client.signedIn(with: approved.token)
                var user = approved.user
                if user == nil { user = try await signedIn.session().user }
                var home = household.flatMap { $0.baseURL == baseURL ? $0 : nil } ?? Household(baseURL: baseURL)
                home.add(PairedPerson(userId: user?.id ?? UUID().uuidString, name: user?.name ?? "", token: approved.token))
                try store.save(home)
                household = home
                clearSession()
                tab = .home
                await open(signedIn, user: user)
            } catch is CancellationError {
                return
            } catch {
                nearby.stop()
                pairingQR = nil
                phase = restingPhase
                message = error.localizedDescription
            }
        }
    }

    private func signIn(as person: PairedPerson) async {
        guard let household else { return }
        let client = ChurnClient(baseURL: household.baseURL, token: person.token, transport: transport)
        if let snapshot = homeCache.load(for: person.userId) {
            // Show Home as it was last time, at once. Home refreshes itself as it
            // appears, which also catches a token Churn no longer accepts.
            library = snapshot.library
            continueWatching = snapshot.continueWatching
            await open(client, user: nil, refreshing: false)
            guard let session = try? await client.session(), let user = session.user, self.client == client else { return }
            canDownload = session.downloads != false
            self.user = user
            remember(user, for: person)
            return
        }
        do {
            let session = try await client.session()
            guard session.authenticated, let user = session.user else {
                throw ChurnError.http(status: 401, code: nil, message: nil)
            }
            remember(user, for: person)
            canDownload = session.downloads != false
            await open(client, user: user)
        } catch let error as ChurnError where error.isUnauthorized {
            unpair(person.id, saying: Self.unpairedMessage(person.name))
        } catch {
            // Offline or the server is down: keep the pairing and try the library anyway.
            await open(client, user: nil)
        }
    }

    /// Churn's name or id for someone changed since they paired: keep the new one.
    private func remember(_ user: AuthUser, for person: PairedPerson) {
        guard user.id != person.userId || user.name != person.name else { return }
        household?.identify(token: person.token, as: user)
        if let household { try? store.save(household) }
    }

    /// - Parameter refreshing: load before showing Home, so Resume is there to
    ///   take the focus; false when Home already has what it showed last time.
    private func open(_ client: ChurnClient, user: AuthUser?, refreshing: Bool = true) async {
        pairingQR = nil
        self.client = client
        self.user = user
        recentSearches.show(for: household?.current?.userId ?? user?.id)
        launchFocusGiven = false
        // AVPlayer can't send an Authorization header, so media requests are
        // signed in with Churn's session cookie instead. One cookie at a time:
        // it replaces the last person's.
        if let cookie = client.sessionCookie { cookies.setCookie(cookie) }
        loadArrivals()
        if refreshing { await refresh() } else { checkArrivals() }
        if self.client != nil {
            phase = .ready
            if let link = pendingLink {
                pendingLink = nil
                open(link)
            }
            if let spoken = pendingSpoken {
                pendingSpoken = nil
                playSpoken(spoken.term, kind: spoken.kind)
            }
            if let term = pendingSearch {
                pendingSearch = nil
                showSearch(term)
            }
        }
    }

    private static func unpairedMessage(_ name: String) -> String {
        name.isEmpty ? String(localized: "This Apple TV was unpaired. Pair it again.")
            : String(localized: "\(name) was unpaired from this Apple TV. Pair again from their phone.")
    }

    /// Removes someone from this Apple TV. Their token stays on Churn's list
    /// of paired devices until it is removed there.
    private func unpair(_ id: String, saying text: String?) {
        homeCache.remove(for: id)
        recentSearches.forget(id)
        guard var household else { return forgetEveryone(saying: text) }
        household.remove(id)
        guard !household.people.isEmpty else { return forgetEveryone(saying: text) }
        self.household = household
        try? store.save(household)
        clearSession()
        message = text
        if let next = household.current {
            phase = .launching
            Task { await signIn(as: next) }
        } else {
            phase = .choosing
        }
    }

    private func forgetEveryone(saying text: String?) {
        phones.forgetAll()
        store.delete()
        homeCache.clear()
        recentSearches.forgetEveryone()
        topShelf?.clear()
        reloadTopShelf()
        clearSession()
        household = nil
        message = text
        phase = .connect
    }

    private func clearSession() {
        if let client, let saved = cookies.cookies(for: client.baseURL) {
            saved.filter { $0.name == "churn_session" }.forEach(cookies.deleteCookie)
        }
        client = nil
        user = nil
        library = []
        continueWatching = []
        libraryProblem = nil
        playing = nil
        arrivals = ArrivalList()
        fetchSteps = [:]
        peopleChanges += 1
        justArrived = nil
        downloads = Downloads()
        downloadsKnown = false
        lastRequested = nil
        hidden = []
        favourites = []
        ratings.clear()
        watchLater.clear()
        homePath = NavigationPath()
        recentSearches.show(for: nil)
        searchText = ""
    }

    // MARK: Library

    @ObservationIgnored private var refreshGeneration = 0

    /// A title page can stay open while another device saves progress.
    func becameActive() async {
        guard phase == .ready, playing == nil else { return }
        await refresh()
    }

    func refresh() async {
        guard let client else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            async let libraryResponse = client.library()
            async let resumeResponse = client.continueWatching()
            let (lib, resume) = try await (libraryResponse, resumeResponse)
            guard isCurrentRefresh(generation, client: client) else { return }
            library = lib.items
            continueWatching = resume.items
            if demoArrivals { seedDemoArrivals() } else {
                let requested = try? await client.requested()
                guard isCurrentRefresh(generation, client: client) else { return }
                if let requested { lastRequested = requested }
                syncWithChurn(refreshedLibrary: lib.state == .ok && requested != nil)
                checkArrivals()
            }
            updateTopShelf(resume.items)
            Task { await ratings.load(client) }
            Task { await watchLater.load(client) }
            if lib.state == .ok, let person = watching {
                try? homeCache.save(HomeSnapshot(library: lib.items, continueWatching: resume.items), for: person.userId)
            }
            libraryProblem = lib.state == .ok ? nil
                : (lib.detail ?? String(localized: "Churn can't read the library (\(lib.state.rawValue))."))
        } catch {
            guard isCurrentRefresh(generation, client: client) else { return }
            if (error as? ChurnError)?.isUnauthorized == true {
                if let person = watching { unpair(person.id, saying: Self.unpairedMessage(person.name)) }
                else { forgetEveryone(saying: Self.unpairedMessage("")) }
            } else {
                libraryProblem = error.localizedDescription
            }
        }
    }

    private func isCurrentRefresh(_ generation: Int, client: ChurnClient) -> Bool {
        !Task.isCancelled && refreshGeneration == generation && self.client == client
    }

    /// The saved position of a movie or episode, if it is in Continue watching.
    func resumeItem(for itemId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.id == itemId && $0.upNext != true && $0.positionTicks > 0 }
    }

    /// The episode to offer for a show: the one in progress or up next.
    func resumeItem(forSeries seriesId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.seriesId == seriesId }
    }

    func play(_ request: PlayRequest) {
        phones.dismiss()
        ratings.doneAsking()
        playing = request
        if let item = library.first(where: { $0.id == request.itemId }) { markSeen(item) }
    }

    // MARK: Asked by an iPhone

    /// Listens while Churn is on screen with someone signed in.
    func hearPhones(_ listening: Bool) {
        if listening { phoneHearing.start() } else {
            phoneHearing.stop()
            phones.dismiss()
        }
    }

    /// An iPhone on this Wi-Fi asks to play something. One allowed before
    /// plays at once, in place of whatever is on; a new one is asked about,
    /// but never over something playing.
    func answer(_ ask: TVPlayAsk, asking: @MainActor () async -> Void) async -> TVPlayAnswer {
        guard phase == .ready, let client else { return .unavailable }
        let known = phones.allowed.contains(ask.key)
        guard known || (playing == nil && phones.canAsk) else { return .busy }
        guard let item = try? await client.playback(itemId: ask.itemId) else { return .notFound }
        let title = item.seriesName.map { "\($0): \(item.name)" } ?? item.name
        if !known {
            guard playing == nil, phones.canAsk else { return .busy }
            let answer = await phones.ask(ask, title: title, telling: asking)
            guard answer == .playing else { return answer }
        }
        // Someone else may have been chosen to watch, or signed out, meanwhile.
        guard phase == .ready, self.client == client else { return .unavailable }
        play(PlayRequest(itemId: item.id, title: item.name))
        return .playing
    }

    #if DEBUG
    private func demoPhoneAsks() {
        Task {
            while phase != .ready { try await Task.sleep(for: .milliseconds(200)) }
            try await Task.sleep(for: .seconds(2))
            guard let id = movies.last?.id else { return }
            let ask = try TVPlayAsk(itemId: id, device: "Sam's iPhone", answering: .fresh(), with: .init())
            _ = await answer(ask, asking: {})
        }
    }
    #endif

    // MARK: Top Shelf and links

    /// The Home tab's pages, so a link from the Top Shelf can open one.
    var homePath = NavigationPath()
    /// A link that arrived before anyone was signed in; opened once someone is.
    @ObservationIgnored private var pendingLink: DeepLink?
    @ObservationIgnored private var topShelfTask: Task<Void, Never>?

    /// A `churn://` link from the Top Shelf.
    func open(_ link: DeepLink) {
        guard phase == .ready else {
            pendingLink = link
            return
        }
        switch link {
        case .play(let id):
            if let show = library.first(where: { $0.id == id && $0.type == .series }) { return showPage(show) }
            let title = continueWatching.first { $0.id == id }?.episodeTitle
                ?? continueWatching.first { $0.id == id }?.title
                ?? library.first { $0.id == id }?.name ?? ""
            play(PlayRequest(itemId: id, title: title))
        case .title(let id):
            guard let item = library.first(where: { $0.id == id }) else { return }
            showPage(item)
        }
    }

    private func showPage(_ item: LibraryItem) {
        playing = nil
        tab = .home
        homePath = NavigationPath([item])
    }

    // MARK: Siri

    /// What Search shows; Siri fills it in when it can't find what was asked for.
    var searchText = ""
    /// A Siri request that arrived before anyone was signed in.
    @ObservationIgnored private var pendingSpoken: (term: String, kind: LibraryItem.Kind?)?

    /// Opens Search, filled in with `term` when there is one
    /// ("Search Churn for Paddington", or the Find something new card).
    func showSearch(_ term: String? = nil) {
        guard phase == .ready else {
            if let term { pendingSearch = term }
            return
        }
        playing = nil
        searchText = term ?? ""
        tab = .search
    }

    /// A Siri search that arrived before anyone was signed in.
    @ObservationIgnored private var pendingSearch: String?

    /// "Play South Park in Churn": a movie plays from where it was left, a show
    /// from its episode in progress or up next, or opens its page when there
    /// is none. Nothing in the library by that name opens Search with it.
    func playSpoken(_ term: String, kind: LibraryItem.Kind? = nil) {
        guard phase == .ready else {
            pendingSpoken = (term, kind)
            return
        }
        guard let item = SpokenTitle.match(term, in: library, kind: kind) else {
            playing = nil
            searchText = term
            tab = .search
            return
        }
        switch item.type {
        case .movie:
            play(PlayRequest(itemId: item.id, title: item.name))
        case .series:
            if let episode = resumeItem(forSeries: item.id) {
                play(PlayRequest(itemId: episode.id, title: episode.episodeTitle ?? episode.title))
            } else {
                showPage(item)
            }
        }
    }

    /// Saves Continue watching for the Top Shelf, with its artwork, then asks
    /// the system to redraw it.
    private func updateTopShelf(_ items: [ContinueWatchingItem]) {
        guard let shelf = topShelf, let client else { return }
        var snapshot = TopShelfSnapshot(items) { season, episode in
            String(localized: "S\(season), E\(episode)", comment: "Season and episode number, e.g. S29, E4")
        }
        snapshot.ready = arrivals.unseenReady.compactMap { library.item(for: $0) }
            .prefix(TopShelfSnapshot.rowLimit).map(TopShelfSnapshot.readyEntry)
        topShelfTask?.cancel()
        topShelfTask = Task {
            // Artwork first, so the shelf never points at a file that isn't there yet.
            for entry in snapshot.entries where !shelf.hasImage(for: entry) {
                let kind = ChurnClient.ImageKind(rawValue: entry.imageKind) ?? .primary
                let url = client.imageURL(itemId: entry.imageItemId, kind: kind, maxWidth: 1000)
                guard let (data, response) = try? await transport.send(URLRequest(url: url)),
                      response.statusCode == 200 else { continue }
                try? shelf.saveImage(data, for: entry)
            }
            guard !Task.isCancelled else { return }
            if (try? shelf.save(snapshot)) != nil {
                reloadTopShelf()
            }
        }
    }

    // MARK: Getting titles

    /// What the person watching asked for on this Apple TV, until they watch
    /// it (the On its way row on Home).
    private(set) var arrivals = ArrivalList()
    /// What the app is doing for a title right now, by search key.
    private(set) var fetchSteps: [String: FetchStep] = [:]
    /// Something that has just become ready to play, for the banner.
    var justArrived: Arrival?
    @ObservationIgnored private var lastArrivalCheck = Date.distantPast

    private var arrivalsKey: String? { watching.map { "arrivals.\($0.userId)" } }

    private func loadArrivals() {
        guard let key = arrivalsKey, let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(ArrivalList.self, from: data) else {
            arrivals = ArrivalList()
            return
        }
        arrivals = saved
    }

    private func saveArrivals() {
        guard !demoArrivals, let key = arrivalsKey, let data = try? JSONEncoder().encode(arrivals) else { return }
        defaults.set(data, forKey: key)
    }

    /// Where something asked for has got to.
    func status(of arrival: Arrival) -> Arrival.Status {
        arrival.status(step: fetchSteps[arrival.key], download: downloads.download(for: arrival),
                       inLibrary: library.item(for: arrival) != nil)
    }

    /// The On its way entry for a search result, if this person asked for it here.
    func arrival(for result: SearchResult) -> Arrival? { arrivals[result.key] }

    /// How often who is watching has changed: what was being got before is no
    /// longer this list's business, even if the same person comes back.
    @ObservationIgnored private var peopleChanges = 0

    /// One press. A movie is added to Churn and its download started, with
    /// the release the web's Download button would pick; a show is added, and
    /// its seasons are picked on its page.
    /// - Parameter cinema: a copy filmed in a cinema will do, if there is nothing else.
    /// - Parameter again: search again, however new Churn's last search is.
    func get(_ result: SearchResult, quality: DownloadQuality? = nil, cinema: Bool = false, again: Bool = false) async {
        guard let client, fetchSteps[result.key] == nil else { return }
        let key = result.key, people = peopleChanges
        // The answer to a question about it keeps what was chosen before.
        let quality = quality ?? (cinema || again ? arrivals[key]?.quality : nil)
        arrivals.add(result, at: .now)
        arrivals.update(key) { $0.quality = quality }
        saveArrivals()
        fetchSteps[key] = .requesting
        do {
            if result.kind == .series {
                _ = try await client.requestTitle(result)
            } else {
                let outcome = try await MovieFetcher(client: client, screen4K: screen4K()).fetch(result, quality: quality, cinema: cinema, again: again) { step in
                    await self.setStep(step, for: key, people: people)
                }
                // Someone else may be watching by now: the list is theirs.
                guard people == peopleChanges else { return }
                switch outcome {
                // Unconfirmed: if it never shows up, it can be got again in ten minutes.
                case let .started(movieId), let .unconfirmed(movieId):
                    arrivals.update(key) {
                        $0.started = true
                        $0.arrId = movieId
                    }
                case let .noCopy(_, detail): arrivals.update(key) { $0.problem = .noCopy(detail) }
                case let .cinemaOnly(movieId):
                    arrivals.update(key) {
                        $0.problem = .cinemaOnly
                        $0.arrId = movieId
                    }
                }
            }
        } catch {
            guard people == peopleChanges else { return }
            arrivals.update(key) { $0.problem = .failed(error.localizedDescription) }
        }
        guard people == peopleChanges else { return }
        fetchSteps[key] = nil
        saveArrivals()
        await refreshDownloads()
    }

    private func setStep(_ step: FetchStep, for key: String, people: Int) {
        if people == peopleChanges { fetchSteps[key] = step }
    }

    /// Whether a movie's download can be stopped from here: it is downloading,
    /// waiting or stuck, and not already being added to the library.
    func canStop(_ arrival: Arrival) -> Bool { stoppable(arrival) != nil }

    /// Radarr's id for it, if its download can be stopped.
    private func stoppable(_ arrival: Arrival) -> Int? {
        guard canDownload, !demoArrivals, arrival.kind == .movie, fetchSteps[arrival.key] == nil,
              let download = downloads.download(for: arrival), download.status != .importing else { return nil }
        // Churn's own first: a movie removed and added again has a new one.
        return download.arrId ?? arrival.arrId
    }

    /// Stops a movie's download in Churn, for the whole household.
    /// - Returns: what went wrong, if anything.
    func stop(_ arrival: Arrival) async -> String? {
        guard let client else { return nil }
        // Finished, or stopped elsewhere, while the question was open.
        await refreshDownloads()
        guard let movieId = stoppable(arrival) else { return String(localized: "It had already finished or stopped downloading.") }
        let people = peopleChanges
        do { try await client.cancelMovieDownload(movieId: movieId) } catch {
            guard people == peopleChanges else { return nil }
            let unknown = ChurnClient.mayHaveHappened(despite: error)
            if unknown { arrivals.stopping(arrival.key, at: .now) }
            await refreshDownloads()
            guard people == peopleChanges else { return nil }
            guard unknown else { return error.localizedDescription }
            if downloads.download(for: arrival) != nil { return String(localized: "Churn didn't answer. It may still stop.") }
        }
        // Someone else may have started watching meanwhile: the list is theirs now.
        guard people == peopleChanges else { return nil }
        arrivals.stopped(arrival.key, at: .now)
        downloads = Downloads(downloads.items.filter { !arrival.matches($0) })
        saveArrivals()
        await refreshDownloads()
        return nil
    }

    /// A show's page: its seasons and episodes, and getting them for this TV.
    func showGetting(_ source: ShowGetting.Source) -> ShowGetting? {
        guard let client else { return nil }
        let fetcher = demo
            ? ShowFetcher(client: client, screen4K: screen4K(), sleep: { _ in try await Task.sleep(for: .milliseconds(600)) })
            : ShowFetcher(client: client, screen4K: screen4K())
        return ShowGetting(source: source, client: client, screen4K: screen4K(), canDownload: canDownload, fetcher: fetcher,
                           started: { [weak self] in await self?.refreshDownloads() })
    }

    /// Debug builds launched with CHURN_DEMO_ARRIVALS=1 fill On its way with
    /// made-up entries in every state, from the library's own posters, and
    /// save, request and download nothing.
    @ObservationIgnored private let demoArrivals: Bool

    private func seedDemoArrivals() {
        let movies = library.filter { $0.type == .movie && $0.tmdbId != nil }
        guard demoArrivals, !movies.isEmpty else { return }
        func decode<T: Decodable>(_ value: [String: Any?]) -> T {
            try! JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value.compactMapValues { $0 }))
        }
        func result(_ item: LibraryItem, id: Int) -> SearchResult {
            decode(["key": "movie:\(id)", "kind": "movie", "title": item.name, "year": item.year,
                    "imageUrl": item.imageUrl, "inLibrary": true, "tmdbId": id])
        }
        func download(_ id: Int, _ status: String, _ progress: Double, _ left: String?) -> Download {
            decode(["key": "d\(id)", "kind": "movie", "title": "", "tmdbId": id, "status": status,
                    "progress": progress, "timeLeft": left])
        }
        var list = ArrivalList()
        list.add(result(movies[0], id: movies[0].tmdbId!), at: .now)  // in the library: ready
        for i in 0..<5 { list.add(result(movies[(i + 1) % movies.count], id: 900_000 + i), at: .now) }
        list.update("movie:900004") { $0.problem = .noCopy(nil) }
        // Added with nothing downloading: its page offers the seasons.
        list.add(decode(["key": "series:371980", "kind": "series", "title": "Severance", "year": 2022,
                         "inLibrary": true, "tvdbId": 371_980]), at: .now)
        arrivals = list
        fetchSteps = ["movie:900003": .finding]
        downloads = Downloads([download(900_002, "downloading", 42, "00:12:30"),
                               download(900_001, "importing", 100, nil)])
        checkArrivals()
    }

    /// Opened or played: off the On its way row.
    func markSeen(_ item: LibraryItem) {
        guard let arrival = arrivals.items.first(where: { library.item(for: $0)?.id == item.id }),
              !arrival.seen else { return }
        arrivals.update(arrival.key) { $0.seen = true }
        if justArrived?.key == arrival.key { justArrived = nil }
        changeArrivals { $0.prune(at: .now) }
        saveArrivals()
        updateTopShelf(continueWatching)
    }

    /// Churn's requests, from the last library refresh. Nil until fetched.
    private var lastRequested: [RequestedItem]?
    /// Whether `downloads` has been fetched at least once.
    private var downloadsKnown = false

    /// Changes the list, telling the screens that show it only if it is different
    /// afterwards. Telling them each time Churn is asked about downloads draws
    /// them all again, and an open menu loses a tap while that happens.
    private func changeArrivals<Result>(_ change: (inout ArrivalList) -> Result) -> Result {
        var changed = arrivals
        let result = change(&changed)
        if changed != arrivals { arrivals = changed }
        return result
    }

    /// Brings On its way in line with Churn: everything it is downloading and
    /// everything anyone requested that isn't here yet, however it was started.
    /// Waits until both lists have been read, so nothing is dropped by mistake.
    private func syncWithChurn(refreshedLibrary: Bool = false) {
        guard let lastRequested, downloadsKnown else { return }
        let changed = changeArrivals {
            $0.sync(requested: lastRequested, downloads: downloads.items, at: .now, refreshedLibrary: refreshedLibrary,
                    inLibrary: { arrival in library.item(for: arrival) != nil })
        }
        if changed {
            saveArrivals()
        }
    }

    /// Marks what the library now has as ready, and says so.
    private func checkArrivals() {
        let before = arrivals
        // Ready once the library has it and nothing is still downloading for
        // it (a show getting a new episode arrives when the episode does).
        // Until Churn's downloads are known, a title still downloading would
        // look arrived; wait for them. The demo's made-up entries need no wait.
        let new = downloadsKnown || demoArrivals
            ? changeArrivals { $0.arrived({ arrival in library.item(for: arrival) != nil && downloads.download(for: arrival) == nil }, at: .now) }
            : []
        changeArrivals { $0.prune(at: .now) }
        if let first = new.first {
            justArrived = first
            AccessibilityNotification.Announcement(String(localized: "\(first.title) is ready to watch.")).post()
        }
        if arrivals != before { saveArrivals() }
    }

    /// What Churn is downloading, so cards can show their progress.
    private(set) var downloads = Downloads()

    func refreshDownloads() async {
        guard !demoArrivals, let client, let latest = try? await client.downloads() else { return }
        let now = Date.now
        let due = changeArrivals { $0.observeDownloads(from: downloadsKnown ? downloads : nil, to: latest,
                                            at: now, lastCheck: lastArrivalCheck) }
        if latest != downloads { downloads = latest }
        downloadsKnown = true
        syncWithChurn()
        if due {
            lastArrivalCheck = now
            await refresh()
        }
    }

    /// Movies marked Not interested on this visit, hidden from every row at once.
    private(set) var hidden: Set<String> = []
    /// Movies favourited on this visit.
    private(set) var favourites: Set<String> = []

    func hide(_ movie: SearchResult) async {
        guard let client else { return }
        hidden.insert(movie.key)
        do { try await client.hide(movie) } catch { hidden.remove(movie.key) }
    }

    func favourite(_ movie: SearchResult) async {
        guard let client else { return }
        favourites.insert(movie.key)
        do { try await client.favourite(movie) } catch { favourites.remove(movie.key) }
    }

    func imageURL(_ itemId: String, _ kind: ChurnClient.ImageKind = .primary, width: Int) -> URL? {
        #if DEBUG
        // The demo's titles have their real artwork, straight from TMDB and TheTVDB.
        if let demo = transport as? DemoServer, demo.artwork { return demo.artworkURL(itemId: itemId, kind: kind) }
        #endif
        return client?.imageURL(itemId: itemId, kind: kind, maxWidth: width)
    }
}

/// SwiftUI has its own `LibraryItem` (for Xcode's library); in this app the name means Churn's.
typealias LibraryItem = ChurnAPI.LibraryItem

enum AppTab: Hashable { case home, movies, shows, discover, search, people, settings }

/// Pages reached from a card, besides a library title's own page.
enum Route: Hashable {
    case person(id: String, name: String)
    case learn
    case subject(LearnSubject)
    case browse(BrowseRoute)
    case thisDayInFiction
    case story(StorySummary)
    case guide(GuideOffer, asks: Bool = false)
    case guides
    case directors
    /// A movie from search or Discover, before it's downloaded.
    case movie(SearchResult)
}

extension AppModel {
    /// What a title from search has got to: asked for on this Apple TV, or
    /// downloading in Churn.
    func requestStatus(for result: SearchResult) -> Arrival.Status? {
        if let arrival = arrival(for: result) { return status(of: arrival) }
        guard let download = downloads.download(for: result) else { return nil }
        return Arrival(result, at: .now).status(step: nil, download: download, inLibrary: false)
    }

    /// Nobody has asked for it, or a movie was asked for (perhaps on the web)
    /// and never downloaded, or the last try here didn't work.
    func canRequest(_ result: SearchResult) -> Bool {
        guard canDownload else { return false }
        if let status = requestStatus(for: result) { return status.canRetry }
        if result.canRequest { return true }
        return result.kind == .movie && result.inLibrary == true && result.available != true && result.tmdbId != nil
    }
}
