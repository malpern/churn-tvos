import AppKit
import ChurnServerKit
import Observation
import ServiceManagement
import SystemConfiguration

/// Everything the windows and the menu need: the server, the films and the
/// person's choices.
@MainActor @Observable
final class Cinema {
    let server: HomeServer
    let door: FrontDoor
    @ObservationIgnored private let sign = HomeSign()
    private let folder: ServerFolder
    @ObservationIgnored private var awake: NSObjectProtocol?
    /// Kept only until the first start has used it.
    @ObservationIgnored private var signIn: (name: String, password: String)?

    private static let filmsKey = "filmsFolder"

    static var suggestedFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appending(path: "Churn")
    }

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // CHURN_SERVER_HOME, CHURN_FILMS and CHURN_PORT are for trying a build
        // beside a real one.
        let home = environment["CHURN_SERVER_HOME"].map { URL(filePath: $0) }
        folder = ServerFolder(root: home ?? support.appending(path: "Churn Server"))
        let chosen = environment["CHURN_FILMS"] ?? UserDefaults.standard.string(forKey: Self.filmsKey)
        let films = chosen.map { URL(filePath: $0) } ?? Self.suggestedFolder
        server = HomeServer(
            folder: folder, films: FilmsFolder(chosen: films, spare: folder.noShows),
            pieces: .init(guest: Bundle.main.resourceURL!.appending(path: "Guest")),
            port: environment["CHURN_PORT"].flatMap(UInt16.init) ?? 4000)
        door = FrontDoor(folder: folder, port: server.port)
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

    // MARK: Running

    func setUp(name: String, password: String) async {
        signIn = (name, password)
        await retry()
    }

    /// Again, from wherever it stopped.
    func retry() async {
        if let signIn, !server.isSetUp {
            await server.setUp(name: signIn.name, password: signIn.password)
            guard server.state == .on else { return }
            // Without a key Churn still works; devices then sign in by name.
            for _ in 0..<3 where !door.hasKey {
                try? await door.getKey(name: signIn.name, password: signIn.password, macName: macName)
            }
            self.signIn = nil
            door.open()
            // Said on the last page, and in the menu to turn off.
            try? SMAppService.mainApp.register()
            stayAwake(true)
        } else {
            await start()
        }
    }

    func start() async {
        await server.start()
        stayAwake(server.state == .on)
        guard server.state == .on else { return }
        door.open()
        announce()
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

    /// The screen may sleep; the Mac may not, or films would stop.
    private func stayAwake(_ on: Bool) {
        if on, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
                reason: "Churn is serving films to your other screens")
        } else if !on, let awake {
            ProcessInfo.processInfo.endActivity(awake)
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

    func open() { NSWorkspace.shared.open(here) }

    // MARK: Leaving

    /// Deletes everything but the films, puts the app in the Trash and quits.
    func remove() async {
        try? await SMAppService.mainApp.unregister()
        sign.takeDown()
        door.close()
        try? await server.remove()
        stayAwake(false)
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        _ = try? await NSWorkspace.shared.recycle([Bundle.main.bundleURL])
        NSApp.terminate(nil)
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
        case .off: "Churn is off"
        case .settingUp: "Setting up…"
        case .starting: "Starting…"
        case .updating: "Updating…"
        case .on: "Churn is on"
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
        case .notSupported: "This Mac can’t run Churn"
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
        case .notSupported: "Churn needs a Mac with Apple silicon."
        case .couldNotStart, .stoppedByItself: "Your films and your place in them are safe. Try starting it again."
        case .setupFailed: "Nothing is lost. Check your connection, then try again."
        }
    }
}
