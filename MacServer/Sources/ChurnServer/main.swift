// For now a plain command, to prove the engine before the windows exist:
// ChurnServer <server folder> <films> <guest pieces> <system disk> [port]
import ChurnServerKit
import Foundation

let a = CommandLine.arguments
guard a.count >= 5 else { fatalError("folder, films, guest pieces, system disk") }
func url(_ i: Int) -> URL { URL(filePath: a[i]) }
setvbuf(stdout, nil, _IONBF, 0)
signal(SIGTERM, SIG_IGN)
signal(SIGPIPE, SIG_IGN)

let server = HomeServer(
    folder: ServerFolder(root: url(1)), films: url(2),
    pieces: .init(guest: url(3), systemDisk: url(4)),
    port: a.count > 5 ? UInt16(a[5])! : 4000)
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
}
RunLoop.main.run()
