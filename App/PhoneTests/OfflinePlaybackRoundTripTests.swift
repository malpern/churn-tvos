#if targetEnvironment(simulator) && os(iOS)
import AVKit
import ChurnAPI
import ChurnPlayback
import Foundation
import Network
import Synchronization
import Testing
@testable import Churn

@MainActor
@Suite struct OfflinePlaybackRoundTripTests {
    @Test(.timeLimit(.minutes(1)))
    func aDownloadedMoviePlaysAfterOfflineRelaunchAndSyncsItsSeek() async throws {
        let folder = freshFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        // Eight seconds of solid colour, generated with ffmpeg's color
        // source (64x64, 8 fps, H.264 baseline). No library media is used.
        let original = try #require(Bundle(for: OfflineMovieFixture.self)
            .url(forResource: "OfflineFixture", withExtension: "mp4"))
        let movie = try OfflineFixtureServer(assets: ["/fixture.mp4": .init(bytes: Data(contentsOf: original), type: "video/mp4")])
        defer { movie.stop() }
        try #require(await eventually(.seconds(3)) { movie.baseURL != nil || movie.failure != nil },
                     "The local HTTP server did not become ready")
        let stream = try #require(movie.baseURL, "Loopback listener failed: \(movie.failure ?? "no port")").appending(path: "fixture.mp4")

        let server = OfflinePlaybackServer(stream: stream)
        let cache = folder.appending(path: "downloads")
        let downloadSession = URLSessionConfiguration.ephemeral
        downloadSession.httpCookieStorage = nil
        downloadSession.httpShouldSetCookies = false
        downloadSession.connectionProxyDictionary = [:]
        let downloading = OfflineLibrary(directory: cache, sessions: nil, artwork: server,
                                         fileConfiguration: downloadSession)
        let online = model(server: server, offline: downloading)
        await online.start()
        try #require(online.client != nil)
        online.download("j1", seriesId: nil)
        try #require(await eventually(.seconds(8)) { downloading.playableURL("j1") != nil },
                     "The download did not finish: \(downloading.problem("j1") ?? "no reported error")")
        #expect(movie.getRequests == ["/fixture.mp4"])
        movie.stop()

        server.api.offline = true
        let saved = OfflineLibrary(directory: cache, sessions: nil, artwork: server)
        let offline = model(server: server, offline: saved)
        await offline.start()
        #expect(offline.reachable == false)
        let file = try #require(saved.playableURL("j1"))
        #expect(file.isFileURL && file != original)

        let controller = AVPlayerViewController()
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Christmas Test Clip"),
                                  client: nil, offline: saved, churnPosition: nil,
                                  coordinate: { _, _ in })
        defer { session.close() }
        var playbackError: String?
        session.failed = { playbackError = $0 }
        await session.start(in: controller)
        try #require(playbackError == nil, "The saved file did not open: \(playbackError ?? "")")
        let player = try #require(controller.player)
        try #require(await eventually(.seconds(5)) { player.currentTime().seconds > 0.1 },
                     "The player did not advance using the saved movie")
        player.pause()
        let sought = CMTime(seconds: 4, preferredTimescale: 600)
        // Look at the position rather than wait for the seek to report back:
        // on a Mac with no one signed in to its desktop, as in CI, the player
        // gets there but sometimes never says so.
        player.seek(to: sought, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        try #require(await eventually(.seconds(5)) { abs(player.currentTime().seconds - 4) < 0.1 },
                     "The player did not reach the position it was sent to")
        session.close()
        try #require(await eventually {
            abs((saved.shelf.unsent.first?.positionTicks ?? 0) - Ticks.ticks(4)) < Ticks.ticks(0.1)
        }, "Closing the player should save its seek position for later delivery")

        // A new model and shelf stand in for the next app launch. A failed
        // sync must leave the saved position on disk for the next refresh.
        let reopened = OfflineLibrary(directory: cache, sessions: nil, artwork: server)
        let nextLaunch = model(server: server, offline: reopened)
        await nextLaunch.start()
        let queued = try #require(reopened.shelf.unsent.first?.positionTicks)
        #expect(server.position == nil)

        server.api.offline = false
        await nextLaunch.refresh()
        #expect(server.position == queued)
        #expect(reopened.shelf.unsent.isEmpty)
        #expect(nextLaunch.resumeItem(for: "j1")?.positionTicks == queued)
        let anotherClient = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: server)
        let resume = try await anotherClient.continueWatching()
        #expect(resume.items.first?.positionTicks == queued)
    }

    private func model(server: OfflinePlaybackServer, offline: OfflineLibrary) -> PhoneModel {
        PhoneModel(services: PhoneServices(transport: server, store: MemoryPairingStore(household()),
                                          defaults: freshDefaults(), cookies: MemoryCookieJar(),
                                          notices: FakeNotices(), activity: FakeActivity(),
                                          offline: offline, spotlight: nil))
    }
}

/// Emulates only the API. The separate loopback endpoint transfers real
/// MP4 bytes through URLSession to the app's download delegate.
private final class OfflinePlaybackServer: HTTPTransport {
    private struct PositionReport: Decodable { let positionTicks: Int }

    let api = StubChurn()
    private let ticks = Mutex<Int?>(nil)
    var position: Int? { ticks.withLock { $0 } }

    init(stream: URL) {
        api.answer("GET playback/items/j1", ["state": "ok", "item": [
            "id": "j1", "name": "Christmas Test Clip", "type": "Movie", "streamUrl": stream.absoluteString,
            "playbackMethod": "direct", "quality": "medium", "runtimeTicks": Ticks.ticks(8),
            "subtitles": [],
        ] as [String: Any]])
        api.answer("POST playback/items/j1/stop", [:] as [String: Any])
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await api.send(request)
        guard (200..<300).contains(response.statusCode), let path = request.url?.path else {
            return (data, response)
        }
        if request.httpMethod == "POST", path.hasSuffix("/playback/items/j1/stop"),
           let body = request.httpBody,
           let report = try? JSONDecoder().decode(PositionReport.self, from: body) {
            ticks.withLock { $0 = report.positionTicks }
        }
        if path.hasSuffix("/library/resume"), let position {
            let body = try JSONSerialization.data(withJSONObject: [
                "state": "ok", "items": [Fixture.resume("j1", ticks: position)],
            ])
            return (body, response)
        }
        return (data, response)
    }
}

/// Serves synthetic test media on an OS-assigned, loopback-only TCP port.
final class OfflineFixtureServer: Sendable {
    struct Asset: Sendable {
        enum Delivery: Sendable {
            case immediate
            case delayed(seconds: TimeInterval)
            case heldOpen
        }

        let bytes: Data
        let type: String
        let delivery: Delivery

        init(bytes: Data, type: String, delivery: Delivery = .immediate) {
            self.bytes = bytes
            self.type = type
            self.delivery = delivery
        }
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ChurnTests.OfflineFixtureServer")
    private let requests = Mutex<[String]>([])
    private let ready = Mutex<(port: UInt16?, error: String?)>((nil, nil))
    private struct Connections {
        var stopped = false
        var open: [ObjectIdentifier: NWConnection] = [:]
        var held: Set<ObjectIdentifier> = []
        var failHeld = false
    }

    private let connections = Mutex(Connections())

    var getRequests: [String] { requests.withLock { $0 } }
    var failure: String? { ready.withLock { $0.error } }
    var baseURL: URL? {
        ready.withLock { $0.port }.flatMap { URL(string: "http://127.0.0.1:\($0)") }
    }

    init(assets: [String: Asset]) throws {
        let parameters = NWParameters.tcp
        let loopback = NWEndpoint.Host.ipv4(IPv4Address.loopback)
        parameters.requiredLocalEndpoint = .hostPort(host: loopback, port: .any)
        listener = try NWListener(using: parameters, on: .any)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let port = self.listener.port?.rawValue
                self.ready.withLock { $0 = (port.flatMap { $0 > 0 ? $0 : nil }, nil) }
            case .failed(let error):
                self.ready.withLock { $0 = (nil, error.localizedDescription) }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let key = ObjectIdentifier(connection)
            let accepted = self.connections.withLock { state in
                guard !state.stopped else { return false }
                state.open[key] = connection
                return true
            }
            guard accepted else { connection.cancel(); return }
            connection.stateUpdateHandler = { [weak self] state in
                if case .cancelled = state {
                    self?.connections.withLock {
                        $0.open[key] = nil
                        $0.held.remove(key)
                    }
                }
            }
            connection.start(queue: self.queue)
            self.readRequest(connection, assets: assets, received: Data())
        }
        listener.start(queue: queue)
    }

    /// Make held media unavailable, including on AVFoundation's internal
    /// retries. A terminal response keeps the test independent of TCP timeouts.
    func failHeldRequests() {
        let waiting = connections.withLock { state in
            state.failHeld = true
            let waiting = state.held.compactMap { state.open[$0] }
            state.held.removeAll()
            return waiting
        }
        for connection in waiting { Self.sendMissingSegment(to: connection) }
    }

    private static func sendMissingSegment(to connection: NWConnection) {
        let response = Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        let open = connections.withLock { state -> [NWConnection] in
            state.stopped = true
            let open = Array(state.open.values)
            state.open.removeAll()
            state.held.removeAll()
            return open
        }
        listener.cancel()
        for connection in open { connection.cancel() }
    }

    private func readRequest(_ connection: NWConnection, assets: [String: Asset], received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            guard let self, error == nil, let data else { connection.cancel(); return }
            let request = received + data
            let delimiter = Data("\r\n\r\n".utf8)
            guard let end = request.range(of: delimiter) else {
                if complete || request.count >= 8_192 { connection.cancel() }
                else { self.readRequest(connection, assets: assets, received: request) }
                return
            }
            let line = String(decoding: request[..<end.lowerBound], as: UTF8.self)
                .split(separator: "\r\n", maxSplits: 1).first ?? ""
            let parts = line.split(separator: " ")
            let method = parts.first
            let path = parts.count == 3 ? String(parts[1]) : ""
            if method == "GET" { self.requests.withLock { $0.append(path) } }
            let asset = method == "GET" || method == "HEAD" ? assets[path] : nil
            let status = asset == nil ? "404 Not Found" : "200 OK"
            let length = asset?.bytes.count ?? 0
            let type = asset?.type ?? "text/plain"
            var response = Data(("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n"
                                + "Content-Length: \(length)\r\nConnection: close\r\n\r\n").utf8)
            if method == "GET", let asset {
                if case .heldOpen = asset.delivery {
                    let waiting = self.connections.withLock { state in
                        guard !state.stopped, !state.failHeld else { return false }
                        state.held.insert(ObjectIdentifier(connection))
                        return true
                    }
                    if !waiting { Self.sendMissingSegment(to: connection) }
                    return
                }
                response.append(asset.bytes)
                if case let .delayed(seconds) = asset.delivery {
                    let delayedResponse = response
                    self.queue.asyncAfter(deadline: .now() + seconds) {
                        connection.send(content: delayedResponse, completion: .contentProcessed { _ in connection.cancel() })
                    }
                    return
                }
            }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

private final class OfflineMovieFixture: NSObject {}
#endif
