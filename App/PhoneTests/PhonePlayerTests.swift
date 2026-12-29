#if targetEnvironment(simulator) && os(iOS)
import AVKit
import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
import UIKit
@testable import Churn

/// The skip button and Picture in Picture, with a real player and an
/// eight-second local film. The simulator can't open the small window itself,
/// so these call what the system calls.
@MainActor
@Suite(.serialized) struct PhonePlayerTests {
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func advancingOfflineRemovesOnlyTheFinishedIPhoneDownload(skipCredits: Bool) async throws {
        let rig = try Rig(segments: ["outro": ["startSec": 0, "endSec": 8]], savedEpisodes: true)
        defer { rig.stop() }
        let file = try #require(rig.offline.playableURL("j1"))
        let session = try await rig.play(PlayRequest(itemId: "j1", title: "Show"), disconnected: true)
        if skipCredits {
            let button = try #require(session.skipButton?.button)
            try #require(await eventually { !button.isHidden })
            button.sendActions(for: .primaryActionTriggered)
        }
        try #require(await eventually(.seconds(15)) {
            rig.player.session?.request.itemId == "j2" && (rig.player.session?.position ?? 0) > 0
        })
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        #expect((rig.offline.title("j1") == nil) == phone)
        #expect(FileManager.default.fileExists(atPath: file.path) == !phone)
        #expect(rig.offline.playableURL("j2") != nil)
        guard phone else { return }

        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.title("j1") == nil)
        let stop = try #require(reopened.pendingPositions.first { $0.id == "j1" })
        #expect(stop.positionTicks >= Ticks.ticks(7.9))
        let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(household()),
                                                       defaults: freshDefaults(), cookies: MemoryCookieJar(),
                                                       notices: FakeNotices(), activity: FakeActivity(),
                                                       offline: reopened, spotlight: nil))
        await model.start()
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(!reopened.pendingPositions.contains { $0.id == "j1" })
        #expect(reopened.playableURL("j2") != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func lastSavedEpisodeStaysWhenThereIsNoNextEpisode() async throws {
        let rig = try Rig(segments: ["outro": ["startSec": 0, "endSec": 8]], savedEpisodes: true)
        defer { rig.stop() }
        await rig.offline.remove("j2")
        let session = try await rig.play()
        let button = try #require(session.skipButton?.button)
        try #require(await eventually { !button.isHidden })
        button.sendActions(for: .primaryActionTriggered)
        try #require(await eventually { rig.closed == 1 })
        #expect(rig.offline.playableURL("j1") != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNaturalEndWithTheNextDownloadRemovedKeepsTheEpisode() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        _ = try await rig.play()
        await rig.offline.remove("j2")
        try #require(await eventually(.seconds(15)) { rig.player.session?.request.itemId == "j2" })
        #expect(rig.offline.playableURL("j1") != nil)
    }

    @Test(arguments: [true, false]) func onlineReplaySendsThePreviousStopBeforeStarting(saved: Bool) async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        var title = try #require(rig.offline.title("j1"))
        let file = try #require(rig.offline.playableURL("j1"))
        let bytes = try Data(contentsOf: file)
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        if saved {
            try bytes.write(to: file)
            title.downloadID = UUID()
            var shelf = OfflineShelf(directory: rig.folder)
            try shelf.add(title)
        }
        rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        rig.offline.selectSam(rig.server)
        _ = try await rig.play()
        try #require(await eventually { rig.server.requested("POST playback/items/j1/start") })
        #expect(rig.server.requests.first { $0.hasPrefix("POST playback/") } == "POST playback/items/j1/stop")
    }

    @Test(arguments: [false, true])
    func savedReplayIgnoresStaleProgressOnlyAfterACompletion(completed: Bool) async throws {
        let rig = try Rig(savedEpisodes: true, duration: 48)
        defer { rig.stop() }
        var title = try #require(rig.offline.title("j1"))
        let file = try #require(rig.offline.playableURL("j1"))
        let asset = AVURLAsset(url: file)
        let composition = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        for _ in 0..<6 { try await composition.insertTimeRange(range, of: asset, at: composition.duration) }
        let export = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        let longer = rig.folder.appending(path: "long.mp4")
        try await export.export(to: longer, as: .mp4)
        if completed { rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(48)) }
        title.path = OfflineLibrary.homeRelative(longer)
        title.downloadID = UUID()
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(title)
        rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        rig.offline.selectSam(rig.server)
        let session = try await rig.play(PlayRequest(itemId: "j1", title: "Episode"), stale: Ticks.ticks(40))
        if completed { #expect(session.position < 4) } else { #expect(session.position >= 39) }
    }

    @Test func repairingTheSameOfflinePairingDoesNotInterruptAdvance() async throws {
        let rig = try Rig(segments: ["outro": ["startSec": 0, "endSec": 8]], savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let old = UUID().uuidString
        rig.offline.selectViewer(client: client, person: old, transport: rig.server)
        let session = try await rig.play(PlayRequest(itemId: "j1", title: "Episode"), disconnected: true)
        let button = try #require(session.skipButton?.button)
        try #require(await eventually { !button.isHidden })
        rig.offline.selectViewer(client: client, person: "sam", transport: rig.server, previousPlaybackID: old)
        button.sendActions(for: .primaryActionTriggered)
        try #require(await eventually { rig.player.session?.request.itemId == "j2" })
        #expect((rig.offline.title("j1") == nil) == (UIDevice.current.userInterfaceIdiom == .phone))
    }

    @Test func pendingCompletionOverridesStaleStreamPosition() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        rig.server.answer("POST playback/items/j1/stop", status: 503, [:] as [String: Any])
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let local = await rig.offline.prepareStream("j1", client: client)
        let stale = Ticks.ticks(90)
        let runtime = Ticks.ticks(100)
        #expect(StartPosition.seconds(requested: nil, saved: stale, runtimeTicks: runtime) == 90)
        #expect(StartPosition.seconds(requested: nil, saved: local ?? stale, runtimeTicks: runtime) == 0)
        let session = try await rig.play()
        #expect(session.position < 4)
    }

    @Test func losingConnectivityAfterTheEarlierCompletionKeepsTheReplayStop() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        let session = try await rig.play()
        #expect(rig.offline.pendingPositions.isEmpty)
        rig.server.offline = true
        await session.close()?.value
        rig.server.offline = false
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        let replay = try #require(reopened.pendingPositions.first)
        #expect(replay.positionTicks < Ticks.ticks(8))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j1", client: client))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == replay.positionTicks)
    }

    @Test func aPermanentRejectionDoesNotBlockTheNextViewing() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        rig.server.answer("POST playback/items/j1/stop", status: 404, ["error": ["code": "playback_item_not_found"]])
        _ = try await rig.play()
        #expect(rig.offline.pendingPositions.isEmpty)
        #expect(await eventually { rig.server.requested("POST playback/items/j1/start") })
    }

    @Test func removingWhileDisconnectedKeepsTheLaterStop() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let session = try await rig.play(PlayRequest(itemId: "j1", title: "Episode"), disconnected: true)
        await rig.offline.remove("j1")
        let player = try #require(rig.controller?.player)
        await player.seek(to: CMTime(seconds: 4, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        await session.close()?.value
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect((reopened.pendingPositions.last?.positionTicks ?? 0) >= Ticks.ticks(4))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j1", client: client))
        #expect((rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int ?? 0) >= Ticks.ticks(4))
    }

    @Test func aStreamStopSurvivesAServiceFailure() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        await rig.offline.remove("j1")
        let session = try await rig.play()
        rig.server.answer("POST playback/items/j1/stop", status: 503, [:] as [String: Any])
        await session.close()?.value
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.id) == ["j1"])
    }

    @Test func removingDuringPlaybackStillEndsTheOriginalSession() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let session = try await rig.play()
        try #require(await eventually { rig.server.requested("POST playback/items/j1/start") })
        await rig.offline.remove("j1")
        await session.close()?.value
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(rig.offline.title("j1") == nil)
    }

    @Test(arguments: [false, true])
    func streamedReplaySurvivesARejectedCompletion(failedRemoval: Bool) async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        if failedRemoval {
            rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                         deleteItem: { _ in throw CocoaError(.fileWriteNoPermission) })
            rig.offline.selectSam(rig.server)
        }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        rig.server.answer("POST playback/items/j1/stop", status: 503, [:] as [String: Any])
        let session = try await rig.play()
        await session.close()?.value
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        try #require(reopened.pendingPositions.count == 2)
        let replay = try #require(reopened.pendingPositions.last)
        #expect(replay.positionTicks < Ticks.ticks(8))
        rig.server.answer("POST playback/items/j1/stop", [:] as [String: Any])
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j1", client: client))
        #expect(reopened.pendingPositions.isEmpty)
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == replay.positionTicks)
    }

    @Test func damagedHistoryDoesNotSilenceUnrelatedStreamsAndRefreshRetriesLoading() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(first, positionTicks: 80)
        await rig.offline.remove("j2")
        let files = try FileManager.default.contentsOfDirectory(at: rig.folder.appending(path: "finished"),
                                                                 includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        let history = try Data(contentsOf: file)
        try Data("invalid".utf8).write(to: file)
        rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        rig.offline.selectSam(rig.server)
        let session = try await rig.play("j2")
        await session.close()?.value
        #expect(rig.server.requested("POST playback/items/j2/stop"))
        try history.write(to: file)
        #expect(rig.offline.pendingPositions.map(\.id) == ["j1"])
    }

    @Test func streamedViewingDuringDirectoryFailureSurvivesRelaunch() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(first, positionTicks: 80)
        await rig.offline.remove("j2")
        try rig.blockCompletionWrites()
        rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        rig.offline.selectSam(rig.server)
        let session = try await rig.play("j2")
        await session.close()?.value
        let directory = rig.folder.appending(path: "finished")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: rig.folder.appending(path: "leftover"), to: directory)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.id) == ["j1", "j2"])
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j2", client: client))
        #expect(rig.server.requested("POST playback/items/j2/stop"))
    }

    @Test func offlinePlaybackOfAnUnrelatedEpisodeSurvivesAHistoryOutage() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(first, positionTicks: 80)
        try rig.blockCompletionWrites()
        rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        rig.offline.selectSam(rig.server)
        try #require(rig.offline.playableURL("j2") != nil)
        let session = try await rig.play(PlayRequest(itemId: "j2", title: "Episode"), disconnected: true)
        #expect(session.position > 0)
    }

    @Test func initialDirectoryFailurePreservesOrderWhenAccessReturns() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        try rig.blockCompletionWrites()
        rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        rig.offline.selectSam(rig.server)
        let second = try #require(rig.offline.title("j2"))
        rig.offline.finishEpisode(second, positionTicks: 70)
        #expect(rig.offline.title("j2")?.isReady == true)
        #expect(rig.offline.playableURL("j2") != nil)
        rig.server.answer("POST playback/items/j1/stop", status: 503, [:] as [String: Any])
        let session = try await rig.play()
        let directory = rig.folder.appending(path: "finished")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: rig.folder.appending(path: "leftover"), to: directory)
        await session.close()?.value
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.id) == ["j1", "j1"])
        #expect(reopened.pendingPositions.first?.positionTicks == Ticks.ticks(8))
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingEarlyKeepsTheDownload() async throws {
        let rig = try Rig(savedEpisodes: true)
        defer { rig.stop() }
        _ = try await rig.play()
        rig.player.stop()
        #expect(rig.offline.playableURL("j1") != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func skipIntroJumpsToItsEndAndGoesAway() async throws {
        let rig = try Rig(segments: ["intro": ["startSec": 0, "endSec": 3]])
        defer { rig.stop() }
        let session = try await rig.play()
        let button = try #require(session.skipButton?.button)
        #expect(await eventually { !button.isHidden })
        #expect(button.configuration?.title == "Skip Intro")
        rig.controller?.view.layoutIfNeeded()
        // On top of the player's own controls once it has opened, so it can be tapped.
        let view = try #require(rig.controller?.view)
        #expect(await eventually {
            view.hitTest(view.convert(button.bounds.center, from: button), with: nil)?.isDescendant(of: button) == true
        })
        button.sendActions(for: .primaryActionTriggered)
        #expect(await eventually { session.position >= 2.9 && button.isHidden })
        #expect(rig.closed == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func skippingCreditsThatRunToTheEndGoesOnToTheNextEpisode() async throws {
        let rig = try Rig(segments: ["outro": ["startSec": 0, "endSec": 8]], next: "j2")
        defer { rig.stop() }
        let session = try await rig.play()
        let first = rig.controller?.player
        let button = try #require(session.skipButton?.button)
        #expect(await eventually { !button.isHidden })
        #expect(button.configuration?.title == "Skip Credits")
        button.sendActions(for: .primaryActionTriggered)
        #expect(await eventually { rig.player.session?.request.itemId == "j2" })
        // The same player, so Picture in Picture carries on across episodes.
        #expect(await eventually { rig.player.session?.position ?? 0 > 0 })
        #expect(rig.controller?.player === first)
        #expect(button.superview == nil)
        #expect(rig.closed == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func skippingAMoviesCreditsClosesThePlayer() async throws {
        let rig = try Rig(segments: ["outro": ["startSec": 0, "endSec": 8]])
        defer { rig.stop() }
        let session = try await rig.play()
        let button = try #require(session.skipButton?.button)
        #expect(await eventually { !button.isHidden })
        button.sendActions(for: .primaryActionTriggered)
        #expect(await eventually { rig.closed == 1 })
        #expect(rig.player.controller == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func pictureInPictureCarriesOnOutsideTheAppAndComesBack() async throws {
        let rig = try Rig()
        defer { rig.stop() }
        let session = try await rig.play()
        let controller = try #require(rig.controller)
        #expect(controller.allowsPictureInPicturePlayback)
        // Tests and the demo are silent; the app on its own isn't.
        #expect(controller.player?.isMuted == true)
        #expect(AVPlayer.isSilent(["CHURN_DEMO": "1"]))
        #expect(!AVPlayer.isSilent([:]))
        // The app can be left just before the small window starts.
        session.leftTheApp()
        #expect(controller.player?.timeControlStatus == .paused)
        rig.player.playerViewControllerWillStartPictureInPicture(controller)
        #expect(await eventually { controller.player?.timeControlStatus == .playing })
        session.leftTheApp()
        #expect(controller.player?.timeControlStatus != .paused)
        #expect(rig.closed == 0)

        await rig.dismissFullScreen()
        var restored: Bool?
        rig.player.playerViewController(controller) { restored = $0 }
        #expect(await eventually { restored == true })
        rig.player.playerViewControllerDidStopPictureInPicture(controller)
        #expect(controller.presentingViewController != nil)
        #expect(rig.closed == 0)
        #expect(rig.player.session === session)
        #expect(!session.inPictureInPicture)
        // Full screen again: leaving the app pauses it.
        session.leftTheApp()
        #expect(controller.player?.timeControlStatus == .paused)
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheSmallWindowEndsPlayback() async throws {
        let rig = try Rig()
        defer { rig.stop() }
        _ = try await rig.play()
        let controller = try #require(rig.controller)
        rig.player.playerViewControllerWillStartPictureInPicture(controller)
        await rig.dismissFullScreen()
        rig.player.playerViewControllerDidStopPictureInPicture(controller)
        #expect(rig.closed == 1)
        #expect(rig.player.session == nil)
        #expect(await eventually { rig.server.requested("POST playback/items/j1/stop") })
    }

    @Test(.timeLimit(.minutes(1)))
    func playingSomethingElseReplacesTheSmallWindow() async throws {
        let rig = try Rig()
        defer { rig.stop() }
        _ = try await rig.play()
        let small = try #require(rig.controller)
        rig.player.playerViewControllerWillStartPictureInPicture(small)
        await rig.dismissFullScreen()
        let session = try await rig.play("j2")
        #expect(session.request.itemId == "j2")
        #expect(rig.controller !== small)
        #expect(small.player == nil)
        // The old window's last words don't end the new title.
        rig.player.playerViewControllerDidStopPictureInPicture(small)
        #expect(rig.closed == 0)
        #expect(rig.player.session === session)
    }

    @Test(.timeLimit(.minutes(1)))
    func askingForTheSameTitleBringsItBackWhereItWas() async throws {
        let rig = try Rig()
        defer { rig.stop() }
        let first = try await rig.play()
        let small = try #require(rig.controller)
        await small.player?.seek(to: CMTime(seconds: 4, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        #expect(first.position >= 4)
        rig.player.playerViewControllerWillStartPictureInPicture(small)
        await rig.dismissFullScreen()
        // A title page's Play asks for the start, not knowing it's playing.
        let second = try await rig.play(PlayRequest(itemId: "j1", title: "Film", startSeconds: 0, bringsBack: true))
        #expect(second !== first)
        #expect(second.request.startSeconds ?? 0 >= 4)
        #expect(second.position >= 3.4)
        #expect(!second.inPictureInPicture)

        let full = try #require(rig.controller)
        rig.player.playerViewControllerWillStartPictureInPicture(full)
        await rig.dismissFullScreen()
        let third = try await rig.play(PlayRequest(itemId: "j1", title: "Film", startSeconds: 0))
        #expect(third.request.startSeconds == 0)
    }

    /// As when a SharePlay group moves on to another title.
    @Test(.timeLimit(.minutes(1)))
    func anotherTitleTakesOverTheFullScreenPlayer() async throws {
        let rig = try Rig()
        defer { rig.stop() }
        let first = try await rig.play()
        let controller = rig.controller
        #expect(try await rig.play() === first)
        let second = try await rig.play("j2")
        #expect(second.request.itemId == "j2")
        #expect(rig.controller === controller)
        #expect(rig.closed == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingEndsPictureInPicture() async throws {
        let rig = try Rig()
        defer { rig.stop() }
        _ = try await rig.play()
        let small = try #require(rig.controller)
        rig.player.playerViewControllerWillStartPictureInPicture(small)
        await rig.dismissFullScreen()
        rig.player.stop()
        #expect(small.player == nil)
        #expect(rig.closed == 1)
        rig.player.stop()
        #expect(rig.closed == 1)
    }
}

@MainActor
@Suite struct CompletionHistoryTests {
    @Test(arguments: [true, false])
    func sharedDownloadKeepsEachViewersPosition(sent: Bool) throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 20, sent: sent)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        #expect(rig.offline.playableURL("j1") != nil)
        #expect(rig.offline.title("j1")?.positionTicks == 0)
        rig.offline.played("j1", positionTicks: 40, sent: false)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.title("j1")?.positionTicks == 20)
        #expect(reopened.pendingPositions.isEmpty == sent)
        reopened.selectViewer(client: lee, person: "lee", transport: rig.server)
        #expect(reopened.title("j1")?.positionTicks == 40)
    }

    @Test func finishingTheSharedCopyPreservesAnotherViewersUnsentStop() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 20, sent: false)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        #expect(rig.offline.title("j1") == nil)
        #expect(rig.offline.pendingPositions.map(\.positionTicks) == [80])
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [20])
        #expect(reopened.pendingReplayPosition("j1") == 20)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j1", client: client))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 20)
    }

    @Test func originalViewerReturnsBeforeTheOtherViewerFinishesCleanup() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 20, sent: false)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(title)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [20])
        let sam = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        for position in reopened.pendingPositions { _ = await reopened.retryPosition(position, client: sam) }
        #expect(rig.server.requests.filter { $0 == "POST playback/items/j1/stop" }.count == 1)
        #expect(reopened.pendingPositions.isEmpty)
    }

    @Test func interruptedCleanupPreservesTheOtherStopOnlyOnce() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 20, sent: false)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(title)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        rig.server.answer("GET auth/session", ["authenticated": true, "user": ["id": "lee", "name": "Lee", "isAdmin": false]])
        reopened.selectViewer(client: lee, person: "lee", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j1", client: lee))
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [20])
    }

    @Test func livePlaybackUsesOnlyTheSelectedPairing() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = DelayedStop(server: rig.server)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: transport)
        library.selectViewer(client: client, person: "sam", transport: transport)
        let title = try #require(library.title("j1"))
        for kind in [PlaybackReport.Kind.start, .progress, .stop] {
            await library.sendPlayback(title, kind: kind, report: title.stopReport, client: client,
                                       generation: library.playbackGeneration)
            await library.sendStream(title, kind: kind, report: title.stopReport, client: client,
                                     generation: library.playbackGeneration)
        }
        #expect(transport.pairingOnly == Array(repeating: true, count: 12))
    }

    @Test func upgradeRecoversAnUnsentPositionForTheExistingPairing() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        var old = OfflineShelf(directory: rig.folder)
        try old.update("j1") { $0.positionOwner = nil }
        try old.played("j1", positionTicks: 70, sent: false)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(household()),
                                                       defaults: freshDefaults(), cookies: MemoryCookieJar(),
                                                       notices: FakeNotices(), activity: FakeActivity(),
                                                       offline: reopened, spotlight: nil))
        await model.start()
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 70)
        #expect(reopened.shelf.unsent.isEmpty)
    }

    @Test func signingOutClearsPendingCompletions() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        rig.offline.selectViewer(client: ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server),
                                 person: "lee", transport: rig.server)
        await rig.offline.removeAll()
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.isEmpty)
    }

    @Test func aMismatchedSessionCannotReceiveACompletion() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        rig.server.answer("GET auth/session", ["authenticated": true, "user": ["id": "lee", "name": "Lee", "isAdmin": false]])
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await !rig.offline.deliverCompletion(for: "j1", client: client))
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        #expect(rig.offline.pendingPositions.count == 1)
    }

    @Test(arguments: [true, false])
    func restartCompletesOnlyTheInterruptedRemoval(replaced: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        var title = try #require(rig.offline.title("j1"))
        let file = try #require(rig.offline.playableURL("j1"))
        let bytes = try Data(contentsOf: file)
        rig.offline.finishEpisode(title, positionTicks: 80)
        try bytes.write(to: file)
        if replaced { title.downloadID = UUID() }
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(title)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j1", client: client))
        #expect((reopened.title("j1") != nil) == replaced)
        #expect(FileManager.default.fileExists(atPath: file.path) == replaced)
    }

    @Test func rejectedCompletionDoesNotBlockOtherTitles() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        rig.offline.played("j2", positionTicks: 10, sent: false)
        rig.server.answer("POST playback/items/j1/stop", status: 503, [:] as [String: Any])
        let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(household()),
                                                       defaults: freshDefaults(), cookies: MemoryCookieJar(),
                                                       notices: FakeNotices(), activity: FakeActivity(),
                                                       offline: rig.offline, spotlight: nil))
        await model.start()
        #expect(rig.offline.pendingPositions.map(\.id) == ["j1"])
        #expect(rig.server.requested("POST playback/items/j2/stop"))
    }

    @Test func failedAcknowledgementKeepsTheCompletionPending() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        try rig.blockCompletionWrites()
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await !rig.offline.deliverCompletion(for: "j1", client: client))
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(rig.offline.pendingPositions.count == 1)
    }

    @Test func failedSignOutCleanupCannotReportToAnotherAccount() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: Ticks.ticks(8))
        let directory = rig.folder.appending(path: "finished")
        let signingOut = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server, deleteItem: { url in
            if url.lastPathComponent == "finished" { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        })
        signingOut.selectSam(rig.server)
        await signingOut.removeAll()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        rig.server.answer("GET auth/session", ["authenticated": true, "user": ["id": "lee", "name": "Lee", "isAdmin": false]])
        let other = household([("lee", "Lee")], current: "lee")
        let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(other),
                                                       defaults: freshDefaults(), cookies: MemoryCookieJar(),
                                                       notices: FakeNotices(), activity: FakeActivity(),
                                                       offline: reopened, spotlight: nil))
        await model.start()
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
    }

    @Test func offlineReplayDoesNotEraseThePreviousCompletion() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        var shelf = OfflineShelf(directory: rig.folder)
        var replacement = title
        replacement.downloadID = UUID()
        try shelf.add(replacement)
        let replay = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        replay.selectSam(rig.server)
        replay.reported(replacement, kind: .start, positionTicks: 0, sent: false)
        replay.reported(replacement, kind: .stop, positionTicks: 10, sent: false)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [80, 10])
    }

    @Test func aDelayedRefreshCannotOvertakeTheCompletion() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        let transport = DelayedStop(server: rig.server)
        rig.offline = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: transport)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let model = PhoneModel(services: PhoneServices(transport: transport, store: MemoryPairingStore(household()),
                                                       defaults: freshDefaults(), cookies: MemoryCookieJar(),
                                                       notices: FakeNotices(), activity: FakeActivity(),
                                                       offline: rig.offline, spotlight: nil))
        await model.start()
        rig.offline.played("j1", positionTicks: 10, sent: false)
        let refresh = Task { await model.refresh() }
        defer { transport.release() }
        try #require(await eventually { transport.waiting != nil })
        rig.offline.finishEpisode(title, positionTicks: 80)
        let earlier = try #require(rig.offline.reportTicket("j1"))
        let final = Task { await rig.offline.deliverCompletion(for: "j1", client: client) }
        try #require(await eventually { rig.offline.reportTicket("j1") != earlier })
        transport.release()
        await refresh.value
        #expect(await final.value)
        #expect(transport.positions == [10, 80])
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 80)
    }

    @Test func damagedRecordDoesNotBlockRemovingAnotherEpisode() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(first, positionTicks: 80)
        let directory = rig.folder.appending(path: "finished")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        let history = try Data(contentsOf: file)
        let damaged = Data("invalid".utf8)
        try damaged.write(to: file)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        let second = try #require(reopened.title("j2"))
        reopened.finishEpisode(second, positionTicks: 70)
        #expect(reopened.playableURL("j2") == nil)
        #expect(try Data(contentsOf: file) == damaged)
        try history.write(to: file)
        #expect(reopened.playableURL("j2") == nil)
        #expect(reopened.pendingPositions.map(\.id) == ["j1", "j2"])
    }

    @Test(arguments: [false, true]) func interruptedRemovalCannotSendShelfHistoryUnderAnotherViewer(sent: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 10, sent: sent)
        let title = try #require(rig.offline.title("j1"))
        let file = try #require(rig.offline.playableURL("j1"))
        let bytes = try Data(contentsOf: file)
        rig.offline.finishEpisode(title, positionTicks: 80)
        try bytes.write(to: file)
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(title)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        reopened.selectViewer(client: client, person: "lee", transport: rig.server)
        #expect(reopened.pendingPositions.isEmpty)
        #expect(reopened.playableURL("j1") != nil)
        #expect(reopened.title("j1")?.positionTicks == 0)
        _ = await reopened.retryPosition(title, client: client)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        reopened.played("j1", positionTicks: 50, sent: false)
        reopened.selectSam(rig.server)
        let sam = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.deliverCompletion(for: "j1", client: sam))
        reopened.selectViewer(client: client, person: "lee", transport: rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [50])
    }

    @Test func changingViewerWhilePreparingADownloadDiscardsTheOldResponse() async throws {
        let rig = try LibraryRig()
        defer { rig.stop() }
        let transport = DelayedStop(server: rig.server)
        transport.delayMetadata = true
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        rig.server.answer("GET playback/items/j1", Fixture.playback("j1"))
        let download = Task { await rig.offline.download("j1", seriesId: nil, client: client) }
        defer { transport.release() }
        try #require(await eventually { transport.waiting != nil })
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        transport.release()
        await download.value
        #expect(rig.offline.title("j1") == nil)
    }

    @Test func exhaustedSequenceDoesNotPreventLoadingValidRecords() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        let directory = rig.folder.appending(path: "finished")
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var parts = try #require(names.first).components(separatedBy: "-")
        parts[1] = String(Int.max)
        try Data().write(to: directory.appending(path: parts.joined(separator: "-")))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.id) == ["j1"])
    }

    @Test func streamingAMissingDownloadCannotRollBackToItsOldShelfPosition() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let file = try #require(rig.offline.playableURL("j1"))
        rig.offline.played("j1", positionTicks: 40, sent: false)
        try FileManager.default.removeItem(at: file)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.server.answer("POST playback/items/j1/stop", status: 503, [:] as [String: Any])
        let local = await rig.offline.prepareStream("j1", client: client)
        #expect(local == 40)
        var replay = try #require(rig.offline.title("j1"))
        replay.state = .downloading(progress: 0)
        replay.downloadID = nil
        replay.positionTicks = 60
        rig.server.answer("POST playback/items/j1/stop", [:] as [String: Any])
        await rig.offline.sendStream(replay, kind: .stop, report: replay.stopReport,
                                     client: client, generation: rig.offline.playbackGeneration)
        for position in rig.offline.pendingPositions { _ = await rig.offline.retryPosition(position, client: client) }
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 60)
        #expect(rig.offline.pendingPositions.isEmpty)
    }

    @Test func aReplacementDownloadInheritsBothPendingPositions() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let file = try #require(rig.offline.playableURL("j1"))
        rig.offline.played("j1", positionTicks: 10, sent: false)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        rig.offline.played("j1", positionTicks: 20, sent: false)
        try FileManager.default.removeItem(at: file)
        rig.server.answer("GET playback/items/j1", Fixture.playback("j1"))
        await rig.offline.download("j1", seriesId: "show", client: lee)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [10])
        reopened.selectViewer(client: lee, person: "lee", transport: rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [20])
    }

    @Test func lateHistoryAccessDoesNotExposeAnInterruptedRemoval() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        let file = try #require(rig.offline.playableURL("j1"))
        let bytes = try Data(contentsOf: file)
        rig.offline.finishEpisode(title, positionTicks: 80)
        try bytes.write(to: file)
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(title)
        try rig.blockCompletionWrites()
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.playableURL("j1") == nil)
        let directory = rig.folder.appending(path: "finished")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: rig.folder.appending(path: "leftover"), to: directory)
        #expect(reopened.playableURL("j1") == nil)
        #expect(reopened.playableURL("j2") != nil)
    }

    @Test func unwritableHistoryCannotRollBackAStreamedStop() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let file = try #require(rig.offline.playableURL("j1"))
        try FileManager.default.removeItem(at: file)
        rig.offline.played("j1", positionTicks: 10, sent: false)
        for name in ["finished", "pending-playback"] {
            try Data().write(to: rig.folder.appending(path: name))
        }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let local = await rig.offline.prepareStream("j1", client: client)
        #expect(local == 10)
        var replay = try #require(rig.offline.title("j1"))
        replay.positionTicks = 70
        await rig.offline.sendStream(replay, kind: .stop, report: replay.stopReport,
                                     client: client, generation: rig.offline.playbackGeneration)
        for name in ["finished", "pending-playback"] {
            try FileManager.default.removeItem(at: rig.folder.appending(path: name))
        }
        for position in rig.offline.pendingPositions { _ = await rig.offline.retryPosition(position, client: client) }
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 70)
    }

    @Test(arguments: [false, true])
    func newerStreamedPositionSurvivesReplacementOrRecoveredWrites(replace: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let file = try #require(rig.offline.playableURL("j1"))
        try FileManager.default.removeItem(at: file)
        rig.offline.played("j1", positionTicks: 10, sent: false)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let folders = ["finished", "pending-playback"].map { rig.folder.appending(path: $0) }
        if !replace { for url in folders { try Data().write(to: url) } }
        rig.server.answer("POST playback/items/j1/stop", status: 503, [:] as [String: Any])
        _ = await rig.offline.prepareStream("j1", client: client)
        if !replace { for url in folders { try FileManager.default.removeItem(at: url) } }
        var replay = try #require(rig.offline.title("j1"))
        replay.downloadID = nil
        replay.state = .downloading(progress: 0)
        replay.positionTicks = 70
        await rig.offline.sendStream(replay, kind: .stop, report: replay.stopReport,
                                     client: client, generation: rig.offline.playbackGeneration)
        if replace {
            rig.server.answer("GET playback/items/j1", Fixture.playback("j1"))
            await rig.offline.download("j1", seriesId: "show", client: client)
        }
        rig.server.answer("POST playback/items/j1/stop", [:] as [String: Any])
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        for item in reopened.pendingPositions { _ = await reopened.retryPosition(item, client: client) }
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 70)
        #expect(reopened.pendingPositions.isEmpty)
    }

    @Test func aRecordRenamedForAnotherViewerIsNotAccepted() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        let folder = rig.folder.appending(path: "finished")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        var parts = file.lastPathComponent.components(separatedBy: "-")
        parts[0] = try #require(rig.offline.title("j2")?.positionOwner)
        try FileManager.default.moveItem(at: file, to: folder.appending(path: parts.joined(separator: "-")))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectViewer(client: lee, person: "lee", transport: rig.server)
        #expect(reopened.pendingPositions.isEmpty)
    }

    @Test func replacementAfterInterruptedCleanupDoesNotInheritSupersededProgress() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 10, sent: false)
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(title)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        let sam = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.server.answer("GET playback/items/j1", Fixture.playback("j1"))
        await reopened.download("j1", seriesId: "show", client: sam)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [80])
        for position in reopened.pendingPositions { _ = await reopened.retryPosition(position, client: sam) }
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 80)
    }

    @Test func mismatchedSessionCannotReceiveLiveReports() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.server.answer("GET auth/session", ["authenticated": true, "user": ["id": "lee", "name": "Lee", "isAdmin": false]])
        let title = try #require(rig.offline.title("j1"))
        await rig.offline.sendPlayback(title, kind: .progress, report: title.stopReport, client: client,
                                       generation: rig.offline.playbackGeneration)
        await rig.offline.sendStream(title, kind: .start, report: title.stopReport,
                                     client: client, generation: rig.offline.playbackGeneration)
        #expect(!rig.server.requests.contains { $0.hasPrefix("POST playback/") })
        #expect(rig.offline.title("j1")?.unsent == true)
    }

    @Test(arguments: [false, true])
    func manualAndStorageRemovalSaveOtherViewerProgress(makeRoom: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.update("j1") { $0.bytes = 5_000_000_000 }
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server, availableBytes: { 0 })
        library.selectSam(rig.server)
        library.played("j1", positionTicks: 50, sent: false)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        library.selectViewer(client: lee, person: "lee", transport: rig.server)
        if makeRoom {
            rig.server.answer("GET playback/items/j3", Fixture.playback("j3"))
            await library.download("j3", seriesId: nil, client: lee)
            let prompt = try #require(library.storagePrompt)
            await library.makeRoom(prompt, client: lee, protecting: nil)
        } else {
            await library.remove("j1")
        }
        #expect(library.title("j1") == nil)
        library.selectSam(rig.server)
        #expect(library.pendingPositions.map(\.positionTicks) == [50])
    }

    @Test func failedShelfRemovalKeepsTheCompletionOnDisk() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 10, sent: false)
        let title = try #require(rig.offline.title("j1"))
        let file = rig.folder.appending(path: "offline.json")
        let backup = rig.folder.appending(path: "backup")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        rig.offline.finishEpisode(title, positionTicks: 80)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await !rig.offline.deliverCompletion(for: "j1", client: client))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [80])
    }

    @Test func failedShelfWriteDoesNotExposeAnotherViewersPosition() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.played("j1", positionTicks: 20, sent: false)
        let file = rig.folder.appending(path: "offline.json")
        try FileManager.default.moveItem(at: file, to: rig.folder.appending(path: "backup"))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        #expect(rig.offline.title("j1")?.positionTicks == 0)
        try FileManager.default.removeItem(at: file)
        rig.offline.selectViewer(client: lee, person: "lee", transport: rig.server)
        #expect(OfflineShelf(directory: rig.folder).title("j1")?.positionTicks == 0)
    }

    @Test func replayStopIsOnDiskBeforeEarlierDeliveryResumes() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = DelayedStop(server: rig.server)
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: transport)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        library.selectViewer(client: client, person: "sam", transport: transport)
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, positionTicks: 10)
        let sending = Task { await library.deliverCompletion(for: "j1", client: client) }
        defer { transport.release() }
        try #require(await eventually { transport.waiting != nil })
        let beforeOpening = try #require(library.reportTicket("j1"))
        let opening = Task { await library.prepareStream("j1", client: client) }
        try #require(await eventually { library.reportTicket("j1") != beforeOpening })
        let ticket = try #require(library.reportTicket("j1"))
        var replay = first
        replay.downloadID = nil
        replay.state = .downloading(progress: 0)
        replay.positionTicks = Ticks.ticks(40)
        let final = Task {
            await library.sendStream(replay, kind: .stop, report: replay.stopReport,
                                     client: client, generation: library.playbackGeneration)
        }
        try #require(await eventually { library.reportTicket("j1") != ticket })
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingReplayPosition("j1") == Ticks.ticks(40))
        transport.release()
        #expect(await opening.value == Ticks.ticks(40))
        _ = await sending.value
        await final.value
        #expect(transport.positions == [10, Ticks.ticks(40)])
    }

    @Test func historyBecomingUnavailableAfterLaunchKeepsTheReplay() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(title, positionTicks: 80)
        try rig.blockCompletionWrites()
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        var replay = title
        replay.positionTicks = 20
        await rig.offline.sendStream(replay, kind: .stop, report: replay.stopReport,
                                     client: client, generation: rig.offline.playbackGeneration)
        let directory = rig.folder.appending(path: "finished")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: rig.folder.appending(path: "leftover"), to: directory)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [80, 20])
    }

    @Test(arguments: [true, false])
    func removalDuringDelayedDeliveryKeepsFinalStop(removeFirst: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(first, positionTicks: 10)
        var replacement = first
        replacement.downloadID = UUID()
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(replacement)
        let transport = DelayedStop(server: rig.server)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let replay = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: transport)
        replay.selectViewer(client: client, person: "sam", transport: transport)
        let sending = Task { await replay.deliverCompletion(for: "j1", client: client) }
        defer { transport.release() }
        try #require(await eventually { transport.waiting != nil })
        let earlier = replay.reportTicket("j1")
        let progress = Task {
            await replay.sendPlayback(replacement, kind: .progress, report: replacement.stopReport,
                                      client: client, generation: replay.playbackGeneration)
        }
        try #require(await eventually { replay.reportTicket("j1") != earlier })
        let ticket = replay.reportTicket("j1")
        if removeFirst { await replay.remove("j1") }
        replacement.positionTicks = 80
        let stop = Task {
            await replay.sendPlayback(replacement, kind: .stop, report: replacement.stopReport,
                                      client: removeFirst ? client : nil, generation: replay.playbackGeneration)
        }
        try #require(await eventually { replay.reportTicket("j1") != ticket })
        if !removeFirst { await replay.remove("j1") }
        transport.release()
        _ = await sending.value
        await progress.value
        await stop.value
        #expect(await replay.deliverCompletion(for: "j1", client: client))
        #expect(transport.positions.last == 80)
        if removeFirst { #expect(!rig.server.requested("POST playback/items/j1/progress")) }
    }

    @Test func finishingWhileAnEarlierStopIsSendingSuppressesTheWaitingProgress() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(first, positionTicks: 10)
        var replacement = first
        replacement.downloadID = UUID()
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(replacement)
        let transport = DelayedStop(server: rig.server)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let replay = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: transport)
        replay.selectViewer(client: client, person: "sam", transport: transport)
        let progress = Task {
            await replay.sendPlayback(replacement, kind: .progress, report: replacement.stopReport,
                                      client: client, generation: replay.playbackGeneration)
        }
        defer { transport.release() }
        try #require(await eventually { transport.waiting != nil })
        replay.finishEpisode(replacement, positionTicks: 80)
        transport.release()
        await progress.value
        #expect(transport.positions == [10, 80])
        #expect(!rig.server.requested("POST playback/items/j1/progress"))
        #expect(transport.pairingOnly == [true, true, true, true])
    }

    @Test func aDelayedReportCannotOvertakeTwoCompletedViewings() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        rig.offline.finishEpisode(first, positionTicks: 80)
        var replacement = first
        replacement.downloadID = UUID()
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.add(replacement)
        let replay = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        replay.selectSam(rig.server)
        replay.finishEpisode(replacement, positionTicks: 80)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        await replay.sendPlayback(replacement, kind: .progress, report: replacement.stopReport,
                                  client: client, generation: replay.playbackGeneration)
        await replay.sendPlayback(replacement, kind: .stop, report: replacement.stopReport,
                                  client: client, generation: replay.playbackGeneration)
        #expect(!rig.server.requested("POST playback/items/j1/progress"))
        #expect(rig.server.requests.filter { $0 == "POST playback/items/j1/stop" }.count == 2)
    }

    @Test func failedDeletionCannotResendAnOlderPosition() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                     deleteItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        library.selectSam(rig.server)
        let title = try #require(library.title("j1"))
        library.played("j1", positionTicks: 10, sent: false)
        library.finishEpisode(title, positionTicks: 80)
        // A failed removal is not a playable download. A replay uses the stream.
        #expect(library.playableURL("j1") == nil)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectSam(rig.server)
        #expect(reopened.playableURL("j1") == nil)
        #expect(reopened.pendingPositions.map(\.positionTicks) == [80])
        reopened.acknowledge(try #require(reopened.pendingPositions.first))
        let synced = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        synced.selectSam(rig.server)
        #expect(synced.pendingPositions.isEmpty)
    }

    @Test func latePlaybackEventsCannotRemoveAReplacementOrLoseTheFinalStop() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let title = try #require(rig.offline.title("j1"))
        var old = title
        old.downloadID = UUID()
        rig.offline.finishEpisode(old, positionTicks: 80)
        #expect(rig.offline.playableURL("j1") != nil)
        rig.offline.finishEpisode(title, positionTicks: 80)
        rig.offline.reported(title, kind: .progress, positionTicks: 40, sent: true)
        rig.offline.reported(old, kind: .stop, positionTicks: 80, sent: true)
        #expect(rig.offline.pendingPositions.first?.positionTicks == 80)
        rig.offline.reported(title, kind: .stop, positionTicks: 80, sent: true)
        #expect(rig.offline.pendingPositions.isEmpty)
    }
}

@MainActor
private class LibraryRig {
    let server = StubChurn()
    let folder = freshFolder()
    var offline: OfflineLibrary

    init(segments: [String: [String: Double]] = [:], next: String? = nil, savedEpisodes: Bool = false, duration: Double = 8) throws {
        let film = try #require(Bundle(for: PlayerFixture.self).url(forResource: "OfflineFixture", withExtension: "mp4"))
        var shelf = OfflineShelf(directory: folder)
        for id in ["j1", "j2"] {
            var item: [String: Any] = [
                "id": id, "name": "Film \(id)", "type": "Movie", "streamUrl": film.absoluteString,
                "playbackMethod": "direct", "quality": "medium", "runtimeTicks": Ticks.ticks(duration), "subtitles": [] as [Any],
            ]
            if id == "j1" {
                item["segments"] = segments
                if let next { item["nextEpisode"] = ["id": next, "name": "Next", "seasonNumber": 1, "episodeNumber": 2] }
            }
            if savedEpisodes {
                item["type"] = "Episode"
                item["seriesName"] = "Show"
                item["seasonNumber"] = 1
                item["episodeNumber"] = id == "j1" ? 1 : 2
                let playback = try JSONDecoder().decode(PlaybackItem.self, from: JSONSerialization.data(withJSONObject: item))
                var title = OfflineTitle(item: playback, seriesId: "show", addedAt: .now)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appending(path: id + ".mp4")
                try FileManager.default.copyItem(at: film, to: url)
                title.path = OfflineLibrary.homeRelative(url)
                title.downloadID = UUID()
                title.state = .ready
                try shelf.add(title)
            }
            server.answer("GET playback/items/\(id)", ["state": "ok", "item": item] as [String: Any])
            for kind in ["start", "progress", "stop"] {
                server.answer("POST playback/items/\(id)/\(kind)", [:] as [String: Any])
            }
        }
        offline = OfflineLibrary(directory: folder, sessions: nil, artwork: server)
        offline.selectSam(server)
    }

    func blockCompletionWrites() throws {
        let directory = folder.appending(path: "finished")
        try FileManager.default.moveItem(at: directory, to: folder.appending(path: "leftover"))
        try Data().write(to: directory)
    }

    func stop() {
        offline.invalidatePlayback()
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
private final class Rig: LibraryRig {
    let player: PhonePlayer
    private(set) var closed = 0
    private let window: UIWindow
    var controller: AVPlayerViewController? { player.controller }

    override init(segments: [String: [String: Double]] = [:], next: String? = nil,
                  savedEpisodes: Bool = false, duration: Double = 8) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        // This serialized suite is the sole owner of presentation windows in ChurnPhoneTests.
        window.windowLevel = .normal
        window.isHidden = false
        self.window = window
        player = PhonePlayer(presenter: { window.rootViewController })
        try super.init(segments: segments, next: next, savedEpisodes: savedEpisodes, duration: duration)
        player.closed = { [weak self] in self?.closed += 1 }
    }

    /// Plays a title, and waits until it's under way.
    func play(_ id: String = "j1") async throws -> ItemSession {
        try await play(PlayRequest(itemId: id, title: "Film"))
    }

    func play(_ request: PlayRequest, disconnected: Bool = false, stale: Int? = nil) async throws -> ItemSession {
        offline.onlineForPlayback = { !disconnected }
        player.present(request,
                       client: disconnected ? nil : ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: server),
                       offline: offline) { _ in stale }
        let session = try #require(player.session)
        let failed = session.failed
        session.failed = { Issue.record("Didn't play: \($0)"); failed($0) }
        try #require(await eventually { session.skipButton != nil && session.position > 0
            && self.controller?.player?.timeControlStatus == .playing })
        return session
    }

    /// What the system does as the small window opens.
    func dismissFullScreen() async {
        await withCheckedContinuation { done in window.rootViewController!.dismiss(animated: false) { done.resume() } }
    }

    override func stop() {
        player.closed = {}
        offline.invalidatePlayback()
        player.stop()
        window.isHidden = true
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
private final class DelayedStop: HTTPTransport {
    let server: StubChurn
    var waiting: CheckedContinuation<Void, Never>?
    var delayMetadata = false
    var positions: [Int] = []
    var pairingOnly: [Bool] = []
    init(server: StubChurn) { self.server = server }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if delayMetadata, request.url?.path.hasSuffix("/items/j1") == true { await withCheckedContinuation { waiting = $0 } }
        if request.url?.path.contains("/items/j1/") == true || request.url?.path.hasSuffix("/auth/session") == true {
            pairingOnly.append(!request.httpShouldHandleCookies && request.value(forHTTPHeaderField: "Authorization") == "Bearer token-sam")
        }
        if request.url?.path.hasSuffix("/j1/stop") == true, let body = request.httpBody,
           (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["positionTicks"] as? Int == 10 {
            await withCheckedContinuation { waiting = $0 }
        }
        if request.url?.path.hasSuffix("/j1/stop") == true, let body = request.httpBody,
           let ticks = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["positionTicks"] as? Int {
            positions.append(ticks)
        }
        return try await server.send(request)
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

private extension OfflineLibrary {
    func selectSam(_ server: StubChurn) {
        selectViewer(client: ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: server),
                     person: "sam", transport: server)
    }
}

private final class PlayerFixture: NSObject {}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
#endif
