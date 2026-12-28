import AppKit
import ChurnAPI
import ChurnServerKit
import IOKit.ps
import IOKit.pwr_mgt
import Observation
import ServiceManagement
import SystemConfiguration

/// Sharing this Mac's films: the server, the films folder and the person's
/// choices. Until someone sets sharing up, none of it does anything.
@MainActor @Observable
final class Cinema {
    let server: HomeServer
    let door: FrontDoor
    @ObservationIgnored private let sign = HomeSign()
    let folder: ServerFolder
    @ObservationIgnored private var awake: IOPMAssertionID?
    @ObservationIgnored private let model: PhoneModel
    /// The first run is on screen, or being gone through again from Settings.
    var inSetup = false
    /// Where the setup was when its window closed, once Churn itself was going in.
    @ObservationIgnored var leftSetupAt: SetupView.Step?
    /// Settings asked for sharing: the setup starts at the films.
    var startsAtFilms = false
    /// Churn is on, but this Mac's own app didn't get in.
    private(set) var cantSignIn = false
    /// Setup has begun and this Mac isn't watching yet.
    private(set) var settingUp = false
    /// The Keychain wouldn't keep the sign-in, or say whether it has one.
    private(set) var keychainTrouble = false
    /// Deleting everything didn't work.
    private(set) var couldNotRemove = false
    private(set) var uninstalling = false
    @ObservationIgnored private var gettingKey: Task<Void, Never>?
    /// The sign-in Churn made for whoever set it up. They only ever need it in a browser.
    private(set) var owner: Owner?
    @ObservationIgnored private let ownerKeychain: PhoneKeychain

    /// The switch in Settings. Off keeps everything, and stops the server.
    private(set) var sharing = !UserDefaults.standard.bool(forKey: "sharingOff")
    /// Other screens can watch at any time: this Mac stays awake while it's
    /// plugged in. Otherwise only while it's awake anyway.
    var anyTime = UserDefaults.standard.object(forKey: "anyTime") as? Bool ?? !Cinema.isPortable {
        didSet {
            UserDefaults.standard.set(anyTime, forKey: "anyTime")
            stayAwake(server.state == .on)
        }
    }

    static let isPortable: Bool = {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return sources.contains {
            let source = IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
            return source?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }()

    private static let filmsKey = "filmsFolder"
    private static let loginKey = "opensAtLoginSet"

    static var suggestedFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appending(path: "Churn")
    }

    init(model: PhoneModel, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.model = model
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // CHURN_SERVER_HOME, CHURN_FILMS and CHURN_PORT are for trying a build
        // beside a real one.
        let home = environment["CHURN_SERVER_HOME"].map { URL(filePath: $0) }
        folder = ServerFolder(root: home ?? support.appending(path: "Churn/Sharing"))
        let chosen = environment["CHURN_FILMS"] ?? UserDefaults.standard.string(forKey: Self.filmsKey)
        let films = chosen.map { URL(filePath: $0) } ?? Self.suggestedFolder
        server = HomeServer(
            folder: folder, films: FilmsFolder(chosen: films, spare: folder.noShows),
            pieces: .init(guest: Bundle.main.resourceURL!.appending(path: "Guest")),
            port: environment["CHURN_PORT"].flatMap(UInt16.init) ?? 4000)
        door = FrontDoor(folder: folder, port: server.port)
        // By folder, so a build being tried beside a real one keeps its own.
        ownerKeychain = PhoneKeychain(service: PhoneKeychain.appService + ".owner", account: folder.root.path)
        #if DEBUG
        // CHURN_STAND_IN, or `defaults write com.malpern.churn.mac standIn host:port`.
        server.standIn = environment["CHURN_STAND_IN"] ?? UserDefaults.standard.string(forKey: "standIn")
        #endif
        door.lostKey = { [weak self] in await self?.regainKey() }
    }

    // MARK: Films

    var filmsFolder: URL { server.films.chosen }

    func use(_ url: URL) {
        UserDefaults.standard.set(url.path, forKey: Self.filmsKey)
        server.use(FilmsFolder(chosen: url, spare: folder.noShows))
    }

    /// Makes the folder if it's new, once the person has agreed to it.
    func settleFilms() throws {
        try FilmsFolder.prepare(filmsFolder)
        use(filmsFolder)
    }

    /// Another folder, for a server that's already set up.
    func move(to url: URL) async {
        let running = server.needsStopping
        if running { await stop() }
        use(url)
        if running { await start() }
    }

    /// Asks for a folder with the Mac's own window.
    func chooseFolder() -> URL? {
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.canCreateDirectories = true
        open.directoryURL = filmsFolder.deletingLastPathComponent()
        open.prompt = "Use This Folder"
        open.message = "Choose the folder with your films. It can be on another drive."
        return open.runModal() == .OK ? open.url : nil
    }

    /// Films dropped on the window. True if there was one among them.
    func add(_ urls: [URL]) async -> Bool {
        let films = server.films
        let good = urls.filter {
            $0.hasDirectoryPath || FilmsFolder.filmTypes.contains($0.pathExtension.lowercased())
        }
        guard !good.isEmpty else { return false }
        return await Task.detached {
            good.allSatisfy { (try? films.add($0)) != nil }
        }.value
    }

    /// What happened to the films just added, for a few seconds.
    private(set) var filmNews: String?
    @ObservationIgnored private var newsEnds: Task<Void, Never>?

    /// Adds films and says how it went.
    func take(_ urls: [URL]) async {
        say(urls.count == 1 ? "Adding…" : "Adding \(urls.count) films…", stays: true)
        guard await add(urls) else { return say("Churn can’t play that, or couldn’t copy it.") }
        say("Added. It’ll be here in a few seconds.")
        // Churn hears about a new film within seconds and looks it up.
        for _ in 0..<4 {
            try? await Task.sleep(for: .seconds(6))
            await model.refresh()
        }
    }

    private func say(_ news: String, stays: Bool = false) {
        newsEnds?.cancel()
        filmNews = news
        guard !stays else { return }
        newsEnds = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { filmNews = nil }
        }
    }

    // MARK: Running

    /// Churn makes the sign-in itself: the name is the one on this Mac, and
    /// the password is kept in the Keychain.
    func setUp() async {
        guard !uninstalling else { return }
        settingUp = true
        keychainTrouble = false
        readOwner()
        if owner == nil {
            // Kept before it's used: without it, a setup cut short could never pick up again.
            do {
                guard try ownerKeychain.find() == nil else { throw CocoaError(.coderReadCorrupt) }
                let made = Owner(name: Self.myName, password: Owner.newPassword())
                try ownerKeychain.save(data: JSONEncoder().encode(made))
                owner = made
            } catch { return keychainTrouble = true }
        }
        await retry()
    }

    /// Only when it's needed: the Keychain belongs to the person.
    func readOwner() {
        #if DEBUG
        // The Churn a trial build stands in for has a sign-in already.
        if let password = UserDefaults.standard.string(forKey: "standInPassword"), server.standIn != nil {
            return owner = Owner(name: "tester", password: password)
        }
        #endif
        if owner == nil { owner = ownerKeychain.loadData().flatMap { try? JSONDecoder().decode(Owner.self, from: $0) } }
    }

    static var myName: String {
        let first = NSFullUserName().split(separator: " ").first.flatMap { HomeServer.usableName(String($0)) }
        return first ?? HomeServer.usableName(NSUserName()) ?? "Me"
    }

    /// Again, from wherever it stopped.
    func retry() async {
        // A button pressed behind the question waits, then runs once it's
        // answered: it mustn't bring back what's being deleted.
        guard !uninstalling else { return }
        cantSignIn = false
        if settingUp {
            guard let owner else { return await setUp() }
            if !server.isSetUp { await server.setUp(name: owner.name, password: owner.password) }
            else if server.state != .on { await server.start() }
            guard server.state == .on else { return }
            await getKey()
            guard door.hasKey else { return cantSignIn = true }
            setSharing(on: true)
            door.open()
            stayAwake(true)
            await signInHere()
            if cantSignIn { return }
            settingUp = false
        } else {
            await start()
        }
    }

    func start() async {
        guard !uninstalling else { return }
        await server.start()
        stayAwake(server.state == .on)
        guard server.state == .on else { return }
        // A setup cut short after Churn was up, on a Mac that watches elsewhere.
        await getKey()
        cantSignIn = !door.hasKey
        door.open()
        openAtLoginFromNowOn()
        announce()
        // Opened before its own server was up.
        if isWatchingHere {
            await signBackInHere()
            await model.refresh()
        }
    }

    /// Said during setup, and in Settings to turn off. Once only, and not
    /// before setup ends: macOS's notice about it would cover the page.
    func openAtLoginFromNowOn() {
        guard sharing, door.hasKey, !UserDefaults.standard.bool(forKey: Self.loginKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.loginKey)
        try? SMAppService.mainApp.register()
    }

    /// This Mac's own app watches from its own server, with nothing to type.
    func signInHere() async {
        await getKey()
        guard door.hasKey else { return cantSignIn = true }
        cantSignIn = await !door.lettingSelfIn { [model, here] letIn in await model.signInHere(here, letIn: letIn) }
    }

    /// This Mac was signed out of its own Churn, and with it every device it
    /// let in, its own app too. Whoever set Churn up is still known here.
    private func regainKey() async {
        guard !uninstalling, !settingUp else { return }
        await getKey()
        guard door.hasKey else { return cantSignIn = true }
        await signBackInHere()
    }

    /// If this Mac's own app watches from here, and Churn no longer knows it.
    private func signBackInHere() async {
        guard isWatchingHere, door.hasKey, !uninstalling, let client = model.client else { return }
        do { guard try await !client.session().authenticated else { return } }
        catch ChurnError.http(status: 401, _, _) {} catch { return }
        await signInHere()
    }

    /// This Mac's key, if it hasn't one: after a setup that was cut short.
    private func getKey() async {
        if let gettingKey { return await gettingKey.value }
        guard !door.hasKey else { return }
        readOwner()
        guard let owner else { return }
        let getting = Task { [door, macName] in
            _ = try? await door.getKey(name: owner.name, password: owner.password,
                                      // As the list of devices shows it, beside this Mac's app.
                                      macName: "\(macName) (lets devices in)")
        }
        gettingKey = getting
        await getting.value
        gettingKey = nil
    }

    /// A setup that can't finish goes back to the start. Only before Churn has
    /// ever run here, when there is nothing in it to lose.
    func startOver() async {
        guard !server.isSetUp else { return }
        do { try await server.remove() } catch { return couldNotRemove = true }
        ownerKeychain.delete()
        owner = nil
        await setUp()
    }

    var isWatchingHere: Bool { model.client?.baseURL == here }

    /// The panel that floats over everything does the asking.
    var asksWhoMayComeIn: Bool { isWatchingHere && door.hasKey && server.state == .on }

    func share(_ on: Bool) async {
        setSharing(on: on)
        if on { await start() } else { await stop() }
    }

    private func setSharing(on: Bool) {
        sharing = on
        UserDefaults.standard.set(!on, forKey: "sharingOff")
    }

    /// Says on the home network that Churn is here. After setup this waits for
    /// the page about other screens, because macOS asks the person first.
    func announce() {
        guard server.state == .on, elsewhere != here else { return }
        sign.put(up: elsewhere, name: macName, port: server.port)
    }

    private var macName: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    func stop() async {
        sign.takeDown()
        door.close()
        await server.stop()
        stayAwake(false)
    }

    /// The screen may sleep; the Mac may not. macOS itself keeps this to when
    /// the Mac is plugged in.
    private func stayAwake(_ on: Bool) {
        let on = on && anyTime
        if on, awake == nil {
            var id = IOPMAssertionID(0)
            let made = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Churn is sharing films with your other screens" as CFString, &id)
            if made == kIOReturnSuccess { awake = id }
        } else if !on, let awake {
            IOPMAssertionRelease(awake)
            self.awake = nil
        }
    }

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            if newValue { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        }
    }

    // MARK: Reaching it

    var here: URL { URL(string: "http://localhost:\(server.port)")! }

    /// What other devices at home use. Names ending in .local work on every
    /// Apple device, and don't change when the router hands out new addresses.
    var elsewhere: URL {
        // From System Settings, not ProcessInfo.hostName: that asks the network,
        // which freezes the window and makes macOS ask for permission.
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else { return here }
        return URL(string: "http://\(name.lowercased()).local:\(server.port)") ?? here
    }

    /// What the code on the "other screens" page opens: the page that gets the
    /// app, with a pass that signs that one device in.
    var invitation: URL {
        URL(string: elsewhere.absoluteString + (door.passPath ?? "/#/get")) ?? elsewhere
    }

    /// The link for someone else's phone. Nil until it's made.
    var inviteLink: URL? {
        door.invite.flatMap { URL(string: elsewhere.absoluteString + $0.path) }
    }

    // MARK: Leaving

    /// Deletes everything sharing made, and never the films. The app stays.
    func remove() async {
        couldNotRemove = false
        sign.takeDown()
        door.close()
        let wasHere = isWatchingHere
        // What's left still needs its sign-in, so keep that until all of it is gone.
        do { try await server.remove(forGood: uninstalling) } catch { return couldNotRemove = true }
        try? await SMAppService.mainApp.unregister()
        stayAwake(false)
        ownerKeychain.delete()
        owner = nil
        for key in [Self.filmsKey, Self.loginKey, "sharingOff", "anyTime"] { UserDefaults.standard.removeObject(forKey: key) }
        sharing = true
        if wasHere { model.signOut() }
    }

    /// Churn ▸ Uninstall Churn…: everything goes but the films, then the app
    /// itself goes to the Trash.
    func uninstall() async {
        guard !uninstalling else { return }
        NSApp.activate()
        // Drawn now: macOS can't find the icon once the app has moved.
        let icon = NSApp.applicationIconImage.tiffRepresentation.flatMap(NSImage.init(data:))
        let ask = NSAlert()
        ask.messageText = "Uninstall Churn?"
        if let icon { ask.icon = icon }
        ask.informativeText = server.isSetUp
            ? "Your films stay where they are. Everyone’s sign-ins, settings and places in what they’re watching are deleted for good, and other screens can’t watch from this Mac any more."
            : "Churn’s settings and sign-in on this Mac are deleted, and the app goes to the Trash. Nothing changes on the Churn you watch from."
        ask.addButton(withTitle: "Uninstall").hasDestructiveAction = true
        ask.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        guard ask.runModal() == .alertFirstButtonReturn else { return }

        uninstalling = true
        // Gone at once; the server takes a few seconds to stop behind it.
        let windows = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }
        windows.forEach { $0.orderOut(nil) }
        let hadFilms = server.isSetUp
        let films = filmsFolder
        await remove()
        guard !couldNotRemove else {
            uninstalling = false
            windows.forEach { $0.makeKeyAndOrderFront(nil) }
            tell("Churn couldn’t delete everything", "Churn is still installed. Try again, or restart your Mac first.")
            return
        }
        if model.client != nil { model.signOut() }
        let keepsFilms = !FilmsFolder.removeIfEmpty(films, madeByChurn: films == Self.suggestedFolder)
        // Time to tell the Churn it watched from.
        try? await Task.sleep(for: .seconds(1))

        let app = Bundle.main.bundleURL
        let trashed = (try? await NSWorkspace.shared.recycle([app])) != nil
        if trashed {
            tell("Churn is uninstalled", hadFilms && keepsFilms
                 ? "Your films are still here:\n\((films.path as NSString).abbreviatingWithTildeInPath)"
                 : "The app is in the Trash.", icon: icon)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([app])
            tell("One thing left", "macOS didn’t let Churn move itself. Drag it to the Trash to finish.")
        }
        // Last, and without the usual goodbye, which would write settings again.
        if let id = Bundle.main.bundleIdentifier {
            Leftovers(bundleID: id).remove()
            UserDefaults.standard.removePersistentDomain(forName: id)
            CFPreferencesAppSynchronize(id as CFString)
        }
        exit(0)
    }

    private func tell(_ title: String, _ more: String, icon: NSImage? = nil) {
        NSApp.activate()
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, more)
        if let icon { alert.icon = icon }
        alert.runModal()
    }
}

struct Owner: Codable, Equatable {
    let name: String
    let password: String

    /// In three groups, like the ones macOS suggests: easy to read across to
    /// another screen, and far too many to guess.
    static func newPassword() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return (0..<3).map { _ in String((0..<6).map { _ in letters.randomElement()! }) }.joined(separator: "-")
    }
}

extension HomeServer {
    var needsStopping: Bool {
        switch state {
        case .off, .problem: false
        default: true
        }
    }

    /// The one status line.
    var says: String {
        switch state {
        case .off: "Not sharing"
        case .settingUp: "Setting up…"
        case .starting: "Starting…"
        case .updating: "Updating…"
        case .on: "Sharing your films"
        case .stopping: "Turning off…"
        case .problem(let problem): problem.title
        }
    }
}

extension HomeServer.Problem {
    var title: String {
        switch self {
        case .offline: "Can’t reach the internet"
        case .notGenuine: "The download wasn’t right"
        case .portTaken: "Another app is in the way"
        case .notSupported: "This Mac can’t share films"
        case .couldNotStart, .stoppedByItself: "Churn stopped"
        case .setupFailed: "Setup didn’t finish"
        }
    }

    /// What it means and what to do, in a sentence or two.
    var help: String {
        switch self {
        case .offline: "Check your connection. Churn picks up where it left off."
        case .notGenuine: "Churn threw away a file that wasn’t the one it expected. Trying again usually fixes it."
        case .portTaken: "Another program is using Churn’s place on your network. Quit it, then try again."
        case .notSupported: "Films can’t be shared from a Mac that runs inside another one. You can still watch from another Churn at home."
        case .couldNotStart, .stoppedByItself: "Your films and your place in them are safe. Try starting it again."
        case .setupFailed: "Nothing is lost. Check your connection, then try again."
        }
    }
}
