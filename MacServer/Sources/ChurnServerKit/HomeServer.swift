import Foundation
import Observation
@preconcurrency import Virtualization

/// Churn's server on this Mac, from first setup to everyday running.
///
/// It decides the order of things: set up, start, wait until Churn answers,
/// update with a way back, stop cleanly. The windows only show `state`.
@MainActor @Observable
public final class HomeServer {
    public enum State: Equatable, Sendable {
        case off
        /// The first start, which downloads the server's pieces.
        case settingUp
        case starting
        case updating
        case on
        case stopping
        case problem(Problem)
    }

    public enum Problem: String, Equatable, Sendable {
        case notSupported, couldNotStart, setupFailed, portTaken, stoppedByItself
        case offline, notGenuine
    }

    public private(set) var state: State = .off
    /// The release running.
    public private(set) var version: String?
    /// The last update failed, and the version before it was put back.
    public private(set) var wentBack = false
    /// How far the first setup is, 0 to 1. Measured, not guessed: bytes
    /// downloaded, then how much of the Linux disk has been filled.
    public private(set) var progress = 0.0

    public let port: UInt16
    @ObservationIgnored private let folder: ServerFolder
    @ObservationIgnored public private(set) var films: FilmsFolder
    @ObservationIgnored private let pieces: Pieces
    @ObservationIgnored private var machine: Machine?
    @ObservationIgnored private var relay: Relay?
    @ObservationIgnored private var watcher: FilmsWatcher?

    /// The app's own files for Linux, from inside its signed bundle.
    public struct Pieces: Sendable {
        /// Guest scripts, the installer and `release.json`.
        public var guest: URL
        public init(guest: URL) { self.guest = guest }
        public var release: ServerRelease {
            get throws {
                try JSONDecoder().decode(
                    ServerRelease.self,
                    from: Data(contentsOf: guest.appending(path: "release.json")))
            }
        }
    }

    public init(folder: ServerFolder, films: FilmsFolder, pieces: Pieces, port: UInt16 = 4000) {
        self.folder = folder
        self.films = films
        self.pieces = pieces
        self.port = port
        version = installedVersion
    }

    private var installedVersion: String? {
        try? String(contentsOf: folder.installed, encoding: .utf8)
    }

    /// The disk has the answer. Reading `version` and `state` as well lets a
    /// window that shows it follow along.
    public var isSetUp: Bool {
        _ = (version, state)
        return installedVersion != nil
    }

    /// Before anything has started, the person can still choose another folder.
    public func use(_ films: FilmsFolder) {
        guard machine == nil else { return }
        self.films = films
    }

    /// False in a virtual Mac, which can't run another machine inside it.
    public var canShare: Bool {
        #if DEBUG
        if standIn != nil { return true }
        #endif
        return Machine.isSupported
    }

    /// Starts fetching Linux while the person is still answering questions.
    public func getReady() {
        guard !isGone, canShare, fetching == nil, let release = try? pieces.release else { return }
        fetching = Task { [weak self, folder, clearing] in
            await clearing?.value
            try folder.create()
            try await release.linux.fetch(to: folder.system) { part in
                Task { @MainActor in
                    if let self, self.fetching != nil { self.reached(part * Self.linuxShare) }
                }
            }
        }
    }
    @ObservationIgnored private var fetching: Task<Void, Error>?
    @ObservationIgnored private var clearing: Task<Void, Never>?

    /// They'd rather watch from another computer: stops the download and leaves
    /// nothing behind. Only before setting up has begun.
    public func neverMind() {
        guard let fetching, !isSetUp, machine == nil, state == .off else { return }
        fetching.cancel()
        self.fetching = nil
        progress = 0
        clearing = Task { [folder] in
            _ = try? await fetching.value
            try? FileManager.default.removeItem(at: folder.root)
        }
    }
    /// Linux's part of the wait; the rest is what Linux downloads itself.
    private static let linuxShare = 0.2

    private func reached(_ part: Double) { progress = max(progress, min(1, part)) }

    /// A finished setup fills the Linux disk with about 3 GB, in bursts. In
    /// between, the usual pace keeps the picture moving, ever more slowly.
    private func measureSetup(from start: Int, after waited: Duration) {
        let now = (try? folder.system.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?
            .totalFileAllocatedSize ?? start
        let filled = min(0.97, Double(now - start) / 3.0e9)
        reached(Self.linuxShare + max(filled, Self.usual(after: waited)) * (1 - Self.linuxShare))
    }

    /// How far a setup usually is by now: two thirds after three minutes, and
    /// never quite done.
    static func usual(after waited: Duration) -> Double {
        0.9 * (1 - exp(-(waited / .seconds(140))))
    }

    /// The start under way, which anyone else asking joins: two at once would
    /// run two Linuxes on the same disks.
    @ObservationIgnored private var underWay: Task<Void, Never>?

    /// A name the server takes, from what this Mac calls the person: letters,
    /// digits, spaces and a few marks. Nil if nothing is left of it.
    public nonisolated static func usableName(_ name: String) -> String? {
        let marks = CharacterSet(charactersIn: "-'._@+ ")
        let kept = name.replacingOccurrences(of: "\u{2019}", with: "'").unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) || marks.contains($0) }
        let usable = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        return usable.isEmpty ? nil : String(usable.prefix(32))
    }

    /// The first start. The sign-in goes to Linux once and is then deleted.
    public func setUp(name: String, password: String) async {
        // Linux may not have read the first one's answers yet.
        if let underWay { return await underWay.value }
        guard !isGone, machine == nil, relay == nil else { return }
        // The installer reads each answer as the rest of its line.
        func clean(_ text: String) -> Bool {
            !text.isEmpty && !text.contains(where: \.isNewline)
                && text == text.trimmingCharacters(in: .whitespaces)
        }
        guard clean(name), clean(password) else { return state = .problem(.setupFailed) }
        guard canShare else { return state = .problem(.notSupported) }
        do {
            try folder.create()
            let lines = "JELLYFIN_ADMIN_USER=\(name)\nJELLYFIN_ADMIN_PASSWORD=\(password)\n"
            FileManager.default.createFile(
                atPath: folder.answers.path, contents: Data(lines.utf8),
                attributes: [.posixPermissions: 0o600])
        } catch {
            state = .problem(.setupFailed)
            return
        }
        await start()
        try? FileManager.default.removeItem(at: folder.answers)
    }

    public func start() async {
        if let underWay { return await underWay.value }
        guard !isGone, machine == nil, relay == nil else { return }
        let start = Task { await startNow() }
        underWay = start
        await start.value
        underWay = nil
    }

    private func startNow() async {
        #if DEBUG
        if let standIn { return await start(standIn: standIn) }
        #endif
        // Before downloading anything.
        guard canShare else { return state = .problem(.notSupported) }
        guard let release = try? pieces.release else { return state = .problem(.couldNotStart) }
        let backup = DataBackup(folder)
        let installed = installedVersion
        let isUpdate = installed != nil && installed != release.version
        state = installed == nil ? .settingUp : isUpdate ? .updating : .starting
        do {
            if !FileManager.default.fileExists(atPath: folder.system.path) {
                // A new Linux needs new firmware settings too.
                try? FileManager.default.removeItem(at: folder.firmware)
                getReady()
            }
            defer { fetching = nil }
            try await fetching?.value
            folder.keepSystemOutOfBackups()
            try backup.recover()
            if isUpdate { try backup.begin() }
            if try await run(release, hold: false) {
                backup.finish(with: release.version)
                finishStarting(release.version)
                return
            }
            await halt()
            guard isUpdate, let installed else { return state = .problem(.setupFailed) }
            // Back to how it was, running what the restored disk came with.
            try backup.restore()
            backup.finish()
            state = .starting
            if try await run(release, hold: true) {
                wentBack = true
                finishStarting(installed)
            } else {
                await halt()
                state = .problem(.couldNotStart)
            }
        } catch let error as LinuxDisk.Failure {
            state = .problem(error == .offline ? .offline : .notGenuine)
        } catch Machine.Failure.notSupported {
            await halt()
            state = .problem(.notSupported)
        } catch let error as POSIXError where error.code == .EADDRINUSE {
            await halt()
            state = .problem(.portTaken)
        } catch {
            await halt()
            state = .problem(.couldNotStart)
        }
    }

    /// The app is being uninstalled: nothing may make the folder again.
    @ObservationIgnored private var isGone = false

    /// Deletes the server and everything it kept. Never the films. `forGood`
    /// when the app goes too: a button pressed just before, whose turn comes
    /// just after, would otherwise bring the server back.
    public func remove(forGood: Bool = false) async throws {
        isGone = forGood
        do { try await removeNow() } catch {
            isGone = false
            throw error
        }
    }

    private func removeNow() async throws {
        fetching?.cancel()
        // Still downloading: the start ends by itself, and mustn't write here afterwards.
        if machine == nil { await underWay?.value }
        await stop()
        // Not there if sharing was never set up.
        if FileManager.default.fileExists(atPath: folder.root.path) {
            try FileManager.default.removeItem(at: folder.root)
        }
        state = .off
        version = nil
        progress = 0
    }

    public func stop() async {
        guard machine != nil || relay != nil else { return }
        state = .stopping
        await halt()
        state = .off
    }

    private func finishStarting(_ version: String) {
        self.version = version
        progress = 1
        state = .on
        let watcher = FilmsWatcher(folders: [films.movies, films.shows]) { [weak self] changed in
            Task { @MainActor in await self?.tellAboutFilms(changed) }
        }
        watcher.start()
        self.watcher = watcher
    }

    private func halt() async {
        watcher?.stop()
        watcher = nil
        relay?.stop()
        relay = nil
        guard let machine else { return }
        machine.expectStop(true)
        do { try await machine.stop() } catch { await machine.cutPower() }
        self.machine = nil
    }

    /// Lets go of everything, so that Try Again can start from the beginning.
    func stoppedByItself() {
        guard state == .on else { return }
        watcher?.stop()
        watcher = nil
        relay?.stop()
        relay = nil
        machine = nil
        state = .problem(.stoppedByItself)
    }

    /// Starts Linux and waits for its word. True once Churn answers.
    private func run(_ release: ServerRelease, hold: Bool) async throws -> Bool {
        let boot = UUID().uuidString
        try prepare(release, boot: boot, hold: hold)
        let machine = Machine(folder: folder, films: films, shape: .fitting(
            processors: ProcessInfo.processInfo.processorCount,
            memoryGigabytes: Int(ProcessInfo.processInfo.physicalMemory >> 30)))
        var died = false
        machine.onUnexpectedStop = { [weak self] _ in
            died = true
            self?.stoppedByItself()
        }
        self.machine = machine
        try await machine.start()

        let relay = Relay { [weak machine] in
            guard let machine else { throw Machine.Failure.notRunning }
            return try await machine.connect(toPort: 4000)
        }
        try relay.start(port: port)
        self.relay = relay

        // A first setup downloads about a gigabyte, so it gets as long as it
        // keeps going; anything else that takes this long is stuck.
        let limit: Duration = installedVersion == nil ? .seconds(3600) : .seconds(900)
        let clock = ContinuousClock(), began = clock.now, end = began + limit
        let empty = (try? folder.system.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?
            .totalFileAllocatedSize ?? 0
        while clock.now < end, !died {
            if state == .settingUp { measureSetup(from: empty, after: clock.now - began) }
            switch GuestStatus.read(folder.status, boot: boot)?.stage {
            case .ready: return true
            case .failed: return false
            default: try await Task.sleep(for: .milliseconds(250))
            }
        }
        return false
    }

    /// Lays out the disks and everything Linux will read.
    private func prepare(_ release: ServerRelease, boot: String, hold: Bool) throws {
        try folder.create()
        let files = FileManager.default
        try ServerFolder.makeDisk(at: folder.data, gigabytes: 64)
        for name in ["first-start.sh", "start.sh", "churn", "docker.asc"] {
            let target = folder.toGuest.appending(path: name)
            try? files.removeItem(at: target)
            try files.copyItem(at: pieces.guest.appending(path: name), to: target)
        }
        func tell(_ name: String, _ text: String) throws {
            try text.write(to: folder.toGuest.appending(path: name), atomically: true, encoding: .utf8)
        }
        try tell("boot", boot)
        try tell("version", release.version)
        try tell("dashboard-image", release.dashboardImage)
        try tell("app-link", release.appLink ?? "")
        let holdFile = folder.toGuest.appending(path: "hold")
        try? files.removeItem(at: holdFile)
        if hold { try tell("hold", "") }
        if !files.fileExists(atPath: folder.seed.path) { try makeSeed() }
    }

    /// The little disk that tells a new Linux what to do on its first start.
    private func makeSeed() throws {
        let source = folder.root.appending(path: "seed")
        try? FileManager.default.removeItem(at: source)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: source) }
        try FileManager.default.copyItem(
            at: pieces.guest.appending(path: "user-data"), to: source.appending(path: "user-data"))
        try "instance-id: churn-1\nlocal-hostname: churn\n".write(
            to: source.appending(path: "meta-data"), atomically: true, encoding: .utf8)
        let make = Process()
        make.executableURL = URL(filePath: "/usr/bin/hdiutil")
        make.arguments = ["makehybrid", "-quiet", "-iso", "-joliet", "-default-volume-name", "cidata",
                          "-o", folder.seed.path, source.path]
        try make.run()
        make.waitUntilExit()
        guard make.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Linux can't see the Mac adding a film, so the app says so.
    private func tellAboutFilms(_ changed: [URL]) async {
        guard let machine, state == .on else { return }
        await FilmsMessage(films: films, changed: changed).send(
            key: jellyfinKey) { @Sendable in try await machine.connect(toPort: 8096) }
    }

    #if DEBUG
    /// For looking at the windows without a server.
    public func pretend(_ state: State, progress: Double) {
        (self.state, self.progress) = (state, progress)
    }

    /// "host:port" of a Churn already running somewhere else, used in place of
    /// Linux. For a Mac that can't run Linux: a test Mac that is itself one.
    @ObservationIgnored public var standIn: String?

    private func start(standIn: String) async {
        let parts = standIn.split(separator: ":").map(String.init)
        guard parts.count == 2, let far = UInt16(parts[1]) else { return state = .problem(.couldNotStart) }
        let first = !isSetUp
        state = first ? .settingUp : .starting
        for step in 0..<(first ? 40 : 4) {
            reached(Double(step) / 40)
            try? await Task.sleep(for: .milliseconds(500))
        }
        do {
            try folder.create()
            let relay = Relay { try await SocketLine.dial(parts[0], far) }
            try relay.start(port: port)
            self.relay = relay
            try "stand-in".write(to: folder.installed, atomically: true, encoding: .utf8)
            finishStarting("stand-in")
        } catch let error as POSIXError where error.code == .EADDRINUSE {
            state = .problem(.portTaken)
        } catch { state = .problem(.couldNotStart) }
    }
    #endif

    private var jellyfinKey: String? {
        try? String(contentsOf: folder.fromGuest.appending(path: "films-key"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
