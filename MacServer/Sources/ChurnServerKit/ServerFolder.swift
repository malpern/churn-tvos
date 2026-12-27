import Foundation

/// Where the server lives on this Mac. Everything but the films is in here, so
/// removing Churn means deleting this one folder.
public struct ServerFolder: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// Linux itself. Replaceable: nothing worth keeping is on it.
    public var system: URL { root.appending(path: "system.img") }
    /// Databases, sign-ins and settings. The disk that matters.
    public var data: URL { root.appending(path: "data.img") }
    /// `data` as it was before the last update.
    public var dataBefore: URL { root.appending(path: "data-before-update.img") }
    public var firmware: URL { root.appending(path: "firmware") }
    /// Linux's network identity, which has to stay the same.
    public var networkAddress: URL { root.appending(path: "network-address") }
    /// The release that last worked.
    public var installed: URL { root.appending(path: "installed") }
    public var seed: URL { root.appending(path: "seed.iso") }
    /// What the app tells Linux. Linux can only read it.
    public var toGuest: URL { root.appending(path: "to-guest") }
    /// What Linux tells the app.
    public var fromGuest: URL { root.appending(path: "from-guest") }
    public var status: URL { fromGuest.appending(path: "status.json") }
    /// Stands in for shows when the person's folder has none.
    public var noShows: URL { root.appending(path: "no-shows") }
    public var answers: URL { toGuest.appending(path: "answers") }

    /// Makes the folders, readable by this Mac user only: the answers hold a
    /// password until the first start has used them.
    public func create() throws {
        for folder in [root, toGuest, fromGuest, noShows] {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
    }

    /// Time Machine skips Linux itself, which Churn makes again when it's
    /// missing. The data is still backed up.
    public func keepSystemOutOfBackups() {
        var (system, values) = (system, URLResourceValues())
        values.isExcludedFromBackup = true
        try? system.setResourceValues(values)
    }

    /// An empty disk that takes no space until something is written.
    public static func makeDisk(at url: URL, gigabytes: Int) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        guard FileManager.default.createFile(
            atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(gigabytes) << 30)
    }
}

/// Which pieces belong together. It ships inside the signed app, so the app's
/// signature vouches for everything Linux is told to run.
public struct ServerRelease: Codable, Equatable, Sendable {
    /// Shown to people and compared to decide whether to update.
    public var version: String
    /// The dashboard image with its digest, so a changed image can't slip in.
    public var dashboardImage: String
    /// Linux itself, for the first start.
    public var linux: LinuxDisk
    /// Where phones and TVs get Churn's app: TestFlight, for now.
    public var appLink: String?

    public init(version: String, dashboardImage: String, linux: LinuxDisk) {
        self.version = version
        self.dashboardImage = dashboardImage
        self.linux = linux
    }
}

/// What Linux last said about itself.
public struct GuestStatus: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable {
        case starting, installing, updating, ready, failed
    }
    public var stage: Stage
    /// The release running, once there is one.
    public var version: String?
    /// Plain words for the log, never shown as they are.
    public var detail: String?
    /// Ties the status to one start, so an old file isn't believed.
    public var boot: String

    public static func read(_ url: URL, boot: String) -> GuestStatus? {
        guard let data = try? Data(contentsOf: url),
              let status = try? JSONDecoder().decode(GuestStatus.self, from: data),
              status.boot == boot
        else { return nil }
        return status
    }
}

/// Going back when an update fails.
public struct DataBackup: Sendable {
    let folder: ServerFolder
    public init(_ folder: ServerFolder) { self.folder = folder }

    /// There while an update is under way.
    private var marker: URL { folder.root.appending(path: "updating") }

    /// Before an update: saves the data and notes that an update has begun.
    public func begin() throws {
        try save()
        try Data().write(to: marker)
    }

    /// Everything is back as it was.
    public func finish() { try? FileManager.default.removeItem(at: marker) }

    /// `version` works. The mark goes before the version is written down, so a
    /// power cut in between repeats the update, with a fresh copy, rather than
    /// undoing one that's down as done.
    public func finish(with version: String) {
        finish()
        try? version.write(to: folder.installed, atomically: true, encoding: .utf8)
    }

    /// An update that was cut off, by a power cut say, may have left the data
    /// half changed. Puts the copy back before anything can save over it.
    public func recover() throws {
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        // Without the copy, what's there is all there is.
        if exists { try restore() }
        finish()
    }

    /// Copies the data disk. Instant and free on APFS, which shares the blocks
    /// until one side changes. The machine must be off.
    func save() throws {
        let fresh = folder.dataBefore.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: fresh)
        try FileManager.default.copyItem(at: folder.data, to: fresh)
        // Swapped in one step, so a crash can't leave half a backup.
        _ = try FileManager.default.replaceItemAt(folder.dataBefore, withItemAt: fresh)
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: folder.dataBefore.path) }

    /// Puts the saved disk back. The saved copy stays until the next update.
    public func restore() throws {
        let fresh = folder.data.appendingPathExtension("new")
        try? FileManager.default.removeItem(at: fresh)
        try FileManager.default.copyItem(at: folder.dataBefore, to: fresh)
        _ = try FileManager.default.replaceItemAt(folder.data, withItemAt: fresh)
    }
}
