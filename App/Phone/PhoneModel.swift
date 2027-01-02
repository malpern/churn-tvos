import ChurnAPI
import ChurnPlayback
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
		let session: Int
		let id = UUID()
		let text: String
	}

    private(set) var client: ChurnClient? {
        didSet { offline.selectPairing(client) }
    }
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
    var reachable: Bool { connection == .good }
    /// Nothing gets through: only what's saved on this device plays.
    var isOffline: Bool { connection == .offline }
    var connection: Connection { hasNetwork || needsNoNetwork ? lastAnswer : .offline }
    private var lastAnswer = Connection.good
    /// When the latest thing Churn has answered was asked.
    @ObservationIgnored private var heard = ContinuousClock.now
    /// When the latest thing to get nothing through was asked, or the network
    /// went. What was asked before it says nothing about now.
    @ObservationIgnored var missed: ContinuousClock.Instant?
    @ObservationIgnored private var asking: (session: Int, since: ContinuousClock.Instant, patient: Bool, task: Task<Void, Never>)?
    #if os(iOS)
    /// Finding out whether a title can play, before it does.
    @ObservationIgnored private(set) var askingToPlay: Task<Void, Never>?
    /// The title being looked into, once that takes long enough to show.
    private(set) var findingOut: String?
    @ObservationIgnored private var findingOutCount = 0
    /// How long a tap on Play goes without a sign that it was heard.
    @ObservationIgnored var beforeFindingOutShows: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(0.5)) }
    #endif
    /// When the library shown was asked for: an older one can come later.
    @ObservationIgnored private var libraryAsked = ContinuousClock.now
    /// When the latest refresh to hear about its library, good or bad, began.
    /// One that began before it changes nothing more.
    @ObservationIgnored private var refreshHeard = ContinuousClock.now
    /// What the system says about this device's own network.
    private var hasNetwork = true
    #if os(iOS)
    /// Something not saved here that someone tried to play offline.
    var needsConnection: PlayRequest?
    #endif
    /// The optional accounts Churn can use, for admins.
    let extras = Extras()
    /// What this person thought of things.
    let ratings = YourRatings()
    let watchLater = WatchLater()
    private(set) var arrivals = ArrivalList()
    private(set) var fetchSteps: [String: FetchStep] = [:]
    private(set) var downloads = Downloads()

    @ObservationIgnored private let store: any PhonePairingStore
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
    @ObservationIgnored private(set) var downloadWatchers: Set<UUID> = []
    @ObservationIgnored private var downloadMonitor: Task<Void, Never>?
    @ObservationIgnored private var pollingSession: Int?
    @ObservationIgnored var downloadPause: @MainActor @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    /// When the library was last loaded. Internal so tests can age it.
    @ObservationIgnored var lastLibraryCheck = Date.distantPast
	@ObservationIgnored var lastAttempt = Date.distantPast
    /// When Churn last answered without its library. Reading the library is
    /// work for it, so the app's own checks leave it a minute.
    @ObservationIgnored private var libraryRefused: ContinuousClock.Instant?
    /// It was dropped the last time it was asked for.
    @ObservationIgnored private var libraryDropped = false
    private var libraryResting: Bool {
        lastAnswer == .churnDown && libraryRefused.map { $0.duration(to: .now) < .seconds(60) } == true
    }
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
	@ObservationIgnored private var whenReady: [(playback: Bool, request: PlayRequest?, count: Int, local: @MainActor () -> Bool, action: @MainActor () -> Void)] = []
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
	@ObservationIgnored private var openingClient: ChurnClient?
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
    @ObservationIgnored var appIsActive: @MainActor () -> Bool = {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        NSApp.isActive
        #endif
    }
    @ObservationIgnored private let push: any RemotePushing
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
        #if os(iOS)
        offline.onSettled = { [weak self] in self?.startQueuedEpisodes() }
        offline.onNotReady = { [weak self] in self?.saveWhenReady($0, seriesId: $1) }
        #endif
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

	typealias Instant = ContinuousClock.Instant

	// Wait for sign-in.
	// Cancel only after the last waiter.
	private func joinRestoration(until deadline: Instant? = nil) async {
		guard restoringSession, phase != .ready else { return }
		let id = UUID()
		let signal = AsyncStream<Void>.makeStream()
		sessionWaiters[id] = signal.continuation
		let expiry = deadline.map { end in Task {
			try? await Task.sleep(until: end, clock: .continuous)
			signal.continuation.finish()
		} }
		defer {
			expiry?.cancel()
			if sessionWaiters.removeValue(forKey:id) != nil && sessionWaiters.isEmpty { stopBackgroundOpening() }
		}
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
		// Never carry optional removal into sign-out.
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
	private(set) var mustVerify = false
	private var offlineLaunch = false
	private var removalTask: Task<Void, Never>?

	private var locallySignedOut: Bool { !demo && (defaults.bool(forKey:"locallySignedOut") || defaults.string(forKey:"cleanupAccount") != nil) }

	private func forgetPairing() {
		if !demo { defaults.set(true,forKey:"locallySignedOut") }
		store.delete()
		if !demo {
			do {
				if try store.lookupPairing() == nil { defaults.removeObject(forKey:"locallySignedOut") }
			} catch { /* Do not restore until an explicit new pairing. */ }
		}
	}

	private func stopBackgroundOpening() {
		if phase == .launching, let pending = backgroundOpening {
			pending.cancel()
			backgroundOpening = nil
			restoringSession = false
		}
	}

	func start() async {
		let generation = signOuts
		stopBackgroundOpening()
		if phase == .ready, mustVerify || foregroundOpening != nil {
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

    func waitForPairing() async {
        guard let task = pairingTask else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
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
			return try await finishSigningIn(client, approval)
        } catch {
			guard !(error is CancellationError), pairingAttempt == attempt, !Task.isCancelled else { return false }
            message = error.localizedDescription
            phase = .signIn(server)
            return false
        }
    }

    /// Asks Churn for a code. A Mac at home that was just switched on answers
    /// before it can sign anyone in, so there it's worth asking again.
    private func startPairing(_ client: ChurnClient, askPhones: Bool = false) async throws -> PairingStart {
		#if os(iOS)
		guard await finishCleanup(signOuts), !Task.isCancelled else { throw CancellationError() }
		#endif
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
		// Only the original pairing may adopt a legacy shelf.
		if restoring && owner == nil { return true }
		if !demo, !offline.shelf.titles.isEmpty,
		   !defaults.bool(forKey:"offlineCleanupRequired"),
		   owner != [baseURL.absoluteString,userId] {
			message = String(localized:"Churn can’t verify that the downloads on this device belong to this account. Remove them to sign in again, or cancel to keep them. Your shared library won’t change.")
			if restoring {
				if let cookie = openingClient?.sessionCookie { cookies.deleteCookie(cookie) }
				openingClient = nil
				forgetPairing()
			}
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
	@discardableResult
	private func finishSigningIn(_ client: ChurnClient, _ approved: (token: String, user: AuthUser?)) async throws -> Bool {
        // Abandoned (another address chosen) as the approval came in:
        // don't sign in behind the person's back.
        try Task.checkCancellation()
        let baseURL = client.baseURL
        let signedIn = client.signedIn(with: approved.token)
		let attempt = pairingAttempt
		let identity:SessionResponse
		do { identity = try await signedIn.session() }
		catch where Task.isCancelled || attempt != pairingAttempt { return false }
		guard attempt == pairingAttempt, !Task.isCancelled else { return false }
		var household = Household(baseURL: baseURL)
		guard identity.authenticated, let user=identity.user, validID(user.id),
			  approved.user == nil || approved.user?.id == user.id else {
			throw ChurnError.http(status: 502, code: nil, message: String(localized:"Churn couldn’t confirm the account. Please sign in again."))
		}
		let userId=user.id
		household.add(PairedPerson(userId:userId,name:user.name,token:approved.token))
		#if os(iOS)
		guard await finishCleanup(signOuts), attempt == pairingAttempt, !Task.isCancelled, canUseDownloads(baseURL,userId,restoring:false) else { return false }
		#endif
		if !demo {
			let previous = defaults.stringArray(forKey:"offlineOwner")
			defaults.set([baseURL.absoluteString,userId],forKey:"offlineOwner")
			do { try store.save(household) }
			catch {
				defaults.set(previous,forKey:"offlineOwner")
				throw error
			}
			defaults.removeObject(forKey:"locallySignedOut")
		}
        personId = userId
		downloadsOn = identity.downloads ?? true
		defaults.removeObject(forKey:"identityMissing")
        // This Mac's own Churn is "localhost" only here, never to the person's
        // other devices, which share the address through iCloud.
        if baseURL.host() != "localhost" { server.remember(baseURL.absoluteString) }
        self.user = user
        finished(true)
        await open(signedIn, checking: false)
		return pairingAttempt == attempt && !Task.isCancelled && phase == .ready && self.client == signedIn
    }

	private func discardQueue(_ account:String) {
		let receipts = "phoneMovieReceipts."+account
		for key in ["episodeSaves."+account,"queuedEpisodes."+account,"pendingReady."+account,receipts+".failed",receipts+".inbox"] {
			defaults.removeObject(forKey:key)
		}
	}

	#if os(iOS)
	private func finishCleanup(_ opening: Int) async -> Bool {
		if !demo, let account = defaults.string(forKey:"cleanupAccount") {
			if !defaults.bool(forKey:"offlineCleanupRequired") { defaults.set(true,forKey:"locallySignedOut") }
			defaults.set(true,forKey:"offlineCleanupRequired")
			discardQueue(account)
		}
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
			defaults.removeObject(forKey:"cleanupAccount")
			defaults.removeObject(forKey: "offlineCleanupRequired")
		}
		return true
	}
	#endif

	func transferClient(_ session:Int) async throws -> ChurnClient {
		guard session==signOuts, phase == .ready, let client else { throw CancellationError() }
		if !demo {
			guard await validateRestoredSession(), session==signOuts, self.client==client,
				  phase == .ready, canDownload else { throw URLError(.userAuthenticationRequired) }
		}
		try Task.checkCancellation()
		return client
	}

	private func validID(_ id:String) -> Bool { !id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }

	private func requireVerification(_ client:ChurnClient) {
		if self.client != nil {
			let owner = personId
			endSession(keepDownloads:true, retry:true)
			openingClient = client
			personId = owner
			phase = .launching
		}
		defaults.set(true,forKey:"identityMissing")
		mustVerify=true
		message = String(localized:"Couldn’t verify your Churn account. Try again.")
	}

	private func sessionUnavailable(_ error: Error) -> Bool {
		// A failed check cannot revoke an established session. Explicit
		// rejection and changed or missing identities are handled separately.
		if client != nil && user != nil { return true }
		// A hotel's or plane's sign-in page can answer in Churn's place. That
		// says nothing about the account, and what's saved must still play.
		if Connection.isSomethingElse(error) { return true }
		if case let ChurnError.http(status, _, _) = error {
			return status == 429 || (500...599).contains(status)
		}
		return error is URLError
	}

	private func accept(_ session: SessionResponse, _ client: ChurnClient) throws -> Bool {
		guard session.authenticated else { throw ChurnError.http(status:401,code:nil,message:nil) }
		guard let id=session.user?.id, validID(id) else {
			requireVerification(client)
			return false
		}
		guard id == personId else { requireNewSignIn(client); return false }
		defaults.removeObject(forKey:"identityMissing")
		user = session.user
		downloadsOn = session.downloads ?? true
		return true
	}

    /// - Parameter checking: ask Churn whether the saved token still works.
	private func open(_ client: ChurnClient, checking: Bool, loadLibrary: Bool = true) async {
		let opening = signOuts
		openingClient = client
		await removalTask?.value
		guard opening == signOuts, loadLibrary || !Task.isCancelled else { return }
		#if os(iOS)
		if let personId, !canUseDownloads(client.baseURL,personId,restoring:true) { return }
		guard await finishCleanup(opening), loadLibrary || !Task.isCancelled else { return }
		#endif
		offlineLaunch = false
		lastAnswer = .good
		mustVerify = !loadLibrary || defaults.bool(forKey:"identityMissing")
        if checking {
            let asked = ContinuousClock.now
            do {
                // Someone opening the app on Wi-Fi that goes nowhere gets what's
                // saved here soon, not a minute of "Looking for Churn".
                let session = try await client.session(within: loadLibrary ? Self.openingLimit : nil)
				guard opening == signOuts, loadLibrary || !Task.isCancelled else { return }
				guard try accept(session,client) else { return }
				mustVerify = !loadLibrary
            } catch let error as ChurnError where error.isUnauthorized {
				guard opening == signOuts, loadLibrary || !Task.isCancelled else { return }
				if let cookie = client.sessionCookie { cookies.deleteCookie(cookie) }
				signOut()
                message = String(localized: "This \(ThisDevice.name) was signed out of Churn. Sign in again.")
                phase = .signIn(client.baseURL)
				if loadLibrary { await removalTask?.value }
                return
            } catch {
				guard opening == signOuts, !Task.isCancelled else { return }
				guard sessionUnavailable(error) else { requireVerification(client); return }
				guard loadLibrary, !mustVerify else { return }
				// Revalidate before account writes.
				offlineLaunch = true
				(lastAnswer, missed) = (Connection(after: error), max(asked, missed ?? asked))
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
		if !demo, phoneDestination, personId != nil, let data = defaults.data(forKey: receiptKey + ".inbox"),
		   let saved = try? JSONDecoder().decode([MovieTransfer].self, from: data) {
			let acknowledged = Set(pendingReceipts)
			movieInbox = saved.filter { !acknowledged.contains($0.id) }
		}
		if !demo { failedRequests = defaults.dictionary(forKey: receiptKey + ".failed") as? [String: String] ?? [:] }
		restoreEpisodeSaves()
		restoreQueuedEpisodes()
		#endif
		phase = .ready
		wakeSessionWaiters()
		if loadLibrary && !offlineLaunch { activateServices(client) }
		guard loadLibrary else { return }
		if offlineLaunch { return finishFirstLook() }
		let signedOutBefore = signOuts
		await refresh()
		// Leave new actions for the next session.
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
        let generation = signOuts
        push.tokenChanged = { [weak self] token in
            guard let self, generation == self.signOuts else { return }
            let bundleId = Bundle.main.bundleIdentifier ?? "com.malpern.churn"
            let registration = PushRegistration(token: token, environment: .thisBuild, bundleId: bundleId)
            guard (try? await client.registerSignInAlerts(registration)) == true else { return }
            guard generation == self.signOuts else { return }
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
		// Leave foreground actions for the next activation.
		guard !libraryLoaded else { return }
		triedForeground = true
		if !loaded || mustVerify || offlineLaunch {
			let waiting = whenReady
			whenReady = []
			for item in waiting where !item.playback || (playing == nil && item.count == playCount) {
				if !item.local() {
					// Settled now: nothing should start by itself once Churn is back.
					if let request = item.request, isOffline { cannotPlay(request) }
					// Trying says what's wrong, as with any other title.
					else if item.playback, connection == .churnDown { item.action() }
					else { whenReady.append(item) }
				}
				else if !item.playback { whenReady.removeAll { !$0.playback } }
			}
			return
		}
        libraryLoaded = true
        let waiting = whenReady
        whenReady = []
		for item in waiting where !item.playback || (playing == nil && item.count == playCount) {
			if library.isEmpty && item.local() { continue }
			item.action()
		}
    }

    /// Does it now if the library is loaded, or once it is: Siri, Spotlight,
    /// Handoff and links on a cold launch arrive before the first look.
    /// - Parameter request: what it would play, to say so if that needs a
    /// connection there isn't. Without a title if that's not certain.
	func onceReady(playback: Bool = false, request: PlayRequest? = nil, local: @escaping @MainActor () -> Bool = { false }, _ action: @escaping @MainActor () -> Void) {
		if phase == .ready {
			if libraryLoaded {
				if !library.isEmpty || !local() { action() }
				return
			}
			if playback && playing != nil { return }
			if triedForeground && local() {
				if !playback { whenReady.removeAll { !$0.playback } }
				return
			}
		}
		guard !playback || playing == nil else { return }
		whenReady.append((playback, request, playCount, local, action))
		// The last answer can be an old one, so ask again before saying no.
		if playback, phase == .ready, triedForeground, isOffline || connection == .churnDown { Task { await askAboutWaiting() } }
	}

	private func askAboutWaiting() async {
		let session = signOuts
		let offline = await isOfflineNow()
		guard session == signOuts else { return }
		if offline { finishFirstLook() } else { await becameActive() }
	}

    private func cannotPlay(_ request: PlayRequest) {
        #if os(iOS)
        needsConnection = request
        #else
        // A Mac's player window says so itself.
        play(request)
        #endif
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
	// Resolve only against this account’s library.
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
		accountKey("phoneMovieReceipts") ?? "unpaired"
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
		static var deadline:Date { .now + 14*86400 }
		var expires = deadline
		var retryUntil: Date? = .now + 120
		mutating func renew() {
			expires = max(Self.deadline, expires + 0.001)
			// Allow four foreground polls for the old failure to disappear.
			retryUntil = .now + 120
		}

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
	private(set) var requesting = Set<[Int]>() // session, show, season, episode

	func restoreEpisodeSaves() {
		let data = episodeKey.flatMap { defaults.data(forKey: $0) }
		episodeSaves = data.flatMap { try? JSONDecoder().decode([EpisodeSave].self, from: $0) } ?? []
		expireSaves()
	}

	private func expireSaves() {
		for entry in episodeSaves where entry.expires <= .now { cancelSave(entry.id) }
	}

	@ObservationIgnored private var acquisitions: [UUID:Task<Void,Never>] = [:]
	@discardableResult func getAndSave(_ episode: ShowEpisode, getting: ShowGetting, seriesId: String?) -> Task<Void,Never> {
		let session=signOuts
		let existing = episodeSaves.first { $0.matches(episode,showID:getting.sonarrId) }?.id
		let id = UUID()
		let task = Task {
			defer { acquisitions[id] = nil }
			guard session == signOuts, phase == .ready, getting.uses(client) else { return }
			if mustVerify || offlineLaunch {
				guard await validateRestoredSession() else {
					if session == signOuts, phase == .ready, getting.uses(client), !Task.isCancelled {
						getting.connectionFailed()
					}
					return
				}
			}
			guard session == signOuts, getting.uses(client), canDownload, !Task.isCancelled else { return }
			guard let show = getting.sonarrId, let name = getting.detail?.series.title else { return }
			let key=[session,show,episode.seasonNumber,episode.episodeNumber]
			guard requesting.insert(key).inserted else { return }
			defer { requesting.remove(key) }
			let tvdbId: Int? = if case let .search(result) = getting.source { result.tvdbId } else { shows.first { $0.id == seriesId }?.tvdbId }
			await getting.getEpisode(episode) {
				guard session == signOuts, getting.uses(client) else { return }
				if let existing {
					guard let i = episodeSaves.firstIndex(where: { $0.id == existing }) else { return }
					if episodeSaves[i].itemID==nil {
						failedRequests["episode."+episodeSaves[i].id.uuidString]=nil
						episodeSaves[i].needsLookup=true
						episodeSaves[i].renew()
					}
					return
				}
				guard !episodeSaves.contains(where: { $0.matches(episode,showID:show) }) else { return }
				episodeSaves.append(EpisodeSave(id: UUID(), show: show, seriesId: seriesId, tvdbId: tvdbId, name: name,
												season: episode.seasonNumber, number: episode.episodeNumber))
			}
		}
		acquisitions[id] = task
		return task
	}

	func retryEpisode(_ r:EpisodeSave) async {
		let key="episode."+r.id.uuidString, session=signOuts
		func accepted() {
			if session==signOuts,let i=episodeSaves.firstIndex(where:{$0.id==r.id}) {
				episodeSaves[i].renew()
				failedRequests[key]=nil
			}
		}
		func current()->Bool {
			!Task.isCancelled && phase == .ready && signOuts==session && canDownload && failedRequests[key] != nil &&
				episodeSaves.contains { $0.id==r.id && $0.itemID==nil && $0.expires > .now }
		}
		guard current(),let client,startingEpisodes.insert(r.id).inserted else { return }
		defer { startingEpisodes.remove(r.id) }
		let episode=[session,r.show,r.season,r.number]
		guard requesting.insert(episode).inserted else { return }
		defer { requesting.remove(episode) }
		if mustVerify || offlineLaunch {
			guard await validateRestoredSession(),current() else { return }
		}
		do {
			let detail=try await client.show(sonarrId:r.show)
			guard current() else { return }
			guard let ep=detail.episodes.first(where:{ r.matches($0,showID:detail.sonarrId) }) else {
				failedRequests[key]=String(localized:"Episode unavailable. Check the show in Search.")
				return
			}
			if !ep.playable && ep.imported != true {
				switch ep.download?.status {
				case "queued","downloading","importing","completed": accepted(); return
				case nil,"failed","cancelled","canceled": break
				default:
					failedRequests[key]=String(localized:"Churn is still checking this download. Try again later.")
					return
				}
				var list=try await client.refreshShowReleases(sonarrId:r.show,season:r.season,episode:r.number)
				for _ in 0..<12 where list.state == .searching {
					try await wait(.seconds(2))
					guard current() else { return }
					list=try await client.showReleases(sonarrId:r.show,season:r.season,episode:r.number)
				}
				if list.state == .searching { throw ShowFetchError.stillSearching }
				guard current() else { return }
				guard let release=list.bestEpisode(screen4K:display4K) else {
					failedRequests[key]=String(localized:"No matching download. Retry later.")
					return
				}
				// Once submitted the shared request cannot be recalled locally.
				submitting.insert(r.id)
				defer { submitting.remove(r.id) }
				try await client.grabShowRelease(sonarrId:r.show,season:r.season,episode:r.number,release:release)

			}
			accepted()
		} catch { if current() { failedRequests[key]=error.localizedDescription } }
	}

	private(set) var submitting = Set<UUID>()

	func cancelSave(_ id: UUID) {
		guard !submitting.contains(id) else { return }
		if let item = episodeSaves.first(where: { $0.id == id })?.itemID {
			offline.clearAutomaticProblem(item)
		}
		failedRequests["episode." + id.uuidString] = nil
		episodeSaves.removeAll { $0.id == id }
	}

    // MARK: Saving a season

    /// Churn converts a large episode as it is saved, so only this many at once.
    static let savesAtOnce = 2

    /// Episodes waiting their turn, in order.
    private(set) var queuedEpisodes: [QueuedEpisode] = [] {
        didSet { persist(queuedEpisodes, accountKey("queuedEpisodes")) }
    }
    /// The ones being asked for now.
    @ObservationIgnored private var startingQueued: [String: (episode: QueuedEpisode, task: Task<Void, Never>)] = [:]
    /// How often each was asked for and nothing came back.
    @ObservationIgnored private var unanswered: [String: Int] = [:]
    /// Stopped and then wanted again while being asked for.
    @ObservationIgnored private var askedAgain: Set<String> = []
    /// Ones Churn is still getting ready, and when to ask again.
    @ObservationIgnored private var notReady: [String: Instant] = [:]
    @ObservationIgnored var notReadyPause: Duration = .seconds(30)
    /// How often each wasn't in the library at all.
    @ObservationIgnored private var timesMissing: [String: Int] = [:]

    func isQueued(_ id: String) -> Bool { queuedEpisodes.contains { $0.id == id } }

    func unqueue(_ ids: [String]) {
        if queuedEpisodes.contains(where: { ids.contains($0.id) }) { queuedEpisodes.removeAll { ids.contains($0.id) } }
    }

    private func restoreQueuedEpisodes() {
        let data = accountKey("queuedEpisodes").flatMap { defaults.data(forKey: $0) }
        queuedEpisodes = data.flatMap { try? JSONDecoder().decode([QueuedEpisode].self, from: $0) } ?? []
    }

    /// Saves these on this device, a couple at a time. Nothing starts when
    /// they won't all fit: the answer says how much there is.
    func saveSeason(_ episodes: [QueuedEpisode]) -> SeasonTooBig? {
        let new = episodes.filter { !isQueued($0.id) && !offline.hasTransferOrCopy($0.id) }
        let needed = new.reduce(0) { $0 + $1.bytes }
        if let room = offline.roomForMore() {
            let free = max(0, room - queuedEpisodes.reduce(0) { $0 + $1.bytes })
            if needed > free { return SeasonTooBig(needed: needed, free: free) }
        }
        queuedEpisodes += new
        startQueuedEpisodes()
        return nil
    }

    /// Stops the ones waiting or under way.
    func stopSaving(_ ids: [String]) async {
        // First, or the next would start as the first stops.
        unqueue(ids)
        for id in ids {
            guard case .downloading = offline.title(id)?.state else { continue }
            await offline.remove(id)
        }
    }

    func removeSaved(_ ids: [String]) async {
        for id in ids where offline.title(id)?.isReady == true { await offline.remove(id) }
    }

    /// Stops a download, or removes a saved one, waiting its turn or not.
    func removeDownload(_ id: String) async {
        unqueue([id])
        await offline.remove(id)
    }

    /// Keeps a place for one Churn is still getting ready.
    private func saveWhenReady(_ item: PlaybackItem, seriesId: String?) {
        waitUntilReady(item.id)
        if !isQueued(item.id) { queuedEpisodes.insert(
            QueuedEpisode(item, seriesId: seriesId, tmdbId: movies.first { $0.id == item.id }?.tmdbId), at: 0) }
    }

    /// Churn repackaged the file, which gave it a new id.
    private func findAgain(_ episode: QueuedEpisode, client: ChurnClient, session: Int) async {
        let found: QueuedEpisode?
        var answered = true
        do {
            if let seriesId = episode.seriesId {
                found = episode.found(in: try await client.show(jellyfinId: seriesId))
            } else {
                let library = try await client.library()
                answered = library.state == .ok
                found = episode.found(in: library.items)
            }
        } catch {
            if case ChurnError.http(404, _, _) = error {} else { answered = false }
            found = nil
        }
        guard session == signOuts, let index = queuedEpisodes.firstIndex(where: { $0.id == episode.id }) else { return }
        if let found {
            timesMissing[episode.id] = nil
            if isQueued(found.id) || offline.hasTransferOrCopy(found.id) { queuedEpisodes.remove(at: index) }
            else { queuedEpisodes[index] = found }
            // A row from a time it failed can't be tried again under the old id.
            if case .failed = offline.title(episode.id)?.state { await offline.remove(episode.id) }
            return
        }
        // Jellyfin may still be reading it. After five minutes it's gone.
        if answered { timesMissing[episode.id, default: 0] += 1 }
        if timesMissing[episode.id, default: 0] < 10 {
            waitUntilReady(episode.id)
        } else {
            timesMissing[episode.id] = nil
            unqueue([episode.id])
            offline.noLongerInLibrary(episode.id)
        }
    }

    /// The others go ahead of it meanwhile.
    private func waitUntilReady(_ id: String) {
        let session = signOuts
        notReady[id] = .now + notReadyPause
        Task { [weak self, notReadyPause] in
            try? await Task.sleep(for: notReadyPause)
            guard let self, session == signOuts else { return }
            startQueuedEpisodes()
        }
    }

    /// Gives every free place to the next one waiting. Safe to call at any time.
    func startQueuedEpisodes() {
        guard phase == .ready, client != nil else { return }
        notReady = notReady.filter { $0.value > .now }
        for next in queuedEpisodes where startingQueued[next.id] == nil && notReady[next.id] == nil {
            guard offline.busy.union(startingQueued.keys).count < Self.savesAtOnce else { return }
            startingQueued[next.id] = (next, Task { await start(next) })
        }
    }

    private func start(_ episode: QueuedEpisode) async {
        let session = signOuts
        // The app is woken only briefly when a download ends while it's closed.
        let time = BackgroundTime("Save the next episode")
        defer { time.end() }
        let decided = await save(episode, session: session)
        guard session == signOuts else { return }
        startingQueued[episode.id] = nil
        // Otherwise it stays in the queue, for when there's a connection.
        if decided {
            unanswered[episode.id] = nil
            startQueuedEpisodes()
        }
    }

    /// Whether it started, can't be saved, is no longer wanted, or must wait
    /// for Churn: the next can have its place.
    private func save(_ episode: QueuedEpisode, session: Int) async -> Bool {
        await offline.waitForTransfers()
        guard session == signOuts, let client else { return false }
        if mustVerify || offlineLaunch {
            guard await validateRestoredSession(foreground: appIsActive()), session == signOuts else { return false }
        }
        if offline.hasTransferOrCopy(episode.id) {
            unqueue([episode.id])
            return true
        }
        guard isQueued(episode.id) else { return true }
        // Its turn comes when that ends, and Churn hasn't failed to answer.
        guard !offline.isOccupied(episode.id) else { return false }
        var decided = false
        var missing = false
        await offline.download(episode.id, seriesId: episode.seriesId, client: client, protecting: playing?.itemId, queued: true,
                               stillRequested: {
                                   let wanted = session == self.signOuts && self.isQueued(episode.id)
                                   if !wanted { decided = true }
                                   return wanted
                               }, didStart: {
                                   decided = true
                                   self.unqueue([episode.id])
                               }, refused: {
                                   // Its row says what went wrong, and offers to try again.
                                   decided = true
                                   self.unqueue([episode.id])
                               }, notReady: {
                                   decided = true
                                   self.waitUntilReady(episode.id)
                               }, missing: { missing = true })
        if missing, session == signOuts, isQueued(episode.id) {
            await findAgain(episode, client: client, session: session)
            return true
        }
        guard session == signOuts else { return false }
        // Stopped while it was being asked for, and perhaps wanted again since.
        if askedAgain.remove(episode.id) != nil || !isQueued(episode.id) { return true }
        if decided { return true }

        // Churn answering other things, but never for this one, mustn't hold up the rest.
        unanswered[episode.id, default: 0] += 1
        guard unanswered[episode.id, default: 0] >= 3 else { return false }
        let answers = (try? await client.session()) != nil
        guard session == signOuts else { return false }
        guard answers else {
            // It was the connection, not this episode.
            unanswered[episode.id] = nil
            return false
        }
        unqueue([episode.id])
        offline.validationFailed(episode.id)
        return true
    }

    /// A download ended while the app was closed: start the next before the
    /// system puts the app away again.
    func continueSavingInBackground(_ session: String) async {
        if phase != .ready { await restoreBackgroundSession() }
        // The system wakes the app before it says which download ended.
        await offline.waitForEvents(session)
        startQueuedEpisodes()
        while let next = startingQueued.values.first { await next.task.value }
    }

    /// As many as there's time for. One still being asked for has its own
    /// background time, so it isn't waited for past the deadline.
    private func startQueuedEpisodes(until deadline: Instant) async {
        startQueuedEpisodes()
        while !startingQueued.isEmpty, !Task.isCancelled, inTime(deadline) {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

	// Keep queue cursors across launches.
	func backgroundOrder<Element>(_ entries: [Element], queue: String, background: Bool) -> [Element] {
		guard background, !demo, entries.count > 1 else { return entries }
		let key = receiptKey + "." + queue + ".offset"
		let start = defaults.integer(forKey: key) % entries.count
		defaults.set((start + 1) % entries.count, forKey: key)
		return Array(entries[start...] + entries[..<start])
	}

	private func inTime(_ deadline: Instant?) -> Bool {
		!Task.isCancelled && (deadline.map { ContinuousClock.now < $0 } ?? true)
	}

	private func finishSave(_ request:EpisodeSave,_ status:String) {
		guard let i=episodeSaves.firstIndex(where:{$0.id==request.id}), episodeSaves[i].seriesId==request.seriesId else { return }
		guard episodeSaves[i].expires==request.expires, (episodeSaves[i].retryUntil ?? .distantPast) <= .now else { return }
		guard status=="failed" else { return cancelSave(request.id) }
		episodeSaves[i].needsLookup=nil
		episodeSaves[i].itemID=nil
		failedRequests["episode."+request.id.uuidString]=String(localized:"Churn couldn’t get this episode. Retry the shared download.")
	}

	private func permitted(_ session:Int,_ deadline:Instant?)->Bool {
		canDownload && inTime(deadline) && session == signOuts
	}

	private func eligible(_ session:Int,_ deadline:Instant?)->Bool {
		downloadWiFi && permitted(session,deadline)
	}

	private func startEpisodeSaves(_ client: ChurnClient, session: Int, deadline: Instant?,
								   requests: [EpisodeSave], lookup: Bool) async {
		guard !requests.isEmpty, eligible(session,deadline) else { return }
		if lookup { await refreshQueuedLibrary(client, session: session, ids: requests.map { $0.id.uuidString }) }
		guard permitted(session,deadline) else { return }
		var details: [String: ShowDetail] = [:]
		var checked = Set<String>(), missing = Set<String>()
		for request in backgroundOrder(requests, queue: lookup ? "lookup" : "episodes", background: deadline != nil) {
			guard eligible(session,deadline) else { return }
			// Search can precede indexing. Verify the show ID.
			var candidates = lookup
				? shows.filter { $0.id != request.seriesId && request.matchesShow($0) }.map(\.id)
				: request.seriesId.map { [$0] } ?? []
			if lookup,let next=backgroundOrder(shows.filter { !request.matchesShow($0) && ($0.tvdbId==nil || request.tvdbId==nil) },queue:"series.\(request.show)",background:true).first {
				candidates.append(next.id)
			}
			var terminal:String?
			var conclusive = recentLookups[request.id.uuidString] != nil || self.lookup.succeeded
			for candidate in candidates.map(Optional.some) + (lookup ? [nil] : []) {
				if let deadline, ContinuousClock.now >= deadline { return }
				let detail:ShowDetail?
				if let series=candidate {
					if checked.insert(series).inserted {
						do { details[series] = try await client.show(jellyfinId: series) }
						catch ChurnError.http(404,_,_) { missing.insert(series) }
						catch {}
					}
					detail=details[series]
					if detail == nil && !missing.contains(series) { conclusive = false }
				} else {
					do { detail = try await client.show(sonarrId:request.show) }
					catch ChurnError.http(404,_,_) { detail = nil }
					catch { terminal = nil; break }
				}
				guard eligible(session,deadline) else { return }
				guard let index = episodeSaves.firstIndex(where: { $0.id == request.id }),
					  episodeSaves[index].seriesId == request.seriesId,
					  !lookup || request.seriesId == nil || episodeSaves[index].needsLookup == true else { break }
				let key="episode."+request.id.uuidString
				guard !startingEpisodes.contains(request.id) else { break }
				let episode = detail?.episodes.first { request.matches($0, showID: detail?.sonarrId) }
				let series=candidate
				if episodeSaves[index].expires != request.expires { break }
				if episode?.playable == true || ["queued","downloading","importing"].contains(episode?.download?.status ?? "") {
					if lookup, candidate != nil { conclusive = false }
					episodeSaves[index].retryUntil=nil
					if episodeSaves[index].itemID == nil { failedRequests[key] = nil }
					terminal=nil
				}
				if candidate == nil {
					if episode?.download == nil && episode?.playable != true && conclusive { self.lookup.absent.insert(request.id) }
					else { terminal = nil }
				}
				guard let episode, episode.playable, let id = episode.jellyfinId else {
					if !lookup, request.needsLookup == true, let series, detail != nil || missing.contains(series),
					   !["queued","downloading","importing"].contains(episode?.download?.status ?? "") {
						self.lookup.checkedOriginal.insert(request.id)
					}
					if let old = request.itemID, episodeSaves[index].itemID == old,
					   (candidate == request.seriesId && (detail != nil || candidate.map(missing.contains) == true)) {
						offline.clearAutomaticProblem(old)
						episodeSaves[index].itemID = nil
						failedRequests[key]=nil
					}
					if let status=episode?.download?.status, ["failed","cancelled","canceled"].contains(status) {
						if lookup, candidate != nil { terminal=status; continue }
						if lookup, request.seriesId != nil {
							if conclusive { self.lookup.terminal[request.id] = status }
						} else if !lookup {
							episodeSaves[index].needsLookup=true
							self.lookup.original[request.id]=status
						} else if conclusive { finishSave(request,status) }
						break
					}
					if !lookup, request.needsLookup != true, let series, detail != nil || missing.contains(series) {
						episodeSaves[index].needsLookup = !["queued","downloading"].contains(episode?.download?.status ?? "") || (episode?.download?.progress ?? 0) >= 100
					}
					continue
				}
				terminal=nil
				episodeSaves[index].needsLookup = nil
				if lookup { episodeSaves[index].seriesId = series }
				if episodeSaves[index].itemID != id {
					if let old = episodeSaves[index].itemID {
						offline.clearAutomaticProblem(old)
					}
					failedRequests[key]=nil
					offline.clearAutomaticProblem(id)
					episodeSaves[index].itemID = id
				}
				if !offline.hasTransferOrCopy(id) {
					guard failedRequests[key] == nil, offline.problems[id] == nil, offline.storagePrompt == nil,
						  offline.title(id)?.removalRequested != true else { break }
					func current() -> Bool {
						session == signOuts && episodeSaves.contains {
							$0.id == request.id && $0.itemID == id && $0.seriesId == series && $0.expires > .now
						}
					}
					startingEpisodes.insert(request.id)
					await offline.download(id, seriesId: series, client: client, protecting: playing?.itemId,
										   automaticWiFi: true, allowed:{ canDownload }, stillRequested: {
						eligible(session,deadline) && current()
					}) {
						if current() { cancelSave(request.id) }
					}
					if current(), let issue = offline.problems[id] {
						failedRequests[key] = issue
					}
					startingEpisodes.remove(request.id)
				} else {
					cancelSave(request.id)
				}
				break
			}
			if let terminal, conclusive, episodeSaves.contains(where:{$0.id==request.id && ($0.seriesId==nil || $0.needsLookup==true)}) {
				if request.seriesId != nil { self.lookup.terminal[request.id] = terminal }
				else { finishSave(request,terminal) }
			}
		}
	}

	// Space out idle checks without reusing credentials for a later transfer.
	var nextQueuePoll: Duration {
		if mustVerify || offlineLaunch || !episodeSaves.isEmpty || !movieInbox.isEmpty ||
			!pendingReceipts.isEmpty || hasArrivalWork { return .seconds(30) }
		return .seconds(60)
	}

	func checkQueuedDownloads(verified:Int?=nil,until deadline: Instant? = nil,
							  waitUntil: @escaping @Sendable (Instant) async -> Void = { instant in
								  try? await Task.sleep(until: instant, clock: .continuous)
							  }) async {
		if !phoneDestination {
			guard downloadWiFi, offline.shelf.titles.contains(where: {
				$0.pendingCaptions == true || $0.pendingArtwork == true
			}) else { return }
		}
		if let old=queueTask,old.isCancelled,deadline == nil { await old.value }
		guard phase == .ready, let client, queueTask?.isCancelled != false, inTime(deadline) else { return }
		let session = signOuts
		lookup = QueueLookup()
		let task = Task {
			guard session == self.signOuts, self.inTime(deadline) else { return }
			await self.runQueue(client, session:session,verified:verified,deadline:deadline,waitUntil:waitUntil)
		}
		queueTask = task
		defer { if queueTask == task { queueTask = nil } }
		await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
	}

	private func runQueue(_ client: ChurnClient, session: Int, verified:Int?, deadline: Instant?,
						  waitUntil: @escaping @Sendable (Instant) async -> Void) async {
		guard let deadline else {
			await processQueues(client, session: session, deadline: nil)
			return
		}
		guard ContinuousClock.now < deadline else { return }
		await withTaskGroup(of: Void.self) { group in
			group.addTask { await self.processQueues(client,session:session,deadline:deadline,verified:verified) }
			group.addTask { await waitUntil(deadline) }
			await group.next()
			group.cancelAll()
		}
	}

	private func processQueues(_ client: ChurnClient, session: Int, deadline: Instant?,verified:Int?=nil) async {
		expireSaves()
		let foreground = deadline == nil && triedForeground
		if verified != session { guard await validateRestoredSession(foreground:foreground) else { return } }
		guard session==signOuts else { return }
		if foreground {
			if !libraryLoaded {
				await refresh()
				guard session == signOuts, !Task.isCancelled else { return }
			}
		}
		await offline.waitForTransfers()
		let wifiClient = client.wifiOnly
		async let extras:Void = offline.resumeExtras(wifiClient,automatic:{ canDownload }) {
			session==signOuts && inTime(deadline) && downloadWiFi
		}
		guard phoneDestination, permitted(session,deadline) else { return await extras }
		async let movies: Void = checkMovieSaves(client, session: session, deadline: deadline)
		let known = episodeSaves.filter { $0.seriesId != nil }
		let unknown = episodeSaves.filter { $0.seriesId == nil || $0.needsLookup == true }
		async let resolving: Void = startEpisodeSaves(wifiClient, session: session, deadline: deadline,
													 requests: unknown, lookup: true)
		let pass = lookup
		await startEpisodeSaves(wifiClient,session:session,deadline:deadline,requests:known,lookup:false)
		await resolving
		if eligible(session,deadline), pass === lookup {
			for row in unknown where pass.checkedOriginal.contains(row.id) {
				guard let status = pass.terminal[row.id] ?? (pass.absent.contains(row.id) ? pass.original[row.id] : nil),
					  episodeSaves.contains(where:{$0.id==row.id && $0.needsLookup==true}) else { continue }
				finishSave(row,status)
			}
		}
		await movies
		await extras
	}

	@MainActor private final class QueueLookup {
		var original:[UUID:String]=[:]
		var absent = Set<UUID>()
		var checkedOriginal = Set<UUID>()
		var terminal: [UUID:String] = [:]
		var succeeded = false
		var checked = false
		var waiting: [CheckedContinuation<Void, Never>]?
	}
	@ObservationIgnored private var lookup = QueueLookup()
	var pendingTerminal: Bool { !lookup.terminal.isEmpty }
	// Throttle within this session only.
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

	private func checkMovieSaves(_ client: ChurnClient, session: Int, deadline: Instant?) async {
		guard permitted(session,deadline) else { return }
		guard await refreshInbox(client,session:session), permitted(session,deadline) else { return }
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

	private func startMovies(_ client: ChurnClient, session: Int, deadline: Instant?,
							 entries: [MovieTransfer], lookup: Bool) async {
		guard !entries.isEmpty, permitted(session,deadline) else { return }
		if lookup && downloadWiFi { await refreshQueuedLibrary(client, session: session, ids: entries.map(\.id)) }
		guard permitted(session,deadline) else { return }
		for entry in backgroundOrder(entries, queue: lookup ? "movieLookup" : "movies", background: deadline != nil) {
			guard permitted(session,deadline) else { return }
			guard movieInbox.contains(where: { $0.id == entry.id }) else { continue }
			let id = entry.itemId
			if !offline.hasTransferOrCopy(id) {
				guard offline.title(id)?.removalRequested != true else { continue }
				guard downloadWiFi, movies.contains(where: { $0.id == id }), offline.storagePrompt == nil else { continue }
				guard failedRequests[entry.id] == nil else { continue }
				if freshMovieRequests.remove(entry.id) != nil { offline.clearAutomaticProblem(id) }
				guard offline.problems[id] == nil else { continue }
				let wifiClient = client.wifiOnly
				await offline.download(id, seriesId: nil, client: wifiClient, protecting: playing?.itemId, automaticWiFi: true, allowed:{ canDownload }, stillRequested: {
					eligible(session,deadline) && movies.contains { $0.id == id } && movieInbox.contains { $0.id == entry.id }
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
			guard !Task.isCancelled, session == signOuts else { return false }
			// Retain receipts for concurrent cancellations.
			let pending = pendingReceipts
			let outstanding = Set(entries.requests.map(\.id))
			pendingReceipts = pending.filter { !receipts.contains($0) } + receipts.filter(outstanding.contains)
			downloadPhoneCode = entries.phoneId
			let incoming = entries.requests.filter { !pending.contains($0.id) }
			for request in incoming where !movieInbox.contains(where: { $0.id == request.id }) {
				freshMovieRequests.insert(request.id)
			}
			freshMovieRequests.formIntersection(incoming.map(\.id))
			// Missing requests have expired or been acknowledged.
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
			if !Task.isCancelled, session == signOuts { signOut() }
		} catch {
			// Retry receipts on reconnect.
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
		lastAttempt = .distantPast
		libraryRefused = nil
	}

	@discardableResult
	private func beginDownloadRemoval() -> Task<Void, Never> {
		offline.prepareSignOut()
		let previous = removalTask
		let task = Task { [offline] in
			await previous?.value
			#if os(iOS)
			await offline.waitForTransfers()
			#endif
			await offline.finishSignOut()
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

	// Legacy IDs cannot prove ownership.
	private func requireNewSignIn(_ session: ChurnClient) {
		if let cookie = session.sessionCookie { cookies.deleteCookie(cookie) }
		endSession(keepDownloads: true)
		message = String(localized: "Sign in again to verify your Churn account. Your downloads are still on this device.")
		phase = .signIn(session.baseURL)
	}

	func signOut() { endSession(keepDownloads: false) }

	private func endSession(keepDownloads: Bool, retry: Bool = false) {
		let retiring = client ?? (keepDownloads ? nil : openingClient)
		if !demo, !keepDownloads, let retiring, let personId {
			let account = Self.scope(retiring.baseURL.absoluteString,personId)
			#if os(iOS)
			defaults.set(account,forKey:"cleanupAccount")
			#endif
			discardQueue(account)
		}
		openingClient = nil
		defaults.removeObject(forKey:"identityMissing")
		if !demo && !retry { defaults.set(true,forKey:"locallySignedOut") }
		pairingTask?.cancel()
		pairingTask = nil
		waitingForUnlock = false
		needsDownloadDecision = false
		wakeSessionWaiters()
		noticeDelivery?.cancel()
		noticeDelivery = nil
		if keepDownloads { personId=nil }
		pendingNotices = [:]
		postingNotices = false
		needsDownloadCleanup = false
		message = nil
		foregroundOpening = nil
		#if os(iOS)
		needsConnection = nil
		stopFindingOut()
		if !demo && !keepDownloads { defaults.set(true, forKey: "offlineCleanupRequired") }
		for task in acquisitions.values { task.cancel() }
		acquisitions.removeAll()
		queueTask?.cancel()
		queueTask = nil
		recentLookups = [:]
		episodeSaves = []
		queuedEpisodes = []
		startingQueued.removeAll()
		unanswered = [:]
		askedAgain = []
		notReady = [:]
		timesMissing = [:]
		downloadPhoneCode = nil
		failedRequests = [:]
		freshMovieRequests.removeAll()
		movieInbox = []
		// Retain account-scoped receipts until the server confirms.
		demoReceipts = []
		#endif
        // Churn stops pushing to this device's Live Activity; asked before
        // the sign-in is cleared below.
		if !retry, let client = retiring {
			let cleared = AsyncStream<Void>.makeStream()
			let cleanup = Task {
				async let live: Void? = try? client.unregisterLiveActivity()
				try? await client.unregisterSignInAlerts()
				_ = await live
				cleared.continuation.finish()
			}
			#if os(iOS)
			// Retry revocation separately, with credentials in memory.
			if phoneDestination, !demo {
				Task { [wait] in
					let timer=Task {
						try? await wait(.seconds(2))
						cleared.continuation.finish()
					}
					for await _ in cleared.stream {}
					timer.cancel()
					cleanup.cancel()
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
		mustVerify = false
		if keepDownloads { offline.invalidatePreparations() }
		else { beginDownloadRemoval() }
		if !retry { forgetPairing() }
        if let cookie = retiring?.sessionCookie { cookies.deleteCookie(cookie) }
        letGoOfUnfinished()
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
        fetchSteps = [:]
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
		if foreground && (mustVerify || offlineLaunch) {
			guard await validateRestoredSession(foreground:foreground), generation == signOuts else { return }
		}
		lastAttempt = .now
        // First, where anything watched offline stopped, so Continue
        // Watching (here and on the TV) includes it.
        await sendOfflinePositions(client)
		guard generation == signOuts else { return }
        let asked = ContinuousClock.now
        func isCurrent() -> Bool { generation == signOuts && asked >= refreshHeard }
        async let libraryResponse = Connection.askAgainIfDropped(foreground) { try await client.library(within: 30) }
        async let resumeItems = try? client.continueWatching().items
        let response: LibraryResponse?
        let failure: (any Error)?
        do { (response, failure) = (try await libraryResponse, nil) } catch { (response, failure) = (nil, error) }
		guard generation == signOuts else { return }
        let items = response?.items
        if let failure {
            await libraryUnanswered(failure, client, asked: asked, foreground: foreground)
            // The rest would only wait as long again, each for nothing.
            guard isCurrent(), lastAnswer != .offline else { return }
        } else if isCurrent() {
            refreshHeard = asked
            (libraryRefused, libraryDropped) = (nil, false)
            if countsNow(asked) {
                (lastAnswer, heard) = (.good, max(heard, asked))
                // It came since the network was lost, whatever the system says.
                hasNetwork = true
            }
        }
        if let items, asked >= libraryAsked {
            (library, libraryAsked) = (items, asked)
            await spotlight?.update(items)
        }
        // A background refresh can overtake the one someone opened the app to,
        // and there's a library by then for what they asked to see or play.
        var finished = false
        defer {
            if foreground, generation == signOuts, response?.state == .ok, !Task.isCancelled, finished || !isCurrent() {
                finishFirstLook(loaded: true)
            }
        }
        guard isCurrent() else { return }
		let resumed = await resumeItems
		guard isCurrent() else { return }
		if let items = resumed {
            continueWatching = items
            continueWatchingKnown = true
        }
        // Just signed in, or opened offline or in the background: learn who is
        // signed in, and whether this Churn downloads, once it answers.
		if foreground, user == nil || downloadsOn == nil, items != nil {
			guard await validateRestoredSession() else { return }
        }
		guard isCurrent() else { return }
        await findHouseTVs(client)
		guard isCurrent() else { return }
        await ratings.load(client)
		guard isCurrent() else { return }
        await watchLater.load(client)
		guard isCurrent() else { return }
        let requests = try? await client.requested()
		guard isCurrent() else { return }
        if let requests { requested = requests }
		if response?.state == .ok, requests != nil {
			lastLibraryCheck = .now
			lastAttempt = .distantPast
			completed()
			#if os(iOS)
			if !demo { defaults.set(lastLibraryCheck, forKey: receiptKey + ".lastCheck") }
			#endif
		}
        syncWithChurn(refreshedLibrary: response?.state == .ok && requests != nil)
        // Until Churn's downloads are known, a title still downloading would
        // look arrived; wait for them.
        let new = downloadsKnown && response?.state == .ok
            ? changeArrivals { $0.arrived({ arrival in library.item(for: arrival) != nil && downloads.download(for: arrival) == nil }, at: .now) }
            : []
        changeArrivals { $0.prune(at: .now) }
		// Persist notices before advancing arrivals.
		for arrival in new { pendingNotices[arrival.key] = PendingNotice(arrival: arrival) }
        saveArrivals()
		await deliverNotices(client, generation: generation)
		guard isCurrent() else { return }
        await updateActivity()
		finished = true
	}

	func saw(_ arrival: Arrival) {
		guard arrival.readyAt != nil, pendingNotices[arrival.key]?.arrival.requestedAt == arrival.requestedAt else { return }
		pendingNotices[arrival.key] = nil
		if postingKey == arrival.key { noticeDelivery?.cancel() }
	}

	private func persist<T: Collection & Encodable>(_ items:T, _ key:String?) {
		guard let key else { return }
		if items.isEmpty { defaults.removeObject(forKey:key) }
		else if let data = try? JSONEncoder().encode(items) { defaults.set(data,forKey:key) }
	}

	static func scope(_ server:String,_ user:String)->String { Data(server.utf8).base64EncodedString()+"."+Data(user.utf8).base64EncodedString() }

	private func accountKey(_ name:String) -> String? {
		guard !demo, let client, let personId else { return nil }
		return name + "." + Self.scope(client.baseURL.absoluteString,personId)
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
	private var postingKey: String?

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
				let mine: Set<String>?
				do { mine = demo ? Set(keys) : try await client.authorizedClaim(Array(pending.prefix(200))) }
				catch ChurnClient.LegacyClaim.unavailable {
					guard generation == signOuts, await validateRestoredSession(foreground:false) else { return }
					mine = Set(keys)
				} catch { return }
				guard generation == signOuts else { return }
				guard let mine else {
					for a in pending.prefix(200) where pendingNotices[a.key]?.arrival.requestedAt == a.requestedAt {
						pendingNotices[a.key] = nil
					}
					mustVerify = true
					_ = await validateRestoredSession(foreground:false)
					return
				}
				// Save grants even after expiry.
				prune()
				for arrival in pending where keys.contains(arrival.key) {
					let key = arrival.key
					guard pendingNotices[key]?.arrival.requestedAt == arrival.requestedAt else { continue }
					if mine.contains(key) { pendingNotices[key]?.claimed = true }
					else { pendingNotices[key] = nil }
				}
			}
			guard !Task.isCancelled else { return }
			prune()
			let deadline = ContinuousClock.now + .milliseconds(650)
			for arrival in pending {
				let key = arrival.key
				guard generation == signOuts, !Task.isCancelled else { return }
				guard let notice = pendingNotices[key], notice.claimed,
					  notice.arrival.requestedAt == arrival.requestedAt else { continue }
				postingKey = key
				let delivery = Task { () -> Set<String> in
					guard generation == signOuts, !Task.isCancelled else { return [] }
					return await notices.post([arrival], valid: {
						self.signOuts == generation && self.pendingNotices[key]?.arrival.requestedAt == arrival.requestedAt
					}) { ContinuousClock.now < deadline ? self.image($0) : nil }
				}
				noticeDelivery = delivery
				let delivered = await withTaskCancellationHandler { await delivery.value } onCancel: { delivery.cancel() }
				guard generation == signOuts else { return }
				noticeDelivery = nil
				postingKey = nil
				if delivered.contains(key), pendingNotices[key]?.arrival.requestedAt == arrival.requestedAt {
					pendingNotices[key] = nil
				}
			}
		}
    }

    /// The Lock Screen and Dynamic Island's On Its Way.
    func updateActivity() async {
        let generation = signOuts
        let moving = OnItsWaySummary.make(arrivals.items, status: { status(of: $0) }, now: .now)
        let arrived = OnItsWaySummary.arrived(arrivals.items)
        await activity.show(moving, arrived: arrived)
        guard generation == signOuts else { return }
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

	// Only a complete check can stop scheduling.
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

	func phoneRefresh(until deadline: Instant,
					  path: @escaping @MainActor @Sendable () async -> Bool = { false },
					  alertReserve:Duration = .seconds(3),
					  alertTimeout: @escaping @Sendable (Instant) async -> Void = { end in
						  try? await Task.sleep(until:end,clock:.continuous)
					  }) async {
		guard !Task.isCancelled, !defaults.bool(forKey: "offlineCleanupRequired") else { return }
		let generation = signOuts
		let end=deadline.advanced(by:alertReserve)
		await withTaskGroup(of:Void.self) { group in
			group.addTask { await self.refreshPhone(generation,deadline,end,path) }
			group.addTask { await alertTimeout(end) }
			await group.next()
			group.cancelAll()
		}
	}

	private func refreshPhone(_ generation:Int,_ deadline:Instant,_ end:Instant,
							  _ path:@escaping @MainActor @Sendable () async ->Bool) async {
		guard generation==signOuts, inTime(end) else { return }
		if phase != .ready {
			beginRestoration()
			await joinRestoration(until:end)
			guard !offlineLaunch else { return }
		} else {
			guard await validateRestoredSession(foreground:false) else { return }
		}
		guard phase == .ready, generation == signOuts, inTime(end) else { return }
		if let cookie=client?.sessionCookie { cookies.setCookie(cookie) }
		async let alerts=checkBackgroundArrivals(verified:generation)
		if inTime(deadline) {
			await prepareNetwork(until: deadline, path: path)
			if generation == signOuts, inTime(deadline) { await checkQueuedDownloads(verified:generation,until:deadline) }
			if generation == signOuts, inTime(deadline) { await startQueuedEpisodes(until: deadline) }
		}
		_ = await alerts
	}

	private func prepareNetwork(until deadline: Instant,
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
		await joinRestoration()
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

	func checkBackgroundArrivals(verified:Int?=nil, completed: () -> Void = {}) async -> Bool {
        guard let client, phase == .ready else { return false }
		let current = signOuts
		let latest = try? await client.downloads()
		if verified != current {
			guard current==signOuts, !Task.isCancelled, await validateRestoredSession(foreground:false) else { return false }
		}
		guard current==signOuts, !Task.isCancelled else { return false }
		guard let latest else {
			await deliverNotices(client,generation:current)
			return current==signOuts && activeCount > 0
		}
		do {
            _ = changeArrivals { $0.observeDownloads(from: downloadsKnown ? downloads : nil, to: latest,
                                          at: .now, lastCheck: lastLibraryCheck) }
            downloads = latest
            downloadsKnown = true
        }
		if verified != nil, pendingNotices.isEmpty, activeCount == 0, downloads.items.isEmpty,
		   Date.now.timeIntervalSince(lastLibraryCheck) < Self.libraryMaxAge {
			return false
		}
		await refreshLibrary(foreground:false,completed:completed)
		guard current == signOuts, !Task.isCancelled else { return false }
        // Before the system suspends the app again.
        await widgetsSaved()
        return activeCount > 0
    }

    /// Waits for the widgets' files to be written.
	func widgetsSaved() async {
		guard let widgetsTask, !Task.isCancelled else { return }
		// Foreground may still need the artwork.
		let finished = AsyncStream<Void>.makeStream()
		Task {
			await widgetsTask.value
			finished.continuation.finish()
		}
		for await _ in finished.stream {}
	}

	@discardableResult
	private func validateRestoredSession(foreground: Bool = true, reopening: Bool = false) async -> Bool {
		guard let client else { return false }

		let current = signOuts
		let asked = ContinuousClock.now
		do {
			// Someone is waiting when the app comes back. Pulling to refresh, and the
			// look at downloads, give a Churn that's only slow the time to answer. So
			// does coming back to one that has just been slow to.
			let limit: TimeInterval? = reopening ? (reachable ? 10 : connection == .returning ? 15 : 5) : (reachable ? nil : 15)
			let result = try await Connection.askAgainIfDropped(reopening) { try await client.session(within: limit) }
			guard !Task.isCancelled, current == signOuts else { return false }
			guard try accept(result,client) else { return false }
			if foreground {
				offlineLaunch = false
				mustVerify = false
				heardFromChurn(asked: asked)
				if servicesActive, !demo, reopening || (result.registrationRequired == true && appIsActive()) {
					push.register()
				}
				activateServices(client)
			} else if let cookie = client.sessionCookie { cookies.setCookie(cookie) }
			return true
		} catch let error as ChurnError where error.isUnauthorized {
			guard !Task.isCancelled, current == signOuts else { return false }
			signOut()
			if foreground { await removalTask?.value }
		} catch {
			if !Task.isCancelled, current == signOuts {
				if sessionUnavailable(error) {
					mustVerify = true
					if foreground { unanswered(error, asked: asked) }
				}
				else { requireVerification(client) }
			}
		}
		return false
	}

    /// The app came back to the front: reload if it has been a while, so
    /// what others added or watched elsewhere shows without a manual refresh.
    func becameActive() async {
        #if os(iOS)
        offline.retryShelfRead()
        #endif
		if phase == .launching && (backgroundOpening != nil || waitingForUnlock || mustVerify) { return await start() }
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
		let validated = await validateRestoredSession(reopening:true)
		guard generation == signOuts else { return }
        guard phase == .ready else { return }
		if validated {
			await checkWaitingDevices()
		} else if !reachable {
			return finishFirstLook()
		}
		guard generation == signOuts, phase == .ready, !libraryLoaded || !reachable || Date.now.timeIntervalSince(lastLibraryCheck) > Self.reloadOnReturnAfter else { return }
		let session = signOuts
        await refresh()
		if session == signOuts && !Task.isCancelled { finishFirstLook() }
    }

    // MARK: The connection

    /// How long opening the app waits for Churn before showing what's saved.
    static let openingLimit: TimeInterval = 4

    /// A demo, or a Churn on this very Mac, answers with no network at all.
    private var needsNoNetwork: Bool {
        demo || ["localhost", "127.0.0.1", "::1"].contains(client?.baseURL.host() ?? "")
    }

    /// Between Wi-Fi and cellular there can be nothing for a moment, so a loss
    /// is believed a second later. Cancel it if the network returns first.
    func losingNetwork(pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) -> Task<Void, Never> {
        Task {
            do { try await pause(.seconds(1)) } catch { return }
            // The network can return just as the second ends.
            guard !Task.isCancelled else { return }
            networkChanged(available: false)
        }
    }

    /// The system gained or lost its network. Gaining one asks Churn at once,
    /// if the app is in front; otherwise coming back to it does.
    @discardableResult
    func networkChanged(available: Bool) -> Task<Void, Never>? {
        guard available != hasNetwork else { return nil }
        hasNetwork = available
        if !available {
            if !needsNoNetwork {
                (lastAnswer, missed) = (.offline, .now)
                // Left from before: its answer won't count.
                asking = nil
            }
            return nil
        }
        guard phase == .ready, appIsActive() else { return nil }
        return Task { await becameActive() }
    }

    /// Asks Churn whether it's there, when something suggests that has changed:
    /// a request that failed or is taking long, or time passing offline.
    /// - Parameter patient: gives a link that's slow, but works, the time to answer.
    func checkConnection(patient: Bool = false) async {
        guard phase == .ready, let client, hasNetwork || needsNoNetwork else { return }
        guard lastAnswer != .churnDown else {
            // The library gets its rest, but Churn may have signed this device out, or gone.
            if libraryResting { await askChurn(client, patient: patient) } else if !Task.isCancelled { await becameActive() }
            return
        }
        // Asked by itself first: an earlier look at the library may be stuck,
        // and whatever isn't saved can play as soon as Churn answers.
        await askChurn(client, patient: patient)
        // The question outlasts an app that's put away; what follows doesn't.
        if !reachable, !isOffline, !Task.isCancelled { await becameActive() }
    }

    /// Everyone asking at once shares one question, unless it was left over
    /// from before the app was put away.
    private func askChurn(_ client: ChurnClient, patient: Bool = false) async {
        if let asking, patient || !asking.patient, asking.session == signOuts, asking.since.duration(to: .now) < .seconds(5) { return await asking.task.value }
        // Whose question it is, settled before the task gets its turn.
        let session = signOuts
        let task = Task { await askOnce(client, for: session, within: patient ? 15 : 4) }
        asking = (session, .now, patient, task)
        await task.value
        if asking?.task == task { asking = nil }
    }

    private func askOnce(_ client: ChurnClient, for generation: Int, within limit: TimeInterval) async {
        guard generation == signOuts, self.client == client else { return }
        let asked = ContinuousClock.now
        do {
            try await Connection.askAgainIfDropped { try await hear(client, for: generation, within: limit) }
            if generation == signOuts { heardFromChurn(asked: asked) }
        } catch {
            guard generation == signOuts else { return }
            // Any other failure is an answer, if not a happy one.
            if error is URLError || Connection(after: error) == .offline { unanswered(error, asked: asked) }
            else { heardFromChurn(asked: asked) }
        }
    }

    /// Returns once Churn answers, and acts on that one answer if it ends the
    /// session: asking again could fail and leave it open.
    /// - Parameter session: whose question this is, from when it was first wanted.
    private func hear(_ client: ChurnClient, for session: Int, foreground: Bool = true, within limit: TimeInterval = 4) async throws {
        do {
            let answer = try await client.session(within: limit)
            guard session == signOuts, !demo, !answer.authenticated || answer.user?.id != personId else { return }
            _ = try accept(answer, client)
        } catch let error as ChurnError where error.isUnauthorized {
            guard session == signOuts, !demo else { return }
            signOut()
            if foreground { await removalTask?.value }
        }
    }

    /// Whether nothing gets through now, rather than when last asked: coming
    /// back to the app, that can be hours ago.
    func isOfflineNow() async -> Bool {
        guard isOffline, let client else { return isOffline }
        if let missed, missed.duration(to: .now) < .seconds(10) { return true }
        let generation = signOuts
        await askChurn(client)
        guard generation == signOuts, lastAnswer != .offline else { return true }
        // It answered, whatever the system last said about the network.
        hasNetwork = true
        return false
    }

    /// Does something that needs Churn, and looks into the connection if that
    /// fails or is slow, rather than leaving someone with a spinner.
    func watchingConnection(pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                            _ work: () async -> Bool) async {
        var slowly = false
        let slow = Task {
            do { try await pause(.seconds(6)) } catch { return }
            slowly = true
            // Not patiently: ten seconds of a spinner is enough. Anything slower
            // than that couldn't play a title either.
            await checkConnection()
        }
        let worked = await work()
        slow.cancel()
        // Slow, but it got through: whether anything does is no longer a question.
        // If one asked before now fails, it says less than this did.
        if worked, slowly, reachable, !Task.isCancelled { heard = .now }
        if !worked, !Task.isCancelled { await checkConnection() }
    }

    /// A library that fails or takes too long isn't a lost connection if Churn
    /// answers otherwise.
    private func libraryUnanswered(_ error: any Error, _ client: ChurnClient, asked: ContinuousClock.Instant, foreground: Bool) async {
        let generation = signOuts
        var (answers, cause, lastAsked) = (true, error, asked)
        if Connection.isInDoubt(after: error) {
            lastAsked = .now
            do { try await hear(client, for: generation, foreground: foreground) }
            catch where error is URLError || Connection(after: error) == .offline { (answers, cause) = (false, error) }
            catch { /* An error from Churn is an answer too. */ }
        }
        guard !Task.isCancelled, !(error is CancellationError), generation == signOuts,
              asked >= refreshHeard else { return }
        refreshHeard = asked
        guard answers else { return unanswered(cause, asked: lastAsked) }
        guard countsNow(lastAsked) else { return }
        // Dropped once, as between networks, it's worth asking again soon.
        let dropped = [.networkConnectionLost, .notConnectedToInternet].contains((error as? URLError)?.code)
        (lastAnswer, heard, libraryRefused) = (.churnDown, max(heard, lastAsked), dropped && !libraryDropped ? nil : .now)
        libraryDropped = dropped
    }

    /// Whether nothing asked later has failed to get through.
    private func countsNow(_ asked: ContinuousClock.Instant) -> Bool { missed.map { asked >= $0 } ?? true }

    /// Churn answered, so anything can play, even before its library is here.
    private func heardFromChurn(asked: ContinuousClock.Instant) {
        guard countsNow(asked) else { return }
        heard = max(heard, asked)
        if lastAnswer == .offline { lastAnswer = .returning }
    }

    private func unanswered(_ error: any Error, asked: ContinuousClock.Instant) {
        // An older question failing doesn't outweigh a newer answer, or loss.
        guard asked >= heard, countsNow(asked) else { return }
        // Giving up on a question says nothing about the connection.
        guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled else { return }
        lastAnswer = Connection(after: error)
        missed = asked
    }

    /// Saved here and ready to play.
    var savedTitles: [OfflineTitle] {
        (offline.shelf.movies + offline.shelf.shows.flatMap(\.episodes)).filter(\.isReady)
    }

    /// Whether a title would play now: always, until the connection goes.
    func playsNow(_ itemId: String) -> Bool { !isOffline || offline.title(itemId)?.isReady == true }

    /// A show plays if any of its episodes does.
    func playsNow(_ item: ChurnAPI.LibraryItem) -> Bool {
        playsNow(item.id) || (item.type == .series && savedTitles.contains { $0.seriesId == item.id })
    }

    /// For a player to ask whether Churn is there, for whoever is signed in now.
    func asksChurn() -> Connection.Ask {
        let (session, client) = (signOuts, client)
        return { [weak self] in
            guard let self, let client, session == signOuts else { throw CancellationError() }
            try await hear(client, for: session)
            guard session == signOuts else { throw CancellationError() }
        }
    }

    /// For a page that couldn't load: waits while Churn is down, and says
    /// whether it was and is back. If it answers already, the page's trouble is
    /// its own, and asking again would only repeat it.
    func churnCameBack(pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async -> Bool {
        let ask = asksChurn()
        var wasDown = false
        // Coming back from offline loads every page again by itself: `Loading`.
        while !isOffline {
            do {
                try await ask()
                if connection != .churnDown { return wasDown && !Task.isCancelled }
            } catch is CancellationError { return false } catch { /* Still down. */ }
            wasDown = true
            do { try await pause(.seconds(5)) } catch { return false }
        }
        return false
    }

    /// What to do if nothing gets through while the title just asked for
    /// opens. The player closes first, and by then someone else may have
    /// signed in, or another title started: that one isn't to be stopped.
    func losingConnection() -> (PlayRequest, ContinuousClock.Instant) -> Void {
        let (session, play) = (signOuts, playCount)
        return { [weak self] request, lost in
            guard let self, session == signOuts, play == playCount else { return }
            lostConnection(playing: request, at: lost)
        }
    }

    /// Nothing got through while a title was opening.
    func lostConnection(playing request: PlayRequest, at lost: ContinuousClock.Instant = .now) {
        // Churn can have answered while the player closed.
        if lost >= heard { (lastAnswer, missed) = (.offline, max(lost, missed ?? lost)) }
        #if os(iOS)
        needsConnection = request
        #endif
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
    func checkWaitingDevices() async { await checkWaitingDevices(readOnlyFor:nil) }

    private func checkWaitingDevices(readOnlyFor saved: Household?) async {
        let generation = signOuts
        func current() -> Bool {
            generation == signOuts && !locallySignedOut && (saved == nil || store.load() == saved)
        }
        guard !Task.isCancelled, phase == .ready, !mustVerify, !offlineLaunch, !signingInDevice, let client, !demo else { return }
        guard !asksElsewhere() else { return waitingDevice = nil }
		var currentSession: Bool {
			!Task.isCancelled && current() && !mustVerify && !offlineLaunch && phase == .ready && !signingInDevice
		}
		guard let waiting = try? await client.waitingDevices(within: 5), currentSession else { return }
        for device in waiting where saved == nil && ownCodes.remove(device.code) != nil {
            answeredDevices.insert(device.code)
            try? await client.denyDevice(device)
			guard currentSession else { return }
        }
        let unanswered = waiting.filter { !ownCodes.contains($0.code) && !answeredDevices.contains($0.code) }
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
        guard currentSession, deviceProblem == nil, next.map({ !answeredDevices.contains($0.code) }) ?? true else { return }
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
        // A notification may outlive its pairing. Bind both actions to the
        // original recipient and recheck the session after a cold launch.
        guard !locallySignedOut, !demo, let saved = store.load(), let person = saved.current else { return }
        guard let recipient = device.alertUserId,
              !recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Older notifications lack the server's churnSignIn.userId.
            // Leave them unanswered. Only offer the normal in-app flow
            // based on a fresh list from this account, never the payload.
            let session = signOuts
            if phase == .ready { await checkWaitingDevices(readOnlyFor:saved) }
            guard !Task.isCancelled, session == signOuts, store.load() == saved,
                  waitingDevice == nil else { return }
            deviceProblem = String(localized: "Churn couldn’t verify who this alert was for. Start the sign-in request again.")
            return
        }
        guard validID(person.userId), person.userId == recipient else { return }
        let generation = signOuts
        let client = ChurnClient(baseURL: saved.baseURL, token: person.token, transport: transport)
        do {
            let auth = try await client.session()
            guard !Task.isCancelled, generation == signOuts, !locallySignedOut, store.load() == saved else { return }
            guard auth.authenticated, auth.user?.id == recipient else { throw URLError(.userAuthenticationRequired) }
            if auth.registrationRequired == true, phase == .ready, appIsActive() { push.register() }
            answeredDevices.insert(device.code)
            if waitingDevice?.code == device.code { waitingDevice = nil }
            if allow { try await client.approveDevice(device) } else { try await client.denyDevice(device) }
        } catch {
            // Shown the next time the app is opened.
			if generation==signOuts,store.load()==saved {
				deviceProblem = answeredDevices.contains(device.code) ? Self.describe(error, signingIn: device.deviceName) :
					String(localized:"Couldn’t verify your account. Open Churn to answer the sign-in request again.")
			}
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

    /// Pages and windows share one timer. A new page can wake it early, but
    /// joins an update already in progress. Explicit user actions stay independent.
    func watchDownloads(_ id: UUID, active: Bool) {
        if !active {
            guard downloadWatchers.remove(id) != nil, downloadWatchers.isEmpty else { return }
            downloadMonitor?.cancel()
            pollingSession = nil
            return
        }
        guard downloadWatchers.insert(id).inserted, pollingSession != signOuts else { return }
        let previous = downloadMonitor
        previous?.cancel()
        pollingSession = signOuts
        downloadMonitor = Task { [weak self, pause = downloadPause] in
            // Even a cancelled request can still be finishing a library update.
            // Drain it before polling again after a rapid close and reopen.
            await previous?.value
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.pollingSession = self?.signOuts
                if self?.phase == .ready { await self?.refreshDownloads() }
                guard !Task.isCancelled else { return }
                self?.pollingSession = nil
                do { try await pause(.seconds(10)) } catch { return }
            }
        }
    }

	func refreshDownloads(active:Bool = true) async {
		guard active, !Task.isCancelled else { return }
		let generation = signOuts
		if offlineLaunch || mustVerify {
			guard await validateRestoredSession(), generation == signOuts else { return }
		}
        await checkWaitingDevices()
		guard !Task.isCancelled, generation == signOuts, let client else { return }
		let latest: Downloads
		let asked = ContinuousClock.now
		do { latest = try await client.downloads(within: 15) }
		catch {
			guard !Task.isCancelled, generation == signOuts else { return }
			// Signed out doesn't wait for a resting library.
			if (error as? ChurnError)?.isUnauthorized == true {
				// A question from before this can still be answered as if signed in.
				asking = nil
				await askChurn(client)
			}
			else if Connection.isInDoubt(after: error) { await checkConnection() }
			return
		}
		guard !Task.isCancelled, generation == signOuts, !offlineLaunch, !mustVerify else { return }
        heardFromChurn(asked: asked)
        let now = Date.now
        let due = changeArrivals { $0.observeDownloads(from: downloadsKnown ? downloads : nil, to: latest,
											at: now, lastCheck: max(lastLibraryCheck,lastAttempt)) }
        if latest != downloads { downloads = latest }
        downloadsKnown = true
        syncWithChurn()
        let cutOff = !cutOffGetting().isEmpty && canDownload && appIsActive() && now.timeIntervalSince(lastAttempt) >= 60
        guard !Task.isCancelled else { return }
		let aged = now.timeIntervalSince(lastLibraryCheck) > Self.libraryMaxAge && now.timeIntervalSince(lastAttempt) >= 60
		if due || (!libraryResting && (!reachable || aged || cutOff)) {
            // Finished even if nobody watches the downloads any more: an older one may have stepped aside for it.
            await Task {
                var complete = false
                await refreshLibrary(foreground: true) { complete = true }
                // Now Churn has said what is downloading, then what has arrived.
                if complete, generation == signOuts { finishGetting() }
            }.value
        } else {
            await updateActivity()
        }
    }

    /// Changes the list, telling the screens that show it only if it is different
    /// afterwards. Telling them each time Churn is asked about downloads draws
    /// them all again, and an open menu loses a tap while that happens.
    private func changeArrivals<Result>(_ change: (inout ArrivalList) -> Result) -> Result {
        var changed = arrivals
        let result = change(&changed)
        if changed != arrivals { arrivals = changed }
        return result
    }

    private func syncWithChurn(refreshedLibrary: Bool = false) {
        guard let requested, downloadsKnown else { return }
        let changed = changeArrivals {
            $0.sync(requested: requested, downloads: downloads.items, at: .now, refreshedLibrary: refreshedLibrary,
                    inLibrary: { arrival in library.item(for: arrival) != nil })
        }
        if changed {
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
    /// seasons are chosen on its page.
    /// - Parameter cinema: a copy filmed in a cinema will do, if there is nothing else.
    /// - Parameter again: search again, however new Churn's last search is.
    func get(_ result: SearchResult, quality: DownloadQuality? = nil, cinema: Bool = false, again: Bool = false) async {
        // The answer to a question about it keeps what was chosen before.
        let quality = quality ?? (cinema || again ? arrivals[result.key]?.quality : nil)
        await get(result, .init(quality: quality, cinema: cinema, again: again, askedAt: .now))
    }

    private func get(_ result: SearchResult, _ asked: Arrival.Unfinished) async {
        guard let client, fetchSteps[result.key] == nil else { return }
        let key = result.key, session = signOuts, before = timesLeft
        #if os(iOS)
        // Finding a copy takes a moment, and the phone is often put away meanwhile.
        let time = BackgroundTime("Start a download")
        defer { time.end() }
        #endif
        arrivals.add(result, at: .now)
        if result.kind == .movie {
            arrivals.update(key) {
                $0.unfinished = asked
                $0.quality = asked.quality
            }
        }
        saveArrivals()
        fetchSteps[key] = .requesting
        var unconfirmed = false
        // Asked here, where the reason is plain: it will say when this arrives.
        Task { await notices.askIfNeeded() }
        do {
            if result.kind == .series {
                _ = try await client.requestTitle(result)
            } else {
                let fetcher = demo
                    ? MovieFetcher(client: client, screen4K: display4K, sleep: { _ in try await Task.sleep(for: .milliseconds(600)) })
                    : MovieFetcher(client: client, screen4K: display4K)
                let outcome = try await fetcher.fetch(result, quality: asked.quality, cinema: asked.cinema, again: asked.again) { step in
                    try await self.setStep(step, for: key, session: session)
                }
                guard session == signOuts else { return }
                if case .unconfirmed = outcome { unconfirmed = true }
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
            guard session == signOuts else { return }
            arrivals.update(key) { $0.unfinished = nil }
            if !unconfirmed { finished(arrivals[key]?.problem == nil) }
        } catch {
            // Signed out meanwhile: the list may be someone else's by now.
            guard session == signOuts else { return }
            // Cut off because the phone was put away: carried on with on return.
            if result.kind == .movie, error is URLError, timesLeft != before {
                fetchSteps[key] = nil
                return saveArrivals()
            }
            finished(false)
            arrivals.update(key) {
                $0.problem = .failed(error.localizedDescription)
                $0.unfinished = nil
            }
        }
        fetchSteps[key] = nil
        saveArrivals()
        await refreshDownloads()
        await updateActivity()
    }

    /// How often the app has gone to the background.
    @ObservationIgnored private var timesLeft = 0

    func wentToBackground() {
        timesLeft += 1
        offline.wentToBackground()
    }

    /// Movies whose getting was cut off when the app was closed or put to sleep.
    private func cutOffGetting() -> [Arrival] {
        let before = arrivals
        let cut = changeArrivals {
            $0.interrupted(at: .now, inLibrary: { arrival in library.item(for: arrival) != nil },
                           running: { arrival in fetchSteps[arrival.key] != nil })
        }
        if arrivals != before { saveArrivals() }
        return cut
    }

    /// Carries on getting them. Only once Churn has said what is downloading
    /// and then what has arrived, so nothing is got twice.
    private func finishGetting() {
        let cut = cutOffGetting()
        guard canDownload, appIsActive() else { return }
        for movie in cut {
            guard let asked = movie.unfinished else { continue }
            Task { await get(movie.result, asked) }
        }
    }

    /// Whether a movie's download can be stopped from here: it is downloading,
    /// waiting or stuck, and not already being added to the library.
    func canStop(_ arrival: Arrival) -> Bool { stoppable(arrival) != nil }

    /// Radarr's id for it, if its download can be stopped.
    private func stoppable(_ arrival: Arrival) -> Int? {
        guard canDownload, arrival.kind == .movie, fetchSteps[arrival.key] == nil,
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
        let session = signOuts
        do { try await client.cancelMovieDownload(movieId: movieId) } catch {
            guard session == signOuts else { return nil }
            let unknown = ChurnClient.mayHaveHappened(despite: error)
            if unknown { arrivals.stopping(arrival.key, at: .now) }
            await refreshDownloads()
            guard session == signOuts else { return nil }
            guard unknown else { return error.localizedDescription }
            if downloads.download(for: arrival) != nil { return String(localized: "Churn didn't answer. It may still stop.") }
        }
        guard session == signOuts else { return nil }
        arrivals.stopped(arrival.key, at: .now)
        downloads = Downloads(downloads.items.filter { !arrival.matches($0) })
        saveArrivals()
        await refreshDownloads()
        await updateActivity()
        return nil
    }

    private func finished(_ succeeded: Bool) {
        outcome = Outcome(succeeded: succeeded, count: (outcome?.count ?? 0) + 1)
    }

    /// Before each step of getting a movie. Nothing more is asked of Churn once signed out.
    private func setStep(_ step: FetchStep, for key: String, session: Int) throws {
        guard session == signOuts else { throw CancellationError() }
        fetchSteps[key] = step
        if step == .starting {
            arrivals.update(key) { $0.unfinished?.sent = true }
            saveArrivals()
        }
    }

    /// A show's page: its seasons and episodes, and getting them. Anything
    /// started shows in On Its Way at once.
    /// - Parameter current: what the page already has, kept while it's the same
    ///   show for the same person, so a season being got keeps its place.
    func showGetting(_ source: ShowGetting.Source, keeping current: ShowGetting? = nil) -> ShowGetting? {
        guard let client else { return nil }
        if let current, current.source == source, current.client == client { return current }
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
        if !reachable, kind == .primary, let saved = offline.artwork(itemId) { return saved }
        #if DEBUG
        // The demo's titles have their real artwork, straight from TMDB and TheTVDB.
        if let demo = transport as? DemoServer, demo.artwork { return demo.artworkURL(itemId: itemId, kind: kind) }
        #endif
        return client?.imageURL(itemId: itemId, kind: kind, maxWidth: width)
    }

    // MARK: Watching

    private func sendOfflinePositions(_ client: ChurnClient) async {
        let session = signOuts
        let generation = offline.downloadGeneration
        guard await offline.syncLocalPositions(client) else { return }
        for title in offline.shelf.unsent {
            guard session == signOuts, self.client == client, generation == offline.downloadGeneration else { return }
            if await !offline.syncPosition(title, client: client, continueOnStorageError: true) { return }
        }
    }

    /// Saves a movie or episode on this iPhone.
	@discardableResult func download(_ itemId: String, seriesId: String?) -> Task<Void,Never>? {
		guard let client else { return nil }
		#if os(iOS)
		if let starting = startingQueued[itemId] {
			// Being asked for already. Stopped a moment ago, it's wanted again.
			if !isQueued(itemId) {
				queuedEpisodes.insert(starting.episode, at: 0)
				askedAgain.insert(itemId)
			}
			return starting.task
		}
		unqueue([itemId])
		#endif
		return manualTransfer(client,itemId) {
			await self.offline.download(itemId, seriesId: seriesId, client: client, protecting: self.playing?.itemId)
		}
    }

    func makeRoom(for prompt: OfflineStoragePrompt) {
        guard let client else { return }
		_ = manualTransfer(client,prompt.request.itemID) {
			await self.offline.makeRoom(prompt, client: client, protecting: self.playing?.itemId)
		}
	}

	private func manualTransfer(_ client: ChurnClient, _ id:String, run: @escaping @MainActor () async -> Void) -> Task<Void,Never> {
		let session = signOuts
		return Task {
			guard session == signOuts, phase == .ready, self.client == client else { return }
			if mustVerify || offlineLaunch {
				let valid = await validateRestoredSession()
				guard session == signOuts, self.client == client else { return }
				guard valid else { offline.validationFailed(id); return }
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
        #if os(iOS)
        // Not here as well, if that was still being looked into.
        stopFindingOut()
        #endif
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

    /// A trailer is about to play: nothing else may, not even a title still
    /// finding out whether it can.
    func stopPlaying() {
        #if os(iOS)
        stopFindingOut()
        #endif
        stopPlayer()
    }

    #if os(iOS)
    private func stopFindingOut() {
        askingToPlay?.cancel()
        askingToPlay = nil
        findingOut = nil
        findingOutCount += 1
    }
    #endif

    func play(_ request: PlayRequest) {
        #if os(iOS)
        stopFindingOut()
        // A Mac's player window says so itself.
        if isOffline, offline.playableURL(request.itemId) == nil {
            let count = findingOutCount
            askingToPlay = Task {
                let slow = Task {
                    do { try await beforeFindingOutShows() } catch { return }
                    if !Task.isCancelled, count == findingOutCount { findingOut = request.itemId }
                }
                let offline = await isOfflineNow()
                slow.cancel()
                guard !Task.isCancelled else { return }
                findingOut = nil
                if offline { needsConnection = request } else { play(request) }
            }
            return
        }
        #endif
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

    /// Nothing carries on after signing out. Changes the saved list itself:
    /// signing out can come before it was loaded, as when Churn no longer
    /// knows this phone as the app opens.
    private func letGoOfUnfinished() {
        guard !demo, let arrivalsKey, let data = defaults.data(forKey: arrivalsKey),
              var saved = try? JSONDecoder().decode(ArrivalList.self, from: data) else { return }
        saved.letGoOfUnfinished()
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: arrivalsKey) }
    }

    private func saveArrivals() {
        guard !demo, let arrivalsKey, let data = try? JSONEncoder().encode(arrivals) else { return }
        defaults.set(data, forKey: arrivalsKey)
    }
}
