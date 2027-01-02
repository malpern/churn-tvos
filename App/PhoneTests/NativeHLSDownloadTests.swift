#if targetEnvironment(simulator) && os(iOS)
import AVKit
import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
@testable import Churn

@MainActor
@Suite struct NativeHLSDownloadTests {
    @Test(.timeLimit(.minutes(2)))
    func cancellingANativeHLSDownloadRemovesItsPartialPackage() async throws {
        let fixture = HolidayHLSFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let server = try fixture.server(holdLastSegment: true)
        defer { server.stop() }
        let client = try await fixture.client(for: server)
        let library = fixture.library()

        do {
            await library.download(fixture.id, seriesId: nil, client: client)
            let partialPackage = try await fixture.waitForPartialPackage(in: library, from: server)

            // The same action as Downloads → Stop Download. Keep the HTTP
            // listener running so a server disconnect cannot cancel the task.
            await library.remove(fixture.id)
            let removed = await eventually(.seconds(15)) {
                library.title(fixture.id) == nil && !FileManager.default.fileExists(atPath: partialPackage.path)
            }
            try #require(removed, "Churn must remove both the download row and the exact native package.")
            #expect(OfflineShelf(directory: fixture.folder).title(fixture.id) == nil)
        } catch {
            await fixture.cleanUp(library)
            throw error
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func interruptedNativeHLSDownloadCanBeRetriedAsOnePlayableCopy() async throws {
        let fixture = HolidayHLSFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let interrupted = try fixture.server(holdLastSegment: true)
        defer { interrupted.stop() }
        let client = try await fixture.client(for: interrupted)
        let library = fixture.library()

        do {
            await library.download(fixture.id, seriesId: nil, client: client)
            let partialPackage = try await fixture.waitForPartialPackage(in: library, from: interrupted)
            let firstAttempt = try #require(library.title(fixture.id)?.downloadID)

            // Make the last segment disappear mid-transfer. Churn must
            // handle the real asset task's failure callback.
            interrupted.failHeldRequests()
            try #require(await eventually(.seconds(30)) { library.problem(fixture.id) != nil },
                         fixture.diagnostic(library, server: interrupted))
            let failed = try #require(OfflineShelf(directory: fixture.folder).title(fixture.id))
            guard case .failed = failed.state else {
                Issue.record("The interrupted title must be persisted as failed so it can be retried.")
                await fixture.cleanUp(library)
                return
            }
            #expect(failed.path == nil)
            #expect(failed.bytes == nil)
            #expect(library.playableURL(fixture.id) == nil)
            try #require(!FileManager.default.fileExists(atPath: partialPackage.path),
                         "The partial native package must be gone before retrying.")
            interrupted.stop()

            let restored = try fixture.server(holdLastSegment: false)
            defer { restored.stop() }
            let retryClient = try await fixture.client(for: restored)
            await library.download(fixture.id, seriesId: nil, client: retryClient)
            try #require(await eventually(.seconds(30)) {
                library.playableURL(fixture.id) != nil || library.problem(fixture.id) != nil
            }, fixture.diagnostic(library, server: restored))
            let complete = try #require(library.playableURL(fixture.id), fixture.diagnostic(library, server: restored))
            #expect(restored.getRequests.contains(HolidayHLSFixture.lastSegment))
            restored.stop()

            let saved = OfflineLibrary(directory: fixture.folder, sessions: nil, artwork: fixture.api)
            #expect(saved.shelf.titles.map(\.id) == [fixture.id])
            let retry = try #require(saved.title(fixture.id)?.downloadID)
            #expect(retry != firstAttempt)
            #expect(saved.playableURL(fixture.id) == complete)

            // AVFoundation owns the download directory. Only inspect packages
            // named for this test's title, since other tests can run here too.
            let packageFolders = Set([partialPackage, complete].map { $0.deletingLastPathComponent() })
            let packages = try packageFolders.flatMap { try fixture.packages(in: $0) }
            #expect(packages.map(\.path) == [complete.path])
            try await assertOfflinePlayback(saved, id: fixture.id)
        } catch {
            await fixture.cleanUp(library)
            throw error
        }
        await fixture.cleanUp(library)
    }

    /// The caption track listed in a saved stream is usually not saved with it, so a
    /// player that selects it asks Churn, and plays nothing without an answer.
    /// The track of only the foreign lines counts too: iOS looks for that one by
    /// itself. On and off in Churn's setting, picked in the player's menu while
    /// it plays, turned off while paused, and with none saved.
    @Test(.timeLimit(.minutes(2)))
    func aSavedStreamPlaysWithItsSavedCaptionsAndNoConnection() async throws {
        let fixture = HolidayHLSFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let server = try fixture.server(holdLastSegment: false, captions: true)
        defer { server.stop() }
        let client = try await fixture.client(for: server, captions: true)
        let library = fixture.library()
        do {
            await library.download(fixture.id, seriesId: nil, client: client)
            try #require(await eventually(.seconds(50)) {
                library.playableURL(fixture.id) != nil || library.problem(fixture.id) != nil
            }, fixture.diagnostic(library, server: server))
            let package = try #require(library.playableURL(fixture.id), fixture.diagnostic(library, server: server))
            try #require(await eventually { library.captions(fixture.id) != nil })
            // With captions on in its settings, iOS saves the track's text too. Put
            // in a copy without it, whatever this simulator is set to.
            let stream = client.baseURL.appending(path: "master.m3u8")
            let bare = try await SavedStream.save(stream, name: fixture.id, text: .none)
            try FileManager.default.removeItem(at: package)
            try FileManager.default.moveItem(at: bare, to: package)
            server.stop()
            let asset = AVURLAsset(url: package)
            let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
            try #require(group.track("en") != nil, "The saved stream lists the track")
            try #require(try #require(asset.assetCache).mediaSelectionOptions(in: group).isEmpty)

            let captions = fixture.folder.appending(path: "captions/\(fixture.id).vtt")
            for (on, kept) in [(true, true), (false, true), (true, false)] {
                if !kept { try FileManager.default.removeItem(at: captions) }
                var settings = CaptionSettings(on: on, language: "eng")
                let controller = AVPlayerViewController()
                let player = AVPlayer.forApp()
                controller.player = player
                let session = ItemSession(request: PlayRequest(itemId: fixture.id, title: "Holiday fixture"), client: nil,
                                          offline: library, churnPosition: nil, coordinate: { _, _ in })
                defer { session.close() }
                let center = NotificationCenter()
                session.captionPreference = .init(get: { settings }, set: {
                    settings = $0
                    center.post(name: CaptionPreference.changed, object: nil)
                }, center: center)
                session.failed = { Issue.record("Didn't play with captions on \(on): \($0)") }
                await session.start(in: controller)
                try #require(await eventually(.seconds(10)) { player.currentTime().seconds > 1 },
                             "It didn't play: captions on \(on)")
                let item = try #require(player.currentItem)
                let listed = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
                let track = try #require(listed.track("en"))
                let drawn = controller.contentOverlayView?.subviews.compactMap { $0 as? CaptionView }.first
                #expect((drawn != nil) == kept)
                func goesOn(_ shows: Bool, _ when: Comment) async throws {
                    let from = player.currentTime().seconds
                    try #require(await eventually(.seconds(10)) { player.currentTime().seconds > from + 1 }, when)
                    #expect((drawn?.text == "Saved caption") == (shows && kept), when)
                    #expect(settings.on == shows, when)
                    // Undone a moment after the pick, which can be later on a busy Mac.
                    #expect(await eventually(.seconds(10)) { item.currentMediaSelection.selectedMediaOption(in: listed) == nil }, when)
                }
                try await goesOn(on, "as it opened")
                // A track of only the foreign lines is captions off, as in any stream.
                item.select(try #require(listed.track("en", forced: true)), in: listed)
                try await goesOn(false, "after picking the forced track")
                // In the player's menu: on, and still on when picked again.
                for _ in 0..<2 {
                    item.select(track, in: listed)
                    try await goesOn(true, "after picking the track")
                }

                // The button over the paused movie: off, on and off again, at once.
                #expect(await eventually { (session.captionsButton != nil) == kept })
                guard let button = session.captionsButton?.button else { continue }
                #expect(button.isHidden)
                player.pause()
                #expect(await eventually { !button.isHidden })
                for shows in [false, true, false] {
                    button.sendActions(for: .primaryActionTriggered)
                    #expect(await eventually { (drawn?.text == "Saved caption") == shows })
                    #expect(settings.on == shows)
                    #expect(button.accessibilityValue == (shows ? String(localized: "On") : String(localized: "Off")))
                }
                player.play()
                try await goesOn(false, "after turning them off")
                #expect(button.isHidden)
            }
        } catch {
            await fixture.cleanUp(library)
            throw error
        }
        await fixture.cleanUp(library)
    }

    /// iOS can save a track's text too, as when captions are on in its settings.
    /// Then the player's own menu works, offline as well.
    @Test(.timeLimit(.minutes(2)))
    func aTrackSavedInsideTheStreamIsUsedAsInAnyStream() async throws {
        let fixture = HolidayHLSFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let server = try fixture.server(holdLastSegment: false, captions: true)
        defer { server.stop() }
        let stream = try await fixture.client(for: server, captions: true).baseURL.appending(path: "master.m3u8")
        let package = try await SavedStream.save(stream, name: fixture.id, text: .full)
        defer { try? FileManager.default.removeItem(at: package) }
        server.stop()

        let item = AVPlayerItem(asset: AVURLAsset(url: package))
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        await CaptionsDriver.leaveOutUnsaved(item)
        let player = AVPlayer.forApp()
        CaptionsDriver.place(item, in: player)
        defer { player.replaceCurrentItem(with: nil) }
        var settings = CaptionSettings(on: true, language: "eng")
        let controller = AVPlayerViewController()
        controller.player = player
        let captions = CaptionsDriver(player: player, item: item, controller: controller, tracks: [], saved: "WEBVTT\n",
                                      preference: .init(get: { settings }, set: { settings = $0 }, center: NotificationCenter()))
        defer { captions.stop() }
        await captions.start()
        let track = item.currentMediaSelection.selectedMediaOption(in: group)
        #expect(track != nil && track == group.track("en"))
        #expect(!captions.drawsSaved)
        #expect(controller.contentOverlayView?.subviews.contains { $0 is CaptionView } != true)
        player.play()
        try #require(await eventually(.seconds(10)) { player.currentTime().seconds > 2 }, "It didn't play")
        item.select(nil, in: group)
        #expect(await eventually { !settings.on })
        item.select(track, in: group)
        #expect(await eventually { settings.on })
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == track)

        // Spanish is listed too, but wasn't saved: English stays, and the movie goes on.
        let spanish = try #require(group.track("es"))
        let from = player.currentTime().seconds
        item.select(spanish, in: group)
        try #require(await eventually(.seconds(10)) { player.currentTime().seconds > from + 2 }, "It stopped")
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == track)
        #expect(settings.on && settings.language.flatMap(CaptionPick.code) == "en")

        // A track of only the foreign lines is captions off, as in any stream.
        item.select(try #require(group.track("en", forced: true)), in: group)
        #expect(await eventually { !settings.on && item.currentMediaSelection.selectedMediaOption(in: group) == nil })
        let after = player.currentTime().seconds
        #expect(await eventually(.seconds(10)) { player.currentTime().seconds > after + 1 })
    }

    /// The foreign lines show while captions are off, and make way for them.
    @Test(.timeLimit(.minutes(2)))
    func aSavedTrackOfOnlyTheForeignLinesShowsWhileCaptionsAreOff() async throws {
        let fixture = HolidayHLSFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let server = try fixture.server(holdLastSegment: false, captions: true)
        defer { server.stop() }
        let stream = try await fixture.client(for: server, captions: true).baseURL.appending(path: "master.m3u8")
        let package = try await SavedStream.save(stream, name: fixture.id, text: .foreignLines)
        defer { try? FileManager.default.removeItem(at: package) }
        server.stop()

        let item = AVPlayerItem(asset: AVURLAsset(url: package))
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let foreign = try #require(group.track("en", forced: true))
        func selected() -> AVMediaSelectionOption? { item.currentMediaSelection.selectedMediaOption(in: group) }
        await CaptionsDriver.leaveOutUnsaved(item)
        let player = AVPlayer.forApp()
        CaptionsDriver.place(item, in: player)
        defer { player.replaceCurrentItem(with: nil) }
        let center = NotificationCenter()
        var settings = CaptionSettings(on: false, language: "eng")
        let preference = CaptionPreference.Access(get: { settings }, set: {
            settings = $0
            center.post(name: CaptionPreference.changed, object: nil)
        }, center: center)
        let controller = AVPlayerViewController()
        controller.player = player
        let captions = CaptionsDriver(player: player, item: item, controller: controller, tracks: [],
                                      saved: "WEBVTT\n\n00:00:00.000 --> 00:00:20.000\nSaved caption\n", preference: preference)
        defer { captions.stop() }
        await captions.start()
        #expect(captions.drawsSaved)
        #expect(selected() == foreign)
        // What's selected while a change is announced, after the app heard of it.
        nonisolated(unsafe) let (playing, tracks) = (item, group)
        nonisolated(unsafe) var announced: [AVMediaSelectionOption?] = []
        let token = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: nil) { _ in
            announced.append(playing.currentMediaSelection.selectedMediaOption(in: tracks))
        }
        defer { NotificationCenter.default.removeObserver(token) }
        player.play()
        let drawn = controller.contentOverlayView?.subviews.compactMap { $0 as? CaptionView }.first
        for on in [false, true, false] {
            if on { item.select(group.track("en"), in: group) } else if settings.on { preference.set(CaptionSettings(on: false, language: "eng")) }
            let from = player.currentTime().seconds
            try #require(await eventually(.seconds(10)) { player.currentTime().seconds > from + 1.5 }, "It stopped")
            #expect(selected() == (on ? nil : foreign))
            #expect((drawn?.text == "Saved caption") == on)
            #expect(settings.on == on)
        }
        // Off in the player's menu is no captions; the foreign lines stay. The app
        // selects them once iOS is done announcing Off, as it can miss one made within.
        announced = []
        item.select(nil, in: group)
        #expect(await eventually { selected() == foreign })
        #expect(announced.first == .some(nil))
        #expect(!settings.on)
        // What plays next has the system's own choice again.
        CaptionsDriver.place(AVPlayerItem(url: stream), in: player)
        #expect(player.mediaSelectionCriteria(forMediaCharacteristic: .legible) == nil)
    }

    private func assertOfflinePlayback(_ library: OfflineLibrary, id: String) async throws {
        let controller = AVPlayerViewController()
        let session = ItemSession(request: PlayRequest(itemId: id, title: "Holiday fixture"),
                                  client: nil, offline: library, churnPosition: nil,
                                  coordinate: { _, _ in })
        defer { session.close() }
        var playbackError: String?
        session.failed = { playbackError = $0 }
        await session.start(in: controller)
        try #require(playbackError == nil, "The saved HLS package could not open: \(playbackError ?? "")")
        let player = try #require(controller.player)
        try #require(await eventually(.seconds(5)) { player.currentTime().seconds > 0.1 },
                     "The package did not play with the server stopped.")

        // Seek into the segment that was unavailable before retrying.
        let end = CMTime(seconds: 17, preferredTimescale: 600)
        try #require(await player.seek(to: end, toleranceBefore: .zero, toleranceAfter: .zero))
        try #require(await eventually(.seconds(5)) { player.currentTime().seconds > 17.1 },
                     "Playback did not advance in the recovered final segment.")
    }
}

@MainActor
private struct HolidayHLSFixture {
    let folder = freshFolder()
    let api = StubChurn()
    private let token = UUID().uuidString
    var id: String { "holiday-\(token)" }

    private static let masterPath = "/master.m3u8"
    static let lastSegment = "/HolidayCancellation04.m4s"

    func library() -> OfflineLibrary {
        // Each test uses a unique real background session and its callbacks.
        OfflineLibrary(directory: folder, sessions: "HolidayHLS-\(token)", artwork: api)
    }

    func client(for server: OfflineFixtureServer, captions: Bool = false) async throws -> ChurnClient {
        try #require(await eventually(.seconds(5)) { server.baseURL != nil || server.failure != nil })
        let baseURL = try #require(server.baseURL, "Loopback listener failed: \(server.failure ?? "no port")")
        api.answer("GET playback/items/\(id)", ["state": "ok", "item": [
            "id": id, "name": "Holiday \(token)", "type": "Movie",
            "streamUrl": Self.masterPath, "playbackMethod": "hls", "quality": "medium",
            "runtimeTicks": Ticks.ticks(20),
            "subtitles": captions ? [["index": 2, "title": "English", "language": "eng",
                                      "url": "/api/v1/playback/items/\(id)/subtitles/2"]] : [],
        ] as [String: Any]])
        api.answer("GET playback/items/\(id)/subtitles/2", body: Data("WEBVTT\n\n00:00:00.000 --> 00:00:20.000\nSaved caption\n".utf8))
        return ChurnClient(baseURL: baseURL, token: "fixture-token", transport: api)
    }

    func waitForPartialPackage(in library: OfflineLibrary, from server: OfflineFixtureServer) async throws -> URL {
        var partialPackage: URL?
        let downloadedMedia = await eventually(.seconds(50)) {
            if let path = library.title(id)?.path {
                let url = path.hasPrefix("/") ? URL(filePath: path) : URL.homeDirectory.appending(path: path)
                if ownsPackage(url), Self.hasMediaFragment(in: url) { partialPackage = url }
            }
            return (partialPackage != nil && server.getRequests.contains(Self.lastSegment))
                || library.problem(id) != nil
        }
        let failure = diagnostic(library, server: server)
        try #require(downloadedMedia, failure)
        let package = try #require(partialPackage, failure)
        try #require(server.getRequests.contains(Self.lastSegment), failure)
        try #require(library.downloadingCount == 1, failure)
        #expect(library.playableURL(id) == nil)
        return package
    }

    func cleanUp(_ library: OfflineLibrary) async {
        await library.remove(id)
        _ = await eventually(.seconds(5)) { library.title(id) == nil }
    }

    func diagnostic(_ library: OfflineLibrary, server: OfflineFixtureServer) -> Comment {
        Comment(rawValue: "Download state: \(String(describing: library.title(id)?.state)). "
            + "Error: \(library.problem(id) ?? "none"). Requests: \(server.getRequests.joined(separator: ", ")).")
    }

    func server(holdLastSegment: Bool, captions: Bool = false) throws -> OfflineFixtureServer {
        let bundle = Bundle(for: HolidayCancellationFixture.self)
        let hls = "application/vnd.apple.mpegurl"
        // As Jellyfin lists one for the Apple apps.
        let track = captions ? [("English", "captions", "eng", "NO"), ("Spanish", "spanish", "spa", "NO"),
                                ("English forced", "forced", "eng", "YES")].map {
            "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\($0)\",DEFAULT=NO,FORCED=\($3),"
                + "AUTOSELECT=YES,URI=\"\($1).m3u8\",LANGUAGE=\"\($2)\"\n"
        }.joined() : ""
        let master = """
        #EXTM3U
        \(track)#EXT-X-STREAM-INF:BANDWIDTH=120000,RESOLUTION=160x90,CODECS="avc1.42c01e,mp4a.40.2"\(captions ? ",SUBTITLES=\"subs\"" : "")
        HolidayCancellation.m3u8

        """
        var assets: [String: OfflineFixtureServer.Asset] = [
            Self.masterPath: .init(bytes: Data(master.utf8), type: hls),
        ]
        for name in captions ? ["captions", "spanish", "forced"] : [] {
            let list = "#EXTM3U\n#EXT-X-TARGETDURATION:20\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:20,\n\(name).vtt\n#EXT-X-ENDLIST\n"
            assets["/\(name).m3u8"] = .init(bytes: Data(list.utf8), type: hls)
            assets["/\(name).vtt"] = .init(bytes: Data("WEBVTT\n\n00:00:00.000 --> 00:00:20.000\nListed caption\n".utf8), type: "text/vtt")
        }
        let segments = (0..<5).map { "HolidayCancellation0\($0).m4s" }
        for name in ["HolidayCancellation.m3u8", "HolidayCancellationInit.mp4"] + segments {
            let path = "/" + name
            let file = try #require(bundle.url(forResource: name, withExtension: nil))
            let delivery: OfflineFixtureServer.Asset.Delivery
            if holdLastSegment && path == Self.lastSegment {
                delivery = .heldOpen
            } else {
                delivery = name.hasSuffix(".m4s") ? .delayed(seconds: 0.25) : .immediate
            }
            assets[path] = .init(bytes: try Data(contentsOf: file), type: name.hasSuffix(".m3u8") ? hls : "video/mp4",
                                 delivery: delivery)
        }
        return try OfflineFixtureServer(assets: assets)
    }

    func packages(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { ownsPackage($0) }
    }

    private func ownsPackage(_ url: URL) -> Bool {
        url.pathExtension == "movpkg" && url.lastPathComponent.contains(token)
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

private extension AVMediaSelectionGroup {
    func track(_ language: String, forced: Bool = false) -> AVMediaSelectionOption? {
        options.first {
            $0.locale?.language.languageCode?.identifier(.alpha2) == language
                && $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) == forced
        }
    }
}

/// Saves a stream with the text of its English captions, of its track of only
/// the foreign lines, or of none.
@MainActor
private final class SavedStream: NSObject, AVAssetDownloadDelegate {
    enum Text { case none, full, foreignLines }

    private var location: URL?
    private var done: CheckedContinuation<Void, any Error>?

    static func save(_ stream: URL, name: String, text: Text) async throws -> URL {
        let saver = SavedStream()
        let session = AVAssetDownloadURLSession(configuration: .background(withIdentifier: "track-\(name)"),
                                                assetDownloadDelegate: saver, delegateQueue: .main)
        defer { session.invalidateAndCancel() }
        let asset = AVURLAsset(url: stream)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        let selection = try #require(try await asset.load(.preferredMediaSelection).mutableCopy() as? AVMutableMediaSelection)
        selection.select(text == .none ? nil : try #require(group.track("en", forced: text == .foreignLines)), in: group)
        let configuration = AVAssetDownloadConfiguration(asset: asset, title: name)
        configuration.primaryContentConfiguration.mediaSelections = [selection]
        let task = session.makeAssetDownloadTask(downloadConfiguration: configuration)
        do {
            // A test that runs out of time cancels the download, which ends the wait.
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { done in
                    saver.done = done
                    task.resume()
                }
            } onCancel: { task.cancel() }
        } catch {
            if let partial = saver.location { try? FileManager.default.removeItem(at: partial) }
            throw error
        }
        return try #require(saver.location)
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        MainActor.assumeIsolated { self.location = location }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        MainActor.assumeIsolated {
            done?.resume(with: error.map { .failure($0) } ?? .success(()))
            done = nil
        }
    }
}
#endif
