import Foundation
import Testing
@testable import ChurnServerKit

struct LeftoversTests {
    private func library() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "leftovers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func put(_ path: String, in library: URL) throws -> URL {
        let file = library.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: file)
        return file
    }

    @Test func onlyThisAppsFilesGo() throws {
        let library = try library()
        defer { try? FileManager.default.removeItem(at: library) }
        let mine = try [put("Caches/a.b.churn/Home/me.json", in: library), put("Application Support/Churn/Offline-mac/list", in: library)]
        let others = try [put("Caches/a.b.churn2/x", in: library), put("Caches/Home/x", in: library), put("Application Support/Other/x", in: library)]
        Leftovers(library: library, bundleID: "a.b.churn").remove()
        for file in mine { #expect(!FileManager.default.fileExists(atPath: file.path)) }
        for file in others { #expect(FileManager.default.fileExists(atPath: file.path)) }
        #expect(!FileManager.default.fileExists(atPath: library.appending(path: "Application Support/Churn").path))
    }

    @Test func onlyEmptyFilmFoldersThatChurnMadeGo() throws {
        let library = try library()
        defer { try? FileManager.default.removeItem(at: library) }
        let empty = library.appending(path: "Empty"), used = library.appending(path: "Used")
        try FilmsFolder.prepare(empty)
        try FilmsFolder.prepare(used)
        let film = try put("Used/Movies/film.mkv", in: library)
        #expect(!FilmsFolder.removeIfEmpty(empty, madeByChurn: false))
        #expect(FilmsFolder.removeIfEmpty(empty, madeByChurn: true))
        #expect(!FileManager.default.fileExists(atPath: empty.path))
        #expect(!FilmsFolder.removeIfEmpty(used, madeByChurn: true))
        #expect(FileManager.default.fileExists(atPath: film.path))
    }

    @Test func somethingElseInChurnsFolderStays() throws {
        let library = try library()
        defer { try? FileManager.default.removeItem(at: library) }
        let kept = try put("Application Support/Churn/notes.txt", in: library)
        Leftovers(library: library, bundleID: "a.b.churn").remove()
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func noNameDeletesNothing() throws {
        let library = try library()
        defer { try? FileManager.default.removeItem(at: library) }
        let other = try put("Caches/x", in: library)
        Leftovers(library: library, bundleID: "").remove()
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @Test func anEmptyDiskTakesNoSpace() throws {
        let root = try library()
        defer { try? FileManager.default.removeItem(at: root) }
        try ServerFolder.makeDisk(at: root.appending(path: "data.img"), gigabytes: 8)
        try Data(count: 200_000).write(to: root.appending(path: "real"))
        let used = ServerFolder(root: root).spaceUsed()
        #expect(used >= 200_000 && used < 10_000_000)
    }
}
