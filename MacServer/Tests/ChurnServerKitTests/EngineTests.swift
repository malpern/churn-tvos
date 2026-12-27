import Foundation
import Testing
@testable import ChurnServerKit

/// A folder of its own for each test, gone afterwards.
final class Scratch {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "churn-server-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

@Suite struct FolderTests {
    @Test func foldersAreForThisUserOnly() throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url.appending(path: "server"))
        try folder.create()
        let mode = try FileManager.default.attributesOfItem(atPath: folder.toGuest.path)[.posixPermissions]
        #expect(mode as? Int == 0o700)
    }

    @Test func aNewDiskTakesNoSpaceAndAnOldOneIsKept() throws {
        let scratch = try Scratch()
        let disk = scratch.url.appending(path: "data.img")
        try ServerFolder.makeDisk(at: disk, gigabytes: 64)
        let values = try disk.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        #expect(values.fileSize == 64 << 30)
        #expect((values.totalFileAllocatedSize ?? .max) < 1 << 20)
        try Data("films".utf8).write(to: disk)
        try ServerFolder.makeDisk(at: disk, gigabytes: 64)
        #expect(try Data(contentsOf: disk) == Data("films".utf8))
    }

    @Test func goingBackBringsTheOldDataAndKeepsTheCopy() throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url)
        let backup = DataBackup(folder)
        try Data("before".utf8).write(to: folder.data)
        try backup.save()
        try Data("broken".utf8).write(to: folder.data)
        try backup.restore()
        #expect(try Data(contentsOf: folder.data) == Data("before".utf8))
        #expect(backup.exists)
    }

    @Test func anUpdateCutOffHalfwayIsUndoneBeforeTheNextOne() throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url)
        let backup = DataBackup(folder)
        try Data("good".utf8).write(to: folder.data)
        try backup.begin()
        try Data("half".utf8).write(to: folder.data)
        // The power goes. The next start:
        try backup.recover()
        #expect(try Data(contentsOf: folder.data) == Data("good".utf8))
        // Finished updates are left alone.
        try backup.begin()
        try Data("new".utf8).write(to: folder.data)
        backup.finish()
        try backup.recover()
        #expect(try Data(contentsOf: folder.data) == Data("new".utf8))
    }

    @Test func aStatusFromAnEarlierStartIsNotBelieved() throws {
        let scratch = try Scratch()
        let file = scratch.url.appending(path: "status.json")
        try Data(#"{"stage":"ready","version":"1","detail":"","boot":"old"}"#.utf8).write(to: file)
        #expect(GuestStatus.read(file, boot: "new") == nil)
        #expect(GuestStatus.read(file, boot: "old")?.stage == .ready)
        try Data(#"{"stage":"rea"#.utf8).write(to: file)
        #expect(GuestStatus.read(file, boot: "old") == nil)
    }
}

@Suite struct ShapeTests {
    @Test func linuxKeepsItsNetworkIdentity() throws {
        let scratch = try Scratch(), file = scratch.url.appending(path: "address")
        let first = try Machine.networkAddress(keptAt: file)
        #expect(try Machine.networkAddress(keptAt: file) == first)
        #expect(try Machine.networkAddress(keptAt: scratch.url.appending(path: "other")) != first)
    }

    @Test(arguments: [(8, 8, 4, 2), (4, 16, 2, 2), (14, 64, 4, 4), (10, 24, 4, 3)])
    func takesAFairShare(cores: Int, memory: Int, wantCores: Int, wantMemory: Int) {
        let shape = Machine.Shape.fitting(processors: cores, memoryGigabytes: memory)
        #expect(shape.processors == wantCores)
        #expect(shape.memoryGigabytes == wantMemory)
    }
}

@Suite struct FilmsFolderTests {
    private func make(_ scratch: Scratch, _ folders: String...) throws -> FilmsFolder {
        let chosen = scratch.url.appending(path: "chosen")
        for name in folders + [""] {
            try FileManager.default.createDirectory(at: chosen.appending(path: name), withIntermediateDirectories: true)
        }
        return FilmsFolder(chosen: chosen, spare: scratch.url.appending(path: "spare"))
    }

    @Test func findsFoldersByTheirUsualNames() throws {
        let films = try make(try Scratch(), "movies", "TV Shows")
        #expect(films.movies.lastPathComponent == "movies")
        #expect(films.shows.lastPathComponent == "TV Shows")
    }

    @Test func aFolderOfLooseFilmsIsTheMovies() throws {
        let films = try make(try Scratch(), "Alien (1979)")
        #expect(films.movies == films.chosen)
        #expect(films.shows.lastPathComponent == "spare")
    }

    @Test func onlyAnEmptyFolderIsArranged() throws {
        let scratch = try Scratch()
        let fresh = scratch.url.appending(path: "Churn"), used = scratch.url.appending(path: "used")
        try FilmsFolder.prepare(fresh)
        #expect(FileManager.default.fileExists(atPath: fresh.appending(path: "TV Shows").path))
        try FileManager.default.createDirectory(at: used.appending(path: "Alien"), withIntermediateDirectories: true)
        try FilmsFolder.prepare(used)
        #expect(try FileManager.default.contentsOfDirectory(atPath: used.path) == ["Alien"])
    }

    @Test func aDroppedFilmGetsAFolderAndNeverReplacesOne() throws {
        let scratch = try Scratch()
        let films = try make(scratch, "Movies")
        let file = scratch.url.appending(path: "Alien (1979).mkv")
        try Data("a".utf8).write(to: file)
        let added = try films.add(file)
        #expect(added.path.hasSuffix("Movies/Alien (1979)/Alien (1979).mkv"))
        try Data("b".utf8).write(to: file)
        try films.add(file)
        #expect(try Data(contentsOf: added) == Data("a".utf8))
        #expect(try films.add(added) == added)
    }

    @Test func linuxIsToldItsOwnNamesForWhatChanged() throws {
        let films = try make(try Scratch(), "Movies", "TV Shows")
        let message = FilmsMessage(films: films, changed: [
            films.movies.appending(path: "Metropolis (1927)/a.mkv"), films.movies.appending(path: "Metropolis (1927)/a.mkv"),
            films.movies.appending(path: ".DS_Store"), films.chosen.appending(path: "notes.txt"),
            URL(filePath: "/elsewhere/x.mkv"), films.shows.appending(path: "Show"),
        ])
        #expect(message.paths == ["/data/media/movies/Metropolis (1927)/a.mkv", "/data/media/tv/Show"])
    }
}

@Suite struct LinuxDiskTests {
    /// A real archive on this Mac's disk, with its true fingerprint.
    private func archive(in scratch: Scratch) throws -> URL {
        let disk = scratch.url.appending(path: "disk.raw")
        try Data("linux".utf8).write(to: disk)
        let tar = Process()
        tar.executableURL = URL(filePath: "/usr/bin/tar")
        tar.arguments = ["-cJf", scratch.url.appending(path: "a.tar.xz").path, "-C", scratch.url.path, "disk.raw"]
        try tar.run()
        tar.waitUntilExit()
        try FileManager.default.removeItem(at: disk)
        return scratch.url.appending(path: "a.tar.xz")
    }

    @Test func theRightFileBecomesTheDisk() async throws {
        let scratch = try Scratch(), file = try archive(in: scratch)
        let target = scratch.url.appending(path: "system.img")
        try await LinuxDisk(from: [file], sha512: LinuxDisk.fingerprint(file)).fetch(to: target) { _ in }
        #expect(try target.resourceValues(forKeys: [.fileSizeKey]).fileSize == 20 << 30)
        #expect(!FileManager.default.fileExists(atPath: scratch.url.appending(path: "getting-linux").path))
    }

    @Test func anyOtherFileIsThrownAway() async throws {
        let scratch = try Scratch(), file = try archive(in: scratch)
        let target = scratch.url.appending(path: "system.img")
        await #expect(throws: LinuxDisk.Failure.notGenuine) {
            try await LinuxDisk(from: [file], sha512: String(repeating: "0", count: 128)).fetch(to: target) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
}

@Suite struct SignInTests {
    @Test(arguments: ["", " spaced", "two\nlines"]) @MainActor
    func aPasswordTheInstallerWouldMisreadIsRefused(password: String) async throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url.appending(path: "server"))
        let server = HomeServer(folder: folder, films: FilmsFolder(chosen: scratch.url, spare: scratch.url),
                                pieces: .init(guest: scratch.url))
        await server.setUp(name: "someone", password: password)
        #expect(server.state == .problem(.setupFailed))
        #expect(!FileManager.default.fileExists(atPath: folder.root.path))
    }
}

/// One end of a pair of connected sockets, standing in for Linux.
final class PairLine: Line, @unchecked Sendable {
    let descriptor: Int32
    init(_ descriptor: Int32) { self.descriptor = descriptor }
    func close() { Darwin.close(descriptor) }
}

@Suite struct RelayTests {
    /// A server that reads until the other side says it's done, then answers
    /// with how much it got and `reply` bytes.
    static func answering(_ reply: Int) -> Relay {
        Relay {
            var pair: [Int32] = [0, 0]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw POSIXError(.EIO) }
            let far = pair[1]
            Thread.detachNewThread {
                var buffer = [UInt8](repeating: 0, count: 65536), got = 0
                while true {
                    let n = read(far, &buffer, buffer.count)
                    guard n > 0 else { break }
                    got += n
                }
                var answer = Data("\(got)\n".utf8) + Data(repeating: 7, count: reply)
                var yes: Int32 = 1
                setsockopt(far, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
                while !answer.isEmpty {
                    let n = answer.withUnsafeBytes { write(far, $0.baseAddress!, $0.count) }
                    guard n > 0 else { break }
                    answer = Data(answer.dropFirst(n))
                }
                Darwin.close(far)
            }
            return PairLine(pair[0])
        }
    }

    static func dial(_ port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return ok == 0 ? fd : -1
    }

    static func talk(_ port: UInt16, sending count: Int) -> Data {
        let fd = dial(port)
        guard fd >= 0 else { return Data() }
        defer { Darwin.close(fd) }
        let out = [UInt8](repeating: 1, count: count)
        var sent = 0
        while sent < count {
            let n = out.withUnsafeBytes { write(fd, $0.baseAddress! + sent, count - sent) }
            guard n > 0 else { break }
            sent += n
        }
        shutdown(fd, SHUT_WR)
        var got = Data(), buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { break }
            got.append(contentsOf: buffer[0..<n])
        }
        return got
    }

    @Test func passesEverythingBothWaysAtOnce() async throws {
        let relay = Self.answering(3_000_000)
        try relay.start(port: 0, local: true)
        defer { relay.stop() }
        let port = relay.port
        await withTaskGroup(of: Bool.self) { group in
            for i in 1...8 {
                group.addTask {
                    await withCheckedContinuation { done in
                        Thread.detachNewThread {
                            let got = Self.talk(port, sending: i * 100_000)
                            let head = Data("\(i * 100_000)\n".utf8)
                            done.resume(returning: got.count == head.count + 3_000_000 && got.starts(with: head))
                        }
                    }
                }
            }
            for await good in group { #expect(good) }
        }
    }

    @Test func aDeviceThatLeavesHalfwayDoesNoHarm() async throws {
        let relay = Self.answering(20_000_000)
        try relay.start(port: 0, local: true)
        defer { relay.stop() }
        let fd = Self.dial(relay.port)
        shutdown(fd, SHUT_WR)
        var some = [UInt8](repeating: 0, count: 1000)
        _ = read(fd, &some, some.count)
        Darwin.close(fd)
        #expect(Self.talk(relay.port, sending: 10).starts(with: Data("10\n".utf8)))
    }

    @Test func aPortInUseIsReported() throws {
        let first = Self.answering(0), second = Self.answering(0)
        try first.start(port: 0, local: true)
        defer { first.stop() }
        #expect(throws: POSIXError.self) { try second.start(port: first.port, local: true) }
    }

    @Test func aServerThatIsOffClosesTheConnection() throws {
        let relay = Relay { throw Machine.Failure.notRunning }
        try relay.start(port: 0, local: true)
        defer { relay.stop() }
        #expect(Self.talk(relay.port, sending: 0).isEmpty)
    }
}
