import Foundation
import Observation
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
        backup.finish(with: "2")
        try backup.recover()
        #expect(try Data(contentsOf: folder.data) == Data("new".utf8))
        #expect(try String(contentsOf: folder.installed, encoding: .utf8) == "2")
    }

    @Test func aVersionIsNeverDownAsDoneWhileItCouldStillBeUndone() throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url)
        let backup = DataBackup(folder)
        try Data("good".utf8).write(to: folder.data)
        try backup.begin()
        // The version can't be written: as if the power went at that moment.
        try FileManager.default.createDirectory(at: folder.installed, withIntermediateDirectories: false)
        try Data().write(to: folder.installed.appending(path: "x"))
        try Data("new".utf8).write(to: folder.data)
        backup.finish(with: "2")
        try backup.recover()
        #expect(try Data(contentsOf: folder.data) == Data("new".utf8))
    }

    @Test func onlyLinuxItselfIsLeftOutOfBackups() throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url)
        try Data("linux".utf8).write(to: folder.system)
        try Data("sign-ins".utf8).write(to: folder.data)
        folder.keepSystemOutOfBackups()
        func leftOut(_ file: URL) throws -> Bool? {
            try URL(filePath: file.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        }
        #expect(try leftOut(folder.system) == true)
        #expect(try leftOut(folder.data) == false)
    }

    @Test func aMissingCopyDoesntStopChurnFromStarting() throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url)
        let backup = DataBackup(folder)
        try Data("good".utf8).write(to: folder.data)
        try backup.begin()
        try FileManager.default.removeItem(at: folder.dataBefore)
        try backup.recover()
        #expect(try Data(contentsOf: folder.data) == Data("good".utf8))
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

@Suite struct GettingReadyTests {
    /// The download is from a server that never answers, so only stopping it
    /// can end it in time.
    @Test @MainActor func choosingAnotherComputerStopsTheDownloadAndLeavesNothing() async throws {
        let scratch = try Scratch(), silent = Relay {
            try await Task.sleep(for: .seconds(600))
            throw Machine.Failure.notRunning
        }
        try silent.start(port: 0, local: true)
        defer { silent.stop() }
        let release = #"{"version":"a","dashboardImage":"b","churnSHA256":"c","linux":{"from":["http://127.0.0.1:\#(silent.port)/x"],"sha512":"d"}}"#
        try Data(release.utf8).write(to: scratch.url.appending(path: "release.json"))
        let folder = ServerFolder(root: scratch.url.appending(path: "server"))
        let server = HomeServer(folder: folder, films: FilmsFolder(chosen: scratch.url, spare: scratch.url),
                                pieces: .init(guest: scratch.url))
        func waits(until there: Bool) async throws -> Bool {
            for _ in 0..<200 {
                if FileManager.default.fileExists(atPath: folder.root.path) == there { return true }
                try await Task.sleep(for: .milliseconds(20))
            }
            return false
        }
        server.getReady()
        #expect(try await waits(until: true))
        server.neverMind()
        #expect(try await waits(until: false))
        #expect(server.progress == 0)
        // And they can change their mind again.
        server.getReady()
        #expect(try await waits(until: true))
        server.neverMind()
        #expect(try await waits(until: false))
    }
}

    /// Settings stays open while sharing is set up or deleted.
    @MainActor @Test func aWindowShowingWhetherItIsSetUpHearsOfAChange() async throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url.appending(path: "server"))
        try folder.create()
        try "1".write(to: folder.installed, atomically: true, encoding: .utf8)
        let server = HomeServer(folder: folder, films: FilmsFolder(chosen: scratch.url, spare: scratch.url),
                                pieces: .init(guest: scratch.url))
        await confirmation { heard in
            withObservationTracking { #expect(server.isSetUp) } onChange: { heard() }
            try? await server.remove()
        }
        #expect(!server.isSetUp)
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

@Suite struct StartingOnceTests {
    /// Closing the window and going through setup again: the first one's
    /// answers stay until Linux has had them, and there is only one download.
    @Test(.timeLimit(.minutes(1))) @MainActor func settingUpTwiceIsOneSetup() async throws {
        let scratch = try Scratch(), silent = Relay {
            try await Task.sleep(for: .seconds(600))
            throw Machine.Failure.notRunning
        }
        try silent.start(port: 0, local: true)
        defer { silent.stop() }
        let release = #"{"version":"a","dashboardImage":"b","churnSHA256":"c","linux":{"from":["http://127.0.0.1:\#(silent.port)/x"],"sha512":"d"}}"#
        try Data(release.utf8).write(to: scratch.url.appending(path: "release.json"))
        let folder = ServerFolder(root: scratch.url.appending(path: "server"))
        let server = HomeServer(folder: folder, films: FilmsFolder(chosen: scratch.url, spare: scratch.url),
                                pieces: .init(guest: scratch.url))
        let first = Task { await server.setUp(name: "Sam", password: "first") }
        while server.state != .settingUp { await Task.yield() }
        let second = Task { await server.setUp(name: "Sam", password: "second") }
        for _ in 0..<200 { await Task.yield() }
        #expect(try String(contentsOf: folder.answers, encoding: .utf8).contains("PASSWORD=first\n"))
        try await server.remove()
        await first.value
        await second.value
        #expect(server.state == .off)
        #expect(!FileManager.default.fileExists(atPath: folder.root.path))
    }

    /// Try Again pressed just before Uninstall gets its turn just after.
    @Test @MainActor func nothingComesBackAfterUninstalling() async throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url.appending(path: "server"))
        let server = HomeServer(folder: folder, films: FilmsFolder(chosen: scratch.url, spare: scratch.url),
                                pieces: .init(guest: scratch.url))
        try await server.remove(forGood: true)
        await server.setUp(name: "Sam", password: "pretend")
        await server.start()
        #expect(server.state == .off)
        #expect(!FileManager.default.fileExists(atPath: folder.root.path))
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func itCanStartAgainAfterStoppingByItself() async throws {
        let scratch = try Scratch()
        let folder = ServerFolder(root: scratch.url.appending(path: "server"))
        try folder.create()
        try "1".write(to: folder.installed, atomically: true, encoding: .utf8)
        let server = HomeServer(folder: folder, films: FilmsFolder(chosen: scratch.url, spare: scratch.url),
                                pieces: .init(guest: scratch.url), port: 0)
        server.standIn = "127.0.0.1:1"
        await server.start()
        #expect(server.state == .on)
        server.stoppedByItself()
        #expect(server.state == .problem(.stoppedByItself))
        await server.start()
        #expect(server.state == .on)
        await server.stop()
    }

    @Test(arguments: [("O\u{2019}Brien", "O'Brien"), ("Zoë", "Zoë"), ("Sam/🎬", "Sam"), ("李", "李"), ("🎬", nil), ("", nil)])
    func aMacsNameIsMadeUsable(name: String, usable: String?) {
        #expect(HomeServer.usableName(name) == usable)
    }
}

/// One end of a pair of connected sockets, standing in for Linux.
final class PairLine: Line, @unchecked Sendable {
    let descriptor: Int32
    init(_ descriptor: Int32) { self.descriptor = descriptor }
    func close() { Darwin.close(descriptor) }
}

@Suite struct RelayTests {
    /// macOS would share the port out between them, and phones would reach the
    /// other program while Churn says it's on.
    @Test func aPortAnotherProgramHasIsTaken() throws {
        let other = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(other) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listens = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(other, $0, length) == 0 && listen(other, 1) == 0 && getsockname(other, $0, &length) == 0
            }
        }
        try #require(listens)
        let relay = Self.answering(0)
        defer { relay.stop() }
        #expect(throws: POSIXError(.EADDRINUSE)) { try relay.start(port: UInt16(bigEndian: address.sin_port)) }
    }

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
                    // macOS now and then forgets to wake a reader of a socket
                    // pair when the other end finishes, so look again.
                    var ready = pollfd(fd: far, events: Int16(POLLIN), revents: 0)
                    guard poll(&ready, 1, 200) != 0 else { continue }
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

/// Churn, as far as the front door can tell.
private actor PretendChurn {
    var answers: [String: (Int, String)] = [:]
    private(set) var asked: [(route: String, auth: String?, body: String)] = []
    func answer(_ route: String, _ status: Int = 200, _ json: String = "{}") { answers[route] = (status, json) }
    func hear(_ request: URLRequest) -> (Data, URLResponse) {
        let route = "\(request.httpMethod!) \(request.url!.path.replacing("/api/v1/", with: ""))"
        asked.append((route, request.value(forHTTPHeaderField: "Authorization") ?? request.value(forHTTPHeaderField: "Cookie"),
                      String(decoding: request.httpBody ?? Data(), as: UTF8.self)))
        let (status, json) = answers[route] ?? (404, "{}")
        let headers = route == "POST auth/login" ? ["Set-Cookie": "churn_session=abc; Path=/; HttpOnly"] : [:]
        return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
    func count(_ route: String) -> Int { asked.count { $0.route == route } }
}

@MainActor
@Suite struct FrontDoorTests {
    private func door(_ churn: PretendChurn, in scratch: Scratch, key: Bool = true) throws -> FrontDoor {
        let folder = ServerFolder(root: scratch.url)
        if key { try Data("mac-key".utf8).write(to: scratch.url.appending(path: "door-key")) }
        return FrontDoor(folder: folder, port: 1) { await churn.hear($0) }
    }

    @Test func theMacGetsItsOwnKeyAndForgetsThePassword() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("POST auth/login")
        await churn.answer("POST tv/pair/start", 200, #"{"code":"ABC234","pollToken":"poll"}"#)
        await churn.answer("POST tv/pair/ABC234/approve")
        await churn.answer("GET tv/pair/ABC234", 200, #"{"status":"approved","token":"mac-key"}"#)
        await churn.answer("POST auth/logout", 204)
        let door = try door(churn, in: scratch, key: false)
        #expect(!door.hasKey)
        try await door.getKey(name: "Alex", password: "correct horse", macName: "Alex's Mac")
        #expect(door.hasKey)
        let asked = await churn.asked
        #expect(asked.first { $0.route == "POST tv/pair/ABC234/approve" }?.auth == "churn_session=abc")
        #expect(asked.contains { $0.route == "POST auth/logout" })
        let file = scratch.url.appending(path: "door-key")
        #expect(try String(contentsOf: file, encoding: .utf8) == "mac-key")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// Asking again helps when Churn wasn't quite up, and only then: a no uses
    /// up how often a home may ask.
    @Test(arguments: [(502, 3), (429, 1), (401, 1)])
    func askingAgainOnlyWhenItCanHelp(status: Int, times: Int) async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("POST auth/login")
        await churn.answer("POST tv/pair/start", status)
        let door = try door(churn, in: scratch, key: false)
        await #expect(throws: FrontDoor.Refused.self) {
            try await door.getKey(name: "Alex", password: "correct horse", macName: "Mac", tries: 3, pause: .zero)
        }
        #expect(await churn.count("POST tv/pair/start") == times)
        #expect(!door.hasKey)
    }

    /// One Mac, however many tries it takes, and no password session left behind.
    @Test func tryingAgainStaysOneDeviceAndAlwaysSignsOut() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("POST auth/login")
        await churn.answer("POST tv/pair/start", 200, #"{"code":"ABC234","pollToken":"poll"}"#)
        await churn.answer("POST tv/pair/ABC234/approve", 409)
        await churn.answer("GET tv/pair/ABC234", 502)
        await churn.answer("POST auth/logout", 204)
        let door = try door(churn, in: scratch, key: false)
        await #expect(throws: FrontDoor.Refused.self) {
            try await door.getKey(name: "Alex", password: "correct horse", macName: "Mac", tries: 3, pause: .zero)
        }
        #expect(await churn.count("POST tv/pair/start") == 1)
        #expect(await churn.count("POST auth/logout") == 3)
        await churn.answer("GET tv/pair/ABC234", 200, #"{"status":"approved","token":"mac-key"}"#)
        try await door.getKey(name: "Alex", password: "correct horse", macName: "Mac")
        #expect(door.hasKey)
    }

    private static let household = #"{"people":[{"id":"p1","name":"Sam"}]}"#

    @Test func aPhoneIsLetInForSomeoneElse() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/pairings/waiting", 200, #"{"pairings":[{"code":"ABC234","deviceName":"iPhone","expiresAt":"x"}]}"#)
        await churn.answer("POST tv/pair/ABC234/approve")
        await churn.answer("GET tv/people", 200, Self.household)
        let door = try door(churn, in: scratch)
        await door.look()
        let guest = try #require(door.guest), sam = try #require(await door.people()?.first)
        #expect(await door.answer(guest, letIn: true, for: .person(sam)))
        #expect(await churn.asked.last { $0.route.hasSuffix("approve") }?.body == #"{"personId":"p1"}"#)
        #expect(door.guest == nil)
    }

    /// Someone who is here already isn't added twice.
    @Test(arguments: [("sam ", "p1", 0), ("Robin", "p2", 1)])
    func aNameIsWhoeverHasItOrSomeoneNew(name: String, id: String, added: Int) async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/people", 200, Self.household)
        await churn.answer("POST tv/people", 200, #"{"id":"p2","name":"Robin"}"#)
        await churn.answer("POST tv/invites", 200, ##"{"id":"one","pass":"p","path":"/#/get?pass=p&for=x","expiresAt":"x"}"##)
        let door = try door(churn, in: scratch)
        #expect(await door.makeInvite(for: .someoneNew(name)))
        #expect(door.invite?.person.id == id)
        #expect(await churn.count("POST tv/people") == added)
        #expect(await churn.asked.last { $0.route == "POST tv/invites" }?.body == #"{"personId":"\#(id)"}"#)
    }

    /// Otherwise the household would gain someone with no name to pick.
    @Test(arguments: ["", "  \n"])
    func nobodyIsAddedWithoutAName(name: String) async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/people", 200, Self.household)
        await churn.answer("POST tv/people", 200, #"{"id":"p2","name":""}"#)
        await churn.answer("POST tv/invites", 200, ##"{"id":"one","pass":"p","path":"/#/get?pass=p&for=x","expiresAt":"x"}"##)
        let door = try door(churn, in: scratch)
        #expect(await !door.makeInvite(for: .someoneNew(name)))
        #expect(door.invite == nil)
        #expect(await churn.count("POST tv/people") == 0)
    }

    @Test func nobodyIsAddedWhileItIsntKnownWhoIsHere() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/people", 502)
        await churn.answer("POST tv/people", 200, #"{"id":"p2","name":"Robin"}"#)
        let door = try door(churn, in: scratch)
        #expect(await !door.makeInvite(for: .someoneNew("Robin")))
        #expect(await churn.count("POST tv/people") == 0)
    }

    /// Never quietly let in as whoever set Churn up instead.
    @Test func aPhoneKeepsWaitingWhenItsPersonCouldNotBeAdded() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/pairings/waiting", 200, #"{"pairings":[{"code":"ABC234","deviceName":"iPhone","expiresAt":"x"}]}"#)
        await churn.answer("GET tv/people", 200, Self.household)
        await churn.answer("POST tv/people", 502)
        let door = try door(churn, in: scratch)
        await door.look()
        let guest = try #require(door.guest)
        #expect(await !door.answer(guest, letIn: true, for: .someoneNew("Robin")))
        #expect(door.guest == guest)
        #expect(await churn.count("POST tv/pair/ABC234/approve") == 0)
    }

    /// Only a code that is over counts as answered: a person removed meanwhile doesn't.
    @Test(arguments: [("person_not_found", 404, false), ("pairing_not_found", 404, true), ("pairing_already_decided", 409, true)])
    func aRefusalIsOnlyFinalWhenTheCodeIsOver(code: String, status: Int, over: Bool) async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/pairings/waiting", 200, #"{"pairings":[{"code":"ABC234","deviceName":"iPhone","expiresAt":"x"}]}"#)
        await churn.answer("GET tv/people", 200, Self.household)
        await churn.answer("POST tv/pair/ABC234/approve", status, #"{"error":{"code":"\#(code)","message":"No"}}"#)
        let door = try door(churn, in: scratch)
        await door.look()
        let guest = try #require(door.guest), sam = try #require(await door.people()?.first)
        #expect(await door.answer(guest, letIn: true, for: .person(sam)) == over)
        #expect((door.guest == nil) == over)
        await door.look()
        #expect((door.guest == nil) == over)
    }

    /// Otherwise a slow answer that fails would come back as a new question, about "Me".
    @Test(.timeLimit(.minutes(1))) func theQuestionStaysWhileItsAnswerIsOnItsWay() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/pairings/waiting", 200, #"{"pairings":[{"code":"ABC234","deviceName":"iPhone","expiresAt":"x"}]}"#)
        try Data("mac-key".utf8).write(to: scratch.url.appending(path: "door-key"))
        let (reached, arrive) = AsyncStream.makeStream(of: Void.self), (release, go) = AsyncStream.makeStream(of: Void.self)
        let door = FrontDoor(folder: ServerFolder(root: scratch.url), port: 1) { request in
            if request.url!.path.hasSuffix("approve") {
                arrive.yield()
                for await _ in release { break }
            }
            return await churn.hear(request)
        }
        await door.look()
        let guest = try #require(door.guest)
        let answer = Task { await door.answer(guest, letIn: true) }
        for await _ in reached { break }
        await door.look()
        #expect(door.guest == guest)
        go.yield()
        _ = await answer.value
    }

    /// Signed out in the list of devices: or else it could never let anyone in again.
    @Test func aKeyChurnNoLongerKnowsIsReplaced() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        let door = try door(churn, in: scratch)
        var lost = 0
        door.lostKey = { lost += 1 }
        // Not for any other trouble.
        for answer in [(502, "{}"), (401, "{}"), (403, #"{"error":{"code":"forbidden","message":"No"}}"#)] {
            await churn.answer("GET tv/pairings/waiting", answer.0, answer.1)
            await door.look()
            #expect(door.hasKey)
        }
        await churn.answer("GET tv/pairings/waiting", 401, #"{"error":{"code":"device_not_paired","message":"No"}}"#)
        await door.look()
        #expect(!door.hasKey)
        #expect(lost == 1)
        await door.look()
        #expect(lost == 1)
    }

    @Test func aLinkThatRanOutSaysSo() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/people", 200, Self.household)
        await churn.answer("POST tv/invites", 200, ##"{"id":"one","pass":"p","path":"/#/get?pass=p&for=Sam","expiresAt":"x"}"##)
        await churn.answer("GET tv/invites/one", 502)
        let door = try door(churn, in: scratch)
        #expect(await door.makeInvite(for: .someoneNew("Sam")))
        await door.look()
        #expect(door.invite?.isOver == false)
        await churn.answer("GET tv/invites/one", 404)
        await door.look()
        #expect(door.invite?.isOver == true)
    }

    @Test func aUsedLinkSaysWhoCameIn() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/people", 200, Self.household)
        await churn.answer("POST tv/invites", 200, ##"{"id":"one","pass":"p","path":"/#/get?pass=p&for=Sam","expiresAt":"x"}"##)
        await churn.answer("GET tv/invites/one", 200, #"{"status":"waiting"}"#)
        let door = try door(churn, in: scratch)
        #expect(await door.makeInvite(for: .someoneNew("Sam")))
        await door.look()
        #expect(door.invite?.usedBy == nil)
        await churn.answer("GET tv/invites/one", 200, #"{"status":"used","deviceName":"Sam's iPhone"}"#)
        await door.look()
        #expect(door.invite?.usedBy == "Sam's iPhone")
    }

    @Test func aWaitingPhoneIsShownOnceAndLetIn() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/pairings/waiting", 200, #"{"pairings":[{"code":"ABC234","deviceName":"iPhone","expiresAt":"x"}]}"#)
        await churn.answer("POST tv/pair/ABC234/approve")
        let door = try door(churn, in: scratch)
        await door.look()
        let guest = try #require(door.guest)
        #expect(guest.deviceName == "iPhone")
        await door.answer(guest, letIn: true)
        #expect(door.guest == nil)
        #expect(door.welcomed == "iPhone")
        // Still listed for a moment: not asked about twice.
        await door.look()
        #expect(door.guest == nil)
        #expect(await churn.count("POST tv/pair/ABC234/approve") == 1)
    }

    @Test func aPhoneThatGaveUpIsNoLongerShown() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("GET tv/pairings/waiting", 200, #"{"pairings":[{"code":"ABC234","deviceName":"iPhone","expiresAt":"x"}]}"#)
        let door = try door(churn, in: scratch)
        await door.look()
        #expect(door.guest != nil)
        await churn.answer("GET tv/pairings/waiting", 200, #"{"pairings":[]}"#)
        await door.look()
        #expect(door.guest == nil)
    }

    @Test func aUsedPassIsReplacedAndTheDeviceNamed() async throws {
        let scratch = try Scratch(), churn = PretendChurn()
        await churn.answer("POST tv/invites", 200, ##"{"id":"one","pass":"p1","path":"/#/get?pass=p1","expiresAt":"x"}"##)
        await churn.answer("GET tv/invites/one", 200, #"{"status":"waiting"}"#)
        let door = try door(churn, in: scratch)
        await door.look()
        #expect(door.passPath == nil, "no pass is made until someone looks at the code")
        door.showsPass = true
        await door.look()
        #expect(door.passPath == "/#/get?pass=p1")
        await door.look()
        #expect(await churn.count("POST tv/invites") == 1)
        await churn.answer("GET tv/invites/one", 200, #"{"status":"used","deviceName":"Alex's iPhone"}"#)
        await churn.answer("POST tv/invites", 200, ##"{"id":"two","pass":"p2","path":"/#/get?pass=p2","expiresAt":"x"}"##)
        await door.look()
        #expect(door.welcomed == "Alex's iPhone")
        #expect(door.passPath == "/#/get?pass=p2")
    }

    @Test func theSignSaysTheAddress() {
        let record = HomeSign.record(URL(string: "http://mini.local:4000")!)
        #expect(record.first == 26)
        #expect(String(decoding: record.dropFirst(), as: UTF8.self) == "url=http://mini.local:4000")
    }
}

@Suite struct SetupPaceTests {
    @Test @MainActor func theBarAlwaysMovesAndNeverFinishesByItself() {
        let pace = [0, 10, 60, 180, 600, 3600].map { HomeServer.usual(after: .seconds($0)) }
        #expect(pace == pace.sorted())
        #expect(pace[0] == 0 && pace[1] > 0.05)
        #expect(pace[3] > 0.6 && pace[3] < 0.7)
        #expect(pace[5] <= 0.9)
    }
}

@Suite struct AddingTests {
    @Test(arguments: [
        ("Some.Show.S01E02.1080p.mkv", "TV Shows/Some Show/Season 1/Some.Show.S01E02.1080p.mkv"),
        ("Some Show - s12e03.mp4", "TV Shows/Some Show/Season 12/Some Show - s12e03.mp4"),
        ("Sesame (1999).mkv", "Movies/Sesame (1999)/Sesame (1999).mkv"),
    ])
    func filmsAndEpisodesGoWhereTheyBelong(name: String, ends: String) throws {
        let scratch = try Scratch()
        try FilmsFolder.prepare(scratch.url.appending(path: "Churn"))
        let films = FilmsFolder(chosen: scratch.url.appending(path: "Churn"), spare: scratch.url.appending(path: "spare"))
        let file = scratch.url.appending(path: name)
        try Data("film".utf8).write(to: file)
        #expect(try films.add(file).path.hasSuffix(ends))
    }

    /// Never into the hidden stand-in, where nobody would find it.
    @Test func withoutAFolderForShowsAnEpisodeStaysInSight() throws {
        let scratch = try Scratch()
        let films = FilmsFolder(chosen: scratch.url, spare: scratch.url.appending(path: "spare"))
        let file = scratch.url.deletingLastPathComponent().appending(path: "\(UUID().uuidString) S01E01.mkv")
        try Data("film".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try !films.add(file).path.contains("spare"))
    }

    @Test func aFolderOfEpisodesIsAShow() throws {
        let scratch = try Scratch()
        try FilmsFolder.prepare(scratch.url.appending(path: "Churn"))
        let films = FilmsFolder(chosen: scratch.url.appending(path: "Churn"), spare: scratch.url.appending(path: "spare"))
        let season = scratch.url.appending(path: "Some Show/Season 1")
        try FileManager.default.createDirectory(at: season, withIntermediateDirectories: true)
        try Data("film".utf8).write(to: season.appending(path: "Some Show S01E01.mkv"))
        #expect(try films.add(scratch.url.appending(path: "Some Show")).path.hasSuffix("TV Shows/Some Show"))
    }
}
