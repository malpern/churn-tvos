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
    }

    public private(set) var state: State = .off
    /// The release running.
    public private(set) var version: String?
    /// The last update failed, and the version before it was put back.
    public private(set) var wentBack = false

    public let port: UInt16
    @ObservationIgnored private let folder: ServerFolder
    @ObservationIgnored private let films: URL
    @ObservationIgnored private let pieces: Pieces
    @ObservationIgnored private var machine: Machine?
    @ObservationIgnored private var relay: Relay?
    @ObservationIgnored private var watcher: FilmsWatcher?

    /// The app's own files for Linux, from inside its signed bundle.
    public struct Pieces: Sendable {
        /// Guest scripts, the installer and `release.json`.
        public var guest: URL
        /// An unused Linux disk to copy from.
        public var systemDisk: URL
        public init(guest: URL, systemDisk: URL) {
            self.guest = guest
            self.systemDisk = systemDisk
        }
        public var release: ServerRelease {
            get throws {
                try JSONDecoder().decode(
                    ServerRelease.self,
                    from: Data(contentsOf: guest.appending(path: "release.json")))
            }
        }
    }

    public init(folder: ServerFolder, films: URL, pieces: Pieces, port: UInt16 = 4000) {
        self.folder = folder
        self.films = films
        self.pieces = pieces
        self.port = port
        version = installedVersion
    }

    /// The release that last worked, kept beside the disks.
    private var installedVersion: String? {
        get { try? String(contentsOf: folder.root.appending(path: "installed"), encoding: .utf8) }
        set {
            try? newValue?.write(
                to: folder.root.appending(path: "installed"), atomically: true, encoding: .utf8)
        }
    }

    public var isSetUp: Bool { installedVersion != nil }

    /// The first start. The sign-in goes to Linux once and is then deleted.
    public func setUp(name: String, password: String) async {
        // The installer reads each answer as the rest of its line.
        func clean(_ text: String) -> Bool {
            !text.isEmpty && !text.contains(where: \.isNewline)
                && text == text.trimmingCharacters(in: .whitespaces)
        }
        guard clean(name), clean(password) else { return state = .problem(.setupFailed) }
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
        guard machine == nil else { return }
        guard let release = try? pieces.release else { return state = .problem(.couldNotStart) }
        let installed = installedVersion
        let isUpdate = installed != nil && installed != release.version
        state = installed == nil ? .settingUp : isUpdate ? .updating : .starting
        do {
            if isUpdate { try DataBackup(folder).save() }
            if try await run(release, hold: false) {
                installedVersion = release.version
                finishStarting(release.version)
                return
            }
            await halt()
            guard isUpdate, let installed else { return state = .problem(.setupFailed) }
            // Back to how it was, running what the restored disk came with.
            try DataBackup(folder).restore()
            state = .starting
            if try await run(release, hold: true) {
                wentBack = true
                finishStarting(installed)
            } else {
                await halt()
                state = .problem(.couldNotStart)
            }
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

    public func stop() async {
        guard machine != nil else { return }
        state = .stopping
        await halt()
        state = .off
    }

    private func finishStarting(_ version: String) {
        self.version = version
        state = .on
        let watcher = FilmsWatcher(folder: films) { [weak self] changed in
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
            guard let self, self.state == .on else { return }
            self.watcher?.stop()
            self.relay?.stop()
            self.machine = nil
            self.state = .problem(.stoppedByItself)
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
        let clock = ContinuousClock(), end = clock.now + limit
        while clock.now < end, !died {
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
        if !files.fileExists(atPath: folder.system.path) {
            // Copied beside and then moved, so a crash can't leave half a disk.
            let fresh = folder.system.appendingPathExtension("new")
            try? files.removeItem(at: fresh)
            try files.copyItem(at: pieces.systemDisk, to: fresh)
            let file = try FileHandle(forWritingTo: fresh)
            try file.truncate(atOffset: 20 << 30)
            try file.close()
            try files.moveItem(at: fresh, to: folder.system)
            try? files.removeItem(at: folder.firmware)
        }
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

    private var jellyfinKey: String? {
        try? String(contentsOf: folder.fromGuest.appending(path: "films-key"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
