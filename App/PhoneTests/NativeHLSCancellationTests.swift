#if targetEnvironment(simulator) && os(iOS)
import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
@testable import Churn

@MainActor
@Suite struct NativeHLSCancellationTests {
    @Test(.timeLimit(.minutes(2)))
    func cancellingANativeHLSDownloadRemovesItsPartialPackage() async throws {
        let folder = freshFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let token = UUID().uuidString
        let id = "holiday-\(token)"
        let api = StubChurn()
        let server = try OfflineFixtureServer(assets: Self.assets())
        defer { server.stop() }
        try #require(await eventually(.seconds(5)) { server.baseURL != nil || server.failure != nil })
        let baseURL = try #require(server.baseURL, "Loopback listener failed: \(server.failure ?? "no port")")

        api.answer("GET playback/items/\(id)", ["state": "ok", "item": [
            "id": id, "name": "Holiday Cancellation \(token)", "type": "Movie",
            "streamUrl": Self.masterPath, "playbackMethod": "hls", "quality": "medium",
            "runtimeTicks": Ticks.ticks(20), "subtitles": [],
        ] as [String: Any]])
        let client = ChurnClient(baseURL: baseURL, token: "fixture-token", transport: api)
        // A unique, real background session uses AVFoundation and its actual
        // callbacks. No test delegate manufactures the package or progress.
        let library = OfflineLibrary(directory: folder, sessions: "HLScancel-\(token)", artwork: api)

        do {
            await library.download(id, seriesId: nil, client: client)
            var partialPackage: URL?
            let downloadedMedia = await eventually(.seconds(50)) {
                if let package = Self.package(for: library.title(id), token: token), Self.hasMediaFragment(in: package) {
                    partialPackage = package
                }
                return (partialPackage != nil && server.getRequests.contains(Self.lastSegment))
                    || library.problem(id) != nil
            }
            let diagnostic = Comment(rawValue: "Download state: \(String(describing: library.title(id)?.state)). "
                + "Error: \(library.problem(id) ?? "none"). Requests: \(server.getRequests.joined(separator: ", ")).")
            try #require(downloadedMedia, diagnostic)
            let package = try #require(partialPackage, diagnostic)
            try #require(server.getRequests.contains(Self.lastSegment), diagnostic)
            guard case .downloading = library.title(id)?.state else {
                Issue.record("The fixture must still be downloading when it is cancelled.")
                await library.remove(id)
                return
            }
            #expect(library.playableURL(id) == nil)

            // The same action as Downloads → Stop Download. Keep the HTTP
            // listener running so a server disconnect cannot cancel the task.
            await library.remove(id)
            let removed = await eventually(.seconds(15)) {
                library.title(id) == nil && !FileManager.default.fileExists(atPath: package.path)
            }
            try #require(removed, "Churn must remove both the download row and the exact native package.")
            #expect(OfflineShelf(directory: folder).title(id) == nil)
        } catch {
            await library.remove(id)
            _ = await eventually(.seconds(5)) { library.title(id) == nil }
            throw error
        }
    }

    private static let masterPath = "/master.m3u8"
    private static let lastSegment = "/HolidayCancellation04.m4s"

    private static func assets() throws -> [String: OfflineFixtureServer.Asset] {
        let bundle = Bundle(for: HolidayCancellationFixture.self)
        let hls = "application/vnd.apple.mpegurl"
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=120000,RESOLUTION=160x90,CODECS="avc1.42c01e,mp4a.40.2"
        HolidayCancellation.m3u8

        """
        var assets: [String: OfflineFixtureServer.Asset] = [
            masterPath: .init(bytes: Data(master.utf8), type: hls),
        ]
        let segments = (0..<5).map { "HolidayCancellation0\($0).m4s" }
        for name in ["HolidayCancellation.m3u8", "HolidayCancellationInit.mp4"] + segments {
            let path = "/" + name
            let file = try #require(bundle.url(forResource: name, withExtension: nil))
            let delivery: OfflineFixtureServer.Asset.Delivery = path == lastSegment ? .heldOpen
                : (name.hasSuffix(".m4s") ? .delayed(seconds: 0.25) : .immediate)
            assets[path] = .init(bytes: try Data(contentsOf: file), type: name.hasSuffix(".m3u8") ? hls : "video/mp4",
                                 delivery: delivery)
        }
        return assets
    }

    private static func package(for title: OfflineTitle?, token: String) -> URL? {
        guard let path = title?.path else { return nil }
        let url = path.hasPrefix("/") ? URL(filePath: path) : URL.homeDirectory.appending(path: path)
        guard url.pathExtension == "movpkg", url.lastPathComponent.contains(token) else { return nil }
        return url
    }

    private static func hasMediaFragment(in package: URL) -> Bool {
        let files = FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.fileSizeKey])
        while let file = files?.nextObject() as? URL {
            // AVFoundation writes media as .frag and uses a different
            // extension for initialization data. A manifest alone cannot pass.
            if file.pathExtension == "frag", let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 {
                return true
            }
        }
        return false
    }
}

private final class HolidayCancellationFixture: NSObject {}
#endif
