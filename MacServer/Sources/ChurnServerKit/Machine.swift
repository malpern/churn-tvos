import Foundation
@preconcurrency import Virtualization

/// The small Linux machine, run by macOS's own Virtualization framework.
///
/// It sees the films folder and the two small message folders, and nothing
/// else on the Mac. Nothing on the network can reach it directly for Churn:
/// `Relay` carries Churn's own port and no other.
@MainActor
public final class Machine: NSObject, VZVirtualMachineDelegate {
    public struct Shape: Sendable {
        public var processors: Int
        public var memoryGigabytes: Int
        public init(processors: Int, memoryGigabytes: Int) {
            self.processors = processors
            self.memoryGigabytes = memoryGigabytes
        }

        /// Half the Mac's processors up to 4, and an eighth of its memory
        /// between 2 and 4 GB. The trial used 1.3 GB.
        public static func fitting(processors: Int, memoryGigabytes: Int) -> Shape {
            Shape(processors: min(4, max(2, processors / 2)),
                  memoryGigabytes: min(4, max(2, memoryGigabytes / 8)))
        }
    }

    public enum Failure: Error, Equatable { case notSupported, notRunning, didNotStop }

    private let folder: ServerFolder
    private let films: FilmsFolder
    private let shape: Shape
    private var machine: VZVirtualMachine?
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    /// Called when Linux goes off without being asked.
    public var onUnexpectedStop: ((Error?) -> Void)?

    public init(folder: ServerFolder, films: FilmsFolder, shape: Shape) {
        self.folder = folder
        self.films = films
        self.shape = shape
    }

    public var isRunning: Bool { machine?.state == .running }

    static var isSupported: Bool { VZVirtualMachine.isSupported }

    public func start() async throws {
        guard Self.isSupported else { throw Failure.notSupported }
        let configuration = try makeConfiguration()
        try configuration.validate()
        let machine = VZVirtualMachine(configuration: configuration)
        machine.delegate = self
        self.machine = machine
        try await machine.start()
    }

    /// Presses the power button, so Linux writes everything out and goes off.
    public func stop(within limit: Duration = .seconds(30)) async throws {
        guard let machine, machine.state == .running else { return }
        try machine.requestStop()
        let clock = ContinuousClock(), end = clock.now + limit
        while machine.state != .stopped {
            if clock.now > end { throw Failure.didNotStop }
            try await Task.sleep(for: .milliseconds(100))
        }
        self.machine = nil
    }

    /// Pulls the plug. The databases survive it, but `stop` comes first.
    public func cutPower() async {
        guard let machine, machine.canStop else { return }
        self.machine = nil
        try? await machine.stop()
    }

    /// A line to one of Linux's private ports.
    public func connect(toPort port: UInt32) async throws -> GuestLine {
        guard let device = machine?.socketDevices.first as? VZVirtioSocketDevice else {
            throw Failure.notRunning
        }
        return GuestLine(try await device.connect(toPort: port))
    }

    // The framework calls these on the queue the machine was made on: main.
    public nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        nonisolated(unsafe) let virtualMachine = virtualMachine
        MainActor.assumeIsolated { ended(virtualMachine, nil) }
    }

    public nonisolated func virtualMachine(
        _ virtualMachine: VZVirtualMachine, didStopWithError error: any Error
    ) {
        nonisolated(unsafe) let virtualMachine = virtualMachine
        MainActor.assumeIsolated { ended(virtualMachine, error) }
    }

    public private(set) var isStopping = false
    /// Set around `stop`, so an asked-for stop isn't reported as a crash.
    public func expectStop(_ expected: Bool) { isStopping = expected }

    private func ended(_ which: VZVirtualMachine, _ error: Error?) {
        guard which === machine, !isStopping else { return }
        machine = nil
        onUnexpectedStop?(error)
    }

    /// The same address at every start. Linux sets up its network for the first
    /// one it sees, so with a new one it would have no internet at all.
    nonisolated static func networkAddress(keptAt file: URL) throws -> VZMACAddress {
        if let kept = try? String(contentsOf: file, encoding: .utf8), let address = VZMACAddress(string: kept) {
            return address
        }
        let address = VZMACAddress.randomLocallyAdministered()
        try address.string.write(to: file, atomically: true, encoding: .utf8)
        return address
    }

    private func makeConfiguration() throws -> VZVirtualMachineConfiguration {
        let c = VZVirtualMachineConfiguration()
        c.platform = VZGenericPlatformConfiguration()
        c.cpuCount = shape.processors
        c.memorySize = UInt64(shape.memoryGigabytes) << 30

        let boot = VZEFIBootLoader()
        boot.variableStore = FileManager.default.fileExists(atPath: folder.firmware.path)
            ? VZEFIVariableStore(url: folder.firmware)
            : try VZEFIVariableStore(creatingVariableStoreAt: folder.firmware)
        c.bootLoader = boot

        // `.full` waits until the Mac's own disk has the data, so a power cut
        // can't lose what a database was told is saved.
        func disk(_ url: URL, readOnly: Bool = false) throws -> VZStorageDeviceConfiguration {
            VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
                url: url, readOnly: readOnly, cachingMode: .cached, synchronizationMode: .full))
        }
        c.storageDevices = [
            try disk(folder.system), try disk(folder.data), try disk(folder.seed, readOnly: true),
        ]

        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        network.macAddress = try Self.networkAddress(keptAt: folder.networkAddress)
        c.networkDevices = [network]

        func share(_ tag: String, _ url: URL, readOnly: Bool) -> VZDirectorySharingDeviceConfiguration {
            let device = VZVirtioFileSystemDeviceConfiguration(tag: tag)
            device.share = VZSingleDirectoryShare(
                directory: VZSharedDirectory(url: url, readOnly: readOnly))
            return device
        }
        // Linux sees them side by side wherever they are on the Mac.
        let filmsShare = VZVirtioFileSystemDeviceConfiguration(tag: "films")
        filmsShare.share = VZMultipleDirectoryShare(directories: [
            "movies": VZSharedDirectory(url: films.movies, readOnly: false),
            "tv": VZSharedDirectory(url: films.shows, readOnly: false),
        ])
        c.directorySharingDevices = [
            filmsShare,
            share("to-guest", folder.toGuest, readOnly: true),
            share("from-guest", folder.fromGuest, readOnly: false),
        ]
        c.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        c.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        c.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        // Linux's own messages, for finding out why something went wrong.
        let console = VZVirtioConsoleDeviceSerialPortConfiguration()
        console.attachment = try VZFileSerialPortAttachment(
            url: folder.root.appending(path: "linux.log"), append: false)
        c.serialPorts = [console]
        return c
    }
}

/// One private connection into Linux.
public final class GuestLine: Line, @unchecked Sendable {
    private let connection: VZVirtioSocketConnection
    init(_ connection: VZVirtioSocketConnection) { self.connection = connection }
    public var descriptor: Int32 { connection.fileDescriptor }
    public func close() { connection.close() }
}
