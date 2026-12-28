// The engine without its windows, for trying it from a terminal:
// EngineTrial <server folder> <films> <guest pieces> [port]
import ChurnServerKit
import Foundation

let a = CommandLine.arguments
guard a.count >= 4 else { fatalError("folder, films, guest pieces") }
func url(_ i: Int) -> URL { URL(filePath: a[i]) }
setvbuf(stdout, nil, _IONBF, 0)
signal(SIGTERM, SIG_IGN)
signal(SIGPIPE, SIG_IGN)

let folder = ServerFolder(root: url(1))
let server = HomeServer(
    folder: folder, films: FilmsFolder(chosen: url(2), spare: folder.noShows),
    pieces: .init(guest: url(3)), port: a.count > 4 ? UInt16(a[4])! : 4000)
let ended = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
ended.setEventHandler {
    Task { @MainActor in
        await server.stop()
        print("stopped")
        exit(0)
    }
}
ended.resume()
Task { @MainActor in
    let clock = ContinuousClock(), began = clock.now
    if server.isSetUp {
        await server.start()
    } else {
        let e = ProcessInfo.processInfo.environment
        await server.setUp(name: e["CHURN_NAME"] ?? "admin", password: e["CHURN_PASSWORD"]!)
    }
    print("\(server.state) version \(server.version ?? "-") went back \(server.wentBack) after \(clock.now - began)")
    if server.state != .on { exit(1) }
    // This Mac's key, as the app gets it after setup, so the app can then be
    // tried on the same folder.
    let door = FrontDoor(folder: folder, port: server.port), e = ProcessInfo.processInfo.environment
    if !door.hasKey, let password = e["CHURN_PASSWORD"] {
        do { try await door.getKey(name: e["CHURN_NAME"] ?? "admin", password: password, macName: "Trial Mac") }
        catch { print("no key: \(error)") }
    }
    print("has a key: \(door.hasKey)")
}
RunLoop.main.run()
