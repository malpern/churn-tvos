#if targetEnvironment(simulator) && os(iOS)
import AVKit
import ChurnAPI
import ChurnPlayback
import Foundation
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
        saved.onlineForPlayback = { false }
        let offline = model(server: server, offline: saved)
        await offline.start()
        #expect(offline.reachable == false)
        let file = try #require(saved.playableURL("j1"))
        #expect(file.isFileURL && file != original)

        let controller = AVPlayerViewController()
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Christmas Test Clip"),
                                  client: try #require(offline.client), offline: saved, churnPosition: nil,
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
        await session.close()?.value
        try #require(await eventually {
            abs((saved.shelf.unsent.first?.positionTicks ?? 0) - Ticks.ticks(4)) < Ticks.ticks(0.1)
        }, "Closing the player should save its seek position for later delivery")

        #expect(!server.api.requests.contains { $0.hasPrefix("POST playback/") || $0.hasPrefix("PUT playback/") })

        // A new model and shelf stand in for the next app launch. A failed
        // sync must leave the saved position on disk for the next refresh.
        let reopened = OfflineLibrary(directory: cache, sessions: nil, artwork: server)
        let nextLaunch = model(server: server, offline: reopened)
        await nextLaunch.start()
        let queued = try #require(reopened.shelf.unsent.first?.positionTicks)
        #expect(server.position == nil)

        server.api.offline = false
        reopened.onlineForPlayback = { true }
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

private final class OfflineMovieFixture: NSObject {}
#endif
