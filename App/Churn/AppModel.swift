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
    var address = UserDefaults.standard.string(forKey: "serverAddress") ?? ""
    var message: String?
    /// Looking for Churn on its own, before anyone types an address.
    private(set) var discovering = false
    private(set) var client: ChurnClient?
    private(set) var user: AuthUser?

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

    private let store = CredentialStore()
    private let homeCache = HomeCache.shared()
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

    /// The address built into this copy of the app, if any (Info.plist
    /// `ChurnServer`, set by the build; empty in the public repo).
    private static var builtInAddress: String? {
        (Bundle.main.object(forInfoDictionaryKey: "ChurnServer") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Finds Churn without typing: the address used before, the one built
    /// in, then `churn` on the tailnet. Found, it goes straight to the code.
    private func discover() {
        let candidates = ServerDiscovery.candidates(saved: UserDefaults.standard.string(forKey: "serverAddress"),
                                                    builtIn: Self.builtInAddress)
        search(candidates, quietly: true)
    }

    /// Stops looking, so the address can be typed.
    func stopDiscovering() {
        discoveryTask?.cancel()
        discoveryTask = nil
        discovering = false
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

    private func search(_ candidates: [URL], quietly: Bool) {
        discoveryTask?.cancel()
        discovering = true
        discoveryTask = Task {
            let found = await ServerDiscovery().find(candidates)
            guard !Task.isCancelled else { return }
            discovering = false
            guard let found else {
                // Typed: pair with it anyway, so the error says what went wrong.
                if !quietly, let first = candidates.first { startPairing(first) }
                return
            }
            address = found.absoluteString
            UserDefaults.standard.set(address, forKey: "serverAddress")
            #if DEBUG
            // The intro preview shows what it found and pairs nothing.
            if IntroPlayer.preview { return }
            #endif
            startPairing(found)
        }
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
            let client = ChurnClient(baseURL: baseURL)
            do {
                try Compatibility.check(try await client.meta())
                let start = try await client.startPairing(deviceName: UIDevice.current.name)
                let approveURL = client.approveURL(start)
                pairingQR = approveURL.flatMap { QRCode.image(for: $0.absoluteString) }
                phase = .pairing(code: start.code, approveURL: approveURL)
                let approved = try await client.waitForApproval(start)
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
                pairingQR = nil
                phase = restingPhase
                message = error.localizedDescription
            }
        }
    }

    private func signIn(as person: PairedPerson) async {
        guard let household else { return }
        let client = ChurnClient(baseURL: household.baseURL, token: person.token)
        if let snapshot = homeCache.load(for: person.userId) {
            // Show Home as it was last time, at once. Home refreshes itself as it
            // appears, which also catches a token Churn no longer accepts.
            library = snapshot.library
            continueWatching = snapshot.continueWatching
            await open(client, user: nil, refreshing: false)
            guard let user = try? await client.session().user, self.client == client else { return }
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
        launchFocusGiven = false
        // AVPlayer can't send an Authorization header, so media requests are
        // signed in with Churn's session cookie instead. One cookie at a time:
        // it replaces the last person's.
        if let cookie = client.sessionCookie { HTTPCookieStorage.shared.setCookie(cookie) }
        if refreshing { await refresh() }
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
        store.delete()
        homeCache.clear()
        TopShelfStore.shared()?.clear()
        TVTopShelfContentProvider.topShelfContentDidChange()
        clearSession()
        household = nil
        message = text
        phase = .connect
    }

    private func clearSession() {
        if let client, let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) {
            cookies.filter { $0.name == "churn_session" }.forEach(HTTPCookieStorage.shared.deleteCookie)
        }
        client = nil
        user = nil
        library = []
        continueWatching = []
        libraryProblem = nil
        playing = nil
        requests = [:]
        downloads = Downloads()
        hidden = []
        favourites = []
        homePath = NavigationPath()
        searchText = ""
    }

    // MARK: Library

    func refresh() async {
        guard let client else { return }
        do {
            async let libraryResponse = client.library()
            async let resumeResponse = client.continueWatching()
            let (lib, resume) = try await (libraryResponse, resumeResponse)
            library = lib.items
            continueWatching = resume.items
            updateTopShelf(resume.items)
            if lib.state == .ok, let person = watching {
                try? homeCache.save(HomeSnapshot(library: lib.items, continueWatching: resume.items), for: person.userId)
            }
            libraryProblem = lib.state == .ok ? nil
                : (lib.detail ?? String(localized: "Churn can't read the library (\(lib.state.rawValue))."))
        } catch let error as ChurnError where error.isUnauthorized {
            if let person = watching { unpair(person.id, saying: Self.unpairedMessage(person.name)) }
            else { forgetEveryone(saying: Self.unpairedMessage("")) }
        } catch {
            libraryProblem = error.localizedDescription
        }
    }

    /// The saved position of a movie or episode, if it is in Continue watching.
    func resumeItem(for itemId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.id == itemId && $0.upNext != true && $0.positionTicks > 0 }
    }

    /// The episode to offer for a show: the one in progress or up next.
    func resumeItem(forSeries seriesId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.seriesId == seriesId }
    }

    func play(_ request: PlayRequest) { playing = request }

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
        guard let shelf = TopShelfStore.shared(), let client else { return }
        let snapshot = TopShelfSnapshot(items) { season, episode in
            String(localized: "S\(season), E\(episode)", comment: "Season and episode number, e.g. S29, E4")
        }
        topShelfTask?.cancel()
        topShelfTask = Task {
            // Artwork first, so the shelf never points at a file that isn't there yet.
            for entry in snapshot.entries where !shelf.hasImage(for: entry) {
                let kind = ChurnClient.ImageKind(rawValue: entry.imageKind) ?? .primary
                let url = client.imageURL(itemId: entry.imageItemId, kind: kind, maxWidth: 1000)
                guard let (data, response) = try? await URLSession.shared.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                try? shelf.saveImage(data, for: entry)
            }
            guard !Task.isCancelled else { return }
            if (try? shelf.save(snapshot)) != nil {
                TVTopShelfContentProvider.topShelfContentDidChange()
            }
        }
    }

    // MARK: Requesting

    enum TitleRequest: Equatable { case sending, done, failed(String) }

    /// Titles asked for from search on this visit, by search key. A new
    /// search shows them as requested before Churn's own answer catches up.
    private(set) var requests: [String: TitleRequest] = [:]

    func requestTitle(_ result: SearchResult) async {
        guard let client, result.canRequest else { return }
        requests[result.key] = .sending
        do {
            _ = try await client.requestTitle(result)
            requests[result.key] = .done
            await refreshDownloads()
        } catch {
            requests[result.key] = .failed(error.localizedDescription)
        }
    }

    /// What Churn is downloading, so cards can show their progress.
    private(set) var downloads = Downloads()

    func refreshDownloads() async {
        guard let client, let latest = try? await client.downloads() else { return }
        if latest != downloads { downloads = latest }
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
        client?.imageURL(itemId: itemId, kind: kind, maxWidth: width)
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
}
