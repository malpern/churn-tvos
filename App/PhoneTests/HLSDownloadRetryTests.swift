#if targetEnvironment(simulator) && os(iOS)
import AVFoundation
import ChurnAPI
import Foundation
import Testing
@testable import Churn

@MainActor
@Suite struct HLSDownloadRetryTests {
    // The hosted simulator can take several seconds to schedule the loopback
    // requests when the rest of the suite is running in parallel.
    private static let downloadDeadline: Duration = .seconds(30)

    @Test(.timeLimit(.minutes(1)))
    func nativeMissingSegmentRetriesTheHLSInOrderAndSavesPlayableMedia() async throws {
        let fixture = try await fixture()
        defer { fixture.cleanup() }
        await fixture.library.download("j1", seriesId: nil, client: fixture.client)
        fixture.library.finishHLS("j1", manifest: fixture.manifest, client: fixture.client, error: missingSegment)

        try #require(await eventually(Self.downloadDeadline) { fixture.library.playableURL("j1") != nil },
                     Comment(rawValue: fixture.library.problem("j1") ?? "The ordered download did not finish"))
        #expect(fixture.server.getRequests == Self.expectedRequests)
        #expect(fixture.api.requests.filter { $0 == "GET playback/items/j1" }.count == 2,
                "The retry should ask Churn for a fresh playback session")

        // The file must remain playable after the server goes away.
        fixture.server.stop()
        let reopened = OfflineLibrary(directory: fixture.folder, sessions: nil, artwork: fixture.api)
        let localFile = try #require(reopened.playableURL("j1"))
        let asset = AVURLAsset(url: localFile)
        #expect(localFile.isFileURL)
        #expect(try await asset.load(.duration).seconds >= 7.9)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)

        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.isMuted = true
        defer { player.pause() }
        let target = CMTime(seconds: 4.5, preferredTimescale: 600)
        let seeked = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        try #require(seeked)
        player.play()
        #expect(await eventually(.seconds(5)) { player.currentTime().seconds > 4.65 },
                "The saved movie should play past the second segment boundary")
    }

    @Test func aMissingSegmentInTheRetryLeavesNoPartiallyPlayableFile() async throws {
        let fixture = try await fixture(missingIndex: 2)
        defer { fixture.cleanup() }
        await fixture.library.download("j1", seriesId: nil, client: fixture.client)
        fixture.library.finishHLS("j1", manifest: fixture.manifest, client: fixture.client, error: missingSegment)

        try #require(await eventually(Self.downloadDeadline) { fixture.library.problem("j1") != nil })
        #expect(fixture.library.problem("j1")?.contains("404") == true)
        #expect(fixture.library.playableURL("j1") == nil)
        #expect(fixture.server.getRequests == Array(Self.expectedRequests.dropLast()))
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.appending(path: "files").path)
        #expect(files.isEmpty)
    }

    @Test func aTruncatedSegmentWithHTTP200LeavesNoPlayableFile() async throws {
        let fixture = try await fixture(truncatedIndex: 2)
        defer { fixture.cleanup() }
        await fixture.library.download("j1", seriesId: nil, client: fixture.client)
        fixture.library.finishHLS("j1", manifest: fixture.manifest, client: fixture.client, error: missingSegment)

        try #require(await eventually(Self.downloadDeadline) { fixture.library.problem("j1") != nil })
        #expect(fixture.library.playableURL("j1") == nil)
        #expect(fixture.server.getRequests == Array(Self.expectedRequests.dropLast()))
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.appending(path: "files").path)
        #expect(files.isEmpty)
    }

    @Test func otherNativeFailuresDoNotStartAnOrderedDownload() async throws {
        let fixture = try await fixture()
        defer { fixture.cleanup() }
        await fixture.library.download("j1", seriesId: nil, client: fixture.client)
        fixture.library.finishHLS("j1", manifest: fixture.manifest, client: fixture.client,
                                  error: URLError(.notConnectedToInternet))
        #expect(fixture.library.problem("j1") != nil)
        #expect(fixture.server.getRequests.isEmpty)
        #expect(fixture.api.requests.filter { $0 == "GET playback/items/j1" }.count == 1)
    }

    private var missingSegment: NSError {
        NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12938),
        ])
    }

    private static let path = "/api/playback/items/j1/"
    private static let segmentNames = (0..<4).map { "HLSFixture\($0).m4s" }
    private static let expectedRequests = [path + "hls.m3u8?session=fresh",
                                           path + "jellyfin/variant.m3u8?session=fresh",
                                           path + "jellyfin/HLSFixtureInit.mp4?session=fresh"]
        + segmentNames.map { path + "jellyfin/" + $0 + "?session=fresh" }

    private struct Fixture {
        let folder: URL
        let server: OfflineFixtureServer
        let api: StubChurn
        let client: ChurnClient
        let library: OfflineLibrary
        let manifest: URL

        func cleanup() {
            server.stop()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func fixture(missingIndex: Int? = nil, truncatedIndex: Int? = nil) async throws -> Fixture {
        let path = Self.path
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=300000,CODECS="avc1.42c01e,mp4a.40.2"
        \(path)jellyfin/variant.m3u8?session=fresh
        """
        let segments = Self.segmentNames.map { "#EXTINF:2.0,\n\($0)?session=fresh" }.joined(separator: "\n")
        let variant = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:2
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-MAP:URI="HLSFixtureInit.mp4?session=fresh"
        \(segments)
        #EXT-X-ENDLIST
        """
        let bundle = Bundle(for: HLSFixtures.self)
        func media(_ name: String) throws -> OfflineFixtureServer.Asset {
            let file = try #require(bundle.url(forResource: name, withExtension: nil))
            return .init(bytes: try Data(contentsOf: file), type: "video/mp4")
        }
        let hlsType = "application/vnd.apple.mpegurl"
        var assets: [String: OfflineFixtureServer.Asset] = [
            Self.expectedRequests[0]: .init(bytes: Data(master.utf8), type: hlsType),
            Self.expectedRequests[1]: .init(bytes: Data(variant.utf8), type: hlsType),
            Self.expectedRequests[2]: try media("HLSFixtureInit.mp4"),
        ]
        for (index, name) in Self.segmentNames.enumerated() where index != missingIndex {
            let segment = try media(name)
            assets[Self.expectedRequests[index + 3]] = index == truncatedIndex
                ? .init(bytes: segment.bytes.dropLast(2), type: segment.type)
                : segment
        }
        let server = try OfflineFixtureServer(assets: assets)
        do {
            try #require(await eventually(.seconds(3)) { server.baseURL != nil || server.failure != nil })
            let baseURL = try #require(server.baseURL, Comment(rawValue: server.failure ?? "The loopback port was not assigned"))
            let api = StubChurn()
            api.answer("GET playback/items/j1", ["state": "ok", "item": [
                "id": "j1", "name": "Christmas Test Clip", "type": "Movie",
                "streamUrl": Self.expectedRequests[0], "playbackMethod": "hls",
                "quality": "medium", "runtimeTicks": Ticks.ticks(8), "subtitles": [],
            ] as [String: Any]])
            let client = ChurnClient(baseURL: baseURL, token: "fixture-token", transport: api)
            let folder = freshFolder()
            let library = OfflineLibrary(directory: folder, sessions: nil, artwork: api)
            return Fixture(folder: folder, server: server, api: api, client: client, library: library,
                           manifest: try #require(client.resolve(path + "hls.m3u8?session=native")))
        } catch {
            server.stop()
            throw error
        }
    }
}

private final class HLSFixtures: NSObject {}
#endif
