import Foundation
import Testing
@testable import ChurnServerKit

struct HomeInApplicationsTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "home-\(UUID().uuidString)")
    private var shared: URL { root.appending(path: "everyone") }
    private var own: URL { root.appending(path: "own") }
    private var home: HomeInApplications { HomeInApplications(shared: shared, own: own) }

    @discardableResult
    private func app(at url: URL, id: String = "a.churn", build: Int = 1) throws -> URL {
        let contents = url.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": id, "CFBundleVersion": "\(build)"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        return url
    }

    @Test func oneInApplicationsStays() {
        #expect(home.plan(for: URL(filePath: "/Applications/Churn.app")) == .settled)
        #expect(home.plan(for: URL(filePath: "/Volumes/Disk/Applications/Video/Churn.app")) == .settled)
    }

    @Test func aDownloadGoesToApplications() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let place = shared.appending(path: "Churn.app")
        #expect(home.plan(for: URL(filePath: "/Volumes/Churn/Churn.app")) == .copy(to: place))
        #expect(home.plan(for: URL(filePath: "/private/var/folders/x/AppTranslocation/Y/d/Churn.app")) == .copy(to: place))
    }

    @Test func withoutPermissionItGoesInTheirOwn() {
        #expect(home.plan(for: URL(filePath: "/Volumes/Churn/Churn.app")) == .copy(to: own.appending(path: "Churn.app")))
    }

    @Test func onlyAnOlderChurnIsReplaced() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let place = try app(at: shared.appending(path: "Churn.app"), build: 5)
        #expect(home.plan(for: try app(at: root.appending(path: "new/Churn.app"), build: 6)) == .copy(to: place))
        #expect(home.plan(for: try app(at: root.appending(path: "old/Churn.app"), build: 4)) == .open(place))
        #expect(home.plan(for: try app(at: root.appending(path: "other/Churn.app"), id: "b.other", build: 9)) == .settled)
    }

    @Test func theCopyIsWholeAndLosesItsDownloadMark() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let from = try app(at: root.appending(path: "new/Churn.app"), build: 6)
        let place = try app(at: shared.appending(path: "Churn.app"), build: 5)
        let plist = from.appending(path: "Contents/Info.plist").path
        #expect(setxattr(plist, "com.apple.quarantine", "x", 1, 0, 0) == 0)
        try HomeInApplications.copy(from, to: place) { _ in true }
        #expect(HomeInApplications.build(place)?.number == 6)
        #expect(getxattr(place.appending(path: "Contents/Info.plist").path, "com.apple.quarantine", nil, 0, 0, 0) == -1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: shared.path) == ["Churn.app"])
    }

    @Test func aDamagedCopyIsNeverPutInPlace() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let from = try app(at: root.appending(path: "new/Churn.app"), build: 6)
        let place = try app(at: shared.appending(path: "Churn.app"), build: 5)
        #expect(throws: (any Error).self) { try HomeInApplications.copy(from, to: place) { _ in false } }
        #expect(HomeInApplications.build(place)?.number == 5)
        #expect(try FileManager.default.contentsOfDirectory(atPath: shared.path) == ["Churn.app"])
    }
}
