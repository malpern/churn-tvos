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
    func advancingRemovesOnlyTheFinishedIPhoneDownloadAfterSync(skipCredits: Bool) async throws {
        let rig = try Rig(segments: ["outro": ["startSec": 0, "endSec": 8]], savedEpisodes: true)
        try await rig.run {
            let file = try #require(rig.offline.playableURL("j1"))
            let session = try await rig.play(PlayRequest(itemId: "j1", title: "Show"), disconnected: skipCredits)
            let failure = try #require(rig.lastFailure)
            if skipCredits {
                let button = try #require(session.skipButton?.button)
                try #require(await eventually { !button.isHidden })
                button.sendActions(for: .primaryActionTriggered)
            }
            try #require(await eventually(.seconds(15)) {
                rig.player.session?.request.itemId == "j2" && (rig.player.session?.position ?? 0) > 0
            })
            failure("Could not save the earlier episode")
            #expect(rig.controller?.presentedViewController == nil)
            let phone = UIDevice.current.userInterfaceIdiom == .phone
            #expect(rig.offline.playableURL("j2") != nil)
            if !skipCredits && phone {
                #expect(await eventually { rig.offline.title("j1") == nil })
                #expect(!FileManager.default.fileExists(atPath: file.path))
                return
            }
            #expect(rig.offline.playableURL("j1") != nil)
            guard phone else { return }
            try #require(await eventually { rig.offline.title("j1")?.unsent == true })
            await rig.player.session?.close()?.value
            rig.player.stop()
            let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
            let stop = try #require(reopened.title("j1"))
            #expect(stop.positionTicks >= Ticks.ticks(7.9))
            rig.server.offline = false
            let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(household()),
                                                           defaults: freshDefaults(), cookies: MemoryCookieJar(),
                                                           notices: FakeNotices(), activity: FakeActivity(),
                                                           offline: reopened, spotlight: nil))
            await model.start()
            #expect(rig.server.requested("PUT playback/items/j1/stop"))
            #expect(reopened.title("j1") == nil)
            #expect(OfflineShelf(directory: rig.folder).title("j1") == nil)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(reopened.playableURL("j2") != nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func successfulCommentaryPreventsDeletionByEarlierStop() async throws {
        let rig = try Rig(savedEpisodes: true)
        try await rig.run {
            let transport = WaitingForStop(rig.server)
            defer { transport.release() }
            let library = rig.offline
            let first = try #require(library.title("j1"))
            let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
            library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
            let stop = try #require(library.shelf.unsent.first)
            let sync = Task { await library.syncPosition(stop, client: client) }
            try #require(await eventually { transport.waiting != nil })
            _ = try await rig.play(PlayRequest(itemId: "j1", title: "Show", audio: 1))
            try #require(await eventually {
                library.title("j1")?.finishedViewing == nil && library.title("j1")?.positionID != stop.positionID
            })
            #expect(!rig.server.requested("POST playback/items/j1/start"))
            transport.release()
            #expect(await sync.value)
            #expect(await eventually { rig.server.requested("POST playback/items/j1/start") })
            #expect(library.playableURL("j1") != nil)
            #expect(library.title("j1")?.finishedViewing == nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func streamAfterRemovalWaitsForCommentaryStop() async throws {
        let rig = try Rig(savedEpisodes: true)
        try await rig.run {
            let transport = WaitingForStop(rig.server)
            defer { transport.release() }
            let library = rig.offline
            let first = try #require(library.title("j1"))
            let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
            let key = library.beginViewing(first.id, stream: true)
            await library.remove(first.id)
            let stop = Task {
                await library.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: client)
            }
            try #require(await eventually { transport.waiting != nil })
            _ = try await rig.play()
            #expect(!rig.server.requested("POST playback/items/j1/start"))
            transport.release()
            await stop.value
            try #require(await eventually { rig.server.requested("POST playback/items/j1/start") })
            #expect(rig.server.requests.first(where: { $0.hasPrefix("POST playback/") }) == "POST playback/items/j1/stop")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func removingSavedCopyDoesNotStopCommentaryReports() async throws {
        let rig = try Rig(savedEpisodes: true)
        try await rig.run {
            let session = try await rig.play(PlayRequest(itemId: "j1", title: "Show", audio: 1))
            try #require(await eventually { rig.server.requested("POST playback/items/j1/start") })
            await rig.offline.remove("j1")
            await session.close()?.value
            #expect(rig.server.requested("POST playback/items/j1/stop"))
            #expect(rig.offline.title("j1") == nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func completedCommentaryReplayIgnoresOldServerSeek() async throws {
        let rig = try Rig(savedEpisodes: true, duration: 100)
        try await rig.run {
            let library = rig.offline
            let first = try #require(library.title("j1"))
            let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
            library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(100), client: client)
            _ = try await rig.play(PlayRequest(itemId: "j1", title: "Show", audio: 1))
            try #require(await eventually { rig.server.requested("POST playback/items/j1/start") })
            let ticks = try #require(rig.server.body(of: "POST playback/items/j1/start")?["positionTicks"] as? Int)
            #expect(ticks < Ticks.ticks(4))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func lastSavedEpisodeStaysWhenThereIsNoNextEpisode() async throws {
        let rig = try Rig(segments: ["outro": ["startSec": 0, "endSec": 8]], savedEpisodes: true)
        try await rig.run {
            await rig.offline.remove("j2")
            let session = try await rig.play()
            let button = try #require(session.skipButton?.button)
            try #require(await eventually { !button.isHidden })
            button.sendActions(for: .primaryActionTriggered)
            try #require(await eventually { rig.closed == 1 })
            try #require(await eventually { rig.server.requested("POST playback/items/j1/stop") && rig.offline.title("j1")?.unsent == false })
            #expect(rig.offline.title("j1")?.finishedViewing == nil)
            #expect(rig.offline.playableURL("j1") != nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aNaturalEndWithTheNextDownloadRemovedKeepsTheEpisode() async throws {
        let rig = try Rig(savedEpisodes: true)
        try await rig.run {
            _ = try await rig.play()
            await rig.offline.remove("j2")
            try #require(await eventually(.seconds(15)) { rig.player.session == nil })
            try #require(await eventually { rig.server.requested("POST playback/items/j1/stop") && rig.offline.title("j1")?.unsent == false })
            #expect(rig.offline.title("j1")?.finishedViewing == nil)
            #expect(rig.offline.playableURL("j1") != nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingEarlyKeepsTheDownload() async throws {
        let rig = try Rig(savedEpisodes: true)
        try await rig.run {
            _ = try await rig.play()
            rig.player.stop()
            try #require(await eventually { rig.server.requested("POST playback/items/j1/stop") && rig.offline.title("j1")?.unsent == false })
            #expect(rig.offline.title("j1")?.finishedViewing == nil)
            #expect(rig.offline.playableURL("j1") != nil)
        }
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

private struct PairingReportCheck: HTTPTransport {
    let server: StubChurn

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        #expect(!request.httpShouldHandleCookies)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token-sam")
        return try await server.send(request)
    }
}

@MainActor
private final class WaitingForStop: HTTPTransport {
    let server: StubChurn
    private(set) var waiting: CheckedContinuation<Void, Never>?
    var passPut = false
    private var blocked = false
    private var released = false

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
    init(_ server: StubChurn) { self.server = server }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if passPut && request.httpMethod == "PUT" { return try await server.send(request) }
        guard !blocked else {
            Issue.record("Unexpected additional request to the delayed transport")
            throw URLError(.badServerResponse)
        }
        blocked = true
        if !released { await withCheckedContinuation { waiting = $0 } }
        return try await server.send(request)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct CompletionHistoryTests {
    @Test(.timeLimit(.minutes(1)))
    func signingOutDuringReplayDetachesThePlayer() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.offline.played("j1", positionTicks: 42, sent: false)
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: client,
                                  offline: rig.offline, churnPosition: nil, coordinate: { _, _ in })
        let controller = AVPlayerViewController()
        var removal: Task<Void, Never>?
        await session.start(in: controller) { player in
            player.play()
            removal = Task { await rig.offline.removeAll() }
        }
        await removal?.value
        #expect(controller.player?.currentItem == nil)
        #expect(session.close() == nil)
        await session.closingReport?.value
    }

    @Test(.timeLimit(.minutes(1)))
    func signingOutWhileAStreamIsOpeningAbandonsPlayback() async throws {
        let rig = try LibraryRig()
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: client,
                                  offline: rig.offline, churnPosition: nil, coordinate: { _, _ in })
        let controller = AVPlayerViewController()
        let start = Task { await session.start(in: controller) }
        try #require(await eventually { transport.waiting != nil })
        await rig.offline.removeAll()
        transport.release()
        await start.value
        await session.close()?.value
        #expect(controller.player == nil)
        #expect(!rig.server.requests.contains { $0.hasPrefix("POST playback/") })
    }

    @Test(.timeLimit(.minutes(1)))
    func cookiePlaybackDoesNotChangePairedDownloads() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        let paired = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.offline.finishEpisode(first, viewing: rig.offline.beginViewing(first.id), ticks: 42, client: paired)
        let pending = rig.offline.title(first.id)
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        rig.offline.sessionCookie = { $0.signedIn(with: "sam-cookie").sessionCookie }
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show", audio: 1), client: client,
                                  offline: rig.offline, churnPosition: nil, coordinate: { _, _ in })
        let controller = AVPlayerViewController()
        await session.start(in: controller)
        await session.close()?.value
        #expect(rig.server.requested("POST playback/items/j1/start"))
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(rig.offline.title(first.id) == pending)
        #expect(rig.server.queries.contains { $0.contains("quality=medium") })
    }

    @Test(.timeLimit(.minutes(1)))
    func endingBeforeFirstReplaySampleStillCleansUp() async throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.offline.played("j1", positionTicks: 42, sent: false)
        let controller = AVPlayerViewController()
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show", startSeconds: 7.99),
                                  client: client, offline: rig.offline, churnPosition: nil, coordinate: { _, _ in })
        var next: NextEpisode?
        session.ended = { next = $0 }
        await session.start(in: controller)
        let advanced = await eventually { next?.id == "j2" }
        session.close()
        await session.closingReport?.value
        #expect(advanced)
        #expect(rig.offline.title("j1") == nil)
        #expect(rig.server.requests.filter { $0.hasSuffix("/start") || $0.hasSuffix("/stop") }
                == ["POST playback/items/j1/start", "PUT playback/items/j1/stop"])
    }

    @Test(.timeLimit(.minutes(1)))
    func replayCannotProceedWithoutSavingTheNewPosition() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let pending = try #require(library.shelf.unsent.first)
        let path = rig.folder.appending(path: "offline.json")
        let backup = rig.folder.appending(path: "saved")
        try FileManager.default.moveItem(at: path, to: backup)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: client,
                                  offline: library, churnPosition: nil, coordinate: { _, _ in })
        let controller = AVPlayerViewController()
        var failed = false
        session.failed = { _ in failed = true }
        await session.start(in: controller)
        #expect(failed)
        #expect(controller.player?.rate == 0)
        #expect(!rig.server.requested("POST playback/items/j1/start"))
        await session.close()?.value
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: backup, to: path)
        #expect(library.title("j1") == pending)
        #expect(OfflineShelf(directory: rig.folder).title("j1") == pending)
    }

    @Test func failedCommentaryLeavesPendingCompletionAlone() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        rig.server.forget("GET playback/items/j1")
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show", audio: 1),
                                  client: client, offline: library, churnPosition: nil, coordinate: { _, _ in })
        var failed = false
        session.failed = { _ in failed = true }
        await session.start(in: AVPlayerViewController())
        await session.close()?.value
        await session.closingReport?.value
        #expect(failed)
        #expect(library.title("j1") == stop)
    }

    @Test func pausingBeforeTheFirstFrameDoesNotTimeOutTheReplay() {
        let start = ContinuousClock.now
        var replay = ItemSession.ReplayStart(previous: 0, started: start)
        let paused = replay.timedOut(at: start + .seconds(60), paused: true)
        let resumed = replay.timedOut(at: start + .seconds(61), paused: false)
        let moved = replay.advanced(to: 0.2, playing: true)
        #expect(!paused)
        #expect(!resumed)
        #expect(moved)
        var buffering = ItemSession.ReplayStart(previous: 0, started: start)
        let stalled = buffering.timedOut(at: start + .seconds(31), paused: false)
        #expect(stalled)
    }

    @Test func backwardSeekDuringStartupDoesNotDiscardReplay() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        var start = ItemSession.ReplayStart(previous: 6)
        let jumped = start.advanced(to: 1, playing: false)
        #expect(!jumped)
        let moved = start.advanced(to: 1.25, playing: true)
        try #require(moved)
        let replay = library.beginViewing(first.id)
        var resumed = first
        resumed.positionTicks = Ticks.ticks(1.25)
        await library.reportPlayback(first, viewing: replay, kind: .start, report: resumed.stopReport, client: client, online: false)
        await library.reportPlayback(first, viewing: replay, kind: .stop, report: resumed.stopReport, client: client, online: false)
        #expect(await library.syncPosition(stop, client: client))
        #expect(library.title("j1")?.positionTicks == resumed.positionTicks)
        #expect(library.playableURL("j1") != nil)
    }

    @Test func commentaryRetryKeepsItsPlaybackSessionAfterRestart() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let commentary = PlaybackReport(positionTicks: 42, playSessionId: "commentary", mediaSourceId: "second",
                                        isPaused: true, playbackMethod: "transcode")
        rig.server.lose("POST playback/items/j1/stop")
        await library.reportPlayback(first, viewing: library.beginViewing(first.id), kind: .stop, report: commentary, client: client)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let retry = try #require(reopened.shelf.unsent.first)
        #expect(await reopened.syncPosition(retry, client: client))
        let body = try #require(rig.server.body(of: "POST playback/items/j1/stop"))
        #expect(body["playSessionId"] as? String == "commentary")
        #expect(body["mediaSourceId"] as? String == "second")
        #expect(body["playbackMethod"] as? String == "transcode")
    }

    @Test func refreshBeforeReporterCloses() async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let title = try #require(library.title("j1"))
        let slow = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:transport)
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        let key = library.beginViewing(title.id, client:client)
        let start = Task { await library.reportPlayback(title, viewing:key, kind:.start, report:title.stopReport, client:slow) }
        try #require(await eventually { transport.waiting != nil })
        library.finishEpisode(title,viewing:key,ticks:42,client:client,awaitingClose:true)
        let pending = try #require(library.shelf.unsent.first)
        let refresh = Task { await library.syncPosition(pending,client:client) }
        transport.release()
        await start.value
        _ = await refresh.value
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
        await library.reportPlayback(title,viewing:key,kind:.stop,report:title.stopReport,client:client)
        #expect(library.title(title.id) == nil)
    }

    @Test(arguments:[false,true]) func openingDuringLegacyStop(replay:Bool) async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        transport.passPut = true
        defer { transport.release() }
        rig.server.answer("PUT playback/items/j1/stop",status:405,[:])
        let library = rig.offline
        let title = try #require(library.title("j1"))
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:transport)
        library.finishEpisode(title,viewing:library.beginViewing(title.id),ticks:42,client:client)
        let pending = try #require(library.shelf.unsent.first)
        let refresh = Task { await library.syncPosition(pending,client:client) }
        try #require(await eventually { transport.waiting != nil })
        let key = UUID()
        library.openingDownload(title.id,key:key,client:client)
        transport.release()
        _ = await refresh.value
        #expect(library.title(title.id) == pending)
        if replay { library.beginViewing(title.id,key:key,client:client) }
        library.finishedOpening(title.id,key:key)
        if replay {
            var newer = title
            newer.positionTicks = 18
            await library.reportPlayback(title,viewing:key,kind:.start,report:newer.stopReport,client:client,online:false)
        }
        #expect(library.title(title.id)?.positionTicks == (replay ? 18 : 0))
        #expect(library.title(title.id)?.finishedViewing == nil)
    }

    @Test func closingBeforeAdvancementResumesDeferredSync() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        let opening = UUID()
        library.openingDownload(first.id, key: opening)
        #expect(await library.syncPosition(stop, client: client))
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
        let retry = try #require(library.finishedOpening(first.id, key: opening))
        await retry.value
        #expect(library.title(first.id) == nil)
    }

    @Test func anotherPairingCannotReplaceAnUnsentCompletion() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        let lee = client.signedIn(with: "token-lee")
        library.selectPairing(lee)
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: lee,
                                  offline: library, churnPosition: 42, coordinate: { _, _ in })
        #expect(session.resumePosition(stop, server: 42) == 42)
        let key = library.beginViewing(first.id)
        await library.reportPlayback(first, viewing: key, kind: .start, report: first.stopReport, client: lee)
        library.finishEpisode(first, viewing: key, ticks: 14, client: lee)
        await library.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: lee)
        #expect(library.title(first.id) == stop)
        #expect(rig.server.requested("POST playback/items/j1/start"))
        #expect(rig.server.requested("POST playback/items/j1/stop"))
    }

    @Test func failedReopenAppliesPendingAcknowledgementOnlyOnce() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        let sync = Task { await library.syncPosition(stop, client: client) }
        try #require(await eventually { transport.waiting != nil })
        let opening = UUID()
        library.openingDownload(first.id, key: opening)
        transport.release()
        #expect(await sync.value)
        #expect(library.playableURL(first.id) != nil)
        library.finishedOpening(first.id, key: opening)
        #expect(library.title(first.id) == nil)
        #expect(library.shelf.unsent.isEmpty)
    }

    @Test func successfulReplayRetiresOldReceipt() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let key = library.beginViewing(first.id)
        library.finishEpisode(first, viewing: key, ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        let sync = Task { await library.syncPosition(pending, client: client) }
        try #require(await eventually { transport.waiting != nil })
        let opening = UUID()
        library.openingDownload(first.id, key: opening)
        transport.release()
        #expect(await sync.value)
        let receipt = rig.folder.appending(path: "ack-" + key.uuidString)
        #expect(FileManager.default.fileExists(atPath: receipt.path))
        library.beginViewing(first.id, key: opening)
        library.finishedOpening(first.id, key: opening)
        await library.reportPlayback(first, viewing: opening, kind: .start, report: first.stopReport, client: client, online: false)
        #expect(!FileManager.default.fileExists(atPath: receipt.path))
    }

    @Test func queuedStreamStopPrecedesTheNextViewing() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let slow = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let normal = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let key = library.beginViewing(first.id, stream: true)
        let progress = Task {
            await library.reportPlayback(first, viewing: key, kind: .progress, report: first.stopReport, client: slow)
        }
        try #require(await eventually { transport.waiting != nil })
        let last = PlaybackReport(positionTicks: 42, playSessionId: "old", mediaSourceId: nil,
                                  isPaused: true, playbackMethod: "direct")
        let closing = Task { await library.reportPlayback(first, viewing: key, kind: .stop, report: last, client: normal) }
        try #require(await eventually { library.title("j1")?.positionTicks == 42 })
        let replay = library.beginViewing(first.id)
        let starting = Task {
            await library.reportPlayback(first, viewing: replay, kind: .start, report: first.stopReport, client: normal)
        }
        try #require(await eventually { library.title("j1")?.positionTicks == 0 })
        transport.release()
        await progress.value
        await closing.value
        await starting.value
        #expect(rig.server.requests.suffix(2) == ["POST playback/items/j1/stop", "POST playback/items/j1/start"])
        #expect(library.title("j1")?.positionTicks == 0)
    }

    @Test(arguments: [false, true])
    func playbackCanReportWithUnwritableStorageAndNoEarlierPendingStop(stream: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let first = try #require(library.title("j1"))
        let path = rig.folder.appending(path: "offline.json")
        try FileManager.default.moveItem(at: path, to: rig.folder.appending(path: "backup"))
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let key = library.beginViewing(first.id, stream: stream)
        for kind in [PlaybackReport.Kind.start, .progress, .stop] {
            await library.reportPlayback(first, viewing: key, kind: kind, report: first.stopReport, client: client)
        }
        #expect(rig.server.requests.count == 3)
        #expect(rig.server.requests.last == "POST playback/items/j1/stop")
    }

    @Test func obsoleteStartupCannotBlockCurrentPositionSync() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        var old = try #require(library.title("j1"))
        old.downloadID = UUID()
        library.selectPairing(ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server))
        library.played("j1", positionTicks: 42, sent: false)
        let latest = try #require(library.shelf.unsent.first)
        let key = library.beginViewing(old.id)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        await library.reportPlayback(old, viewing: key, kind: .stop, report: old.stopReport, client: client)
        #expect(await library.syncPosition(latest, client: client))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 42)
    }

    @Test func queuedProgressCannotReachServerAfterRemovingTheDownload() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        var progress = first
        progress.positionTicks = 12
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let key = library.beginViewing(first.id)
        let start = Task {
            await library.reportPlayback(first, viewing: key, kind: .start, report: first.stopReport, client: client)
        }
        try #require(await eventually { transport.waiting != nil })
        let normal = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let oldReport = Task {
            await library.reportPlayback(first, viewing: key, kind: .progress, report: progress.stopReport, client: normal)
        }
        try #require(await eventually { library.title(first.id)?.positionTicks == 12 })
        await library.remove(first.id)
        transport.release()
        await start.value
        await oldReport.value
        #expect(!rig.server.requested("POST playback/items/j1/progress"))
    }

    @Test func lateProgressCannotReopenAStoppedViewing() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let key = library.beginViewing(first.id)
        var last = first
        last.positionTicks = 42
        await library.reportPlayback(first, viewing: key, kind: .stop, report: last.stopReport, client: client)
        for kind in [PlaybackReport.Kind.progress, .start] {
            await library.reportPlayback(first, viewing: key, kind: kind, report: first.stopReport, client: client)
        }
        #expect(OfflineShelf(directory: rig.folder).title(first.id)?.positionTicks == 42)
        #expect(rig.server.requests.last == "POST playback/items/j1/stop")
    }

    @Test func zeroLengthReplayKeepsCompletionEligibleForCleanup() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        let replay = library.beginViewing(first.id)
        await library.reportPlayback(first, viewing: replay, kind: .stop, report: first.stopReport, client: nil)
        #expect(OfflineShelf(directory: rig.folder).title(first.id) == stop)
        #expect(await library.syncPosition(stop, client: client))
        #expect(library.title(first.id) == nil)
    }

    @Test func refreshingDuringFailedProgressDoesNotStopActivePlayback() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let refresh = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let key = library.beginViewing(first.id)
        rig.server.lose("POST playback/items/j1/progress")
        let progress = Task {
            await library.reportPlayback(first, viewing: key, kind: .progress, report: first.stopReport, client: client)
        }
        try #require(await eventually { transport.waiting != nil })
        let pending = try #require(library.shelf.unsent.first)
        let sync = Task { await library.syncPosition(pending, client: refresh) }
        await Task.yield()
        transport.release()
        await progress.value
        #expect(await sync.value)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        #expect(library.title("j1")?.unsent == true)
        await library.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: refresh)
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(library.title("j1")?.unsent == false)
    }

    @Test func tokenlessClientCannotAcknowledgeAPairedRestart() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let paired = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let unsigned = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        library.selectPairing(paired)
        let first = try #require(library.title("j1"))
        var initial = first
        initial.positionTicks = 42
        await library.reportPlayback(first, viewing: library.beginViewing(first.id), kind: .stop,
                                     report: initial.stopReport, client: paired, online: false)
        let key = library.beginViewing(first.id)
        await library.reportPlayback(first, viewing: key, kind: .start, report: first.stopReport, client: unsigned)
        #expect(!rig.server.requested("POST playback/items/j1/start"))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let latest = try #require(reopened.shelf.unsent.first)
        #expect(latest.positionTicks == 42)
        #expect(latest.positionID != nil)
        #expect(await reopened.syncPosition(latest, client: unsigned))
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        #expect(await reopened.syncPosition(latest, client: paired))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 42)
    }

    @Test func secondViewerDelaysButDoesNotLoseAnAcknowledgement() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        let sync = Task { await library.syncPosition(pending, client: client) }
        try #require(await eventually { transport.waiting != nil })
        let key = UUID()
        library.openingDownload(first.id, key: key)
        transport.release()
        #expect(await sync.value)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        library.selectPairing(lee)
        library.beginViewing(first.id, key: key)
        library.finishedOpening(first.id, key: key)
        #expect(library.playableURL(first.id) != nil)
        await library.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: lee)
        #expect(library.title(first.id) == nil)
    }

    @Test func unpairedViewingStaysLocalAfterRestart() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        let key = rig.offline.beginViewing(first.id)
        var current = first
        for kind in [PlaybackReport.Kind.start, .progress, .stop] {
            current.positionTicks += 14
            await rig.offline.reportPlayback(first, viewing: key, kind: kind, report: current.stopReport, client: nil)
        }
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let pending = try #require(reopened.shelf.unsent.first)
        #expect(pending.positionTicks == 42)
        #expect(reopened.ownsPosition(pending, client: nil))
        let cookie = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        #expect(!reopened.ownsPosition(pending, client: cookie))
        let other = reopened.beginViewing(first.id)
        await reopened.reportPlayback(first, viewing: other, kind: .start,
                                      report: first.stopReport, client: cookie)
        #expect(reopened.title(first.id) == pending)
        await reopened.reportPlayback(first, viewing: other, kind: .stop,
                                      report: first.stopReport, client: cookie, online: false)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await reopened.syncPosition(pending, client: client))
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
    }

    @Test(arguments: [true, false])
    func evictedLocalOnlyHistoryCanBeReplaced(legacy: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        try FileManager.default.removeItem(at: #require(rig.offline.playableURL("j1")))
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.update("j1") {
            $0.positionPairing = legacy ? nil : Data()
            $0.unsent = true
            $0.positionTicks = 42
        }
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        await reopened.download("j1", seriesId: "show", client: client)
        let copy = try #require(reopened.title("j1"))
        #expect(copy.localResumeTicks == 42)
        #expect(!copy.unsent)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
    }

    @Test func stopDuringReplacementSurvives() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let slow = WaitingForStop(rig.server)
        defer { slow.release() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: slow)
        library.selectPairing(client)
        try FileManager.default.removeItem(at: #require(library.playableURL("j1")))
        let replacing = Task { await library.download("j1", seriesId: "show", client: client) }
        try #require(await eventually { slow.waiting != nil })
        library.played("j1", positionTicks: 42, sent: false)
        let pending = try #require(library.shelf.unsent.first)
        slow.release()
        await replacing.value
        #expect(library.shelf.unsent.first == pending)
    }

    @Test func finalStopReportsStorageFailure() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        library.sessionCookie = { $0.signedIn(with:"cookie").sessionCookie }
        library.onlineForPlayback = { false }
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: client,
                                  offline: library, churnPosition: nil, coordinate: { _, _ in })
        let controller = AVPlayerViewController()
        await session.start(in: controller) { _ in }
        var warned = false
        session.failed = { _ in warned = true }
        let folder = try #require(FileManager.default.contentsOfDirectory(at: rig.folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("resume-") })
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        await session.close()?.value
        #expect(warned)
    }

    @Test func legacyDownloadsStillAdvance() throws {
        let rig = try LibraryRig(savedEpisodes:true,secondSeries:nil)
        defer { rig.stop() }
        let path = rig.folder.appending(path:"offline.json")
        var rows = try #require(JSONSerialization.jsonObject(with:Data(contentsOf:path)) as? [[String:Any]])
        for index in rows.indices { rows[index]["seriesId"] = nil }
        try JSONSerialization.data(withJSONObject:rows).write(to:path)
        let reopened = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(reopened.next(after:"j1")?.id == "j2")
    }

    @Test func failedFirstWriteAndStopWarns() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        var title = try #require(library.title("j1"))
        title.positionTicks = 99
        let manager = FileManager.default
        let path = rig.folder.appending(path:"offline.json")
        let saved = rig.folder.appending(path:"saved")
        try manager.moveItem(at:path,to:saved)
        try manager.createDirectory(at:path,withIntermediateDirectories:false)
        rig.server.offline = true
        var warned = false
        await library.reportPlayback(title,viewing:library.beginViewing(title.id,client:client),kind:.stop,
                                     report:title.stopReport,client:client) { warned = true }
        try manager.removeItem(at:path)
        try manager.moveItem(at:saved,to:path)
        let reopened = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(warned || reopened.title(title.id)?.positionTicks == 99)
    }

    @Test func readOnlyAcknowledgedStopDoesNotReplay() async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        let title = try #require(library.title("j1"))
        library.finishEpisode(title,viewing:library.beginViewing(title.id),ticks:42,client:client)
        await library.remove(title.id)
        let folder = rig.folder.appending(path:"pending-stops")
        try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
        await library.syncLocalPositions(client)
        let reopened = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(reopened.retiredPosition("j1",client:client) == nil)
        await reopened.syncLocalPositions(client)
        #expect(rig.server.requests.filter { $0 == "PUT playback/items/j1/stop" }.count == 1)
    }

    @Test func readOnlyResumeCannotOverrideNewerPairedStop() async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let library = rig.offline
        let sam = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        let lee = sam.signedIn(with:"lee")
        func watch(_ client: ChurnClient, _ ticks:Int) async throws {
            library.selectPairing(client)
            var title = try #require(library.title("j1"))
            title.positionTicks = ticks
            await library.reportPlayback(title,viewing:library.beginViewing(title.id,client:client),kind:.stop,
                                         report:title.stopReport,client:client,online:false)
        }
        try await watch(sam, 11)
        try await watch(lee, 22)
        library.selectPairing(sam)
        _ = await library.syncPosition(try #require(library.title("j1")),client:sam)
        let folder = try #require(FileManager.default.contentsOfDirectory(at:rig.folder,includingPropertiesForKeys:nil)
            .first { $0.lastPathComponent.hasPrefix("resume-") })
        try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
        try await watch(lee, 33)
        let reopened = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        let latest = try #require(reopened.title("j1"))
        #expect(latest.positionTicks == 33)
        #expect(reopened.localResume(latest,client:lee) == nil)
        await reopened.syncLocalPositions(lee)
        _ = await reopened.syncPosition(latest,client:lee)
        #expect(rig.server.requests.filter { $0 == "POST playback/items/j1/stop" }.count == 2)
    }

    @Test func pairedReplaySurvivesReadOnlyOutbox() async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        let library = rig.offline
        let title = try #require(library.title("j1"))
        library.finishEpisode(title,viewing:library.beginViewing(title.id),ticks:42,client:client)
        await library.remove(title.id)
        await library.download(title.id,seriesId:"show",client:client)
        let url = rig.folder.appending(path:"new.mp4")
        try Data([1]).write(to:url)
        library.fileArrived(title.id,at:url,response:HTTPURLResponse(url:StubChurn.baseURL,statusCode:200,httpVersion:nil,headerFields:nil))
        library.finished(title.id,error:nil)
        var copy = try #require(library.title(title.id))
        try #require(library.retiredPosition(title.id,client:client) == 0)
        let folder = rig.folder.appending(path:"pending-stops")
        try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
        copy.positionTicks = 99
        await library.reportPlayback(copy,viewing:library.beginViewing(title.id,client:client),kind:.stop,report:copy.stopReport,client:client,online:false)
        let restored = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(restored.title(title.id)?.positionTicks == 99)
        #expect(restored.retiredPosition(title.id,client:client) == nil)
        await restored.syncLocalPositions(client)
        _ = await restored.syncPosition(try #require(restored.title(title.id)),client:client)
        await restored.remove(title.id)
        #expect(restored.title(title.id) == nil)
        let reopened = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        await reopened.syncLocalPositions(client)
        #expect(reopened.retiredPosition(title.id,client:client) == nil)
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
    }

    @Test func rotatingCookieCannotPairAStopWithAnotherViewer() async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL:StubChurn.baseURL, transport:rig.server)
        let sam = try #require(client.signedIn(with:"sam").sessionCookie)
        let lee = try #require(client.signedIn(with:"lee").sessionCookie)
        library.sessionCookie = { _ in sam }
        var title = try #require(library.title("j1"))
        title.positionTicks = 77
        await library.reportPlayback(title,viewing:library.beginViewing("j1",client:client),
                                     kind:.stop,report:title.stopReport,client:client,online:false)
        var reads = 0
        library.sessionCookie = { _ in
            reads += 1
            return reads == 2 ? lee : sam
        }
        await library.syncLocalPositions(client)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        library.sessionCookie = { _ in sam }
        await library.syncLocalPositions(client)
        #expect(rig.server.requested("POST playback/items/j1/stop"))
    }

    @Test(arguments:[true,false]) func detailsStayInsideTheirFolder(resume:Bool) async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let manager = FileManager.default
        let id = try #require(rig.offline.title("j1")?.downloadID)
        let folder = rig.folder.appending(path:resume ? "resume-"+id.uuidString : "art")
        let isolated = rig.folder.appending(path:"isolated")
        try manager.createDirectory(at:isolated,withIntermediateDirectories:true)
        try manager.createSymbolicLink(at:folder,withDestinationURL:isolated)
        let sentinel = isolated.appending(path:resume ? "646576696365" : "j1.jpg")
        try Data([1]).write(to:sentinel)
        if resume {
            var title = try #require(rig.offline.title("j1"))
            title.positionTicks = 77
            await rig.offline.reportPlayback(title, viewing:rig.offline.beginViewing("j1",client:nil),
                kind:.stop,report:title.stopReport,client:nil,online:false)
            #expect(try Data(contentsOf:sentinel) == Data([1]))
        } else {
            #expect(rig.offline.artwork("j1") == nil)
        }
        await rig.offline.remove("j1")
        #expect(manager.fileExists(atPath:sentinel.path))
    }

    @Test(arguments:[true,false], [true,false]) func streamStopAroundTransferCompletion(early:Bool, streamFirst:Bool) async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        await library.remove("j1")
        let viewing = UUID()
        if streamFirst { library.beginViewing("j1",key:viewing,stream:true,client:client) }
        await library.download("j1",seriesId:"show",client:client)
        var title = try #require(library.title("j1"))
        try #require(!title.isReady)
        if !streamFirst { library.beginViewing("j1",key:viewing,stream:true,client:client) }
        title.positionTicks = 77
        func stop() async {
            await library.reportStream("j1",viewing:viewing,kind:.stop,report:title.stopReport,client:client,online:false)
        }
        if early {
            await stop()
            let session = ItemSession(request:PlayRequest(itemId:"j1",title:"Show"), client:client,
                                      offline:library, churnPosition:nil, coordinate:{ _,_ in })
            #expect(session.resumePosition(library.title("j1"),server:12) == 77)
        }
        let url = rig.folder.appending(path:"arrival.mp4")
        try Data([1]).write(to:url)
        library.fileArrived("j1",at:url,response:HTTPURLResponse(url:StubChurn.baseURL,statusCode:200,httpVersion:nil,headerFields:nil))
        library.finished("j1",error:nil)
        if !early { await stop() }
        let reopened = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(reopened.title("j1")?.positionTicks == 77)
        #expect(reopened.title("j1")?.unsent == true)
    }

    @Test(arguments:[true,false]) func delayedReplacementUsesAcknowledgedStop(syncFirst:Bool) async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let slow = WaitingForStop(rig.server)
        defer { slow.release() }
        let library = rig.offline
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        let delayed = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:slow)
        var original = try #require(library.title("j1"))
        original.positionTicks = 77
        await library.reportPlayback(original,viewing:library.beginViewing("j1",client:client),kind:.stop,report:original.stopReport,client:client,online:false)
        await library.remove("j1")
        let download = Task { await library.download("j1",seriesId:"show",client:delayed) }
        try #require(await eventually { slow.waiting != nil })
        if syncFirst { await library.syncLocalPositions(client) }
        slow.release()
        await download.value
        await library.syncLocalPositions(client)
        #expect(library.title("j1")?.positionTicks == 77)
        #expect(library.retiredPosition("j1",client:client) == nil)
    }

    @Test func corruptSideRecordDoesNotBlockRemoval() async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let id = try #require(rig.offline.title("j1")?.downloadID)
        let folder = rig.folder.appending(path:"resume-"+id.uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data("{".utf8).write(to:folder.appending(path:"bad"))
        await rig.offline.remove("j1")
        #expect(rig.offline.title("j1") == nil)
    }

    @Test func failedRemovalThenAutoDelete() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                     deleteItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        await library.remove(first.id)
        #expect(library.title(first.id)?.isReady == true)
        let restored = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        _ = await restored.syncPosition(try #require(restored.title("j1")),client:client)
        #expect(restored.title("j1") == nil)
        let next = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(next.retiredPosition("j1",client:client) == nil)
        await next.syncLocalPositions(client)
        #expect(rig.server.requests.filter { $0 == "PUT playback/items/j1/stop" }.count == 1)
    }

    @Test(arguments:[true,false]) func failedRemovalPreservesUnsentHistory(replay:Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                     deleteItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = library.shelf.unsent
        await library.remove(first.id)
        #expect(library.title(first.id)?.isReady == true)
        let index = rig.folder.appending(path:"offline.json")
        let contents = try Data(contentsOf:index)
        try Data("{".utf8).write(to:index)
        let damaged = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        await damaged.syncLocalPositions(client)
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
        try contents.write(to:index)
        if replay {
            let folder = rig.folder.appending(path:"pending-stops")
            try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
            var newer = first
            newer.positionTicks = 83
            let key = library.beginViewing(first.id,client:client)
            await library.reportPlayback(first,viewing:key,kind:.start,report:newer.stopReport,client:client,online:false)
            let restored = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
            #expect(restored.retiredPosition(first.id,client:client) == nil)
            #expect(restored.title(first.id)?.positionTicks == 83)
            _ = await restored.syncPosition(try #require(restored.title("j1")), client:client)
            await restored.remove("j1")
            #expect(restored.title("j1") == nil)
            let reopened = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
            await reopened.syncLocalPositions(client)
            #expect(!rig.server.requested("PUT playback/items/j1/stop"))
            return
        }
        try FileManager.default.removeItem(at: #require(rig.offline.playableURL(first.id)))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        await reopened.download(first.id, seriesId: nil, client: client.signedIn(with: "other"))
        #expect(library.shelf.unsent == pending)
        #expect(reopened.retiredPosition(first.id,client:client) == 0)
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
    }

    @Test func queuedDownloadCannotStartAfterSignOut() async throws {
        let rig = await PhoneRig.ready()
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let pending = try #require(rig.model.download("j1",seriesId:nil))
        rig.model.signOut()
        await pending.value
        #expect(!rig.churn.requested("GET playback/items/j1"))
    }

    @Test(arguments: [true, false])
    func manualRemovalKeepsOnlyTheViewersReport(paired: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: paired ? "token-sam" : nil, transport: rig.server)
        let library = rig.offline
        library.sessionCookie = { $0.signedIn(with: "first").sessionCookie }
        var title = try #require(library.title("j1"))
        title.positionTicks = 55
        await library.reportPlayback(title, viewing: library.beginViewing(title.id, client: client), kind: .stop,
                                     report: title.stopReport, client: client, online: false)
        await library.remove(title.id)
        #expect(library.title(title.id) == nil)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.sessionCookie = { $0.signedIn(with: "first").sessionCookie }
        await reopened.syncLocalPositions(ChurnClient(baseURL: StubChurn.baseURL, token: "different", transport: rig.server))
        let route = "POST playback/items/j1/stop"
        #expect(!rig.server.requested(route))
        if paired { await reopened.download(title.id, seriesId: nil, client: client) }
        await reopened.syncLocalPositions(client)
        if paired { #expect(reopened.title(title.id)?.positionTicks == 55) }
        await reopened.syncLocalPositions(client)
        #expect(rig.server.requests.filter { $0 == route }.count == 1)
        #expect(rig.server.body(of: route)?["positionTicks"] as? Int == 55)
    }

    @Test(arguments: [true,false]) func replacementDuringSync(rotated: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        var title = try #require(library.title("j1"))
        title.positionTicks = 55
        await library.reportPlayback(title, viewing: library.beginViewing(title.id), kind: .stop,
                                     report: title.stopReport, client: client, online: false)
        let other = ChurnClient(baseURL: StubChurn.baseURL, token: "other", transport: rig.server)
        if rotated { try FileManager.default.removeItem(at: #require(library.playableURL(title.id))) }
        else { await library.remove(title.id) }
        await library.download(title.id, seriesId: nil, client: rotated ? other : client)
        try #require(library.title(title.id)?.downloadID != title.downloadID)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let slow = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let sync = Task { await library.syncLocalPositions(slow) }
        try #require(await eventually { transport.waiting != nil })
        let key = UUID()
        library.openingDownload(title.id, key: key, client: client)
        transport.release()
        await sync.value
        library.finishedOpening(title.id, key: key)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let copy = try #require(reopened.title(title.id))
        let session = ItemSession(request:PlayRequest(itemId:title.id,title:"Show"), client:client,
                                  offline:reopened, churnPosition:nil, coordinate:{ _,_ in })
        #expect(session.resumePosition(copy, server:nil) == 55)
        #expect(reopened.retiredPosition(title.id, client:other) == nil)
    }

    @Test func changingBearerInvalidatesOpening() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        let key = UUID()
        rig.offline.selectPairing(client)
        rig.offline.openingDownload("j1", key: key, client: client)
        #expect(rig.offline.isOpening("j1", key: key))
        rig.offline.selectPairing(client.signedIn(with: "lee"))
        #expect(rig.offline.openingChangedAccount("j1", key: key))
    }

    @Test func offlineFirstStopWarnsWhenShelfCannotSave() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        let title = try #require(library.title("j1"))
        let file = rig.folder.appending(path: "offline.json")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        var warned = false
        await library.reportPlayback(title, viewing: library.beginViewing(title.id), kind: .stop,
                                     report: title.stopReport, client: client, online: false) { warned = true }
        #expect(warned)
    }

    @Test func commentaryStopIsDurableWhileWaitingForStart() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let slow = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: transport)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        var title = try #require(library.title("j1"))
        let key = library.beginViewing(title.id, stream: true, client: client)
        await library.remove(title.id)
        let start = Task { await library.reportStream(title.id, viewing:key, kind:.start, report:title.stopReport, client:slow) }
        try #require(await eventually { transport.waiting != nil })
        let previous = library.reportTicket(title.id)
        title.positionTicks = 77
        let stop = Task { await library.reportPlayback(title, viewing:key, kind:.stop, report:title.stopReport, client:client) }
        try #require(await eventually { library.reportTicket(title.id) != previous })
        #expect(library.retiredPosition(title.id,client:client) == 77)
        transport.release()
        await start.value
        await stop.value
        #expect(library.retiredPosition(title.id,client:client) == nil)
    }

    @Test(arguments: [204,404,405])
    func retiredCompletionClearsOnlyTheServerSeed(status: Int) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let library = rig.offline
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        await library.remove(first.id)
        var response = Fixture.playback(first.id)
        var item = try #require(response["item"] as? [String:Any])
        item["positionTicks"] = 23
        response["item"] = item
        rig.server.answer("GET playback/items/j1", response)
        await library.download(first.id, seriesId: first.seriesId, client: client)
        try #require(library.title(first.id)?.positionTicks == 23)
        rig.server.answer("PUT playback/items/j1/stop", status: status, [:])
        await library.syncLocalPositions(client)
        #expect(rig.server.requested("POST playback/items/j1/stop") == (status != 204))
        #expect(library.retiredPosition(first.id, client: client) == nil)
        #expect(library.title(first.id)?.positionTicks == 0)
    }

    @Test(arguments: ["other", nil] as [String?])
    func sameNameIsInsufficient(second: String?) throws {
        let rig = try LibraryRig(savedEpisodes: true, secondSeries: second)
        defer { rig.stop() }
        #expect(rig.offline.next(after: "j1") == nil)
    }

    @Test func liveStopUpdatesReplacement() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        var title = try #require(library.title("j1"))
        let key = library.beginViewing(title.id, stream: true, client: client)
        await library.remove(title.id)
        rig.server.answer("GET playback/items/j1", Fixture.playback(title.id))
        await library.download(title.id, seriesId: title.seriesId, client: client)
        try #require(library.title(title.id) != nil)
        title.positionTicks = 77
        await library.reportStream(title.id, viewing: key, kind: .stop, report: title.stopReport, client: client, outlivedCopy: true)
        #expect(library.title(title.id)?.positionTicks == 77)
        #expect(library.retiredPosition(title.id, client: client) == nil)
    }

    @Test(arguments: ["offline","lost","disk"]) func commentaryAdvancesAfterManualRemoval(mode:String) async throws {
        let confirmed = mode == "lost"
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        var title = try #require(library.title("j1"))
        let key = library.beginViewing(title.id, stream: true, client: client)
        title.positionTicks = 55
        await library.reportPlayback(title, viewing: key, kind: .progress, report: title.stopReport, client: client, online: confirmed)
        await library.remove(title.id)
        let folder = rig.folder.appending(path:"pending-stops")
        if mode == "disk" {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath:folder.path)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath:folder.path) }
        if confirmed { rig.server.lose("POST playback/items/j1/stop") }
        title.positionTicks = 77
        await library.reportPlayback(title, viewing: key, kind: .stop, report: title.stopReport, client: client)
        if mode == "disk" {
            await library.syncLocalPositions(client)
            #expect(!rig.server.requested("POST playback/items/j1/stop"))
            #expect(library.retiredPosition(title.id,client:client) == 77)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath:folder.path)
            await library.syncLocalPositions(client)
        }
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        await reopened.syncLocalPositions(client)
        let route = "POST playback/items/j1/stop"
        #expect(rig.server.requests.filter { $0 == route }.count == (confirmed ? 2 : 1))
        #expect(rig.server.body(of: route)?["positionTicks"] as? Int == 77)
    }

    @Test func leftoverDetailsCannotFollowANewDownload() async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let manager = FileManager.default
        let folder = rig.folder.appending(path:"captions")
        let file = folder.appending(path:"j1.vtt")
        try manager.createDirectory(at:folder, withIntermediateDirectories:true)
        try Data("old".utf8).write(to:file)
        try manager.setAttributes([.posixPermissions:0o500],ofItemAtPath:folder.path)
        defer { try? manager.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
        await rig.offline.removeAll()
        try #require(manager.fileExists(atPath:file.path))
        try manager.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path)
        let client = ChurnClient(baseURL:StubChurn.baseURL, token:"new", transport:rig.server)
        await rig.offline.download("j1",seriesId:"show",client:client)
        try #require(rig.offline.title("j1") != nil)
        #expect(rig.offline.captions("j1") == nil)
    }

    @Test func failedOutboxCleanupRetainsSignOutMarker() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let defaults = freshDefaults()
        let directory = rig.folder.appending(path: "pending-stops")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                     deleteItem: { _ in throw CocoaError(.fileWriteUnknown) }, defaults: defaults)
        library.prepareSignOut()
        #expect(defaults.bool(forKey: "pendingShelfSignOut"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "new", transport: rig.server)
        let title = try #require(rig.offline.title("j1"))
        let key = library.beginViewing(title.id, stream: true, client: client)
        await library.reportStream(title.id, viewing: key, kind: .stop, report: title.stopReport, client: client)
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        _ = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server, defaults: defaults)
        #expect(!defaults.bool(forKey: "pendingShelfSignOut"))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func unreadableShelfSurvivesPendingSignOut() throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let defaults = freshDefaults()
        defaults.set(true, forKey: "pendingShelfSignOut")
        let file = rig.folder.appending(path: "offline.json")
        let backup = try Data(contentsOf: file)
        let damaged = Data("[".utf8)
        try damaged.write(to: file)
        func reopen() -> OfflineLibrary {
            OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server, defaults: defaults)
        }
        for path in ["art/j1.jpg","captions/j1.vtt"] {
            let url = rig.folder.appending(path:path)
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data("old".utf8).write(to:url)
        }
        let inaccessible = reopen()
        #expect(inaccessible.playableURL("j1") == nil)
        #expect(inaccessible.artwork("j1") == nil)
        #expect(inaccessible.captions("j1") == nil)
        #expect(try Data(contentsOf: file) == damaged)
        #expect(defaults.bool(forKey: "pendingShelfSignOut"))
        try backup.write(to: file)
        let recovered = reopen()
        #expect(recovered.playableURL("j1") == nil)
        recovered.reconcile(recovered.shelf.titles, running: [])
        #expect(recovered.shelf.titles.isEmpty)
    }

    @Test(arguments:[true,false]) func linkedReceiptsCannotAuthorizeDeletion(shelf:Bool) async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let manager = FileManager.default
        let library = rig.offline
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        let item = try #require(library.title("j1"))
        let key = library.beginViewing(item.id)
        library.finishEpisode(item,viewing:key,ticks:42,client:client)
        let other = rig.folder.appending(path:"other")
        try manager.createDirectory(at:other,withIntermediateDirectories:true)
        let file = other.appending(path:key.uuidString)
        try Data([1]).write(to:file)
        if shelf {
            try manager.createSymbolicLink(at:rig.folder.appending(path:"ack-"+key.uuidString),withDestinationURL:file)
        } else {
            await library.remove(item.id)
            try manager.createSymbolicLink(at:rig.folder.appending(path:"stop-receipts"),withDestinationURL:other)
        }
        let restored = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        if shelf { #expect(restored.title(item.id)?.unsent == true) }
        else {
            #expect(restored.retiredPosition(item.id,client:client) == 0)
            await restored.syncLocalPositions(client)
            #expect(rig.server.requested("PUT playback/items/j1/stop"))
        }
        #expect(manager.fileExists(atPath:file.path))
    }

    @Test(arguments:[true,false]) func noFrameAfterRemovingPendingCompletion(cancel:Bool) async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token:"sam", transport:rig.server)
        let title = try #require(library.title("j1"))
        library.finishEpisode(title,viewing:library.beginViewing(title.id),ticks:42,client:client)
        await library.remove(title.id)
        let session = ItemSession(request:PlayRequest(itemId:"j1",title:"Show"), client:client,
                                  offline:library, churnPosition:nil, coordinate:{ _,_ in })
        let controller = AVPlayerViewController()
        var opened = false
        let task = Task { @MainActor in
            await session.start(in:controller) { _ in
                opened = true
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                else { Task { @MainActor in session.close() } }
            }
        }
        await task.value
        if cancel { #expect(controller.player?.currentItem == nil) }
        await session.closingReport?.value
        #expect(opened)
        #expect(!rig.server.requested("POST playback/items/j1/start"))
        #expect(library.retiredPosition(title.id,client:client) == 0)
    }

    @Test func noFrameDoesNotReplaceCookieResume() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        library.sessionCookie = { $0.signedIn(with: "sam").sessionCookie }
        var first = try #require(library.title("j1"))
        first.positionTicks = Ticks.ticks(3)
        await library.reportPlayback(first, viewing: library.beginViewing(first.id,client:client), kind:.stop,
                                     report:first.stopReport, client:client, online:false)
        let session = ItemSession(request:PlayRequest(itemId:"j1",title:"Show"), client:client,
                                  offline:library, churnPosition:nil, coordinate:{ _,_ in })
        let controller = AVPlayerViewController()
        await session.start(in:controller) { _ in Task { @MainActor in session.close() } }
        await session.close()?.value
        await session.closingReport?.value
        #expect(!rig.server.requested("POST playback/items/j1/start"))
        #expect(library.localResume(first,client:client,server:0) == first.positionTicks)
    }

    @Test func signOutHidesFilesEvenWhenDeletionFails() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                     deleteItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        await library.removeAll()
        #expect(library.playableURL("j1") == nil)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        #expect(reopened.playableURL("j1") == nil)
        #expect(reopened.title("j1") == nil)
        #expect(reopened.shelf.title("j1")?.removalRequested == true)
        reopened.reconcile(reopened.shelf.titles, running: [])
        #expect(reopened.shelf.title("j1") == nil)
    }

    @Test func clientlessViewingWhilePairedIsLocal() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        let library = rig.offline
        library.selectPairing(client)
        var first = try #require(library.title("j1"))
        first.positionTicks = 55
        await library.reportPlayback(first, viewing: library.beginViewing(first.id), kind: .stop,
                                     report: first.stopReport, client: nil)
        let local = try #require(library.title(first.id))
        #expect(local.positionTicks == 55)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.selectPairing(client)
        let player = ItemSession(request: PlayRequest(itemId:first.id, title:"Show"), client:nil,
                                 offline:reopened, churnPosition:nil, coordinate:{ _,_ in })
        #expect(player.resumePosition(reopened.title(first.id), server:nil) == 55)
        _ = await library.syncPosition(local, client: client)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
    }

    @Test(arguments: ["stream","progress","disk","original","readonly","twice"])
    func rotatedCookieDoesNotTrapEvictedCopy(mode: String) async throws {
        let stream = mode == "stream"
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        library.sessionCookie = { $0.signedIn(with: "first").sessionCookie }
        var first = try #require(library.title("j1"))
        first.positionTicks = 55
        await library.reportPlayback(first, viewing: library.beginViewing(first.id, client: client), kind: .stop,
                                     report: first.stopReport, client: client, online: false)
        try FileManager.default.removeItem(at: #require(library.playableURL(first.id)))
        library.sessionCookie = { $0.signedIn(with: "other").sessionCookie }
        await library.download(first.id, seriesId: nil, client: client)
        #expect(library.title(first.id)?.downloadID != first.downloadID)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.sessionCookie = { $0.signedIn(with: "first").sessionCookie }
        if mode == "twice" {
            for ticks in [71,82] {
                first.positionTicks = ticks
                let key = reopened.beginViewing(first.id, stream:true, client:client)
                await reopened.reportStream(first.id,viewing:key,kind:.stop,report:first.stopReport,client:client)
            }
            let current = try #require(reopened.title(first.id))
            #expect(reopened.localResume(current,client:client) == 82)
            return
        }
        if mode == "disk" || mode == "readonly" {

            let url = rig.folder.appending(path: "replacement.mp4")
            try Data([1]).write(to: url)
            reopened.fileArrived(first.id, at: url, response: HTTPURLResponse(url: StubChurn.baseURL, statusCode: 200, httpVersion: nil, headerFields: nil))
            reopened.finished(first.id, error: nil)
            try #require(reopened.playableURL(first.id) != nil)
            var copy = try #require(reopened.title(first.id))
            if mode == "readonly" {
                let folder = rig.folder.appending(path:"pending-stops")
                try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:folder.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
                copy.positionTicks = 88
                await reopened.reportPlayback(copy,viewing:reopened.beginViewing(copy.id,client:client),
                                              kind:.stop,report:copy.stopReport,client:client)
                await reopened.remove(copy.id)
                let next = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
                next.sessionCookie = reopened.sessionCookie
                await next.syncLocalPositions(client)
                #expect(next.retiredPosition(copy.id,client:client) == nil)
                #expect(rig.server.requests.filter { $0 == "POST playback/items/j1/stop" }.count == 1)
                return
            }
            let id = try #require(copy.downloadID)
            let folder = rig.folder.appending(path:"resume-" + id.uuidString)
            try Data([1]).write(to:folder)
            copy.positionTicks = 88
            let key = reopened.beginViewing(copy.id, client: client)
            await reopened.reportPlayback(copy, viewing:key, kind:.stop, report:copy.stopReport, client:client)
            try #require(reopened.localResume(copy, client:client) == 88)
            await reopened.syncLocalPositions(client)
            #expect(!rig.server.requested("POST playback/items/j1/stop"))
            try FileManager.default.removeItem(at:folder)
            await reopened.syncLocalPositions(client)
            #expect(rig.server.requests.filter { $0 == "POST playback/items/j1/stop" }.count == 1)
            #expect(rig.server.body(of:"POST playback/items/j1/stop")?["positionTicks"] as? Int == 88)
            return
        }
        if mode == "progress" {
            let key = reopened.beginViewing(first.id, stream:true, client:client)
            first.positionTicks = 77
            await reopened.reportStream(first.id, viewing:key, kind:.progress, report:first.stopReport, client:client)
            let retry = OfflineLibrary(directory:rig.folder, sessions:nil, artwork:rig.server)
            retry.sessionCookie = reopened.sessionCookie
            #expect(retry.retiredPosition(first.id, client:client) == 77)
            await retry.syncLocalPositions(client)
            #expect(rig.server.body(of:"POST playback/items/j1/stop")?["positionTicks"] as? Int == 77)
            return
        }
        if stream {
            let session = ItemSession(request:PlayRequest(itemId:"j1",title:"Show"), client:client,
                                      offline:reopened, churnPosition:nil, coordinate:{ _,_ in })
            #expect(session.resumePosition(reopened.title(first.id), server:10) == 55)
            first.positionTicks = 77
            let key = reopened.beginViewing(first.id, stream: true, client: client)
            await reopened.reportStream(first.id, viewing: key, kind: .start, report: first.stopReport, client: client)
            #expect(session.resumePosition(reopened.title(first.id), server:10) == 55)
            rig.server.lose("POST playback/items/j1/stop")
            await reopened.reportStream(first.id, viewing: key, kind: .stop, report: first.stopReport, client: client)
        }
        let retry = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        retry.sessionCookie = reopened.sessionCookie
        #expect(retry.retiredPosition("j1", client: client) == (stream ? 77 : 55))
        await retry.syncLocalPositions(client)
        #expect(rig.server.requests.filter { $0 == "POST playback/items/j1/stop" }.count == (stream ? 2 : 1))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == (stream ? 77 : 55))
        if !stream {
            let copy = try #require(reopened.title(first.id))
            #expect(reopened.localResume(copy, client:client) == 55)
        }
    }

    @Test func missingVideoAloneDoesNotAcknowledgeACompletion() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.offline.finishEpisode(first, viewing: rig.offline.beginViewing(first.id), ticks: 42, client: client)
        try FileManager.default.removeItem(at: #require(rig.offline.playableURL(first.id)))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let stop = try #require(reopened.shelf.unsent.first)
        await reopened.download(first.id, seriesId: first.seriesId, client: client.signedIn(with: "another"))
        let replacement = try #require(reopened.title(first.id))
        #expect(replacement.downloadID != stop.downloadID)
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
        let recovered = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        await recovered.syncLocalPositions(client)
        #expect(rig.server.requested("PUT playback/items/j1/stop"))
        #expect(recovered.title(first.id) == replacement)
        #expect(recovered.retiredPosition(first.id, client: client) == nil)
    }

    @Test func switchingCookieDuringPreparationAbandonsTheDownload() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        rig.offline.onlineForPlayback = { false }
        let network = URLSession(configuration: .ephemeral)
        defer { network.invalidateAndCancel() }
        let cookies = try #require(network.configuration.httpCookieStorage)
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: URLSessionTransport(session: network))
        cookies.setCookie(try #require(client.signedIn(with: "sam-cookie").sessionCookie))
        let other = try #require(client.signedIn(with: "lee-cookie").sessionCookie)
        let controller = AVPlayerViewController()
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: client,
                                  offline: rig.offline, churnPosition: nil, coordinate: { _, _ in })
        var errors = 0
        session.failed = { _ in errors += 1 }
        await session.start(in: controller) { _ in cookies.setCookie(other) }
        #expect(errors == 1)
        #expect(controller.player?.currentItem == nil)
        session.close()
        await session.closingReport?.value
        let first = try #require(rig.offline.title("j1"))
        #expect(rig.offline.localResume(first, client: client) == nil)
    }

    @Test(arguments: [true, false])
    func reconnectRestoresOnlyTheOriginalViewerOnLegacyDownloads(cookie: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        var shelf = OfflineShelf(directory: rig.folder)
        try shelf.update("j1") { $0.downloadID = nil }
        let sam = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: cookie ? nil : "lee", transport: rig.server)
        func open() -> OfflineLibrary {
            let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
            library.sessionCookie = { $0.signedIn(with: "lee-cookie").sessionCookie }
            return library
        }
        let library = open()
        var title = try #require(library.title("j1"))
        library.finishEpisode(title, viewing: library.beginViewing(title.id), ticks: Ticks.ticks(8), client: sam)
        let pending = library.shelf.unsent
        library.selectPairing(lee)
        title.positionTicks = 42
        await library.reportPlayback(title, viewing: library.beginViewing(title.id, client: lee),
                                     kind: .stop, report: title.stopReport, client: lee, online: false)
        let reopened = open()
        reopened.selectPairing(sam)
        await reopened.syncLocalPositions(sam)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        reopened.selectPairing(lee)
        var transfer = try #require(reopened.title("j1"))
        transfer.state = .downloading(progress:0.2)
        let session = ItemSession(request:PlayRequest(itemId:"j1",title:"Show"),client:lee,
                                  offline:reopened,churnPosition:nil,coordinate:{ _,_ in })
        #expect(session.resumePosition(transfer,server:5) == 42)
        #expect(reopened.localResume(title, client: lee, server: 5) == 42)
        await reopened.syncLocalPositions(lee)
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(reopened.localResume(title, client: lee, server: 5) == 5)
        #expect(reopened.shelf.unsent == pending)
    }

    @Test func cookieResumeStaysWithTheSameSessionAcrossLaunches() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let cookies = try #require(session.configuration.httpCookieStorage)
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: URLSessionTransport(session: session))
        let first = try #require(rig.offline.title("j1"))
        cookies.setCookie(try #require(client.signedIn(with: "sam-cookie").sessionCookie))
        var current = first
        current.positionTicks = 42
        await rig.offline.reportPlayback(first, viewing: rig.offline.beginViewing(first.id), kind: .stop,
                                         report: current.stopReport, client: client, online: false)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        #expect(reopened.localResume(first, client: client) == 42)
        cookies.setCookie(try #require(client.signedIn(with: "another-cookie").sessionCookie))
        #expect(reopened.localResume(first, client: client) == nil)
        current.positionTicks = 14
        await reopened.reportPlayback(first, viewing: reopened.beginViewing(first.id, client: client), kind: .stop,
                                      report: current.stopReport, client: client, online: false)
        #expect(reopened.localResume(first, client: client) == 14)
        cookies.setCookie(try #require(client.signedIn(with: "sam-cookie").sessionCookie))
        #expect(reopened.localResume(first, client: client) == 42)
        #expect(reopened.shelf.unsent.isEmpty)
    }

    @Test func lateCookieProgressCannotReplaceTheStopAndSuccessRestoresServerResume() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: transport)
        let cookie = try #require(client.signedIn(with: "sam-cookie").sessionCookie)
        let library = rig.offline
        library.sessionCookie = { _ in cookie }
        let first = try #require(library.title("j1"))
        var final = first
        final.positionTicks = 42
        let key = library.beginViewing(first.id, client: client)
        let stop = Task {
            await library.reportPlayback(first, viewing: key, kind: .stop, report: final.stopReport, client: client)
        }
        try #require(await eventually { transport.waiting != nil })
        await library.reportPlayback(first, viewing: key, kind: .progress, report: first.stopReport, client: client)
        #expect(library.localResume(first, client: client) == 42)
        transport.release()
        await stop.value
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        reopened.sessionCookie = { _ in cookie }
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: client,
                                  offline: reopened, churnPosition: nil, coordinate: { _, _ in })
        #expect(session.resumePosition(first, server: 99) == 99)
        #expect(session.resumePosition(first, server: nil) == 42)
    }

    @Test func itemScopedCookieCannotChangeTheReportAccount() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let jar = try #require(session.configuration.httpCookieStorage)
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: URLSessionTransport(session: session))
        let cookie = try #require(client.signedIn(with: "sam-cookie").sessionCookie)
        jar.setCookie(cookie)
        var properties = try #require(cookie.properties)
        properties[.path] = "/api/v1/playback/items/j1"
        properties[.value] = "other-cookie"
        jar.setCookie(try #require(HTTPCookie(properties: properties)))
        #expect(client.automaticSessionCookie == nil)
    }

    @Test(arguments: [404, 405, 200])
    func unsupportedCompletionDoesNotBlockAnOrdinaryStop(status: Int) async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        library.selectPairing(client)
        library.played("j2", positionTicks: 13, sent: false)
        rig.server.answer("PUT playback/items/j1/stop", status: status, [:] as [String: Any])
        let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(household()),
                               defaults: freshDefaults(), cookies: MemoryCookieJar(), notices: FakeNotices(),
                               activity: FakeActivity(), offline: library, spotlight: nil))
        await model.start()
        #expect(library.title("j1")?.unsent == (status == 200))
        #expect(rig.server.requested("POST playback/items/j1/stop") == (status != 200))
        #expect(library.playableURL("j1") != nil)
        #expect(rig.server.requested("POST playback/items/j2/stop"))
        #expect(library.title("j2")?.unsent == false)
    }

    @Test func linkedOutboxIsNotUsed() throws {
        let rig = try LibraryRig()
        defer { rig.stop() }
        let manager = FileManager.default
        let other = rig.folder.appending(path:"other")
        try manager.createDirectory(at:other,withIntermediateDirectories:true)
        try manager.createSymbolicLink(at:rig.folder.appending(path:"pending-stops"),withDestinationURL:other)
        let sentinel = other.appending(path:"recover-other")
        try Data([1]).write(to:sentinel)
        _ = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(manager.fileExists(atPath:sentinel.path))
    }

    @Test func suspendedDownloadCannotSwitchPairings() async throws {
        let rig = try LibraryRig()
        defer { rig.stop() }
        let library = rig.offline
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let slow = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:transport)
        library.selectPairing(slow)
        let first = Task { await library.download("j1",seriesId:nil,client:slow) }
        try #require(await eventually { transport.waiting != nil })
        library.selectPairing(ChurnClient(baseURL:StubChurn.baseURL,token:"lee",transport:rig.server))
        transport.release()
        await first.value
        #expect(library.title("j1") == nil)
    }

    @Test func suspendedPreparationDoesNotBlockNextAccount() async throws {
        let rig = try LibraryRig()
        defer { rig.stop() }
        let library = rig.offline
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let slow = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:transport)
        let first = Task { await library.download("j1",seriesId:nil,client:slow) }
        try #require(await eventually { transport.waiting != nil })
        library.prepareSignOut()
        let next = ChurnClient(baseURL:StubChurn.baseURL,token:"lee",transport:rig.server)
        await library.download("j1",seriesId:nil,client:next)
        #expect(rig.server.requested("GET playback/items/j1"))
        transport.release()
        await first.value
    }

    @Test(arguments:[true,false]) func replayAfterRemovalSurvivesTermination(readOnly: Bool) async throws {
        let rig = try LibraryRig(savedEpisodes:true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL:StubChurn.baseURL,token:"sam",transport:rig.server)
        var item = try #require(library.title("j1"))
        library.finishEpisode(item,viewing:library.beginViewing(item.id),ticks:42,client:client)
        await library.remove(item.id)
        let next = library.beginViewing(item.id,stream:true,client:client)
        item.positionTicks = 77
        let folder = rig.folder.appending(path:"pending-stops")
        if readOnly { try FileManager.default.setAttributes([.posixPermissions:0o500],ofItemAtPath:folder.path) }
        defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path) }
        var warned = false
        await library.reportStream(item.id,viewing:next,kind:.start,report:item.stopReport,client:client) { warned = true }
        #expect(warned == readOnly)
        let restored = OfflineLibrary(directory:rig.folder,sessions:nil,artwork:rig.server)
        #expect(restored.retiredPosition(item.id,client:client) == (readOnly ? nil : 77))
        await restored.syncLocalPositions(client)
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
    }

    @Test func damagedReceiptDoesNotBlockAnotherCompletion() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        for id in ["j1", "j2"] {
            let episode = try #require(library.title(id))
            library.finishEpisode(episode, viewing: library.beginViewing(id), ticks: 42, client: client)
        }
        let first = try #require(library.shelf.unsent.first?.finishedViewing)
        try Data([2]).write(to: rig.folder.appending(path: "ack-" + first.uuidString))
        let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(household()),
                               defaults: freshDefaults(), cookies: MemoryCookieJar(), notices: FakeNotices(),
                               activity: FakeActivity(), offline: library, spotlight: nil))
        await model.start()
        #expect(rig.server.requested("PUT playback/items/j1/stop"))
        #expect(library.title("j1") == nil)
        #expect(rig.server.requested("PUT playback/items/j2/stop"))
        #expect(library.title("j2") == nil)
    }

    @Test func liveStopRetryUsesThePersistedPositionID() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let first = try #require(rig.offline.title("j1"))
        rig.server.lose("POST playback/items/j1/stop")
        await rig.offline.reportPlayback(first, viewing: rig.offline.beginViewing(first.id), kind: .stop,
                                         report: first.stopReport, client: client)
        let recovered = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let pending = try #require(recovered.shelf.unsent.first)
        let id = try #require(pending.positionID)
        #expect(await recovered.syncPosition(pending, client: client))
        #expect(rig.server.queries == Array(repeating: "viewing=" + id.uuidString, count: 2))
        #expect(recovered.playableURL(first.id) != nil)
    }

    @Test func ordinaryStopRetriesOnlyTheShelfWrite() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let first = try #require(library.title("j1"))
        await library.reportPlayback(first, viewing: library.beginViewing(first.id), kind: .stop,
                                     report: first.stopReport, client: client, online: false)
        let pending = try #require(library.shelf.unsent.first)
        let path = rig.folder.appending(path: "offline.json")
        let backup = rig.folder.appending(path: "saved")
        try FileManager.default.moveItem(at: path, to: backup)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(await library.syncPosition(pending, client: client))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: backup, to: path)
        let recovered = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        for stop in recovered.shelf.unsent { _ = await recovered.syncPosition(stop, client: client) }
        #expect(rig.server.requests.count == 1)
        #expect(OfflineShelf(directory: rig.folder).unsent.isEmpty)
    }

    @Test func unwritablePositionDoesNotBlockAnotherCompletion() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let second = try #require(library.title("j2"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.finishEpisode(second, viewing: library.beginViewing(second.id), ticks: 42, client: client)
        let path = rig.folder.appending(path: "offline.json")
        try FileManager.default.moveItem(at: path, to: rig.folder.appending(path: "saved"))
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        library.selectPairing(ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server))
        library.played("j1", positionTicks: 3, sent: false)
        let model = PhoneModel(services: PhoneServices(transport: rig.server, store: MemoryPairingStore(household()),
                               defaults: freshDefaults(), cookies: MemoryCookieJar(), notices: FakeNotices(),
                               activity: FakeActivity(), offline: library, spotlight: nil))
        await model.start()
        #expect(rig.server.requested("PUT playback/items/j2/stop"))
        #expect(library.playableURL("j2") == nil)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: rig.folder.appending(path: "saved"), to: path)
        await model.refresh()
        #expect(library.title("j2") == nil)
        #expect(rig.server.requests.filter { $0 == "PUT playback/items/j2/stop" }.count == 1)
    }

    @Test func savedCompletionCanSyncWhenShelfIsUnwritable() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let first = try #require(rig.offline.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        rig.offline.finishEpisode(first, viewing: rig.offline.beginViewing(first.id), ticks: 42, client: client)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let pending = try #require(reopened.shelf.unsent.first)
        let path = rig.folder.appending(path: "offline.json")
        try FileManager.default.moveItem(at: path, to: rig.folder.appending(path: "saved"))
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(await reopened.syncPosition(pending, client: client))
        #expect(rig.server.body(of: "PUT playback/items/j1/stop")?["positionTicks"] as? Int == 42)
        #expect(reopened.playableURL("j1") == nil)
        #expect(reopened.title(first.id) == pending)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: rig.folder.appending(path: "saved"), to: path)
        let restored = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        #expect(restored.title("j1") == nil)
        #expect(await restored.syncPosition(pending, client: client))
        #expect(rig.server.requests.count == 1)
    }

    @Test(arguments: ["none","saved","removed"])
    func queuedStreamStartMustPrecedeItsStop(mode: String) async throws {
        let downloaded = mode != "none"
        let rig = try LibraryRig(savedEpisodes: downloaded)
        defer { rig.stop() }
        let library = rig.offline
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let slow = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let report = PlaybackReport(positionTicks: 42, playSessionId: "stream", mediaSourceId: nil, isPaused: true, playbackMethod: "direct")
        let old = library.beginViewing("j1", stream: true)
        let previous = Task { await library.reportStream("j1", viewing: old, kind: .stop, report: report, client: slow) }
        try #require(await eventually { transport.waiting != nil })
        if mode == "removed" {
            let title = try #require(library.title("j1"))
            library.finishEpisode(title,viewing:library.beginViewing(title.id),ticks:42,client:client)
            await library.remove(title.id)
        }
        let key = library.beginViewing("j1", stream: true)
        func send(_ kind: PlaybackReport.Kind) async {
            let report = PlaybackReport(positionTicks: kind == .start ? 5 : 42, playSessionId:"stream", mediaSourceId:nil, isPaused:true, playbackMethod:"direct")
            if let title = library.title("j1") {
                await library.reportPlayback(title, viewing: key, kind: kind, report: report, client: client)
            } else {
                await library.reportStream("j1", viewing: key, kind: kind, report: report, client: client)
            }
        }
        let before = library.reportTicket("j1")
        let start = Task { await send(.start) }
        try #require(await eventually { library.reportTicket("j1") != before })
        let ticket = library.reportTicket("j1")
        let stop = Task { await send(.stop) }
        try #require(await eventually { library.reportTicket("j1") != ticket })
        library.beginViewing("j1")
        transport.release()
        await previous.value
        await start.value
        await stop.value
        #expect(rig.server.requests == ["POST playback/items/j1/stop", "POST playback/items/j1/start", "POST playback/items/j1/stop"])
    }

    @Test func expiredStreamCallbacksCannotOvertakeTheNextStream() async throws {
        let rig = try LibraryRig()
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let report = PlaybackReport(positionTicks: 42, playSessionId: "stream", mediaSourceId: nil, isPaused: true, playbackMethod: "direct")
        let key = library.beginViewing("j1", stream: true)
        await library.reportStream("j1", viewing: key, kind: .stop, report: report, client: client)
        await library.reportStream("j1", viewing: key, kind: .progress, report: report, client: client)
        let next = library.beginViewing("j1", stream: true)
        await library.reportStream("j1", viewing: next, kind: .start, report: report, client: client)
        await library.reportStream("j1", viewing: key, kind: .progress, report: report, client: client)
        #expect(rig.server.requests == ["POST playback/items/j1/stop", "POST playback/items/j1/start"])
    }

    @Test func pairedPlaybackCanReplaceLocalOnlyPosition() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        var first = try #require(rig.offline.title("j1"))
        first.positionTicks = 77
        await rig.offline.reportPlayback(first, viewing: rig.offline.beginViewing(first.id), kind: .stop,
                                         report: first.stopReport, client: nil)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        reopened.selectPairing(client)
        var start = first
        start.positionTicks = 17
        let key = reopened.beginViewing(first.id)
        await reopened.reportPlayback(first, viewing: key, kind: .start, report: start.stopReport, client: client, online: false)
        #expect(reopened.title("j1")?.positionTicks == 17)
        #expect(reopened.title("j1")?.localResumeTicks == 77)
        reopened.finishEpisode(first, viewing: key, ticks: 42, client: client)
        await reopened.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: client)
        #expect(reopened.title("j1") == nil)
        #expect(rig.server.body(of: "PUT playback/items/j1/stop")?["positionTicks"] as? Int == 42)
    }

    @Test func offlineStopIsSavedBeforeAnEarlierRequestReturns() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let key = library.beginViewing(first.id)
        let start = Task { await library.reportPlayback(first, viewing: key, kind: .start, report: first.stopReport, client: client) }
        try #require(await eventually { transport.waiting != nil })
        var end = first
        end.positionTicks = 42
        let stop = Task { await library.reportPlayback(first, viewing: key, kind: .stop, report: end.stopReport, client: nil) }
        #expect(await eventually(.seconds(1)) { OfflineShelf(directory: rig.folder).title("j1")?.positionTicks == 42 })
        transport.release()
        await start.value
        await stop.value
        let pending = try #require(library.shelf.unsent.first)
        let owner = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        #expect(await library.syncPosition(pending, client: owner.signedIn(with: "token-lee")))
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        #expect(await library.syncPosition(pending, client: owner))
        #expect(rig.server.requested("POST playback/items/j1/stop"))
    }

    @Test func completionWithoutStorageReportsOnlineAndKeepsTheFile() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        var first = try #require(library.title("j1"))
        first.positionTicks = 42
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let path = rig.folder.appending(path: "offline.json")
        try FileManager.default.moveItem(at: path, to: rig.folder.appending(path: "saved"))
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let key = library.beginViewing(first.id)
        library.finishEpisode(first, viewing: key, ticks: 42, client: client)
        await library.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: client)
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 42)
        #expect(library.playableURL("j1") != nil)
    }

    @Test func signingOutInvalidatesInFlightAndQueuedSync() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let slow = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        library.selectPairing(slow)
        library.played("j1", positionTicks: 17, sent: false)
        let stop = try #require(library.shelf.unsent.first)
        let first = Task { await library.syncPosition(stop, client: slow) }
        try #require(await eventually { transport.waiting != nil })
        let ticket = try #require(library.reportTicket("j1"))
        let queued = Task { await library.syncPosition(stop, client: slow) }
        try #require(await eventually { library.reportTicket("j1") != ticket })
        await library.removeAll()
        #expect(library.reportTicket("j1") == nil)
        transport.release()
        #expect(await !first.value)
        #expect(await !queued.value)
        #expect(rig.server.requests.count == 1)
        #expect(library.shelf.titles.isEmpty)
    }

    @Test func legacyPositionIsNotUploadedByAnotherPairing() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        var old = OfflineShelf(directory: rig.folder)
        try old.played("j1", positionTicks: 42, sent: false)
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let lee = ChurnClient(baseURL: StubChurn.baseURL, token: "token-lee", transport: rig.server)
        library.selectPairing(lee)
        let stop = try #require(library.shelf.unsent.first)
        #expect(!library.ownsPosition(stop, client: lee))
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: lee,
                                  offline: library, churnPosition: nil, coordinate: { _, _ in })
        #expect(session.resumePosition(stop, server: 11) == 11)
        #expect(session.resumePosition(stop, server: nil) == nil)
        #expect(await library.syncPosition(stop, client: lee))
        #expect(rig.server.requests.isEmpty)
        #expect(OfflineShelf(directory: rig.folder).unsent == [stop])
        var fresh = stop
        fresh.positionTicks = 11
        await library.reportPlayback(stop, viewing: library.beginViewing(stop.id), kind: .stop,
                                     report: fresh.stopReport, client: lee)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let local = ItemSession(request: PlayRequest(itemId: "j1", title: "Show"), client: nil,
                                offline: reopened, churnPosition: nil, coordinate: { _, _ in })
        #expect(local.resumePosition(reopened.title(stop.id), server: nil) == 42)
        #expect(session.resumePosition(reopened.title(stop.id), server: nil) != 42)
    }

    @Test func cookieDownloadSeedsOnlyTheFetchingSession() async throws {
        let rig = try LibraryRig(duration: 100)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        rig.offline.sessionCookie = { $0.signedIn(with: "sam-cookie").sessionCookie }
        await rig.offline.download("j1", seriesId: nil, client: client)
        let item = try #require(rig.offline.title("j1"))
        #expect(item.positionTicks == 0)
        #expect(rig.offline.localResume(item, client: client) == Ticks.ticks(40))
        rig.offline.sessionCookie = { $0.signedIn(with: "lee-cookie").sessionCookie }
        #expect(rig.offline.localResume(item, client: client) == nil)
    }

    @Test func deviceOnlyResumeSurvivesAPairedStop() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        var item = try #require(library.title("j1"))
        let sam = ChurnClient(baseURL: StubChurn.baseURL, token: "sam", transport: rig.server)
        library.finishEpisode(item, viewing: library.beginViewing(item.id), ticks: Ticks.ticks(8), client: sam)
        item.positionTicks = 123
        await library.reportPlayback(item, viewing: library.beginViewing(item.id), kind: .stop,
                                     report: item.stopReport, client: nil, online: false)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        #expect(reopened.localResume(item, client: nil) == 123)
        #expect(reopened.localResume(item, client: sam) == nil)
        #expect(reopened.shelf.unsent == library.shelf.unsent)
        let pending = try #require(reopened.shelf.unsent.first)
        #expect(await reopened.syncPosition(pending, client: sam))
        #expect(reopened.title(item.id) == nil)
    }

    @Test func failedResumeWriteBlocksObsoleteUpload() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        var item = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        library.sessionCookie = { $0.signedIn(with: "sam-cookie").sessionCookie }
        item.positionTicks = 12
        await library.reportPlayback(item, viewing: library.beginViewing(item.id), kind: .stop,
                                     report: item.stopReport, client: client, online: false)
        let folder = try #require(FileManager.default.contentsOfDirectory(at: rig.folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("resume-") })
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        var warned = false
        item.positionTicks = 42
        await library.reportPlayback(item, viewing: library.beginViewing(item.id), kind: .stop,
                                     report: item.stopReport, client: client) { warned = true }
        #expect(warned)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        await library.syncLocalPositions(client)
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 42)
    }

    @Test func newDownloadIsNotLegacyHistory() async throws {
        let rig = try LibraryRig(duration: 100)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        await rig.offline.download("j1", seriesId: nil, client: client)
        let item = try #require(rig.offline.title("j1"))
        #expect(rig.offline.ownsPosition(item, client: client))
        #expect(!rig.offline.ownsPosition(item, client: nil))
    }

    @Test func rejectedCompletionCanRetryAfterRestart() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let library = rig.offline
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        rig.server.answer("PUT playback/items/j1/stop", status: 503, [:] as [String: Any])
        #expect(await !library.syncPosition(pending, client: client))
        rig.server.answer("PUT playback/items/j1/stop", status: 204, [:] as [String: Any])
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let retry = try #require(reopened.shelf.unsent.first)
        #expect(await reopened.syncPosition(retry, client: client))
        #expect(reopened.title("j1") == nil)
    }

    @Test func uncertainDeliveryPreservesTheDownloadAndPendingStop() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let library = rig.offline
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        rig.server.answer("PUT playback/items/j1/stop", status: 409,
                          ["error": ["code": "viewing_uncertain", "message": "Watch state changed"]])
        #expect(await !library.syncPosition(pending, client: client))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        #expect(reopened.shelf.unsent == [pending])
        #expect(reopened.title(first.id)?.finishedViewing == pending.finishedViewing)
        #expect(reopened.playableURL(first.id) != nil)
    }

    @Test func gatewayTimeoutRequiresReconciliation() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let library = rig.offline
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        rig.server.answer("PUT playback/items/j1/stop", status: 504, [:] as [String: Any])
        #expect(await !library.syncPosition(pending, client: client))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let retry = try #require(reopened.shelf.unsent.first)
        #expect(await !reopened.syncPosition(retry, client: client))
        #expect(!rig.server.requested("GET library/shows/jellyfin/show"))
        #expect(rig.server.requests.filter { $0 == "PUT playback/items/j1/stop" }.count == 2)
        let viewing = try #require(pending.finishedViewing)
        #expect(rig.server.queries.filter { $0 == "viewing=" + viewing.uuidString }.count == 2)
        #expect(reopened.playableURL("j1") != nil)
        rig.server.answer("PUT playback/items/j1/stop", status: 204, [:] as [String: Any])
        #expect(await reopened.syncPosition(retry, client: client))
        #expect(reopened.title("j1") == nil)
    }

    @Test func ambiguousCompletionReusesIdentityAfterRelaunch() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: PairingReportCheck(server: rig.server))
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                     deleteItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        let first = try #require(library.title("j1"))
        let key = library.beginViewing(first.id)
        library.finishEpisode(first, viewing: key, ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        #expect(await library.syncPosition(pending, client: client))
        // Simulate termination with only the original reservation durable.
        try Data([0]).write(to: rig.folder.appending(path: "ack-" + key.uuidString))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let retry = try #require(reopened.shelf.unsent.first)
        let episode: [String: Any] = ["key": "1", "seasonNumber": 1, "episodeNumber": 1,
                                       "title": "First", "availability": "jellyfin", "jellyfinId": "j1", "played": true]
        rig.server.answer("GET library/shows/jellyfin/show",
                          ["series": ["title": "Show"], "seasons": [], "episodes": [episode]] as [String: Any])
        #expect(await reopened.syncPosition(retry, client: client))
        #expect(rig.server.requests.filter { $0 == "PUT playback/items/j1/stop" }.count == 2)
        let viewing = try #require(pending.finishedViewing)
        #expect(rig.server.queries.filter { $0 == "viewing=" + viewing.uuidString }.count == 2)
        #expect(reopened.title("j1") == nil)
    }

    @Test func unavailableReceiptStorageDoesNotRepeatTheStop() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        let moved = rig.folder.appendingPathExtension("saved")
        try FileManager.default.moveItem(at: rig.folder, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }
        try Data().write(to: rig.folder)
        #expect(await !library.syncPosition(pending, client: client))
        #expect(rig.server.requests.isEmpty)
        try FileManager.default.removeItem(at: rig.folder)
        try FileManager.default.moveItem(at: moved, to: rig.folder)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let restored = try #require(reopened.shelf.unsent.first)
        #expect(await reopened.syncPosition(restored, client: client))
        #expect(rig.server.requests.count == 1)
        #expect(reopened.title("j1") == nil)
    }

    @Test func completionSurvivesDirectoryLossDuringTheRequest() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let slow = WaitingForStop(rig.server)
        defer { slow.release() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: slow)
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        let sync = Task { await library.syncPosition(pending, client: client) }
        try #require(await eventually { slow.waiting != nil })
        let moved = rig.folder.appendingPathExtension("saved")
        try FileManager.default.moveItem(at: rig.folder, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }
        try Data().write(to: rig.folder)
        slow.release()
        #expect(await sync.value)
        try FileManager.default.removeItem(at: rig.folder)
        try FileManager.default.moveItem(at: moved, to: rig.folder)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        #expect(reopened.title("j1") == nil)
        #expect(rig.server.requests.count == 1)
    }

    @Test func failedVideoDeletionRetriesWithoutSendingAnotherStop() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server,
                                     deleteItem: { _ in throw CocoaError(.fileWriteNoPermission) })
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let first = try #require(library.title("j1"))
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: 42, client: client)
        let pending = try #require(library.shelf.unsent.first)
        #expect(await library.syncPosition(pending, client: client))
        #expect(library.title("j1") != nil)
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        for title in reopened.shelf.unsent { _ = await reopened.syncPosition(title, client: client) }
        #expect(rig.server.requests.count == 1)
        #expect(reopened.title("j1") == nil)
    }

    @Test func unverifiedCookieCannotReportTheViewing() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        let first = try #require(rig.offline.title("j1"))
        let key = rig.offline.beginViewing(first.id, stream: true, client: client)
        await rig.offline.reportStream(first.id, viewing: key, kind: .stop, report: first.stopReport, client: client)
        #expect(rig.server.requests.isEmpty)
    }

    @Test func cookieCommentaryUsesAndRetiresOfflineProgress() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        rig.offline.sessionCookie = { $0.signedIn(with: "sam-cookie").sessionCookie }
        var first = try #require(rig.offline.title("j1"))
        first.positionTicks = Ticks.ticks(2)
        let key = rig.offline.beginViewing(first.id, client: client)
        await rig.offline.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: client, online: false)
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Show", audio: 1), client: client,
                                  offline: rig.offline, churnPosition: nil, coordinate: { _, _ in })
        // This eight-second film is shorter than the minimum resume time.
        // Check position selection before the player's 30-second cutoff.
        #expect(session.resumePosition(first, server: nil) == first.positionTicks)
        let controller = AVPlayerViewController()
        await session.start(in: controller)
        await session.close()?.value
        let ticks = try #require(rig.server.body(of: "POST playback/items/j1/start")?["positionTicks"] as? Int)
        #expect(ticks < Ticks.ticks(1))
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(rig.offline.localResume(first, client: client, server: 99) == 99)
    }

    @Test func cookieClientCanReportWithoutConfirmingPairedCleanup() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: rig.server)
        rig.offline.sessionCookie = { $0.signedIn(with: "sam-cookie").sessionCookie }
        let first = try #require(library.title("j1"))
        let key = library.beginViewing(first.id)
        await library.reportPlayback(first, viewing: key, kind: .start, report: first.stopReport, client: client)
        library.finishEpisode(first, viewing: key, ticks: 42, client: client)
        await library.reportPlayback(first, viewing: key, kind: .stop, report: first.stopReport, client: client)
        #expect(rig.server.requested("POST playback/items/j1/start"))
        #expect(rig.server.requested("POST playback/items/j1/stop"))
        #expect(library.playableURL("j1") != nil)
    }

    @Test func failedAcknowledgementWriteStillProtectsOlderDiskPosition() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let slow = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        let normal = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        let first = try #require(library.title("j1"))
        let key = library.beginViewing(first.id)
        let progress = Task {
            await library.reportPlayback(first, viewing: key, kind: .progress, report: first.stopReport, client: slow)
        }
        try #require(await eventually { transport.waiting != nil })
        let path = rig.folder.appending(path: "offline.json")
        let backup = rig.folder.appending(path: "saved")
        try FileManager.default.moveItem(at: path, to: backup)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        transport.release()
        await progress.value
        var newer = first
        newer.positionTicks = 42
        var warned = false
        await library.reportPlayback(first, viewing: key, kind: .stop, report: newer.stopReport, client: normal) { warned = true }
        #expect(warned)
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: backup, to: path)
        let recovered = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        let pending = try #require(recovered.shelf.unsent.first)
        #expect(await recovered.syncPosition(pending, client: normal))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 42)
    }

    @Test func unsavedStopWaitsForDiskRecoveryBeforeSending() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server)
        library.selectPairing(ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: rig.server))
        library.played("j1", positionTicks: 3, sent: false)
        let old = try #require(library.shelf.unsent.first)
        let path = rig.folder.appending(path: "offline.json")
        let backup = rig.folder.appending(path: "saved")
        try FileManager.default.moveItem(at: path, to: backup)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        var newer = old
        newer.positionTicks = 42
        await library.reportPlayback(old, viewing: library.beginViewing(old.id), kind: .stop,
                                     report: newer.stopReport, client: client)
        let pending = try #require(library.shelf.unsent.first)
        #expect(pending.positionTicks == 42)
        #expect(await !library.syncPosition(pending, client: client))
        #expect(!rig.server.requested("POST playback/items/j1/stop"))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: backup, to: path)
        #expect(await library.syncPosition(old, client: client))
        #expect(await library.syncPosition(pending, client: client))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 42)
        #expect(OfflineShelf(directory: rig.folder).unsent.isEmpty)
    }

    @Test func acknowledgementOfFirstViewingCannotRemoveIdenticalReplay() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let transport = WaitingForStop(rig.server)
        defer { transport.release() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: transport)
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        let sync = Task { await library.syncPosition(stop, client: client) }
        try #require(await eventually { transport.waiting != nil })
        library.finishEpisode(first, viewing: library.beginViewing(first.id), ticks: Ticks.ticks(8), client: client)
        transport.release()
        #expect(await sync.value)
        #expect(library.title("j1")?.unsent == true)
        #expect(library.playableURL("j1") != nil)
    }

    @Test func onlyTheOriginalPairingCanConfirmCleanup() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: PairingReportCheck(server: rig.server))
        _ = try await client.playback(itemId: first.id)
        let key = library.beginViewing(first.id)
        library.finishEpisode(first, viewing: key, ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        #expect(await library.syncPosition(stop, client: client.signedIn(with: "token-lee")))
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
        rig.server.offline = true
        #expect(await !library.syncPosition(stop, client: client))
        #expect(library.playableURL("j1") != nil)
        rig.server.offline = false
        #expect(await library.syncPosition(stop, client: client))
        #expect(library.title("j1") == nil)
    }

    @Test func replayCancelsCleanupAndSupersedesOldCallbacks() async throws {
        let rig = try LibraryRig(savedEpisodes: true)
        defer { rig.stop() }
        let library = rig.offline
        let first = try #require(library.title("j1"))
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: PairingReportCheck(server: rig.server))
        let key = library.beginViewing(first.id)
        library.finishEpisode(first, viewing: key, ticks: Ticks.ticks(8), client: client)
        let stop = try #require(library.shelf.unsent.first)
        let replay = library.beginViewing("j1")
        var position = first
        position.positionTicks = 42
        await library.reportPlayback(first, viewing: replay, kind: .start, report: position.stopReport, client: client, online: false)
        let recovered = try #require(OfflineShelf(directory: rig.folder).unsent.first)
        #expect(recovered.positionTicks == 42)
        #expect(recovered.finishedViewing == nil)
        library.finishEpisode(first, viewing: key, ticks: Ticks.ticks(8), client: client)
        #expect(await library.syncPosition(stop, client: client))
        #expect(library.playableURL("j1") != nil)
        #expect(!rig.server.requested("PUT playback/items/j1/stop"))
        let reopened = OfflineLibrary(directory: rig.folder, sessions: nil, artwork: rig.server)
        #expect(await reopened.syncPosition(recovered, client: client))
        #expect(rig.server.body(of: "POST playback/items/j1/stop")?["positionTicks"] as? Int == 42)
    }
}

@MainActor
private class LibraryRig {
    let server = StubChurn()
    let folder = freshFolder()
    let offline: OfflineLibrary

    init(segments: [String: [String: Double]] = [:], next: String? = nil, savedEpisodes: Bool = false, duration: Double = 8, secondSeries: String? = "show") throws {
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
                var title = OfflineTitle(item: playback, seriesId: id == "j1" ? "show" : secondSeries, addedAt: .now)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appending(path: id + ".mp4")
                try FileManager.default.copyItem(at: film, to: url)
                title.path = OfflineLibrary.homeRelative(url)
                title.downloadID = UUID()
                title.state = .ready
                try shelf.add(title)
            }
            if duration == 100 { item["positionTicks"] = Ticks.ticks(40) }
            server.answer("GET playback/items/\(id)", ["state": "ok", "item": item] as [String: Any])
            server.answer("PUT playback/items/\(id)/stop", status: 204, [:] as [String: Any])
            for kind in ["start", "progress", "stop"] {
                server.answer("POST playback/items/\(id)/\(kind)", [:] as [String: Any])
            }
        }
        offline = OfflineLibrary(directory: folder, sessions: nil, artwork: server)
        offline.onlineForPlayback = { true }
        offline.playbackQuality = { .medium }
    }

    func stop() {
        try? FileManager.default.removeItem(at: folder)
    }
}

@MainActor
private final class Rig: LibraryRig {
    let player: PhonePlayer
    private(set) var closed = 0
    private let window: UIWindow
    var lastFailure: ((String) -> Void)?
    var controller: AVPlayerViewController? { player.controller }

    override init(segments: [String: [String: Double]] = [:], next: String? = nil,
                  savedEpisodes: Bool = false, duration: Double = 8, secondSeries: String? = "show") throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        // This serialized suite is the sole owner of presentation windows in ChurnPhoneTests.
        window.windowLevel = .normal
        window.isHidden = false
        self.window = window
        player = PhonePlayer(presenter: { window.rootViewController }, coordinate: { _,_ in })
        try super.init(segments: segments, next: next, savedEpisodes: savedEpisodes, duration: duration)
        player.closed = { [weak self] in self?.closed += 1 }
    }

    /// Plays a title, and waits until it's under way.
    func play(_ id: String = "j1") async throws -> ItemSession {
        try await play(PlayRequest(itemId: id, title: "Film"))
    }

    func play(_ request: PlayRequest, disconnected: Bool = false) async throws -> ItemSession {
        offline.onlineForPlayback = { !disconnected }
        server.offline = disconnected
        player.present(request,
                       client: ChurnClient(baseURL: StubChurn.baseURL, token: "token-sam", transport: server),
                       offline: offline) { _ in nil }
        let session = try #require(player.session)
        let failed = session.failed
        lastFailure = failed
        session.failed = { Issue.record("Didn't play: \($0)"); failed($0) }
        try #require(await eventually { session.skipButton != nil && session.position > 0
            && self.controller?.player?.timeControlStatus == .playing })
        return session
    }

    /// What the system does as the small window opens.
    func dismissFullScreen() async {
        await withCheckedContinuation { done in window.rootViewController!.dismiss(animated: false) { done.resume() } }
    }

    func run(_ test: @MainActor () async throws -> Void) async throws {
        do { try await test() }
        catch {
            await finish()
            throw error
        }
        await finish()
    }

    private func finish() async {
        await player.session?.close()?.value
        await player.lastReport?.value
        stop()
    }

    override func stop() {
        player.closed = {}
        player.stop()
        window.isHidden = true
        try? FileManager.default.removeItem(at: folder)
    }
}

private final class PlayerFixture: NSObject {}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
#endif
