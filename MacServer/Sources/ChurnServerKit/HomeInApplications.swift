import Foundation
import Security

/// Getting the app into Applications when it's opened from the disk image or
/// Downloads, where it can't update itself or reliably open at login.
public struct HomeInApplications: Sendable {
    public enum Plan: Equatable, Sendable {
        /// Already where it belongs.
        case settled
        /// This version, or a newer one, is there already.
        case open(URL)
        case copy(to: URL)
    }

    let shared: URL
    let own: URL

    public init(shared: URL = URL(filePath: "/Applications"), own: URL = .homeDirectory.appending(path: "Applications")) {
        self.shared = shared
        self.own = own
    }

    /// - Parameter build: a bundle's identifier and build number.
    public func plan(for app: URL, build: (URL) -> (id: String, number: Int)? = Self.build) -> Plan {
        let folders = app.deletingLastPathComponent().pathComponents
        // Any Applications folder will do: another disk's, or one inside it.
        guard !folders.contains("Applications") || folders.contains("AppTranslocation") else { return .settled }
        // Someone who may not add apps for everyone has a folder of their own.
        let folder = FileManager.default.isWritableFile(atPath: shared.path) ? shared : own
        let place = folder.appending(path: "Churn.app")
        guard FileManager.default.fileExists(atPath: place.path) else { return .copy(to: place) }
        guard let mine = build(app) else { return .settled }
        // Something else by that name isn't ours to replace.
        guard let there = build(place), there.id == mine.id else { return .settled }
        return there.number >= mine.number ? .open(place) : .copy(to: place)
    }

    public static func build(_ app: URL) -> (id: String, number: Int)? {
        let plist = app.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String else { return nil }
        return (id, (info["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0)
    }

    /// Copies beside the final place first, so a copy cut short is never
    /// what's found there.
    public static func copy(_ app: URL, to place: URL, isGenuine: (URL) -> Bool = matchesThisApp) throws {
        let files = FileManager.default
        try files.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = place.deletingLastPathComponent().appending(path: ".Churn-\(UUID().uuidString).app")
        defer { try? files.removeItem(at: partial) }
        try files.copyItem(at: app, to: partial)
        guard isGenuine(partial) else { throw CocoaError(.fileReadCorruptFile) }
        // macOS checked this app and the person agreed to open it. Left on, the
        // mark makes macOS run the copy from a hidden folder too.
        removeDownloadMark(partial)
        if files.fileExists(atPath: place.path) {
            _ = try files.replaceItemAt(place, withItemAt: partial)
        } else {
            try files.moveItem(at: partial, to: place)
        }
    }

    /// The copy is whole, and signed by whoever signed the app that's running.
    public static func matchesThisApp(_ copy: URL) -> Bool {
        var me: SecCode?, mine: SecStaticCode?, rule: SecRequirement?, code: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCreateWithPath(copy as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, strict, rule) == errSecSuccess
    }

    static func removeDownloadMark(_ app: URL) {
        let mark = "com.apple.quarantine"
        removexattr(app.path, mark, XATTR_NOFOLLOW)
        guard let inside = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil) else { return }
        for case let file as URL in inside { removexattr(file.path, mark, XATTR_NOFOLLOW) }
    }
}
