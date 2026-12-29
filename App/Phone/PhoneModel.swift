import ChurnAPI
import Observation
import SwiftUI

/// Churn's page said this device was signed in, but its approval never
/// reached the app.
private struct SignInUnfinished: LocalizedError {
    let device: String
    var errorDescription: String? {
        String(localized: "Churn didn't finish signing in this \(device). Try again.")
    }
}

/// The state of the iPhone, iPad and Mac apps: finding Churn, signing in by
/// pairing, the library (to know what the household has), and getting
/// titles. The work itself is ChurnKit's, shared with the Apple TV app.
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
        /// Showing this code until the person's iPhone signs this device in.
        case waitingForPhone(URL, code: String)
        case ready
    }

    var phase: Phase = .launching {
        didSet {
            if phase == .address {
                pairingTask?.cancel()
                pairingTask = nil
            }
        }
    }
    var address: String
    var message: String?
    struct PhoneConfirmation: Identifiable {
        let id = UUID()
        let text: String
    }

    private(set) var client: ChurnClient?
    private(set) var user: AuthUser?
    /// What Churn said about getting new titles; nil until it has.
    private var downloadsOn: Bool?
    /// This Churn can get new titles, or hasn't said that it can't.
    var canDownload: Bool { downloadsOn != false }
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
    /// What's playing, full screen or in Picture in Picture.
    var playing: PlayRequest?
    /// Counts requests to play, so asking again for the title already in
    /// Picture in Picture brings it back.
    private(set) var playCount = 0
    /// The last thing asked for that finished, for the app to tap out.
    private(set) var outcome: Outcome?
    /// Stops the player, which in Picture in Picture outlives its page.
    @ObservationIgnored var stopPlayer: () -> Void = {}
    /// Counts ⌘F presses; the tabs open Search when it changes.
    var searchRequested = 0
    /// Where a link, Siri, Spotlight or Handoff asked to go. The app's views
    /// take it and set it back to nil (`Destinations.swift`).
    var destination: Destination?
    /// Saved on this iPhone, to watch without a connection.
    let offline: OfflineLibrary
    /// A TV (or another device) showing a code, waiting for someone to sign
    /// it in: this app offers to, as its person.
    private(set) var waitingDevice: WaitingDevice?
    /// Who else that device could be for. Nil unless this person runs this
    /// Churn, and it can sign in devices for others.
    private(set) var household: [DevicePerson]?
    /// Signing the waiting device in.
    private(set) var signingInDevice = false
    /// Why the last device couldn't be signed in.
    var deviceProblem: String?
    /// Codes shown by TVs on this Wi-Fi, heard over Bonjour.
    private(set) var nearbyCodes: Set<String> = []
    /// Apple TVs on this Wi-Fi with Churn open.
    private(set) var tvs: [NearbyTV] = []
    /// Apple TVs Churn can open its app on through Home Assistant, when an
    /// administrator set that up in Churn's own settings.
    private(set) var houseTVs: [HouseTV] = []
    /// What an Apple TV was last asked to play, while it matters.
    var tvPlay: TVPlayStatus?
    /// An Apple TV has played something for this iPhone before.
    private(set) var usedTV = false
    /// Whether Churn answered the last time the app asked.
    private(set) var reachable = true
    /// The optional accounts Churn can use, for admins.
    let extras = Extras()
    /// What this person thought of things.
    let ratings = YourRatings()
    let watchLater = WatchLater()
    private(set) var arrivals = ArrivalList()
    private(set) var fetchSteps: [String: FetchStep] = [:]
    private(set) var downloads = Downloads()

    @ObservationIgnored private let store: any PairingStore
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let cookies: any CookieJar
    @ObservationIgnored private let notices: any ReadyNoticing
    @ObservationIgnored private let activity: any LiveActivityShowing
    @ObservationIgnored private let spotlight: (any LibraryIndexing)?
    @ObservationIgnored private let widgets: TopShelfStore?
    @ObservationIgnored private let reloadWidgets: @MainActor () -> Void
    @ObservationIgnored private var widgetsTask: Task<Void, Never>?
    /// Continue Watching has come from Churn since signing in, so an empty
    /// list means nothing to continue, not "couldn't ask" (offline).
    @ObservationIgnored private var continueWatchingKnown = false
    @ObservationIgnored private let builtInServer: String?
    /// The address found or typed, here and on the person's other devices.
    @ObservationIgnored private let server: ServerMemory
    @ObservationIgnored private let demo: Bool
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var requested: [RequestedItem]?
    @ObservationIgnored private var downloadsKnown = false
    /// When the library was last loaded. Internal so tests can age it.
    @ObservationIgnored var lastLibraryCheck = Date.distantPast
    /// Open this long with no reload: look again, for what others added.
    static let libraryMaxAge: TimeInterval = 300
    /// Back in front after this long: look again.
    static let reloadOnReturnAfter: TimeInterval = 30
    @ObservationIgnored private var pairingAttempt = UUID()
    @ObservationIgnored private var pairingTask: Task<Void, Never>? {
        didSet { pairingAttempt = UUID() }
    }
    /// A link is signing this device in. It works once, so nothing that was
    /// already looking for Churn may start over and waste it.
    @ObservationIgnored private var usingInvite: (id: UUID, invitation: Invitation)?
    /// Asked for before anyone was signed in: done once the library opens.
    @ObservationIgnored private var whenReady: [(playback: Bool, local: @MainActor () -> Bool, action: @MainActor () -> Void)] = []
    @ObservationIgnored private var triedForeground = false
    /// The first look at the library since signing in has finished (or
    /// failed, offline), so a queued action sees the library, not an empty list.
    @ObservationIgnored private var libraryLoaded = false
    /// Counts sign-outs, so a first look that ends after one doesn't mark the
    /// next sign-in's library loaded.
    private(set) var signOuts = 0
    /// Who is signed in, from the saved sign-in, so On Its Way loads and
    /// saves even when Churn can't be asked (offline, or a background launch).
    @ObservationIgnored private var personId: String?
    @ObservationIgnored private let confirmOwner: @MainActor (String) async -> Bool
    /// Waiting devices the person answered or put off, by code.
    @ObservationIgnored private var answeredDevices: Set<String> = []
    /// Requests this app made itself. One that came to nothing can still be
    /// waiting at Churn, and must never be offered back to the person.
    @ObservationIgnored private var ownCodes: Set<String> = []
    /// The Mac's first run shows which Churn it found and asks the person
    /// before asking that Churn to let this Mac in.
    @ObservationIgnored var asksBeforeKnocking = false
    /// True when a panel of this Mac's own asks who may come in, so the window
    /// doesn't ask the same thing behind it.
    @ObservationIgnored var asksElsewhere: @MainActor () -> Bool = { false }
    @ObservationIgnored private let push: any RemotePushing
    @ObservationIgnored private var needsPushRegistration = false
    @ObservationIgnored private let nearby: any NearbyFinding
    @ObservationIgnored private let home: any HomeFinding
    @ObservationIgnored private var checkingHome: Task<Void, Never>?
    @ObservationIgnored private let tvPlayer: any TVPlaying
    @ObservationIgnored private var tvTask: Task<Void, Never>?

    private let phoneDestination: Bool

    init(services: PhoneServices = .live(), phoneDestination: Bool? = nil) {
        #if os(iOS)
        self.phoneDestination = phoneDestination ?? (UIDevice.current.userInterfaceIdiom == .phone)
        #else
        self.phoneDestination = false
        #endif
        store = services.store
        transport = services.transport
        defaults = services.defaults
        cookies = services.cookies
        notices = services.notices
        activity = services.activity
        spotlight = services.spotlight
        widgets = services.widgets
        reloadWidgets = services.reloadWidgets
        builtInServer = services.builtInServer
        demo = services.demo
        wait = services.wait
        confirmOwner = services.confirmOwner
        offline = services.offline
        push = services.push
        nearby = services.nearby
        home = services.home
        tvPlayer = services.tvs
        usedTV = services.defaults.bool(forKey: "usedPlayOnTV")
        server = ServerMemory(defaults: services.defaults, cloud: services.cloud)
        address = server.saved ?? ""
        push.signInAlert = { [weak self] in
            guard let self else { return }
            Task { await self.checkWaitingDevices() }
        }
        home.found = { [weak self] address in self?.foundAtHome(address) }
        nearby.changed = { [weak self] codes in self?.heard(codes) }
        tvPlayer.changed = { [weak self] in self?.tvs = $0 }
        push.answered = { [weak self] device, allow in await self?.answerFromAlert(device, allow: allow) }
    }

    // MARK: Signing in

    private var restoringSession = false {
        didSet { if !restoringSession { wakeSessionWaiters() } }
    }
    @ObservationIgnored private var sessionWaiters: [UUID: AsyncStream<Void>.Continuation] = [:]

    private func wakeSessionWaiters() {
        for waiter in sessionWaiters.values { waiter.finish() }
        sessionWaiters.removeAll()
    }

    /// Wait only for sign-in, never for the window's full library refresh.
    /// Expiration cancels this waiter without cancelling the shared open.
    private func joinRestoration(until deadline: ContinuousClock.Instant) async {
        guard restoringSession, phase != .ready else { return }
        let id = UUID()
        let signal = AsyncStream<Void>.makeStream()
        sessionWaiters[id] = signal.continuation
        let expiry = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            signal.continuation.finish()
        }
        defer { expiry.cancel(); sessionWaiters[id] = nil }
        for await _ in signal.stream {}
    }
    private(set) var needsDownloadCleanup = false
    private(set) var waitingForUnlock = false
    private(set) var needsDownloadDecision = false

    func keepPreviousDownloads() {
        guard needsDownloadDecision else { return }
        needsDownloadDecision = false
        message = nil
        resetForegroundActions()
        phase = .address
    }

    func removePreviousDownloads() async {
        guard needsDownloadDecision else { return }
        needsDownloadDecision = false
        resetForegroundActions()
        // Optional removal must never authorize a later sign-out cleanup.
        await beginDownloadRemoval().value
        guard phase == .launching else { return }
        if !offline.shelf.titles.isEmpty {
            needsDownloadDecision = true
            return
        }
        message = nil
        phase = .address
    }
    @ObservationIgnored private var backgroundOpening: Task<Void, Never>?
    @ObservationIgnored private var foregroundOpening: Task<Void, Never>?
    private var needsForegroundValidation = false
    private var offlineLaunch = false
    private var removalTask: Task<Void, Never>?

    private var locallySignedOut: Bool { !demo && defaults.bool(forKey:"locallySignedOut") }

    private func forgetPairing() {
        if !demo { defaults.set(true,forKey:"locallySignedOut") }
        store.delete()
        if !demo {
            do {
                if try store.lookupPairing() == nil { defaults.removeObject(forKey:"locallySignedOut") }
            } catch { /* Do not restore until an explicit new pairing. */ }
        }
    }

    func start() async {
        let generation = signOuts
        // A short background refresh may have left a session lookup in flight.
        // The foreground owns its own lookup and joins only shared file cleanup.
        if phase == .launching, let pending = backgroundOpening {
            pending.cancel()
            backgroundOpening = nil
            restoringSession = false
        }
        if phase == .ready, needsForegroundValidation || foregroundOpening != nil {
            await becameActive()
            return
        }
        guard phase == .launching, !restoringSession, !needsDownloadDecision else { return }
        restoringSession = true
        defer { restoringSession = false }
        if demo {
            forgetPairing()
            phase = .signIn(Demo.baseURL)
            return
        }
        #if os(iOS)
        guard await finishCleanup(generation), phase == .launching else { return }
        #endif
        let pairing: Household?
        do { pairing = locallySignedOut ? nil : try store.lookupPairing() }
        catch PairingAccessError.locked { waitingForUnlock = true; return }
        catch {
            waitingForUnlock = false
            message = String(localized:"Churn couldn’t read your saved sign-in. Sign in again to continue. Your downloads are still on this device.")
            phase = .address
            return
        }
        waitingForUnlock = false
        if let saved = pairing, let person = saved.current {
            personId = person.userId
            await open(ChurnClient(baseURL: saved.baseURL, token: person.token, transport: transport), checking: true)
            return
        }
        // The Mac's first run explains itself before anything is looked up.
        if asksBeforeKnocking { return phase = .address }
        await look()
    }

    /// Looks for Churn everywhere it might be, without anyone typing.
    func look() async {
        message = nil
        phase = .finding
        let candidates = ServerDiscovery.candidates(saved: address.isEmpty ? nil : address, builtIn: builtInServer)
        let found = await ServerDiscovery(transport: transport).find(candidates)
        guard phase == .finding, usingInvite == nil else { return }
        if let found {
            phase = .signIn(found)
        } else {
            await lookAtHome()
        }
    }

    /// Nothing Churn has been at before answers: perhaps a Mac at home runs
    /// it. Finding one can take until the person lets Churn look at the
    /// network, so it goes on while the address can be typed.
    private func lookAtHome() async {
        guard phase == .finding else { return }
        home.start()
        try? await wait(.seconds(3))
        if phase == .finding, usingInvite == nil { phase = .address }
    }

    /// A Mac at home says it runs Churn. Unless the person has an address
    /// already, or is typing one, ask to be let in there: the Mac shows this
    /// device's code and one button.
    private func foundAtHome(_ address: URL) {
        guard phase == .finding || phase == .address, usingInvite == nil, self.address.isEmpty, checkingHome == nil else { return }
        checkingHome = Task {
            defer { checkingHome = nil }
            guard let found = await ServerDiscovery(transport: transport).find([address], stayingPut: true),
                  phase == .finding || phase == .address, usingInvite == nil, self.address.isEmpty else { return }
            home.stop()
            phase = .signIn(found)
            if !asksBeforeKnocking { signInFromPhone() }
        }
    }

    /// "Open Churn" on the page that Churn's Mac app shows a code for: signs
    /// in with the pass it carries, with nothing to type or approve. Someone
    /// already signed in stays where they are.
    func accept(_ invitation: Invitation) {
        guard !demo else { return }
        let pairing: Household?
        do { pairing = locallySignedOut ? nil : try store.lookupPairing() }
        catch PairingAccessError.locked {
            deviceProblem = String(localized:"Unlock your device and open the link again.")
            return
        } catch {
            deviceProblem = String(localized:"Churn couldn’t read your saved sign-in. Sign in again in Churn.")
            return
        }
        guard phase != .ready, !needsDownloadDecision, pairing?.current == nil else {
            deviceProblem = String(localized: "This \(ThisDevice.name) is already signed in to Churn. To change who it's for, sign out first, then open the link again.")
            return
        }
        // Opened twice.
        guard usingInvite?.invitation != invitation else { return }
        home.stop()
        checkingHome?.cancel()
        pairingTask?.cancel()
        message = nil
        phase = .finding
        let attempt = UUID()
        usingInvite = (attempt, invitation)
        pairingTask = Task {
            defer { if usingInvite?.id == attempt { usingInvite = nil } }
            guard let found = await ServerDiscovery(transport: transport).find([invitation.server], stayingPut: true) else {
                guard !Task.isCancelled else { return }
                message = String(localized: "Couldn't reach your Mac. Check that this \(ThisDevice.name) is on the same Wi-Fi, and that the Mac is awake.")
                phase = .address
                return
            }
            let client = ChurnClient(baseURL: found, transport: transport)
            do {
                let start = try await startPairing(client)
                try await use(invitation, for: start, client)
                try await finishSigningIn(client, try await client.waitForApproval(start, sleep: wait))
            } catch where Task.isCancelled || error is CancellationError {
                // Something newer took over and set the phase already.
            } catch {
                phase = .signIn(found)
                if case ChurnError.http(status: 404, _, _) = error {
                    message = String(localized: "That link or code was used already, or is too old. Ask for a new link, or scan the code on the Mac again.")
                } else {
                    message = error.localizedDescription
                }
                finished(false)
            }
        }
    }

    /// Hands over the pass, which works once. When the answer is lost on the
    /// way Churn may have taken it, so ask again: "already decided" then means
    /// this device is in, and "no such link" may be only that Churn is still
    /// letting it in.
    private func use(_ invitation: Invitation, for start: PairingStart, _ client: ChurnClient) async throws {
        var lost = 0
        while true {
            do { return try await client.useInvite(invitation.pass, for: start) }
            catch let error as URLError where error.code != .cancelled && lost < 4 { lost += 1 }
            catch ChurnError.http(status: 409, "pairing_already_decided", _) where lost > 0 { return }
            catch ChurnError.http(status: 404, "invite_not_found", _) where (1..<4).contains(lost) { lost += 1 }
            try await wait(.seconds(2))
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
            home.stop()
            phase = .signIn(found)
        } else {
            message = String(localized: "Couldn't reach a Churn at that address. Check it, and that this \(ThisDevice.name) is on the same network, or connected to it with Tailscale.")
            phase = .address
        }
    }

    func changeServer() {
        pairingTask?.cancel()
        usingInvite = nil
        home.stop()
        message = nil
        phase = .address
    }

    /// Signs in the way an Apple TV does, without a password in the app:
    /// Churn makes a pairing code and its one-step sign-in page opens in a
    /// browser sheet, where Continue and a passkey approve this device (or the
    /// approve page, on an older Churn). This iPhone then gets its own token.
    func signIn(presenting approval: any ApprovalPage) {
        guard case let .signIn(baseURL) = phase else { return }
        message = nil
        pairingTask?.cancel()
        pairingTask = Task {
            let client = ChurnClient(baseURL: baseURL, transport: transport)
            let showsPage = !demo
            do {
                let start = try await client.startPairing(deviceName: String(localized: "Churn on \(ThisDevice.name)"),
                                                          kind: Self.deviceKind)
                ownCodes.insert(start.code)
                guard let signInURL = client.signInURL(start) else { throw ChurnError.invalidAddress }
                phase = .approving(baseURL)
                let approved = try await withThrowingTaskGroup(of: (token: String, user: AuthUser?)?.self) { group in
                    let pollWait = self.wait
                    group.addTask { try await client.waitForApproval(start, sleep: pollWait) }
                    if showsPage {
                        let unfinished = SignInUnfinished(device: ThisDevice.name)
                        group.addTask {
                            var pageSignedIn = false
                            do {
                                try await approval.present(signInURL)
                                pageSignedIn = true
                            } catch is CancellationError {
                                throw CancellationError()
                            } catch {
                                // Closed the sheet: perhaps after approving.
                            }
                            // Back from the sheet: give the next poll a moment
                            // to see the approval, then stop waiting.
                            try await pollWait(.seconds(max(start.pollIntervalSeconds, 1) * 2 + 1))
                            if pageSignedIn { throw unfinished }
                            throw CancellationError()
                        }
                    }
                    defer { group.cancelAll() }
                    while let next = try await group.next() {
                        if let next { return next }
                    }
                    throw CancellationError()
                }
                try await finishSigningIn(client, approved)
            } catch is CancellationError {
                if case .approving = phase { phase = .signIn(baseURL) }
            } catch {
                phase = .signIn(baseURL)
                message = error.localizedDescription
                finished(false)
            }
        }
    }

    /// Signs this device in from the person's iPhone: Churn makes a code, and
    /// asks their phones to sign it in (an alert, where Churn can send one).
    /// The code shows here until a phone allows it, so the person can check
    /// the two match. A phone that gets no alert finds it when its app opens.
    func signInFromPhone() {
        guard case let .signIn(baseURL) = phase else { return }
        message = nil
        pairingTask?.cancel()
        pairingTask = Task {
            let client = ChurnClient(baseURL: baseURL, transport: transport)
            do {
                if HomeChurn.macName(baseURL) != nil { phase = .finding }
                let start = try await startPairing(client, askPhones: true)
                try Task.checkCancellation()
                phase = .waitingForPhone(baseURL, code: start.code)
                let approved = try await client.waitForApproval(start, sleep: wait)
                try await finishSigningIn(client, approved)
            } catch where Task.isCancelled || error is CancellationError {
                // Cancel, another address or a passkey sign-in stopped it and
                // set the phase already; a newer sign-in may be under way.
            } catch ChurnError.pairingDenied {
                phase = .signIn(baseURL)
                message = HomeChurn.macName(baseURL) == nil
                    ? String(localized: "Your iPhone didn't allow this \(ThisDevice.name).")
                    : String(localized: "Your Mac didn't allow this \(ThisDevice.name).")
                finished(false)
            } catch {
                phase = .signIn(baseURL)
                message = error.localizedDescription
                finished(false)
            }
        }
    }

    /// Signs in to the Churn this Mac runs itself. `letIn` approves the code
    /// with the Mac's own key, so there is nothing to type or press.
    func signInHere(_ server: URL, letIn: @MainActor (String) async -> Void) async -> Bool {
        home.stop()
        checkingHome?.cancel()
        pairingTask?.cancel()
        pairingTask = nil
        let attempt = pairingAttempt
        usingInvite = nil
        let client = ChurnClient(baseURL: server, transport: transport)
        do {
            let start = try await startPairing(client)
            guard pairingAttempt == attempt, !Task.isCancelled else { return false }
            await letIn(start.code)
            let approval = try await client.waitForApproval(start, sleep: wait)
            guard pairingAttempt == attempt else { return false }
            try await finishSigningIn(client, approval)
            return true
        } catch {
            guard pairingAttempt == attempt, !Task.isCancelled else { return false }
            message = error.localizedDescription
            phase = .signIn(server)
            return false
        }
    }

    /// Asks Churn for a code. A Mac at home that was just switched on answers
    /// before it can sign anyone in, so there it's worth asking again.
    private func startPairing(_ client: ChurnClient, askPhones: Bool = false) async throws -> PairingStart {
        var tries = HomeChurn.macName(client.baseURL) == nil ? 1 : 20
        while true {
            do {
                let start = try await client.startPairing(deviceName: String(localized: "Churn on \(ThisDevice.name)"),
                                                          kind: Self.deviceKind, askPhones: askPhones)
                ownCodes.insert(start.code)
                return start
            } catch ChurnError.http(status: 502...504, _, _) where tries > 1 {
                tries -= 1
                try await wait(.seconds(3))
            }
        }
    }

    /// Stops waiting for the iPhone. The code expires by itself on Churn.
    func stopWaitingForPhone() {
        guard case let .waitingForPhone(baseURL, _) = phase else { return }
        pairingTask?.cancel()
        pairingTask = nil
        phase = .signIn(baseURL)
    }

    #if os(iOS)
    private func canUseDownloads(_ baseURL: URL, _ userId: String, restoring: Bool) -> Bool {
        let owner = defaults.stringArray(forKey:"offlineOwner")
        // A pre-upgrade shelf can only be adopted with its existing pairing.
        if restoring && owner == nil { return true }
        if !demo, !offline.shelf.titles.isEmpty,
           !defaults.bool(forKey:"offlineCleanupRequired"),
           owner != [baseURL.absoluteString,userId] {
            message = String(localized:"Churn can’t verify that the downloads on this device belong to this account. Remove them to sign in again, or cancel to keep them. Your shared library won’t change.")
            if restoring { forgetPairing() }
            needsDownloadDecision = true
            phase = .launching
            clearAccountSurfaces()
            personId = nil
            return false
        }
        return true
    }
    #endif

    /// Approved: saves the sign-in and opens the library.
    private func finishSigningIn(_ client: ChurnClient, _ approved: (token: String, user: AuthUser?)) async throws {
        // Abandoned (another address chosen) as the approval came in:
        // don't sign in behind the person's back.
        try Task.checkCancellation()
        let baseURL = client.baseURL
        let signedIn = client.signedIn(with: approved.token)
        var user = approved.user
        if user == nil {
            let attempt = pairingAttempt
            let identity = try await signedIn.session()
            try Task.checkCancellation()
            guard attempt == pairingAttempt else { throw CancellationError() }
            user = identity.authenticated ? identity.user : nil
        }
        var household = Household(baseURL: baseURL)
        guard let userId = user?.id, !userId.isEmpty else {
            throw ChurnError.http(status: 502, code: nil, message: String(localized:"Churn couldn’t confirm the account. Please sign in again."))
        }
        household.add(PairedPerson(userId: userId, name: user?.name ?? "", token: approved.token))
        #if os(iOS)
        if !canUseDownloads(baseURL,userId,restoring:false) { return }
        #endif
        if !demo {
            try store.save(household)
            defaults.removeObject(forKey:"locallySignedOut")
        }
        personId = userId
        // This Mac's own Churn is "localhost" only here, never to the person's
        // other devices, which share the address through iCloud.
        if baseURL.host() != "localhost" { server.remember(baseURL.absoluteString) }
        self.user = user
        finished(true)
        await open(signedIn, checking: false)
    }

    #if os(iOS)
    private func finishCleanup(_ opening: Int) async -> Bool {
        if !demo, defaults.bool(forKey: "offlineCleanupRequired") {
            await beginDownloadRemoval().value
            guard opening == signOuts else { return false }
            guard offline.shelf.titles.isEmpty else {
                needsDownloadCleanup = true
                self.client = nil
                self.user = nil
                self.personId = nil
                message = String(localized: "Churn needs to finish removing the previous account’s downloads before opening your library.")
                phase = .launching
                return false
            }
            needsDownloadCleanup = false
            message = nil
            defaults.removeObject(forKey: "offlineCleanupRequired")
        }
        return true
    }
    #endif

    private func accept(_ session: SessionResponse, _ client: ChurnClient) throws -> Bool {
        guard session.authenticated else { throw ChurnError.http(status:401,code:nil,message:nil) }
        guard let id = session.user?.id, !id.isEmpty else { throw URLError(.badServerResponse) }
        guard id == personId else { requireNewSignIn(client); return false }
        user = session.user
        downloadsOn = session.downloads ?? true
        return true
    }

    /// - Parameter checking: ask Churn whether the saved token still works.
    private func open(_ client: ChurnClient, checking: Bool, loadLibrary: Bool = true) async {
        let opening = signOuts
        await removalTask?.value
        guard opening == signOuts, loadLibrary || !Task.isCancelled else { return }
        #if os(iOS)
        if let personId, !canUseDownloads(client.baseURL,personId,restoring:true) { return }
        guard await finishCleanup(opening), loadLibrary || !Task.isCancelled else { return }
        #endif
        offlineLaunch = false
        needsForegroundValidation = !loadLibrary
        if checking {
            do {
                let session = try await client.session()
                guard opening == signOuts, loadLibrary || !Task.isCancelled else { return }
                guard try accept(session,client) else { return }
            } catch let error as ChurnError where error.isUnauthorized {
                guard opening == signOuts, loadLibrary || !Task.isCancelled else { return }
                if let cookie = client.sessionCookie { cookies.deleteCookie(cookie) }
                if !demo, let personId {
                    let account = client.baseURL.absoluteString + "." + personId
                    for key in ["episodeSaves."+account,"pendingReady."+account,
                                "phoneMovieReceipts."+account+".failed","phoneMovieReceipts."+account+".inbox"] {
                        defaults.removeObject(forKey:key)
                    }
                }
                signOut()
                message = String(localized: "This \(ThisDevice.name) was signed out of Churn. Sign in again.")
                phase = .signIn(client.baseURL)
                if loadLibrary { await removalTask?.value }
                return
            } catch {
                guard opening == signOuts, loadLibrary else { return }
                // Offline: keep local copies, but revalidate before account writes.
                offlineLaunch = true
                reachable = false
            }
        }
        guard opening == signOuts, loadLibrary || !Task.isCancelled else { return }
        if !demo, let personId { defaults.set([client.baseURL.absoluteString,personId],forKey:"offlineOwner") }
        waitingForUnlock = false
        self.client = client
        loadArrivals()
        if let noticeKey, let data = defaults.data(forKey: noticeKey),
           let pending = try? JSONDecoder().decode([String: PendingNotice].self, from: data) {
            pendingNotices = pending
        }
        #if os(iOS)
        if !demo, !loadLibrary, let saved = defaults.object(forKey: receiptKey + ".lastCheck") as? Date,
           saved <= .now {
            lastLibraryCheck = saved
        }
        restoreEpisodeSaves()
        if !demo, phoneDestination, personId != nil, let data = defaults.data(forKey: receiptKey + ".inbox"),
           let saved = try? JSONDecoder().decode([MovieTransfer].self, from: data) {
            let acknowledged = Set(pendingReceipts)
            movieInbox = saved.filter { !acknowledged.contains($0.id) }
        }
        if !demo { failedRequests = defaults.dictionary(forKey: receiptKey + ".failed") as? [String: String] ?? [:] }
        #endif
        phase = .ready
        wakeSessionWaiters()
        if loadLibrary && !offlineLaunch { activateServices(client) }
        guard loadLibrary else { return }
        let signedOutBefore = signOuts
        await refresh()
        // Signed out while that look ran: what waits now is for the next sign-in.
        guard signOuts == signedOutBefore else { return }
        finishFirstLook()
    }

    @ObservationIgnored private var servicesActive = false
    private func activateServices(_ client: ChurnClient) {
        guard !servicesActive else { return }
        servicesActive = true
        // Churn updates the Live Activity by push between the app's own looks.
        activity.tokenChanged = { token in
            let bundleId = Bundle.main.bundleIdentifier ?? "com.malpern.churn"
            _ = try? await client.registerLiveActivity(
                LiveActivityRegistration(token: token, environment: .thisBuild, bundleId: bundleId))
        }
        // Register for VPN alerts and "Ready to watch." Only phones also get TV sign-in prompts.
        needsPushRegistration = true
        let generation = signOuts
        push.tokenChanged = { [weak self] token in
            guard let self, generation == self.signOuts else { return }
            self.needsPushRegistration = true
            let bundleId = Bundle.main.bundleIdentifier ?? "com.malpern.churn"
            let registration = PushRegistration(token: token, environment: .thisBuild, bundleId: bundleId)
            guard (try? await client.registerSignInAlerts(registration)) == true else { return }
            guard generation == self.signOuts else { return }
            self.needsPushRegistration = false
            await self.notices.askIfNeeded()
        }
        // Posters come from Churn, which wants the device token; AsyncImage
        // can't send a header, so the token goes as Churn's session cookie.
        if let cookie = client.sessionCookie { cookies.setCookie(cookie) }
        if !demo {
            push.register()
            nearby.start()
        }
        tvPlayer.start()
    }

    private func finishFirstLook(loaded: Bool = false) {
        // A background restore may read the library but never consumes
        // foreground actions. Offline copies stay available while we wait.
        guard !libraryLoaded else { return }
        triedForeground = true
        if !loaded || needsForegroundValidation || offlineLaunch {
            let waiting = whenReady
            whenReady = []
            for item in waiting where !item.playback || playing == nil {
                if !item.local() { whenReady.append(item) }
            }
            return
        }
        libraryLoaded = true
        let waiting = whenReady
        whenReady = []
        for item in waiting where !item.playback || playing == nil {
            if library.isEmpty && item.local() { continue }
            item.action()
        }
    }

    /// Does it now if the library is loaded, or once it is: Siri, Spotlight,
    /// Handoff and links on a cold launch arrive before the first look.
    func onceReady(playback: Bool = false, local: @escaping @MainActor () -> Bool = { false }, _ action: @escaping @MainActor () -> Void) {
        if phase == .ready {
            if libraryLoaded {
                if !library.isEmpty || !local() { action() }
                return
            }
            if triedForeground && local() { return }
        }
        if !playback || playing == nil { whenReady.append((playback, local, action)) }
    }

    func playSaved(_ id: String, at seconds: Double? = nil) -> Bool {
        #if os(iOS)
        guard phase == .ready, !needsDownloadCleanup, offline.playableURL(id) != nil,
              let title = offline.title(id) else { return false }
        play(PlayRequest(itemId: id, title: title.name, startSeconds: seconds))
        return true
        #else
        return false
        #endif
    }

    #if os(iOS)
    // A matching movie must come from this user's library, never a URL or
    // stream supplied by the sending Mac.
    private(set) var downloadPhoneCode: String?
    private(set) var movieInbox: [MovieTransfer] = [] {
        didSet { persist(movieInbox, accountKey("phoneMovieReceipts").map { $0 + ".inbox" }) }
    }
    @ObservationIgnored private var queueTask: Task<Void, Never>?
    var checkingInbox: Bool { queueTask != nil }
    var demoMode: Bool { demo }
    @ObservationIgnored private var pathVersion = 0
    var downloadWiFi = false { didSet { pathVersion &+= 1 } }
    private var demoReceipts: [String] = []
    private var pendingReceipts: [String] {
        get { demo ? demoReceipts : defaults.stringArray(forKey: receiptKey) ?? [] }
        set {
            if demo { demoReceipts = newValue }
            else if newValue.isEmpty { defaults.removeObject(forKey: receiptKey) }
            else { defaults.set(newValue, forKey: receiptKey) }
        }
    }

    private var receiptKey: String {
        "phoneMovieReceipts.\(client?.baseURL.absoluteString ?? "").\(personId ?? "")"
    }

    struct EpisodeSave: Codable, Identifiable {
        let id: UUID
        let show: Int
        var seriesId: String?
        var needsLookup: Bool?
        let tvdbId: Int?
        let name: String
        let season: Int
        let number: Int
        var itemID: String?
        var expires = Date.now.addingTimeInterval(14 * 86400)

        func matchesShow(_ item: ChurnAPI.LibraryItem) -> Bool {
            if let tvdbId, let known = item.tvdbId { return known == tvdbId }
            return item.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }

        func matches(_ episode: ShowEpisode, showID: Int?) -> Bool {
            show == showID && season == episode.seasonNumber && number == episode.episodeNumber
        }
    }

    private var episodeKey: String? { accountKey("episodeSaves") }

    private(set) var episodeSaves: [EpisodeSave] = [] {
        didSet { persist(episodeSaves, episodeKey) }
    }
    private(set) var startingEpisodes = Set<UUID>()

    func restoreEpisodeSaves() {
        let data = episodeKey.flatMap { defaults.data(forKey: $0) }
        episodeSaves = data.flatMap { try? JSONDecoder().decode([EpisodeSave].self, from: $0) } ?? []
    }

    func getAndSave(_ episode: ShowEpisode, getting: ShowGetting, seriesId: String?) async {
        guard let show = getting.sonarrId, let name = getting.detail?.series.title else { return }
        let session = signOuts
        let tvdbId: Int? = if case let .search(result) = getting.source { result.tvdbId } else { shows.first { $0.id == seriesId }?.tvdbId }
        await getting.getEpisode(episode) {
            guard session == signOuts, !episodeSaves.contains(where: { $0.matches(episode, showID: show) }) else { return }
            episodeSaves.append(EpisodeSave(id: UUID(), show: show, seriesId: seriesId, tvdbId: tvdbId, name: name,
                                            season: episode.seasonNumber, number: episode.episodeNumber))
        }
    }

    func cancelSave(_ id: UUID) {
        if let item = episodeSaves.first(where: { $0.id == id })?.itemID {
            offline.clearAutomaticProblem(item)
        }
        failedRequests["episode." + id.uuidString] = nil
        episodeSaves.removeAll { $0.id == id }
    }

    // Keep a separate starting position for each queue across short iOS
    // refreshes, including cold launches. Never reorder the visible list.
    func backgroundOrder<Element>(_ entries: [Element], queue: String, background: Bool) -> [Element] {
        guard background, !demo, entries.count > 1 else { return entries }
        let key = receiptKey + "." + queue + ".offset"
        let start = defaults.integer(forKey: key) % entries.count
        defaults.set((start + 1) % entries.count, forKey: key)
        return Array(entries[start...] + entries[..<start])
    }

    private func inTime(_ deadline: ContinuousClock.Instant?) -> Bool {
        !Task.isCancelled && (deadline.map { ContinuousClock.now < $0 } ?? true)
    }

    private func startEpisodeSaves(_ client: ChurnClient, session: Int, deadline: ContinuousClock.Instant?,
                                   requests: [EpisodeSave], lookup: Bool) async {
        guard !requests.isEmpty, downloadWiFi, session == signOuts, inTime(deadline) else { return }
        if lookup { await refreshQueuedLibrary(client, session: session, ids: requests.map { $0.id.uuidString }) }
        guard session == signOuts, inTime(deadline) else { return }
        var details: [String: ShowDetail] = [:]
        var checked = Set<String>(), missing = Set<String>()
        for request in backgroundOrder(requests, queue: lookup ? "lookup" : "episodes", background: deadline != nil) {
            guard session == signOuts, downloadWiFi, inTime(deadline) else { return }
            // A request from search may predate the show's first library entry.
            // A title is only a lookup hint. Require the same server show ID.
            let candidates = lookup
                ? shows.filter { $0.id != request.seriesId && request.matchesShow($0) }.map(\.id)
                : request.seriesId.map { [$0] } ?? []
            for series in candidates {
                if let deadline, ContinuousClock.now >= deadline { return }
                if checked.insert(series).inserted {
                    do { details[series] = try await client.show(jellyfinId: series) }
                    catch ChurnError.http(404,_,_) { missing.insert(series) }
                    catch {}
                }
                guard session == signOuts, downloadWiFi, inTime(deadline) else { return }
                guard let index = episodeSaves.firstIndex(where: { $0.id == request.id }) else { break }
                let episode = details[series]?.episodes.first { request.matches($0, showID: details[series]?.sonarrId) }
                if let status = episode?.download?.status, ["failed","cancelled","canceled"].contains(status) {
                    cancelSave(request.id)
                    break
                }
                guard let episode, episode.playable, let id = episode.jellyfinId else {
                    if !lookup { episodeSaves[index].needsLookup = details[series] != nil || missing.contains(series) }
                    continue
                }
                episodeSaves[index].needsLookup = nil
                if lookup { episodeSaves[index].seriesId = series }
                if episodeSaves[index].itemID != id {
                    if let old = episodeSaves[index].itemID {
                        offline.clearAutomaticProblem(old)
                        failedRequests["episode." + request.id.uuidString] = nil
                    }
                    offline.clearAutomaticProblem(id)
                    episodeSaves[index].itemID = id
                }
                if !offline.hasTransferOrCopy(id) {
                    let key = "episode." + request.id.uuidString
                    guard failedRequests[key] == nil, offline.problems[id] == nil, offline.storagePrompt == nil,
                          offline.title(id)?.removalRequested != true else { break }
                    startingEpisodes.insert(request.id)
                    await offline.download(id, seriesId: series, client: client, protecting: playing?.itemId,
                                           automaticWiFi: true, stillRequested: {
                        inTime(deadline) && session == signOuts && downloadWiFi && episodeSaves.contains { $0.id == request.id && $0.expires > .now }
                    }) {
                        if session == signOuts { cancelSave(request.id) }
                    }
                    if session == signOuts, episodeSaves.contains(where: { $0.id == request.id }), let issue = offline.problems[id] {
                        failedRequests[key] = issue
                    }
                    startingEpisodes.remove(request.id)
                } else {
                    cancelSave(request.id)
                }
                break
            }
        }
    }

    func checkQueuedDownloads(until deadline: ContinuousClock.Instant? = nil,
                              waitUntil: @escaping @Sendable (ContinuousClock.Instant) async -> Void = { instant in
                                  try? await Task.sleep(until: instant, clock: .continuous)
                              }) async {
        guard phase == .ready, let client, !checkingInbox, inTime(deadline) else { return }
        let session = signOuts
        lookup = QueueLookup()
        let task = Task {
            guard session == self.signOuts, self.inTime(deadline) else { return }
            await self.runQueue(client, session: session, deadline: deadline, waitUntil: waitUntil)
        }
        queueTask = task
        defer { if session == signOuts { queueTask = nil } }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func runQueue(_ client: ChurnClient, session: Int, deadline: ContinuousClock.Instant?,
                          waitUntil: @escaping @Sendable (ContinuousClock.Instant) async -> Void) async {
        guard let deadline else {
            await processQueues(client, session: session, deadline: nil)
            return
        }
        guard ContinuousClock.now < deadline else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.processQueues(client, session: session, deadline: deadline) }
            group.addTask { await waitUntil(deadline) }
            await group.next()
            group.cancelAll()
        }
    }

    private func processQueues(_ client: ChurnClient, session: Int, deadline: ContinuousClock.Instant?) async {
        let foreground = deadline == nil && triedForeground
        guard await validateRestoredSession(foreground:foreground), session == signOuts else { return }
        if foreground {
            if !libraryLoaded {
                await refresh()
                guard session == signOuts, !Task.isCancelled else { return }
            }
        }
        for entry in episodeSaves where entry.expires <= .now { cancelSave(entry.id) }
        await offline.waitForTransfers()
        guard inTime(deadline), session == signOuts else { return }
        // A slow inbox must not prevent episode saves, or vice versa.
        let wifiClient = client.wifiOnly
        async let extras: Void = resumeExtras(wifiClient, session: session, deadline: deadline)
        async let movies: Void = checkMovieSaves(client, session: session, deadline: deadline)
        let known = episodeSaves.filter { $0.seriesId != nil }
        let unknown = episodeSaves.filter { $0.seriesId == nil }
        async let resolving: Void = startEpisodeSaves(wifiClient, session: session, deadline: deadline,
                                                     requests: unknown, lookup: true)
        await startEpisodeSaves(wifiClient, session: session, deadline: deadline, requests: known, lookup: false)
        let missing = known.filter { r in r.needsLookup == true && episodeSaves.contains { $0.id == r.id && $0.needsLookup == true } }
        await startEpisodeSaves(wifiClient,session:session,deadline:deadline,requests:missing,lookup:true)
        await resolving
        await movies
        await extras
    }

    private func resumeExtras(_ client: ChurnClient, session: Int, deadline: ContinuousClock.Instant?) async {
        await offline.resumeExtras(client) {
            inTime(deadline) && downloadWiFi && session == signOuts
        }
    }

    @MainActor private final class QueueLookup {
        var succeeded = false
        var checked = false
        var waiting: [CheckedContinuation<Void, Never>]?
    }
    @ObservationIgnored private var lookup = QueueLookup()
    // Throttle only within the session that actually holds the library.
    @ObservationIgnored private var recentLookups: [String: Date] = [:]

    private func refreshQueuedLibrary(_ client: ChurnClient, session: Int, ids: [String]) async {
        guard session == signOuts, !Task.isCancelled else { return }
        let pass = lookup
        let now = Date.now
        recentLookups = recentLookups.filter { (0..<Self.libraryMaxAge).contains(now.timeIntervalSince($0.value)) }
        guard ids.contains(where: { recentLookups[$0] == nil }) else { return }
        if pass.waiting != nil {
            await withCheckedContinuation { pass.waiting?.append($0) }
        } else if !pass.checked {
            pass.checked = true
            pass.waiting = []
            let original = library
            if let response = try? await client.wifiOnly.library(), response.state == .ok,
               session == signOuts, library == original, !Task.isCancelled {
                library = response.items
                pass.succeeded = true
            }
            let waiting = pass.waiting ?? []
            pass.waiting = nil
            for waiter in waiting { waiter.resume() }
        }
        guard pass.succeeded, session == signOuts, !Task.isCancelled, !demo else { return }
        for id in ids { recentLookups[id] = Date.now }
    }

    private(set) var failedRequests: [String: String] = [:] {
        didSet {
            guard !demo, client != nil, personId != nil else { return }
            if failedRequests.isEmpty { defaults.removeObject(forKey: receiptKey + ".failed") }
            else { defaults.set(failedRequests, forKey: receiptKey + ".failed") }
        }
    }

    func retryRequest(_ key: String, item: String) {
        failedRequests[key] = nil
        offline.retryQueuedDownload(item)
    }

    private var freshMovieRequests = Set<String>()

    private func checkMovieSaves(_ client: ChurnClient, session: Int, deadline: ContinuousClock.Instant?) async {
        guard session == signOuts, inTime(deadline) else { return }
        guard await refreshInbox(client,session:session), session == signOuts, inTime(deadline) else { return }
        let available = Set(movies.map(\.id))
        let known = movieInbox.filter { available.contains($0.itemId) }
        let unknown = movieInbox.filter { !available.contains($0.itemId) }
        async let resolving: Void = startMovies(client, session: session, deadline: deadline, entries: unknown, lookup: true)
        await startMovies(client, session: session, deadline: deadline, entries: known, lookup: false)
        await resolving
        guard session == signOuts else { return }
        if inTime(deadline), !pendingReceipts.isEmpty {
            _ = await refreshInbox(client, session: session)
        }
    }

    private func startMovies(_ client: ChurnClient, session: Int, deadline: ContinuousClock.Instant?,
                             entries: [MovieTransfer], lookup: Bool) async {
        guard !entries.isEmpty, session == signOuts, inTime(deadline) else { return }
        if lookup && downloadWiFi { await refreshQueuedLibrary(client, session: session, ids: entries.map(\.id)) }
        guard session == signOuts, inTime(deadline) else { return }
        for entry in backgroundOrder(entries, queue: lookup ? "movieLookup" : "movies", background: deadline != nil) {
            guard inTime(deadline), session == signOuts else { return }
            guard movieInbox.contains(where: { $0.id == entry.id }) else { continue }
            let id = entry.itemId
            if !offline.hasTransferOrCopy(id) {
                guard offline.title(id)?.removalRequested != true else { continue }
                guard downloadWiFi, movies.contains(where: { $0.id == id }), offline.storagePrompt == nil else { continue }
                guard failedRequests[entry.id] == nil else { continue }
                if freshMovieRequests.remove(entry.id) != nil { offline.clearAutomaticProblem(id) }
                guard offline.problems[id] == nil else { continue }
                let wifiClient = client.wifiOnly
                await offline.download(id, seriesId: nil, client: wifiClient, protecting: playing?.itemId, automaticWiFi: true, stillRequested: {
                    inTime(deadline) && session == signOuts && downloadWiFi && movies.contains { $0.id == id } && movieInbox.contains { $0.id == entry.id }
                }) {
                    if session == signOuts { acknowledge(entry) }
                }
                if session == signOuts, movieInbox.contains(where: { $0.id == entry.id }), let issue = offline.problems[id] {
                    failedRequests[entry.id] = issue
                }
            } else {
                acknowledge(entry)
            }
        }
    }

    func refreshInbox(_ client: ChurnClient, session: Int) async -> Bool {
        guard session == signOuts, !Task.isCancelled else { return false }
        let receipts = Array(pendingReceipts.prefix(50))
        do {
            let entries = try await client.phoneInbox(received: receipts)
            guard session == signOuts else { return false }
            // Cancellations made during the request still need their own receipt.
            let pending = pendingReceipts
            let outstanding = Set(entries.requests.map(\.id))
            pendingReceipts = pending.filter { !receipts.contains($0) || outstanding.contains($0) }
            downloadPhoneCode = String(entries.phoneId.prefix(8))
            let incoming = entries.requests.filter { !pending.contains($0.id) }
            for request in incoming where !movieInbox.contains(where: { $0.id == request.id }) {
                freshMovieRequests.insert(request.id)
            }
            freshMovieRequests.formIntersection(incoming.map(\.id))
            // The server returns the entire outstanding queue for this phone
            // after receipts and expiry. An absent request is no longer active.
            let active = Set(incoming.map(\.id))
            let items = Set(incoming.map(\.itemId))
            for retired in movieInbox where !items.contains(retired.itemId) {
                offline.clearAutomaticProblem(retired.itemId)
            }
            let remaining = failedRequests.filter { $0.key.hasPrefix("episode.") || active.contains($0.key) }
            if remaining.count != failedRequests.count { failedRequests = remaining }
            movieInbox = incoming
            return true
        } catch let error as ChurnError where error.isUnauthorized {
            if session == signOuts { signOut() }
        } catch {
            // Preserve receipts until the server is reachable again.
        }
        return false
    }

    private func acknowledge(_ entry: MovieTransfer) {
        failedRequests[entry.id] = nil
        var ids = pendingReceipts
        ids.append(entry.id)
        pendingReceipts = ids
        movieInbox.removeAll { $0.id == entry.id }
    }

    func dismissTransfer(_ entry: MovieTransfer) async {
        guard movieInbox.contains(where: { $0.id == entry.id }) else { return }
        offline.clearAutomaticProblem(entry.itemId)
        acknowledge(entry)
        await checkQueuedDownloads()
    }
    #endif

    private func resetForegroundActions() {
        whenReady = []
        triedForeground = false
        libraryLoaded = false
        destination = nil
        lastLibraryCheck = .distantPast
    }

    @discardableResult
    private func beginDownloadRemoval() -> Task<Void, Never> {
        offline.invalidatePreparations()
        let previous = removalTask
        let task = Task { [offline] in
            await previous?.value
            #if os(iOS)
            await offline.waitForTransfers()
            #endif
            await offline.removeAll()
        }
        removalTask = task
        return task
    }

    private func clearAccountSurfaces() {
        notices.clear()
        notices.scheduleCheck(waiting: false)
        Task { await activity.endAll() }
        if let spotlight { Task { await spotlight.removeAll() } }
        widgetsTask?.cancel()
        if let widgets {
            widgets.clear()
            reloadWidgets()
        }
    }

    // Older pairings could store a generated ID when the server omitted
    // the person. A mismatch proves neither revocation nor shelf ownership.
    private func requireNewSignIn(_ session: ChurnClient) {
        if let cookie = session.sessionCookie { cookies.deleteCookie(cookie) }
        endSession(keepDownloads: true)
        message = String(localized: "Sign in again to verify your Churn account. Your downloads are still on this device.")
        phase = .signIn(session.baseURL)
    }

    func signOut() { endSession(keepDownloads: false) }

    private func endSession(keepDownloads: Bool) {
        if !demo { defaults.set(true,forKey:"locallySignedOut") }
        pairingTask?.cancel()
        pairingTask = nil
        waitingForUnlock = false
        needsDownloadDecision = false
        wakeSessionWaiters()
        noticeDelivery?.cancel()
        noticeDelivery = nil
        pendingNotices = [:]
        postingNotices = false
        needsDownloadCleanup = false
        message = nil
        foregroundOpening = nil
        #if os(iOS)
        if !demo && !keepDownloads { defaults.set(true, forKey: "offlineCleanupRequired") }
        queueTask?.cancel()
        queueTask = nil
        recentLookups = [:]
        episodeSaves = []
        downloadPhoneCode = nil
        failedRequests = [:]
        freshMovieRequests.removeAll()
        movieInbox = []
        // Keep unsent acknowledgements scoped to this server and account.
        // Logout can fail offline. Only the inbox response confirms receipt.
        demoReceipts = []
        #endif
        // Churn stops pushing to this device's Live Activity; asked before
        // the sign-in is cleared below.
        if let client {
            Task {
                try? await client.unregisterLiveActivity()
                try? await client.unregisterSignInAlerts()
            }
            #if os(iOS)
            // Revoke the captured session independently of push cleanup.
            // Keep credentials only in memory while retrying transient outages.
            if phoneDestination, !demo {
                Task { [wait] in
                    for delay in [0, 1, 5, 30, 120] {
                        if delay > 0 {
                            do { try await wait(.seconds(delay)) } catch { return }
                        }
                        do { try await client.signOutPhone(); return }
                        catch let error as ChurnError where error.isUnauthorized { return }
                        catch { if Task.isCancelled { return } }
                    }
                }
            }
            #endif
        }
        push.tokenChanged = { _ in }
        activity.tokenChanged = { _ in }
        needsPushRegistration = false
        servicesActive = false
        nearby.stop()
        nearbyCodes = []
        cancelTVPlay()
        tvPlayer.stop()
        tvPlayer.forgetKey()
        usedTV = false
        houseTVs = []
        extras.clear()
        ratings.clear()
        watchLater.clear()
        defaults.removeObject(forKey: "usedPlayOnTV")
        needsForegroundValidation = false
        if keepDownloads { offline.invalidatePreparations() }
        else { beginDownloadRemoval() }
        forgetPairing()
        if let cookie = client?.sessionCookie { cookies.deleteCookie(cookie) }
        client = nil
        user = nil
        downloadsOn = nil
        waitingDevice = nil
        answeredDevices = []
        library = []
        continueWatching = []
        stopPlayer()
        playing = nil
        arrivals = ArrivalList()
        hidden = []
        favourites = []
        clearAccountSurfaces()
        downloads = Downloads()
        requested = nil
        downloadsKnown = false
        personId = nil
        resetForegroundActions()
        signOuts += 1
        continueWatchingKnown = false
        phase = demo ? .signIn(Demo.baseURL) : .address
    }

    // MARK: The library and On its way

    func refresh() async { await refreshLibrary(foreground: true) }

    private func refreshLibrary(foreground: Bool, completed: () -> Void = {}) async {
        guard let client else { return }
        let generation = signOuts
        if !foreground || needsForegroundValidation || offlineLaunch {
            guard await validateRestoredSession(foreground:foreground), generation == signOuts else { return }
        }
        // First, where anything watched offline stopped, so Continue
        // Watching (here and on the TV) includes it.
        await sendOfflinePositions(client)
        guard generation == signOuts else { return }
        async let libraryResponse = try? client.library()
        async let resumeItems = try? client.continueWatching().items
        let response = await libraryResponse
        guard generation == signOuts else { return }
        let items = response?.items
        reachable = items != nil
        if let items {
            library = items
            await spotlight?.update(items)
            guard generation == signOuts else { return }
        }
        let resumed = await resumeItems
        guard generation == signOuts else { return }
        if let items = resumed {
            continueWatching = items
            continueWatchingKnown = true
        }
        // Just signed in, or opened offline or in the background: learn who is
        // signed in, and whether this Churn downloads, once it answers.
        if foreground, user == nil || downloadsOn == nil, items != nil {
            guard await validateRestoredSession() else { return }
        }
        guard generation == signOuts else { return }
        await findHouseTVs(client)
        guard generation == signOuts else { return }
        await ratings.load(client)
        guard generation == signOuts else { return }
        await watchLater.load(client)
        guard generation == signOuts else { return }
        let requests = try? await client.requested()
        guard generation == signOuts else { return }
        if let requests { requested = requests }
        if response?.state == .ok, requests != nil {
            lastLibraryCheck = .now
            completed()
            #if os(iOS)
            if !demo { defaults.set(lastLibraryCheck, forKey: receiptKey + ".lastCheck") }
            #endif
        }
        syncWithChurn(refreshedLibrary: response?.state == .ok && requests != nil)
        // Until Churn's downloads are known, a title still downloading would
        // look arrived; wait for them.
        let new = downloadsKnown
            ? arrivals.arrived({ library.item(for: $0) != nil && downloads.download(for: $0) == nil }, at: .now)
            : []
        arrivals.prune(at: .now)
        // Record undelivered notices before advancing the arrival list.
        for arrival in new { pendingNotices[arrival.key] = PendingNotice(arrival: arrival) }
        saveArrivals()
        await deliverNotices(client, generation: generation)
        guard generation == signOuts else { return }
        await updateActivity()
        if foreground, generation == signOuts, response?.state == .ok, !Task.isCancelled {
            finishFirstLook(loaded: true)
        }
    }

    func saw(_ arrival: Arrival) {
        guard arrival.readyAt != nil, pendingNotices[arrival.key]?.arrival.requestedAt == arrival.requestedAt else { return }
        pendingNotices[arrival.key] = nil
        noticeDelivery?.cancel()
    }

    private func persist<T: Collection & Encodable>(_ items:T, _ key:String?) {
        guard let key else { return }
        if items.isEmpty { defaults.removeObject(forKey:key) }
        else if let data = try? JSONEncoder().encode(items) { defaults.set(data,forKey:key) }
    }

    private func accountKey(_ name:String) -> String? {
        guard !demo, let client, let personId else { return nil }
        return name + "." + client.baseURL.absoluteString + "." + personId
    }

    private struct PendingNotice: Codable {
        let arrival: Arrival
        var claimed = false
    }
    private var noticeKey: String? { accountKey("pendingReady") }
    private var pendingNotices: [String: PendingNotice] = [:] {
        didSet { persist(pendingNotices, noticeKey) }
    }
    @ObservationIgnored private var noticeDelivery: Task<Set<String>, Never>?
    private var postingNotices = false

    private func deliverNotices(_ client: ChurnClient, generation: Int) async {
        guard !postingNotices, !pendingNotices.isEmpty, !Task.isCancelled else { return }
        postingNotices = true
        defer { if generation == signOuts { postingNotices = false } }
        func prune() {
            pendingNotices = pendingNotices.filter { key, notice in
                arrivals.items.contains {
                    $0.key == key && $0.requestedAt == notice.arrival.requestedAt && !$0.seen && $0.readyAt != nil
                }
            }
        }
        prune()
        for claimed in [true,false] {
            guard generation == signOuts, !Task.isCancelled else { return }
            let pending = pendingNotices.values.filter { $0.claimed == claimed }.map(\.arrival)
            guard !pending.isEmpty else { continue }
            if claimed, !demo {
                guard await validateRestoredSession(foreground:false), generation == signOuts else { return }
            }
            let keys = claimed ? [] : pending.prefix(200).map(\.key)
            if !keys.isEmpty {
                // Use the existing server contract and local fallback when unreachable.
                let mine: Set<String>?
                do { mine = demo ? Set(keys) : try await client.authorizedClaim(keys) }
                catch { return }
                guard generation == signOuts else { return }
                guard let mine else {
                    pendingNotices = [:]
                    needsForegroundValidation = true
                    return
                }
                // Persist a confirmed grant even when the refresh just expired.
                prune()
                for arrival in pending where keys.contains(arrival.key) {
                    let key = arrival.key
                    guard pendingNotices[key]?.arrival.requestedAt == arrival.requestedAt else { continue }
                    if mine.contains(key) { pendingNotices[key]?.claimed = true }
                    else { pendingNotices[key] = nil }
                }
            }
            guard !Task.isCancelled else { return }
            // A visible title can interrupt the batch. Resume only outstanding grants.
            while !Task.isCancelled {
                let delivery = Task { () -> Set<String> in
                    guard generation == signOuts, !Task.isCancelled else { return [] }
                    prune()
                    let ready = pending.filter {
                        pendingNotices[$0.key]?.claimed == true && pendingNotices[$0.key]?.arrival.requestedAt == $0.requestedAt
                    }
                    guard !ready.isEmpty else { return [] }
                    return await notices.post(ready) { self.image($0) }
                }
                noticeDelivery = delivery
                let delivered = await withTaskCancellationHandler { await delivery.value } onCancel: { delivery.cancel() }
                guard generation == signOuts else { return }
                noticeDelivery = nil
                for arrival in pending where delivered.contains(arrival.key) {
                    if pendingNotices[arrival.key]?.arrival.requestedAt == arrival.requestedAt {
                        pendingNotices[arrival.key] = nil
                    }
                }
                if !delivery.isCancelled { break }
            }
        }
    }

    /// The Lock Screen and Dynamic Island's On Its Way.
    func updateActivity() async {
        let moving = OnItsWaySummary.make(arrivals.items, status: { status(of: $0) }, now: .now)
        let arrived = OnItsWaySummary.arrived(arrivals.items)
        await activity.show(moving, arrived: arrived)
        updateWidgets(onItsWay: moving ?? arrived)
    }

    /// Saves Continue Watching (with Ready to Watch first) and On Its Way for
    /// the Home Screen widgets, with the artwork, and asks WidgetKit to redraw
    /// them if anything changed: it limits how often a widget redraws.
    private func updateWidgets(onItsWay: OnItsWaySummary?) {
        // Offline, or not asked yet: keep what the widgets show.
        guard let widgets, let client, continueWatchingKnown else { return }
        var shelf = TopShelfSnapshot(continueWatching) { season, episode in
            String(localized: "S\(season), E\(episode)", comment: "Season and episode number, e.g. S29, E4")
        }
        shelf.ready = arrivals.unseenReady.compactMap { library.item(for: $0) }
            .prefix(TopShelfSnapshot.rowLimit).map(TopShelfSnapshot.readyEntry)
        let transport = transport
        let reload = reloadWidgets
        let signedOutBefore = signOuts
        widgetsTask?.cancel()
        widgetsTask = Task { [weak self] in
            // Artwork first, so a widget never points at a file that isn't
            // there yet. A widget shows at most a few titles.
            for entry in shelf.entries.prefix(Self.widgetArtwork) where !widgets.hasImage(for: entry) {
                let kind = ChurnClient.ImageKind(rawValue: entry.imageKind) ?? .primary
                let url = client.imageURL(itemId: entry.imageItemId, kind: kind, maxWidth: 800)
                guard let (data, response) = try? await transport.send(URLRequest(url: url)),
                      response.statusCode == 200 else { continue }
                guard !Task.isCancelled, self?.signOuts == signedOutBefore else { return }
                try? widgets.saveImage(data, for: entry)
            }
            // Signed out meanwhile: the widgets were emptied and stay so.
            guard !Task.isCancelled, self?.signOuts == signedOutBefore else { return }
            guard widgets.load() != shelf || widgets.loadOnItsWay() != onItsWay else { return }
            if (try? widgets.save(shelf)) != nil, (try? widgets.saveOnItsWay(onItsWay)) != nil { reload() }
        }
    }

    /// How many titles' artwork the widgets keep: the large widget's most.
    static let widgetArtwork = 4

    /// A background refresh: signs back in from the saved sign-in if the app
    /// was launched for this, then looks once. Returns whether anything is
    /// still on its way.
    #if os(iOS)
    var hasArrivalWork: Bool { activeCount > 0 || !pendingNotices.isEmpty }

    var shouldScheduleRefresh: Bool {
        if hasArrivalWork { return true }
        guard !demo, !locallySignedOut, !defaults.bool(forKey:"offlineCleanupRequired") else { return false }
        if phase == .ready { return true }
        do { return try store.lookupPairing()?.current != nil }
        catch PairingAccessError.locked { return phase == .launching }
        catch { return false }
    }

    /// Keep an existing scheduling request until a complete check says it is safe to stop.
    func checkScheduledArrivals() async -> Bool {
        let generation = signOuts
        await restoreBackgroundSession()
        guard phase == .ready, signOuts == generation else { return shouldScheduleRefresh }
        var complete = false
        let waiting = await checkBackgroundArrivals { complete = true }
        guard signOuts == generation else { return shouldScheduleRefresh }
        return waiting || !pendingNotices.isEmpty || Task.isCancelled || !complete
    }


    var hasPhoneRegistration: Bool {
        !demo && !locallySignedOut && !defaults.bool(forKey: "offlineCleanupRequired") && (phase == .ready || store.load()?.current != nil)
    }

    func phoneRefresh(until deadline: ContinuousClock.Instant,
                      path: @escaping @MainActor @Sendable () async -> Bool = { false }) async {
        guard !Task.isCancelled, !defaults.bool(forKey: "offlineCleanupRequired") else { return }
        let generation = signOuts
        if phase != .ready {
            guard inTime(deadline) else { return }
            beginRestoration()
            await joinRestoration(until: deadline)
            guard inTime(deadline) else { return }
        }
        guard phase == .ready, generation == signOuts, !Task.isCancelled else { return }
        // A path timeout only defers phone transfers. Library arrivals have
        // their own notification lifecycle, including the server claim.
        async let alerts: Void = boundedArrivals(until: deadline.advanced(by: .seconds(3)), generation: generation)
        if inTime(deadline) {
            await prepareNetwork(until: deadline, path: path)
            if generation == signOuts, inTime(deadline) { await checkQueuedDownloads(until: deadline) }
        }
        _ = await alerts
    }

    /// Reserve three seconds beyond queue work for arrival claims.
    private func boundedArrivals(until deadline: ContinuousClock.Instant, generation: Int) async {
        guard generation == signOuts, inTime(deadline) else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.refreshAlerts(generation, until: deadline) }
            group.addTask { try? await Task.sleep(until: deadline, clock: .continuous) }
            await group.next()
            group.cancelAll()
        }
    }

    private func refreshAlerts(_ generation: Int, until deadline: ContinuousClock.Instant) async {
        guard generation == signOuts, inTime(deadline) else { return }
        _ = await checkBackgroundArrivals(skipIdleLibrary: true)
    }

    private func prepareNetwork(until deadline: ContinuousClock.Instant,
                                path: @escaping @MainActor @Sendable () async -> Bool) async {
        let generation = signOuts
        let version = pathVersion
        let wifi = await withTaskGroup(of: Bool?.self) { group in
            group.addTask { await path() }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        guard inTime(deadline), generation == signOuts else { return }
        if version == pathVersion { downloadWiFi = wifi ?? false }
    }

    #endif

    func checkInBackground() async -> Bool {
        await restoreBackgroundSession()
        return await checkBackgroundArrivals()
    }

    func restoreBackgroundSession() async {
        beginRestoration()
        await backgroundOpening?.value
    }

    private func beginRestoration() {
        guard phase == .launching, !restoringSession, !needsDownloadCleanup, !needsDownloadDecision,
              !demo, !locallySignedOut, let saved = store.load(), let person = saved.current else { return }
        restoringSession = true
        let generation = signOuts
        let opening = Task {
            defer { if !Task.isCancelled { backgroundOpening = nil; restoringSession = false } }
            guard !Task.isCancelled, generation == signOuts, phase == .launching else { return }
            personId = person.userId
            await open(ChurnClient(baseURL: saved.baseURL, token: person.token, transport: transport), checking: true, loadLibrary: false)
        }
        backgroundOpening = opening
    }

    func checkBackgroundArrivals(skipIdleLibrary: Bool = false, completed: () -> Void = {}) async -> Bool {
        guard let client, phase == .ready else { return false }
        let current = signOuts
        let latest = try? await client.downloads()
        // Hold the snapshot until its owner is known.
        guard current == signOuts, !Task.isCancelled,
              await validateRestoredSession(foreground:false), current == signOuts, !Task.isCancelled else { return false }
        if let latest {
            _ = arrivals.observeDownloads(from: downloadsKnown ? downloads : nil, to: latest,
                                          at: .now, lastCheck: lastLibraryCheck)
            downloads = latest
            downloadsKnown = true
        }
        if skipIdleLibrary, pendingNotices.isEmpty, activeCount == 0, downloads.items.isEmpty,
           Date.now.timeIntervalSince(lastLibraryCheck) < Self.libraryMaxAge {
            return false
        }
        await refreshLibrary(foreground: false) { if latest != nil { completed() } }
        guard current == signOuts, !Task.isCancelled else { return false }
        // Before the system suspends the app again.
        await widgetsSaved()
        return activeCount > 0
    }

    /// Waits for the widgets' files to be written.
    func widgetsSaved() async {
        guard let widgetsTask, !Task.isCancelled else { return }
        // The foreground may still need this artwork after a refresh expires.
        let finished = AsyncStream<Void>.makeStream()
        Task {
            await widgetsTask.value
            finished.continuation.finish()
        }
        for await _ in finished.stream {}
    }

    @discardableResult
    private func validateRestoredSession(foreground: Bool = true) async -> Bool {
        guard let client else { return false }

        let current = signOuts
        do {
            let result = try await client.session()
            guard current == signOuts else { return false }
            guard try accept(result,client) else { return false }
            offlineLaunch = false
            if foreground {
                needsForegroundValidation = false
                activateServices(client)
            } else if let cookie = client.sessionCookie { cookies.setCookie(cookie) }
            return true
        } catch let error as ChurnError where error.isUnauthorized {
            guard current == signOuts else { return false }
            signOut()
            if foreground { await removalTask?.value }
        } catch {
            if current == signOuts { needsForegroundValidation = true }
        }
        return false
    }

    /// The app came back to the front: reload if it has been a while, so
    /// what others added or watched elsewhere shows without a manual refresh.
    func becameActive() async {
        if phase == .launching && (backgroundOpening != nil || waitingForUnlock || needsForegroundValidation) { return await start() }
        let generation = signOuts
        guard generation == signOuts, phase == .ready else { return }
        if let foregroundOpening { return await foregroundOpening.value }
        let opening = Task {
            defer { if generation == signOuts { foregroundOpening = nil } }
            guard generation == signOuts else { return }
            await activate(generation)
        }
        foregroundOpening = opening
        await opening.value
    }

    private func activate(_ generation: Int) async {
        let alreadyActive = servicesActive
        let validated = await validateRestoredSession()
        guard generation == signOuts else { return }
        guard phase == .ready else { return }
        if validated {
            if !demo && alreadyActive && needsPushRegistration { push.register() }
            await checkWaitingDevices()
        }
        guard generation == signOuts, phase == .ready, !libraryLoaded || Date.now.timeIntervalSince(lastLibraryCheck) > Self.reloadOnReturnAfter else { return }
        let session = signOuts
        await refresh()
        if session == signOuts && !Task.isCancelled { finishFirstLook() }
    }

    // MARK: Signing in a TV

    /// A phone or a computer: either may sign in a TV later.
    static var deviceKind: ChurnClient.DeviceKind {
        #if os(macOS)
        .computer
        #else
        .phone
        #endif
    }

    /// Asks Churn whether a device is waiting to be signed in, and offers the
    /// first one this person hasn't answered. An older Churn says nothing.
    func checkWaitingDevices() async {
        guard phase == .ready, !offlineLaunch, !needsForegroundValidation, !signingInDevice, let client, !demo else { return }
        guard !asksElsewhere() else { return waitingDevice = nil }
        let generation = signOuts
        var currentSession: Bool {
            generation == signOuts && !needsForegroundValidation && !offlineLaunch && phase == .ready && !signingInDevice
        }
        guard let waiting = try? await client.waitingDevices(), currentSession else { return }
        for device in waiting where ownCodes.remove(device.code) != nil {
            answeredDevices.insert(device.code)
            try? await client.denyDevice(device)
            guard currentSession else { return }
        }
        let unanswered = waiting.filter { !answeredDevices.contains($0.code) }
        // One already offered stays put while it waits; otherwise a TV in
        // the room comes before one elsewhere.
        if let current = waitingDevice, unanswered.contains(current) { return }
        let next = unanswered.first { nearbyCodes.contains($0.code) } ?? unanswered.first
        guard next != waitingDevice else { return }
        // First, because a question already on screen can't gain a button.
        if next != nil {
            var others: [DevicePerson]?
            if user?.isAdmin == true {
                do { others = try await client.devicePeople() }
                // An older Churn, or no longer theirs to run: only for themselves.
                catch ChurnError.http(status: 403...404, _, _) {}
                // Otherwise on the next look: without the choice it would
                // quietly be signed in as whoever runs Churn.
                catch { if currentSession { waitingDevice = nil }; return }
            }
            guard currentSession else { return }
            household = others
        }
        guard phase == .ready, !signingInDevice, deviceProblem == nil, next.map({ !answeredDevices.contains($0.code) }) ?? true else { return }
        waitingDevice = next
    }

    /// The TV showing this device's code is on this Wi-Fi.
    func isNearby(_ device: WaitingDevice) -> Bool { nearbyCodes.contains(device.code) }

    /// TVs on this Wi-Fi changed: one that just started showing a code is
    /// asked about at once.
    func heard(_ codes: Set<String>) {
        let new = codes.subtracting(nearbyCodes)
        nearbyCodes = codes
        guard !new.isEmpty else { return }
        Task { await checkWaitingDevices() }
    }

    /// Sign In: hides the prompt at once, then asks for Face ID, Touch ID or
    /// the passcode and signs the device in. A cancelled or failed check
    /// leaves it waiting, so it is offered again on the next look.
    @discardableResult
    func allow(_ device: WaitingDevice, for owner: DeviceOwner = .me) -> Task<Void, Never> {
        guard let client, !signingInDevice else { return Task {} }
        signingInDevice = true
        if waitingDevice == device { waitingDevice = nil }
        let reason = String(localized: "Sign in \(device.deviceName) to Churn")
        return Task {
            defer { signingInDevice = false }
            guard await confirmOwner(reason) else { return }
            do {
                // Until its person is settled the device hasn't been answered, and is offered again.
                let person: DevicePerson? = switch owner {
                case .me: nil
                case .person(let person): person
                case .someoneNew(let name): try await client.addPerson(named: name)
                }
                answeredDevices.insert(device.code)
                try await client.approveDevice(device, for: person)
            } catch {
                if case .http(_, "person_not_found", _) = error as? ChurnError { answeredDevices.remove(device.code) }
                deviceProblem = Self.describe(error, signingIn: device.deviceName)
            }
        }
    }

    /// Sign In or Don't Allow, tapped on the alert. iOS had the phone
    /// unlocked first, which stands in for the app's Face ID check. The app
    /// may have been launched in the background for this, before it has
    /// opened anyone's library, so the saved sign-in is used directly.
    func answerFromAlert(_ device: WaitingDevice, allow: Bool) async {
        guard !demo, !locallySignedOut else { return }
        let client = client ?? store.load().flatMap { saved in
            saved.current.map { ChurnClient(baseURL: saved.baseURL, token: $0.token, transport: transport) }
        }
        guard let client else { return }
        answeredDevices.insert(device.code)
        if waitingDevice?.code == device.code { waitingDevice = nil }
        do {
            if allow { try await client.approveDevice(device) } else { try await client.denyDevice(device) }
        } catch {
            // Shown the next time the app is opened.
            if allow { deviceProblem = Self.describe(error, signingIn: device.deviceName) }
        }
    }

    /// Not now: asks again only if the device starts over with a new code.
    func putOff(_ device: WaitingDevice) {
        answer(device)
    }

    /// Don't Allow: refuses the device, which shows that it wasn't allowed.
    @discardableResult
    func deny(_ device: WaitingDevice) -> Task<Void, Never> {
        answer(device)
        let client = client
        return Task { try? await client?.denyDevice(device) }
    }

    private func answer(_ device: WaitingDevice) {
        answeredDevices.insert(device.code)
        if waitingDevice == device { waitingDevice = nil }
    }

    private static func describe(_ error: any Error, signingIn name: String) -> String {
        if case let .http(status, code, _) = error as? ChurnError {
            if code == "profile_exists" { return String(localized: "Someone here already has that name. Choose another.") }
            if code == "invalid_name" { return String(localized: "Churn can't use that name. Use letters, numbers and spaces.") }
            if code == "person_not_found" { return String(localized: "They aren't in Churn any more. Choose someone else.") }
            if status == 409 { return String(localized: "\(name) was already answered, here or on another device.") }
            if status == 404 { return String(localized: "\(name) stopped waiting. Start again on it.") }
        }
        return String(localized: "Churn couldn't sign in \(name). Try again from it.")
    }

    func refreshDownloads() async {
        let generation = signOuts
        if offlineLaunch || needsForegroundValidation {
            guard await validateRestoredSession(), generation == signOuts else { return }
        }
        await checkWaitingDevices()
        guard generation == signOuts, let client, let latest = try? await client.downloads(),
              generation == signOuts, !offlineLaunch, !needsForegroundValidation else { return }
        let now = Date.now
        let due = arrivals.observeDownloads(from: downloadsKnown ? downloads : nil, to: latest,
                                            at: now, lastCheck: lastLibraryCheck)
        if latest != downloads { downloads = latest }
        downloadsKnown = true
        syncWithChurn()
        if due || now.timeIntervalSince(lastLibraryCheck) > Self.libraryMaxAge {
            lastLibraryCheck = now
            await refresh()
        } else {
            await updateActivity()
        }
    }

    private func syncWithChurn(refreshedLibrary: Bool = false) {
        guard let requested, downloadsKnown else { return }
        if arrivals.sync(requested: requested, downloads: downloads.items, at: .now,
                         refreshedLibrary: refreshedLibrary, inLibrary: { library.item(for: $0) != nil }) {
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
        guard canDownload else { return false }
        if let status = status(of: result) { return status.canRetry }
        if result.canRequest { return true }
        return result.kind == .movie && result.inLibrary == true && result.available != true && result.tmdbId != nil
    }

    /// Movies marked Not interested since signing in, hidden from every row at once.
    private(set) var hidden: Set<String> = []
    /// Movies favourited since signing in.
    private(set) var favourites: Set<String> = []

    /// Not interested: Churn stops suggesting it, for the whole household.
    func hide(_ movie: SearchResult) async {
        guard let client else { return }
        hidden.insert(movie.key)
        guard !demo else { return }
        do { try await client.hide(movie) } catch { hidden.remove(movie.key) }
    }

    /// A favourite steers this person's recommendations towards films like it.
    func favourite(_ movie: SearchResult) async {
        guard let client else { return }
        favourites.insert(movie.key)
        guard !demo else { return }
        do { try await client.favourite(movie) } catch { favourites.remove(movie.key) }
    }

    /// Titles still on their way, for the tab's badge.
    var activeCount: Int { arrivals.items.filter { $0.readyAt == nil }.count }

    /// Automatic follows the requesting display, even on a phone. A household
    /// that watches on a different display can prefer 4K on all devices.
    static func supports4K(pixels: CGSize) -> Bool {
        max(pixels.width, pixels.height) >= 3840 && min(pixels.width, pixels.height) >= 2160
    }

    private var display4K: Bool {
        #if os(macOS)
        guard let screen = NSScreen.main else { return false }
        return Self.supports4K(pixels: screen.frame.size.applying(CGAffineTransform(scaleX: screen.backingScaleFactor, y: screen.backingScaleFactor)))
        #else
        return UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }
            .contains { Self.supports4K(pixels: $0.nativeBounds.size) }
        #endif
    }

    /// One tap, as on the TV: a movie is added and the preferred copy starts downloading; a show is added, and its
    /// seasons are chosen on the web.
    func get(_ result: SearchResult, quality: DownloadQuality? = nil) async {
        guard let client, fetchSteps[result.key] == nil else { return }
        let key = result.key
        arrivals.add(result, at: .now)
        saveArrivals()
        fetchSteps[key] = .requesting
        // Asked here, where the reason is plain: it will say when this arrives.
        Task { await notices.askIfNeeded() }
        do {
            if result.kind == .series {
                _ = try await client.requestTitle(result)
            } else {
                let fetcher = demo
                    ? MovieFetcher(client: client, screen4K: display4K, sleep: { _ in try await Task.sleep(for: .milliseconds(600)) })
                    : MovieFetcher(client: client, screen4K: display4K)
                let outcome = try await fetcher.fetch(result, quality: quality) { step in await self.setStep(step, for: key) }
                switch outcome {
                case let .started(movieId):
                    arrivals.update(key) {
                        $0.started = true
                        $0.arrId = movieId
                    }
                case let .noCopy(_, detail): arrivals.update(key) { $0.problem = .noCopy(detail) }
                }
            }
            finished(arrivals[key]?.problem == nil)
        } catch {
            finished(false)
            arrivals.update(key) { $0.problem = .failed(error.localizedDescription) }
        }
        fetchSteps[key] = nil
        saveArrivals()
        await refreshDownloads()
        await updateActivity()
    }

    private func finished(_ succeeded: Bool) {
        outcome = Outcome(succeeded: succeeded, count: (outcome?.count ?? 0) + 1)
    }

    private func setStep(_ step: FetchStep, for key: String) { fetchSteps[key] = step }

    /// A show's page: its seasons and episodes, and getting them. Anything
    /// started shows in On Its Way at once.
    func showGetting(_ source: ShowGetting.Source) -> ShowGetting? {
        guard let client else { return nil }
        let fetcher = demo
            ? ShowFetcher(client: client, screen4K: display4K, sleep: { _ in try await Task.sleep(for: .milliseconds(600)) })
            : ShowFetcher(client: client, screen4K: display4K)
        return ShowGetting(source: source, client: client, screen4K: display4K, canDownload: canDownload, fetcher: fetcher, started: { [weak self] in
            await self?.refreshDownloads()
            await self?.updateActivity()
        }, finished: { [weak self] in self?.finished($0) })
    }

    /// Which Churn this is, in words: the Mac's name, or its address.
    var churnName: String? {
        guard let url = client?.baseURL else { return nil }
        if url.host() == "localhost" { return String(localized: "On this \(ThisDevice.name)") }
        return HomeChurn.macName(url) ?? url.host()
    }

    func image(_ path: String?) -> URL? { path.flatMap { client?.resolve($0) } }

    func image(_ itemId: String, _ kind: ChurnClient.ImageKind = .primary, width: Int) -> URL? {
        #if DEBUG
        // The demo's titles have their real artwork, straight from TMDB and TheTVDB.
        if let demo = transport as? DemoServer, demo.artwork { return demo.artworkURL(itemId: itemId, kind: kind) }
        #endif
        return client?.imageURL(itemId: itemId, kind: kind, maxWidth: width)
    }

    // MARK: Watching

    private func sendOfflinePositions(_ client: ChurnClient) async {
        let generation = signOuts
        for title in offline.shelf.unsent {
            guard generation == signOuts, offline.title(title.id) == title,
                  (try? await client.report(itemId: title.id, .stop, title.stopReport)) != nil,
                  generation == signOuts, offline.title(title.id) == title else { return }
            offline.played(title.id, positionTicks: title.positionTicks, sent: true)
        }
    }

    /// Saves a movie or episode on this iPhone.
    @discardableResult func download(_ itemId: String, seriesId: String?) -> Task<Void,Never>? {
        guard let client else { return nil }
        return manualTransfer(client) {
            await self.offline.download(itemId, seriesId: seriesId, client: client, protecting: self.playing?.itemId)
        }
    }

    func makeRoom(for prompt: OfflineStoragePrompt) {
        guard let client else { return }
        _ = manualTransfer(client) {
            await self.offline.makeRoom(prompt, client: client, protecting: self.playing?.itemId)
        }
    }

    private func manualTransfer(_ client: ChurnClient, run: @escaping @MainActor () async -> Void) -> Task<Void,Never> {
        let session = signOuts
        return Task {
            guard session == signOuts, phase == .ready, self.client == client else { return }
            if needsForegroundValidation || offlineLaunch {
                guard await validateRestoredSession(), session == signOuts, self.client == client else { return }
            }
            await run()
        }
    }

    // MARK: Playing on an Apple TV

    /// Without an Apple TV in the house the button would only be in the way.
    var offersTV: Bool { !tvChoices.isEmpty || usedTV }

    /// The TVs to choose from. One with Churn open is asked directly, so
    /// Churn's own way of opening it is left out.
    var tvChoices: [TVChoice] {
        let open = Set(tvs.map { $0.name.lowercased() })
        return tvs.map(TVChoice.nearby) + houseTVs.filter { !open.contains($0.name.lowercased()) }.map(TVChoice.house)
    }

    private func findHouseTVs(_ client: ChurnClient) async {
        let signedOutBefore = signOuts
        let found: [HouseTV]
        do { found = try await client.houseTVs() } catch ChurnError.http(status: 404, _, _) { found = [] } catch { return }
        if signOuts == signedOutBefore { houseTVs = found }
    }

    /// Asks an Apple TV with Churn open to play this itself (PlayOnTV.swift),
    /// or Churn to open its app on one where it's closed.
    func playOnTV(_ itemId: String, _ tv: TVChoice?) {
        guard tvPlay?.busy != true else { return }
        guard let tv else {
            tvPlay = TVPlayStatus(tv: "", stage: .failed(String(localized: "Open Churn on your Apple TV, then try again.")))
            return
        }
        tvPlay = TVPlayStatus(tv: tv.name, stage: .sending)
        switch tv {
        case let .nearby(tv): ask(tv, toPlay: itemId)
        case let .house(tv): open(itemId, on: tv)
        }
    }

    private func ask(_ tv: NearbyTV, toPlay itemId: String) {
        let name = user?.name ?? ""
        let device = name.isEmpty ? ThisDevice.name : String(localized: "\(name)'s \(ThisDevice.name)")
        tvTask = Task {
            let answer = try? await tvPlayer.play(itemId, on: tv, as: device) { [weak self] in
                if !Task.isCancelled { self?.tvPlay?.stage = .asking }
            }
            guard !Task.isCancelled else { return }
            if answer == .playing {
                usedTV = true
                defaults.set(true, forKey: "usedPlayOnTV")
            }
            tvPlay?.stage = Self.stage(answer, on: tv.name)
            finished(answer == .playing)
        }
    }

    private func open(_ itemId: String, on tv: HouseTV) {
        guard let client else { return tvPlay = nil }
        tvTask = Task {
            let stage: TVPlayStatus.Stage
            do {
                try await client.play(itemId, on: tv)
                stage = .opening
            } catch {
                stage = .failed(Self.whyNotOpened(error, on: tv.name))
            }
            guard !Task.isCancelled else { return }
            tvPlay?.stage = stage
            finished(stage == .opening)
        }
    }

    /// Always ends in what still works: opening Churn on the TV by hand.
    private static func whyNotOpened(_ error: any Error, on tv: String) -> String {
        guard case let ChurnError.http(_, code, _) = error else {
            return String(localized: "Couldn't reach Churn. Try again.")
        }
        return switch code {
        case "tv_asleep": String(localized: "\(tv) didn't wake up. Turn it on, then try again.")
        case "item_not_found": String(localized: "Churn couldn't find this title.")
        default: String(localized: "Couldn't open Churn on \(tv). Open it there, then try again.")
        }
    }

    func cancelTVPlay() {
        tvTask?.cancel()
        tvTask = nil
        tvPlay = nil
    }

    private static func stage(_ answer: TVPlayAnswer?, on tv: String) -> TVPlayStatus.Stage {
        switch answer {
        case .playing: .playing
        case .denied: .failed(String(localized: "\(tv) didn't allow this \(ThisDevice.name)."))
        case .notFound: .failed(String(localized: "\(tv) couldn't find this title. Check it's signed in to the same Churn."))
        case .busy: .failed(String(localized: "\(tv) is busy. Try again in a minute."))
        case .unavailable: .failed(String(localized: "Sign in to Churn on \(tv), and check both apps are up to date."))
        case .asking, nil: .failed(String(localized: "Couldn't reach \(tv). Check Churn is still open there."))
        }
    }

    func play(_ request: PlayRequest) {
        whenReady.removeAll { $0.playback }
        playing = request
        playCount += 1
    }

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
        guard !demo, let arrivalsKey, let data = defaults.data(forKey: arrivalsKey),
              let saved = try? JSONDecoder().decode(ArrivalList.self, from: data) else { return }
        arrivals = saved
    }

    private func saveArrivals() {
        guard !demo, let arrivalsKey, let data = try? JSONEncoder().encode(arrivals) else { return }
        defaults.set(data, forKey: arrivalsKey)
    }
}
