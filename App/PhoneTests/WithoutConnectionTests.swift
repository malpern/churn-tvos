import AVKit
import ChurnAPI
import ChurnPlayback
import Foundation
import Synchronization
import Testing
@testable import Churn

/// On a plane, on Wi-Fi that goes nowhere, and coming back.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct WithoutConnectionTests {
    private func saved(_ id: String, series: String? = nil) throws -> OfflineTitle {
        var playback = try #require(Fixture.playback()["item"] as? [String: Any])
        playback["id"] = id
        if series != nil {
            playback["type"] = "Episode"
            playback["seriesName"] = "The Bear"
        }
        let item: PlaybackItem = try decode(playback)
        var title = OfflineTitle(item: item, seriesId: series, addedAt: .distantPast)
        title.state = .ready
        return title
    }

    private func count(_ route: String, _ rig: PhoneRig) -> Int { rig.churn.requests.filter { $0 == route }.count }

    // MARK: Opening

    @Test func openingWaitsOnlyAMomentForChurn() async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        await rig.model.start()
        #expect(rig.churn.limits["GET auth/session"] == PhoneModel.openingLimit)
        #expect(rig.model.phase == .ready)
        #expect(rig.model.isOffline)
    }

    @Test func openedOfflineItComesBackByItself() async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.offline = true
        await rig.model.start()
        // Trying and failing doesn't put off the next try.
        await rig.model.checkConnection()
        #expect(rig.model.isOffline)
        rig.churn.offline = false
        await rig.model.checkConnection()
        #expect(rig.model.reachable)
        #expect(rig.model.library.count == 3)
        #expect(!rig.model.mustVerify)
    }

    // MARK: Losing it and getting it back

    @Test func theSystemSayingThereIsNoNetworkIsEnough() async throws {
        let rig = await PhoneRig.ready()
        #expect(rig.model.networkChanged(available: false) == nil)
        #expect(rig.model.isOffline)
        #expect(rig.model.library.count == 3)
        let asked = rig.churn.requests.count
        await rig.model.checkConnection()
        #expect(rig.churn.requests.count == asked, "With no network there's nothing to ask")

        await rig.model.networkChanged(available: true)?.value
        #expect(rig.model.reachable)
        #expect(rig.churn.requests.count > asked)
    }

    /// A hotel's or plane's Wi-Fi answers every address with its own page.
    @Test(arguments: [false, true], ["page", "redirect", "refusal"])
    func aSignInPageInChurnsPlaceKeepsWhatIsSaved(alreadyOpen: Bool, answer: String) async throws {
        let rig = PhoneRig(signedIn: household(), saved: [try saved("j2")])
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        if alreadyOpen {
            rig.churn.offline = true
            await rig.model.start()
            rig.model.play(PlayRequest(itemId: "j2", title: "Paddington 2"))
            rig.churn.offline = false
        }
        switch answer {
        case "page": rig.churn.answer("GET auth/session", body: Data("<html>Welcome aboard</html>".utf8))
        // Sent on to the page's own address, which this app may not open.
        case "redirect":
            rig.churn.failure = .appTransportSecurityRequiresSecureConnection
            rig.churn.lose("GET auth/session", times: 10)
        default: rig.churn.answer("GET auth/session", status: 403, body: Data("<html>Sign in</html>".utf8))
        }
        if alreadyOpen { await rig.model.becameActive() } else { await rig.model.start() }
        #expect(rig.model.phase == .ready)
        #expect(rig.model.isOffline)
        #expect(!rig.defaults.bool(forKey: "identityMissing"))
        #expect(rig.model.savedTitles.map(\.id) == ["j2"])
        // Still checked with Churn itself before anything of the account changes.
        if alreadyOpen {
            #expect(rig.model.playing?.itemId == "j2")
            #expect(rig.model.mustVerify)
        }
    }

    @Test func networkBackButChurnNotYetStaysOffline() async {
        let rig = await PhoneRig.ready()
        rig.model.networkChanged(available: false)
        rig.churn.offline = true
        await rig.model.networkChanged(available: true)?.value
        #expect(rig.model.isOffline)
    }

    @Test func theDemoNeedsNoNetwork() {
        let rig = PhoneRig(demo: true)
        rig.model.networkChanged(available: false)
        #expect(rig.model.reachable)
    }

    @Test func aFailedLookAtDownloadsNoticesTheConnectionWent() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        await rig.model.refreshDownloads()
        #expect(rig.model.isOffline)
        rig.churn.offline = false
        // Well inside the minute between ordinary tries.
        await rig.model.refreshDownloads()
        #expect(rig.model.reachable)
    }

    @Test func oneFailedLookWhileChurnAnswersIsNotOffline() async {
        let rig = await PhoneRig.ready()
        rig.churn.lose("GET activity")
        await rig.model.refreshDownloads()
        #expect(rig.model.reachable)
    }

    @Test func aStaleConnectionAfterTheBackgroundIsTriedAgain() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .networkConnectionLost
        rig.churn.lose("GET auth/session")
        await rig.model.becameActive()
        #expect(rig.model.reachable)
        #expect(!rig.model.mustVerify)
    }

    @Test func churnAnsweringWithAnErrorIsNotOffline() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library", status: 503, ["error": ["code": "jellyfin_unreachable", "message": "No"]])
        await rig.model.refresh()
        #expect(!rig.model.reachable)
        #expect(!rig.model.isOffline)
        // So Play still tries.
        rig.model.play(PlayRequest(itemId: "j1", title: "Arrival"))
        #expect(rig.model.playing?.itemId == "j1")
    }

    /// Churn restarting behind its web address, which answers with errors meanwhile.
    @Test func aPageThatFailedWhileChurnWasDownHearsItIsBack() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET auth/session", status: 502, [:])
        let waits = Mutex(0)
        let back = await rig.model.churnCameBack { _ in
            let count = waits.withLock { $0 += 1; return $0 }
            if count == 3 { rig.churn.answer("GET auth/session", ["authenticated": true, "user": StubChurn.sam]) }
        }
        #expect(back)
        #expect(waits.withLock { $0 } == 3)
    }

    /// Its trouble is its own: asking again would only repeat it, and a show from search adds itself.
    @Test func aPageThatFailedWhileChurnAnswersIsNotAskedForAgain() async {
        let rig = await PhoneRig.ready()
        #expect(await rig.model.churnCameBack { _ in Issue.record("Nothing to wait for") } == false)
    }

    @Test func aTitleWithNoNameStillSaysSomething() {
        #expect(String.cannotPlay("") == "Can't play this")
        #expect(String.cannotPlay("Arrival") == "Can't play Arrival")
    }

    /// Looking for the library is work for Churn: not every few seconds.
    @Test func aLibraryThatFailsIsLeftAMinuteWhileChurnAnswers() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library", status: 503, [:])
        await rig.model.refresh()
        #expect(rig.model.connection == .churnDown)
        let asked = count("GET library", rig)
        await rig.model.checkConnection()
        await rig.model.refreshDownloads()
        #expect(count("GET library", rig) == asked)
        // Nor because the library is old and was asked for long before it refused.
        (rig.model.lastLibraryCheck, rig.model.lastAttempt) = (.distantPast, .distantPast)
        await rig.model.refreshDownloads()
        #expect(count("GET library", rig) == asked)
    }

    /// Two reads overlap, and the older one fails last.
    @Test func anOldFailureDoesNotUndoANewerLibrary() async {
        let rig = await PhoneRig.ready()
        let release = AsyncStream<Void>.makeStream()
        rig.churn.answer("GET library", status: 503, [:])
        let asked = rig.churn.suspend("GET library", until: release.stream)
        let old = Task { await rig.model.refresh() }
        for await _ in asked { break }
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library])
        await rig.model.refresh()
        #expect(rig.model.reachable)
        release.continuation.finish()
        await old.value
        #expect(rig.model.reachable)
    }

    /// The same when nothing answered the older question, nor the check after it.
    @Test func anOldSilenceDoesNotUndoANewerLibrary() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.lose("GET library")
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library", until: release.stream)
        let older = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        await rig.model.refresh()
        #expect(rig.model.connection == .good)
        let before = count("GET auth/session", rig)
        rig.churn.lose("GET auth/session", times: 10)
        release.continuation.finish()
        await older.value
        #expect(count("GET auth/session", rig) > before)
        #expect(rig.model.connection == .good)
    }

    /// The network returns just as the second it was given runs out.
    @Test(arguments: [false, true]) func aNetworkBackInTimeWasNeverLost(back: Bool) async {
        let rig = await PhoneRig.ready()
        let second = AsyncStream<Void>.makeStream()
        // Ends on its own terms, as a sleep does once its time is up.
        let losing = rig.model.losingNetwork { _ in
            await Task.detached { for await _ in second.stream {} }.value
        }
        if back { losing.cancel() }
        second.continuation.finish()
        await losing.value
        #expect(rig.model.isOffline == !back)
    }

    @Test func aLibraryThatComesMeansThereIsANetwork() async {
        let rig = await PhoneRig.ready()
        rig.model.networkChanged(available: false)
        #expect(rig.model.isOffline)
        await rig.model.refresh()
        #expect(rig.model.connection == .good)
    }

    @Test func anOlderLibraryDoesNotReplaceANewerOne() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library", ["state": "ok", "items": [Any]()])
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library", until: release.stream)
        let older = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library])
        await rig.model.refresh()
        release.continuation.finish()
        await older.value
        #expect(rig.model.library.count == 3)
    }

    /// A slow library, then a newer one Churn refuses: how things are is the newer answer.
    @Test func anOlderLibraryDoesNotUndoANewerFailure() async {
        let rig = await PhoneRig.ready()
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library", until: release.stream)
        let older = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        rig.churn.answer("GET library", status: 503, ["error": ["code": "busy", "message": "Busy."]])
        await rig.model.refresh()
        #expect(rig.model.connection == .churnDown)
        release.continuation.finish()
        await older.value
        #expect(rig.model.connection == .churnDown)
        #expect(rig.model.library.count == 3)
    }

    /// A slow library, then a newer look that gets nothing through.
    @Test func anOlderLibraryDoesNotUndoANewerSilence() async {
        let rig = await PhoneRig.ready()
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library", until: release.stream)
        let older = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        await rig.model.refresh()
        #expect(rig.model.isOffline)
        release.continuation.finish()
        await older.value
        #expect(rig.model.isOffline)
        #expect(rig.model.library.count == 3)
    }

    /// Churn's answer to an old question, after a title found nothing gets through.
    @Test func anOlderAnswerDoesNotUndoANewerLoss() async {
        let rig = await PhoneRig.ready()
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET auth/session", until: release.stream)
        let asking = Task { await rig.model.checkConnection() }
        for await _ in arrived { break }
        rig.model.lostConnection(playing: PlayRequest(itemId: "j1", title: "Arrival"))
        release.continuation.finish()
        await asking.value
        #expect(rig.model.isOffline)
        await rig.model.checkConnection(patient: true)
        #expect(rig.model.reachable)
    }

    /// Nor does an old answer that comes late hide a newer question's failure.
    @Test func aNewerSilenceCountsAfterAnOlderAnswer() async {
        let rig = await PhoneRig.ready()
        let (first, second) = (AsyncStream<Void>.makeStream(), AsyncStream<Void>.makeStream())
        let olderAsked = rig.churn.suspend("GET auth/session", until: first.stream)
        let older = Task { await rig.model.checkConnection() }
        for await _ in olderAsked { break }
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        let newerAsked = rig.churn.suspend("GET library", until: second.stream)
        let newer = Task { await rig.model.refresh() }
        for await _ in newerAsked { break }
        first.continuation.finish()
        await older.value
        #expect(rig.model.reachable)
        second.continuation.finish()
        await newer.value
        #expect(rig.model.isOffline)
    }

    /// Asked patiently, it answered: the next question gets as long.
    @Test func aSlowLinkThatAnsweredIsGivenTheTimeAgain() async {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        await rig.model.checkConnection()
        #expect(rig.model.isOffline)
        rig.churn.offline = false
        let release = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend("GET auth/session", until: release.stream)
        let checking = Task { await rig.model.checkConnection(patient: true) }
        for await _ in asked { break }
        #expect(rig.churn.limits["GET auth/session"] == 15)
        // Then the look that follows an answer.
        let followed = AsyncStream<Void>.makeStream()
        let follows = rig.churn.suspend("GET auth/session", until: followed.stream)
        release.continuation.finish()
        for await _ in follows { break }
        #expect(rig.churn.limits["GET auth/session"] == 15)
        followed.continuation.finish()
        await checking.value
        #expect(rig.model.reachable)
    }

    /// A page that took its time, but came: the question asked meanwhile is dropped.
    @Test func aSlowPageThatCameIsNotALostConnection() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        let release = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend("GET auth/session", until: release.stream)
        await rig.model.watchingConnection(pause: { _ in }) {
            for await _ in asked { break }
            return true
        }
        rig.churn.offline = false
        release.continuation.finish()
        // Would share the question if it were still being asked.
        await rig.model.checkConnection()
        #expect(rig.model.reachable)
        #expect(rig.model.missed == nil)
    }

    /// Asked before the network went, refused after: still offline once it's back, until Churn answers.
    @Test func anOlderRefusalDoesNotReplaceANewerLoss() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .cannotConnectToHost
        rig.churn.offline = true
        let release = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend("GET auth/session", until: release.stream)
        let checking = Task { await rig.model.checkConnection() }
        for await _ in asked { break }
        rig.model.networkChanged(available: false)
        release.continuation.finish()
        await checking.value
        rig.model.appIsActive = { false }
        rig.model.networkChanged(available: true)
        #expect(rig.model.isOffline)
    }

    /// Signed out elsewhere while an older question was being answered: that answer doesn't settle it.
    @Test func aRefusalIsCheckedWithAQuestionOfItsOwn() async {
        let rig = await PhoneRig.ready()
        let release = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend("GET auth/session", until: release.stream)
        let older = Task { await rig.model.checkConnection() }
        for await _ in asked { break }
        rig.churn.answer("GET auth/session", status: 401, ["error": ["code": "unauthorized", "message": "Sign in."]])
        rig.churn.answer("GET activity", status: 401, ["error": ["code": "unauthorized", "message": "Sign in."]])
        let looking = Task { await rig.model.refreshDownloads() }
        #expect(await eventually(.seconds(5)) { rig.model.client == nil })
        release.continuation.finish()
        await older.value
        await looking.value
        #expect(rig.model.phase != .ready)
    }

    /// Dismissed while its title is still coming, a player asks nothing more.
    @Test func aClosedPlayerStopsAskingAfterTheConnection() async throws {
        let rig = await PhoneRig.ready()
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        let client = try #require(rig.model.client)
        let release = AsyncStream<Void>.makeStream()
        _ = rig.churn.suspend("GET playback/items/j1", until: release.stream)
        let asked = Mutex(0), stopped = Mutex(false)
        let never = AsyncStream<Void>.makeStream()
        let pause: @Sendable (Duration) async throws -> Void = { _ in
            let times = asked.withLock { $0 += 1; return $0 }
            guard times > 2 else { return }
            // Waiting to ask again, until it's told not to.
            for await _ in never.stream {}
            stopped.withLock { $0 = true }
            try Task.checkCancellation()
        }
        let request = PlayRequest(itemId: "j1", title: "Arrival")
        #if os(iOS)
        let player = ItemSession(request: request, client: client, offline: rig.model.offline, churnPosition: nil, coordinate: { _, _ in })
        player.connectionPause = pause
        player.lostConnection = { _ in Issue.record("Churn answers") }
        let opening = Task { await player.start(in: AVPlayerViewController()) }
        #else
        let player = MacPlayback()
        player.connectionPause = pause
        player.lostConnection = { _ in Issue.record("Churn answers") }
        let opening = Task { await player.start(request, client: client) }
        #endif
        #expect(await eventually { asked.withLock { $0 } > 2 })
        player.close()
        #expect(await eventually(.seconds(5)) { stopped.withLock { $0 } })
        release.continuation.finish()
        await opening.value
    }

    /// The player gives up seconds after it last asked, and Churn can answer between.
    @Test func aLostTitleIsDatedByItsLastQuestion() async {
        let churn = StubChurn()
        churn.failure = .timedOut
        churn.offline = true
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn)
        var (asks, later) = (0, ContinuousClock.now)
        let ask: Connection.Ask = {
            asks += 1
            if asks == 2 { later = .now }
            throw URLError(.timedOut)
        }
        var lost: ContinuousClock.Instant?
        await Connection.watch(client, ask: ask, pause: { _ in }) { lost = $0 }.value
        #expect(lost.map { $0 <= later } == true)
        let before = ContinuousClock.now
        var asked = before
        let cause = await Connection.cause(client, ask: { asked = .now; throw URLError(.timedOut) }, of: URLError(.timedOut))
        guard case let .lost(at) = cause else { Issue.record("\(cause)"); return }
        #expect(before <= at && at <= asked)
    }

    /// Refused now, by nothing at Churn's address: an older library says nothing about that.
    @Test func anOlderLibraryDoesNotUndoANewerRefusal() async {
        let rig = await PhoneRig.ready()
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library", until: release.stream)
        let older = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        rig.churn.failure = .cannotConnectToHost
        rig.churn.offline = true
        await rig.model.checkConnection()
        #expect(rig.model.connection == .churnDown)
        release.continuation.finish()
        await older.value
        #expect(rig.model.connection == .churnDown)
    }

    /// The same whichever is heard first.
    @Test func aNewerFailureCountsAfterAnOlderLibrary() async {
        let rig = await PhoneRig.ready()
        let (first, second) = (AsyncStream<Void>.makeStream(), AsyncStream<Void>.makeStream())
        let olderAsked = rig.churn.suspend("GET library", until: first.stream)
        let older = Task { await rig.model.refresh() }
        for await _ in olderAsked { break }
        rig.churn.answer("GET library", status: 503, ["error": ["code": "busy", "message": "Busy."]])
        let newerAsked = rig.churn.suspend("GET library", until: second.stream)
        let newer = Task { await rig.model.refresh() }
        for await _ in newerAsked { break }
        first.continuation.finish()
        await older.value
        #expect(rig.model.connection == .good)
        second.continuation.finish()
        await newer.value
        #expect(rig.model.connection == .churnDown)
    }

    /// An old question failing late doesn't make the network's loss older.
    @Test func aLibraryAskedBeforeTheNetworkWentDoesNotBringItBack() async {
        let rig = await PhoneRig.ready()
        let before = ContinuousClock.now
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library", until: release.stream)
        let refreshing = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        rig.model.networkChanged(available: false)
        rig.model.lostConnection(playing: PlayRequest(itemId: "j1", title: "Arrival"), at: before)
        release.continuation.finish()
        await refreshing.value
        #expect(rig.model.isOffline)
        // A network again, but perhaps one that goes nowhere: only a new answer tells.
        let asking = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend("GET auth/session", until: asking.stream)
        let returning = rig.model.networkChanged(available: true)
        for await _ in asked { break }
        #expect(rig.model.isOffline)
        asking.continuation.finish()
        await returning?.value
        #expect(rig.model.reachable)
    }

    /// Siri's "Play Arrival", while a background refresh was under way too.
    @Test func aBackgroundRefreshDoesNotSwallowWhatTheAppWasOpenedFor() async {
        let rig = PhoneRig(signedIn: household())
        var opened = 0
        rig.model.onceReady { opened += 1 }
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library/requested", until: release.stream)
        let opening = Task { await rig.model.start() }
        for await _ in arrived { break }
        _ = await rig.model.checkBackgroundArrivals()
        release.continuation.finish()
        await opening.value
        #expect(opened == 1)
    }

    /// Put away while it was asking: the answer counts, the rest waits.
    @Test func anAnswerAfterTheAppWasPutAwayStartsNothing() async {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        await rig.model.checkConnection()
        rig.churn.offline = false
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET auth/session", until: release.stream)
        let checking = Task { await rig.model.checkConnection() }
        for await _ in arrived { break }
        let asked = rig.churn.requests.count
        checking.cancel()
        release.continuation.finish()
        await checking.value
        #expect(rig.churn.requests.count == asked)
        #expect(!rig.model.isOffline)
    }

    /// Put away, the app does nothing about it until it's opened again.
    @Test func aNetworkBackWhilePutAwayWaitsForTheApp() async {
        let rig = await PhoneRig.ready()
        rig.model.appIsActive = { false }
        let asked = rig.churn.requests.count
        rig.model.networkChanged(available: false)
        #expect(rig.model.networkChanged(available: true) == nil)
        #expect(rig.churn.requests.count == asked)
        #expect(rig.model.isOffline)
        rig.model.appIsActive = { true }
        await rig.model.becameActive()
        #expect(rig.model.reachable)
    }

    @Test func aRefreshTheDownloadsStartedIsFinished() async {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        await rig.model.checkConnection()
        rig.churn.offline = false
        rig.churn.answer("GET library/resume", ["state": "ok", "items": [Fixture.resume("j2")]])
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library/resume", until: release.stream)
        let downloads = Task { await rig.model.refreshDownloads() }
        for await _ in arrived { break }
        downloads.cancel()
        release.continuation.finish()
        await downloads.value
        #expect(rig.model.continueWatching.map(\.id) == ["j2"])
    }

    /// Asked before a title was watched, answered after.
    @Test func anOlderContinueWatchingDoesNotReplaceANewerOne() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library/resume", ["state": "ok", "items": [Fixture.resume("j1")]])
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library/resume", until: release.stream)
        let older = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        rig.churn.answer("GET library/resume", ["state": "ok", "items": [Fixture.resume("j2")]])
        await rig.model.refresh()
        #expect(rig.model.continueWatching.map(\.id) == ["j2"])
        release.continuation.finish()
        await older.value
        #expect(rig.model.continueWatching.map(\.id) == ["j2"])
    }

    /// Churn answers while the player is still closing.
    @Test func aTitleLostBeforeTheLastAnswerDoesNotDimTheApp() async {
        let rig = await PhoneRig.ready()
        let lost = ContinuousClock.now
        await rig.model.refresh()
        rig.model.lostConnection(playing: PlayRequest(itemId: "j1", title: "Arrival"), at: lost)
        #expect(rig.model.connection == .good)
        #if os(iOS)
        #expect(rig.model.needsConnection != nil, "It still says why it didn't play")
        #endif
    }

    /// Its library alone is slow, refused or dropped.
    @Test(arguments: [URLError.Code.timedOut, .cannotConnectToHost, .networkConnectionLost])
    func aLibraryThatNeverComesIsNotOffline(code: URLError.Code) async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = code
        rig.churn.lose("GET library", times: 10)
        await rig.model.refresh()
        #expect(rig.model.connection == .churnDown)
        #expect(rig.model.playsNow("j1"))
        // Dropped, as between networks, it's asked for once more soon.
        if code == .networkConnectionLost {
            let asked = count("GET library", rig)
            await rig.model.checkConnection()
            #expect(count("GET library", rig) > asked)
            #expect(rig.model.connection == .churnDown)
        }
        let asked = count("GET library", rig)
        await rig.model.checkConnection()
        #expect(count("GET library", rig) == asked, "Left its minute")
    }

    @Test(arguments: [(URLError.Code.notConnectedToInternet, Connection.offline), (.timedOut, .offline),
                      (.networkConnectionLost, .offline), (.cannotFindHost, .offline),
                      (.cannotConnectToHost, .churnDown), (.badServerResponse, .churnDown)])
    func whatAFailureMeans(code: URLError.Code, means: Connection) {
        #expect(Connection(after: URLError(code)) == means)
        // As a player reports it.
        let wrapped = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: URLError(code)])
        #expect(Connection(after: wrapped) == means)
    }

    @Test func aShowsPageIsKeptForTheSamePersonOnly() async throws {
        let rig = await PhoneRig.ready()
        let first = try #require(rig.model.showGetting(.jellyfin("j3")))
        #expect(rig.model.showGetting(.jellyfin("j3"), keeping: first) === first)
        #expect(rig.model.showGetting(.jellyfin("j1"), keeping: first) !== first)
        let someoneElses = ShowGetting(source: .jellyfin("j3"), client: ChurnClient(
            baseURL: StubChurn.baseURL, token: "token-someone-else", transport: rig.churn))
        #expect(rig.model.showGetting(.jellyfin("j3"), keeping: someoneElses) !== someoneElses)
    }

    /// Signed out from another device while the app is open.
    @Test(arguments: ["refused", "signed out", "someone else"])
    func anAnswerThatEndsTheSessionIsActedOn(answer: String) async {
        let rig = await PhoneRig.ready()
        switch answer {
        case "refused": rig.churn.answer("GET auth/session", status: 401, ["error": ["code": "unauthorized", "message": "No."]])
        case "signed out": rig.churn.answer("GET auth/session", ["authenticated": false])
        default: rig.churn.answer("GET auth/session", ["authenticated": true, "user": StubChurn.sam.merging(["id": "someone-else"]) { $1 }])
        }
        #expect(rig.model.reachable)
        await rig.model.checkConnection()
        #expect(rig.model.client == nil)
        #expect(rig.model.phase != .ready)
    }

    /// Whatever was asked for when it happened: said by the sign-in, not as "Can't Reach Churn".
    @Test(arguments: ["GET library", "GET activity"])
    func aRefusalAnywhereEndsTheSession(route: String) async {
        let rig = await PhoneRig.ready()
        for route in [route, "GET auth/session"] {
            rig.churn.answer(route, status: 401, ["error": ["code": "unauthorized", "message": "No."]])
        }
        if route == "GET library" { await rig.model.refresh() } else { await rig.model.refreshDownloads() }
        #expect(rig.model.client == nil)
        #expect(rig.model.phase != .ready)
    }

    @Test func anErrorFromChurnIsAnAnswer() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.lose("GET library", times: 10)
        rig.churn.answer("GET auth/session", status: 503, ["error": ["code": "busy", "message": "Busy."]])
        await rig.model.refresh()
        #expect(rig.model.connection == .churnDown)
    }

    /// Churn refuses its library, then nothing gets through at all.
    @Test func theLaterAnswerSaysHowTheConnectionIs() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.answer("GET library", status: 401, body: Data())
        rig.churn.lose("GET auth/session", times: 10)
        await rig.model.refresh()
        #expect(rig.model.isOffline)
        #expect(rig.model.phase == .ready)
    }

    /// Churn answers something else while its library is awaited, then goes silent.
    @Test func anAnswerBeforeTheSilenceDoesNotHideIt() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.lose("GET library", times: 10)
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET library", until: release.stream)
        let refreshing = Task { await rig.model.refresh() }
        for await _ in arrived { break }
        await rig.model.checkConnection()
        rig.churn.lose("GET auth/session", times: 10)
        release.continuation.finish()
        await refreshing.value
        #expect(rig.model.isOffline)
    }

    /// Each request on Wi-Fi that goes nowhere can take a minute to fail.
    @Test func whenNothingAnswersTheRestIsNotAskedFor() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        let before = count("GET library/requested", rig)
        await rig.model.refresh()
        #expect(rig.model.isOffline)
        #expect(count("GET library/requested", rig) == before)
        await rig.model.checkWaitingDevices()
        #expect(rig.churn.limits["GET tv/pairings/waiting"] == 5)
    }

    @Test func aShowsPageSaysWhyItHasNoSeasons() async throws {
        let rig = await PhoneRig.ready()
        let getting = try #require(rig.model.showGetting(.jellyfin("j3")))
        #expect(rig.model.problem(with: getting) == nil)
        rig.churn.offline = true
        await rig.model.load(getting)
        #expect(rig.model.isOffline, "A page that fails looks into the connection")
        // Opened while offline: says so at once, without asking.
        let another = try #require(rig.model.showGetting(.jellyfin("j3")))
        let asked = rig.churn.requests.count
        await rig.model.load(another)
        #expect(rig.churn.requests.count == asked)
        #expect(rig.model.problem(with: another) != nil)
    }

    /// The first answer counts, whatever becomes of the connection after it.
    @Test(arguments: [false, true]) func beingSignedOutIsNotAskedTwice(refused: Bool) async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET auth/session", status: refused ? 401 : 200, ["authenticated": false])
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET auth/session", until: release.stream)
        let asking = Task { await rig.model.checkConnection() }
        for await _ in arrived { break }
        rig.churn.offline = true
        release.continuation.finish()
        await asking.value
        #expect(rig.model.client == nil)
        #expect(rig.model.phase != .ready)
    }

    @Test func aQuestionFromBeforeSigningOutIsNeverAsked() async {
        let rig = await PhoneRig.ready()
        let before = count("GET auth/session", rig)
        // Runs until it waits for the question, which hasn't had its turn yet.
        let asking = Task.immediate { await rig.model.checkConnection() }
        rig.model.signOut()
        await asking.value
        #expect(count("GET auth/session", rig) == before)
    }

    @Test(arguments: [false, true]) func beingSignedOutIsNoticedWhileTheLibraryRests(downloads: Bool) async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library", status: 503, ["error": ["code": "busy", "message": "Busy."]])
        await rig.model.refresh()
        #expect(rig.model.connection == .churnDown)
        for route in ["GET activity", "GET auth/session"] {
            rig.churn.answer(route, status: 401, ["error": ["code": "unauthorized", "message": "No."]])
        }
        // By the downloads, or by a page that failed.
        if downloads { await rig.model.refreshDownloads() } else { await rig.model.checkConnection() }
        #expect(rig.model.client == nil)
    }

    /// The Wi-Fi changes to one with a sign-in page while the app is open.
    @Test(arguments: [200, 403, 511], [false, true])
    func aSignInPageInPlaceOfTheLibrary(status: Int, churnIsThere: Bool) async {
        let rig = await PhoneRig.ready()
        let page = Data("<html>Welcome aboard</html>".utf8)
        rig.churn.answer("GET library", status: status, body: page)
        if !churnIsThere { rig.churn.answer("GET auth/session", status: status, body: page) }
        await rig.model.refresh()
        #expect(rig.model.connection == (churnIsThere ? .churnDown : .offline))
        #expect(rig.model.phase == .ready)
    }

    /// The player takes a moment to close, and someone may not wait for it.
    @Test(arguments: ["nothing", "signed out", "another title"])
    func aLostTitleSaysSoOnlyToWhoeverPlayedIt(meanwhile: String) async {
        let rig = await PhoneRig.ready()
        let arrival = PlayRequest(itemId: "j1", title: "Arrival")
        rig.model.play(arrival)
        let lost = rig.model.losingConnection()
        switch meanwhile {
        case "signed out": rig.model.signOut()
        case "another title": rig.model.play(PlayRequest(itemId: "j2", title: "Paddington 2"))
        default: break
        }
        lost(arrival, .now)
        #expect(rig.model.isOffline == (meanwhile == "nothing"))
    }

    /// Three windows on a Mac, or Play while the app is already asking.
    @Test func askingAtOnceAsksOnce() async {
        let rig = await PhoneRig.ready()
        let before = count("GET auth/session", rig)
        let release = AsyncStream<Void>.makeStream()
        let arrived = rig.churn.suspend("GET auth/session", until: release.stream)
        let first = Task { await rig.model.checkConnection() }
        for await _ in arrived { break }
        // Each runs up to its own wait before the next line.
        let others = (0..<2).map { _ in Task.immediate { await rig.model.checkConnection() } }
        release.continuation.finish()
        await first.value
        for other in others { await other.value }
        #expect(count("GET auth/session", rig) == before + 1)
    }

    // MARK: Waiting for an answer

    @Test func aSlowAnswerLooksIntoTheConnection() async {
        let rig = await PhoneRig.ready()
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        // The work never finishes by itself, like a search on bad Wi-Fi.
        await rig.model.watchingConnection(pause: { _ in }) {
            #expect(await eventually { rig.model.isOffline })
            return true
        }
        #expect(rig.model.isOffline)
    }

    @Test func aPromptAnswerAsksNothingMore() async {
        let rig = await PhoneRig.ready()
        let asked = rig.churn.requests.count
        await rig.model.watchingConnection { true }
        #expect(rig.churn.requests.count == asked)
    }

    @Test func aFailedSearchOfflineLeavesTheLibraryToSearch() async {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        let search = TitleSearch()
        await search.search("arrival", using: rig.model)
        #expect(rig.model.isOffline)
        #expect(search.matches("arrival", in: rig.model.library).inLibrary.map(\.id) == ["j1"])
        await search.search("dune", using: rig.model)
        #expect(search.problem == nil)
        #expect(search.matches("dune", in: rig.model.library).isEmpty)
    }

    // MARK: What plays

    @Test func offlineOnlySavedTitlesPlay() async throws {
        let rig = PhoneRig(signedIn: household(), saved: [try saved("j2"), try saved("e1", series: "j3")])
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        await rig.model.start()
        let (arrival, paddington, bear) = (rig.model.library[0], rig.model.library[1], rig.model.library[2])
        #expect([arrival, paddington, bear].allSatisfy { rig.model.playsNow($0) })

        rig.model.networkChanged(available: false)
        #expect(!rig.model.playsNow(arrival))
        #expect(rig.model.playsNow(paddington))
        #expect(rig.model.playsNow(bear), "One of its episodes is saved")
        #expect(Set(rig.model.savedTitles.map(\.id)) == ["j2", "e1"])

        #if os(iOS)
        rig.model.play(PlayRequest(itemId: "j1", title: "Arrival"))
        await rig.model.askingToPlay?.value
        #expect(rig.model.playing == nil)
        #expect(rig.model.needsConnection?.title == "Arrival")
        rig.model.needsConnection = nil
        rig.model.play(PlayRequest(itemId: "j2", title: "Paddington 2"))
        #expect(rig.model.playing?.itemId == "j2")
        #expect(rig.model.needsConnection == nil)
        #endif
    }

    @Test func watchingATitleOpenSaysOnceWhenNothingGetsThrough() async {
        let churn = StubChurn()
        churn.failure = .timedOut
        churn.offline = true
        var lost = 0
        await Connection.watch(ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn), pause: { _ in }) { _ in lost += 1 }.value
        #expect(lost == 1)
        #expect(churn.limits["GET auth/session"] == 4)
    }

    /// Signed out elsewhere, while a title takes its time or after it failed.
    @Test(arguments: [false, true]) func aTitleOpeningNoticesBeingSignedOut(refused: Bool) async throws {
        for failed in [false, true] {
            let rig = await PhoneRig.ready()
            let client = try #require(rig.model.client)
            rig.churn.answer("GET auth/session", status: refused ? 401 : 200, ["authenticated": false])
            let ask = rig.model.asksChurn()
            if failed {
                let cause = await Connection.cause(client, ask: ask, of: refused
                    ? ChurnError.http(status: 401, code: "unauthorized", message: nil) : URLError(.timedOut))
                #expect(cause == .left)
            } else {
                await Connection.watch(client, ask: ask, pause: { _ in }) { _ in Issue.record("Nobody to tell") }.value
            }
            #expect(rig.model.client == nil)
            #expect(rig.model.phase != .ready)
        }
    }

    @Test func aTitleSlowToOpenIsLeftAloneWhileChurnAnswers() async {
        let churn = StubChurn()
        var lost = 0
        let watch = Connection.watch(ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn),
                                     pause: { _ in try Task.checkCancellation(); await Task.yield() }) { _ in lost += 1 }
        #expect(await eventually { churn.requests.count > 3 })
        watch.cancel()
        await watch.value
        #expect(lost == 0)
    }

    @Test func aTitleStillArrivingIsLeftAloneThoughChurnIsSlow() async {
        let churn = StubChurn()
        churn.failure = .timedOut
        churn.offline = true
        var (lost, loaded) = (0, 0.0)
        let watch = Connection.watch(ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn),
                                     loaded: { loaded += 1; return loaded },
                                     pause: { _ in try Task.checkCancellation(); await Task.yield() }) { _ in lost += 1 }
        #expect(await eventually { churn.requests.count > 4 || lost > 0 })
        watch.cancel()
        await watch.value
        #expect(lost == 0)
    }

    @Test func oneMissedCheckLeavesATitleOpening() async {
        let churn = StubChurn()
        churn.failure = .timedOut
        churn.lose("GET auth/session")
        var lost = 0
        let watch = Connection.watch(ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn),
                                     pause: { _ in try Task.checkCancellation(); await Task.yield() }) { _ in lost += 1 }
        #expect(await eventually { churn.requests.count > 4 || lost > 0 })
        watch.cancel()
        await watch.value
        #expect(lost == 0)
    }

    /// After landing, Play waits for an answer from Churn, not for its whole library.
    @Test func playWorksAsSoonAsChurnAnswers() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        await rig.model.checkConnection()
        #expect(rig.model.isOffline)
        rig.churn.offline = false
        let release = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend("GET library", until: release.stream)
        let back = Task { await rig.model.checkConnection() }
        for await _ in asked { break }
        #expect(rig.model.connection == .returning)
        rig.model.play(PlayRequest(itemId: "j1", title: "Arrival"))
        #expect(rig.model.playing?.itemId == "j1")
        release.continuation.finish()
        await back.value
        #expect(rig.model.reachable)
    }

    #if os(iOS)
    /// Siri, a link or an invitation, as the app comes back long after it was last offline.
    @Test(arguments: [false, true]) func playAsksAgainWhenTheLastAnswerIsOld(back: Bool) async throws {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        await rig.model.checkConnection()
        #expect(rig.model.isOffline)
        rig.churn.offline = !back
        rig.model.missed = .now - .seconds(3600)
        rig.model.play(PlayRequest(itemId: "j1", title: "Arrival"))
        await rig.model.askingToPlay?.value
        #expect((rig.model.playing?.itemId == "j1") == back)
        #expect((rig.model.needsConnection == nil) == back)
    }

    /// Only a wait long enough to wonder about shows, and only on the latest title.
    @Test func playShowsItIsFindingOutOnceThatTakesAWhile() async {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        await rig.model.checkConnection()
        rig.churn.offline = false
        rig.model.missed = .now - .seconds(3600)
        let answer = AsyncStream<Void>.makeStream()
        _ = rig.churn.suspend("GET auth/session", until: answer.stream)
        let wait = AsyncStream<Void>.makeStream()
        rig.model.beforeFindingOutShows = { for await _ in wait.stream { break } }
        rig.model.play(PlayRequest(itemId: "j1", title: "Arrival"))
        #expect(rig.model.findingOut == nil)
        wait.continuation.finish()
        await shown("j1", rig.model)
        let first = rig.model.askingToPlay
        rig.model.play(PlayRequest(itemId: "j2", title: "Dune"))
        #expect(rig.model.findingOut == nil)
        await shown("j2", rig.model)
        answer.continuation.finish()
        await first?.value
        await rig.model.askingToPlay?.value
        #expect(rig.model.findingOut == nil)
        #expect(rig.model.playing?.itemId == "j2")
    }

    private func shown(_ id: String, _ model: PhoneModel) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while model.findingOut != id, .now < deadline { await Task.yield() }
        #expect(model.findingOut == id)
    }

    @Test(arguments: [false, true]) func aTrailerOrTheTVIsNotFollowedByATitleStillAsking(onTV: Bool) async {
        let rig = await PhoneRig.ready()
        rig.tvs.hear(["Living Room"])
        rig.churn.offline = true
        await rig.model.checkConnection()
        rig.churn.offline = false
        rig.model.missed = .now - .seconds(3600)
        rig.model.play(PlayRequest(itemId: "j1", title: "Arrival"))
        let asking = rig.model.askingToPlay
        if onTV { rig.model.playOnTV("j1", rig.model.tvChoices.first) } else { rig.model.stopPlaying() }
        await asking?.value
        #expect(rig.model.playing == nil)
        #expect(rig.model.needsConnection == nil)
    }

    @Test func signingOutForgetsWhatCouldNotPlay() async {
        let rig = await PhoneRig.ready()
        rig.model.lostConnection(playing: PlayRequest(itemId: "j1", title: "Arrival"))
        #expect(rig.model.needsConnection != nil)
        rig.model.signOut()
        #expect(rig.model.needsConnection == nil)
    }

    /// Refused at once, and never answered at all: both say so, and not as "Can't play".
    @Test(arguments: [false, true]) func aTitleThatCannotStartSaysItNeedsAConnection(hangs: Bool) async throws {
        let rig = PhoneRig(signedIn: household())
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        await rig.model.start()
        let release = AsyncStream<Void>.makeStream()
        if hangs { _ = rig.churn.suspend("GET playback/items/j1", until: release.stream) }
        rig.churn.failure = .timedOut
        rig.churn.offline = true
        let session = ItemSession(request: PlayRequest(itemId: "j1", title: "Arrival"), client: try #require(rig.model.client),
                                  offline: rig.model.offline, churnPosition: nil, coordinate: { _, _ in })
        session.connectionPause = { _ in }
        var lost = 0
        session.lostConnection = { _ in
            lost += 1
            release.continuation.finish()
        }
        session.failed = { Issue.record("Said \($0)") }
        await session.start(in: AVPlayerViewController())
        #expect(lost == 1)
    }
    #endif

    #if os(macOS)
    @Test func aClosedPlayerStartsNothing() async throws {
        let rig = await PhoneRig.ready()
        let playback = MacPlayback()
        playback.close()
        await playback.start(PlayRequest(itemId: "j1", title: "Arrival"), client: rig.model.client)
        #expect(!rig.churn.requested("GET playback/items/j1"))
    }

    /// Stopped by the connection, or by its end, then again with its window,
    /// which waits for Churn to know where it stopped.
    @Test(arguments: [false, true]) func closingAgainWaitsForTheSameReport(atTheEnd: Bool) async throws {
        let item = try JSONDecoder().decode(PlaybackItem.self, from: JSONSerialization.data(withJSONObject: #require(Fixture.playback()["item"])))
        let sending = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        let told = Mutex(false)
        let playback = MacPlayback()
        let reporter = PlaybackReporter(item: item) { kind, _ in
            guard kind == .stop else { return }
            sending.continuation.finish()
            for await _ in release.stream {}
            told.withLock { $0 = true }
        }
        await reporter.start(position: 0, now: 0)
        playback.reporter = reporter
        var ended = 0
        playback.ended = { ended += 1 }
        if atTheEnd { playback.reachedEnd() } else { playback.close() }
        for await _ in sending.stream {}
        let again = playback.close()
        #expect(!told.withLock { $0 })
        release.continuation.finish()
        await again?.value
        #expect(told.withLock { $0 })
        #expect(ended == (atTheEnd ? 1 : 0))
    }

    /// Behind "You're Offline", the window's own controls have nothing to play.
    @Test func aClosedPlayerHasNothingToPlay() {
        let playback = MacPlayback()
        playback.player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        playback.close()
        #expect(playback.player.currentItem == nil)
    }

    /// What the window tells it to do holds the player itself.
    @Test(arguments: [false, true]) func aClosedPlayerIsLetGo(atTheEnd: Bool) async {
        weak var gone: MacPlayback?
        do {
            let playback = MacPlayback()
            gone = playback
            playback.ended = { playback.close() }
            playback.failed = { _ in playback.close() }
            playback.lostConnection = { _ in playback.close() }
            playback.asksChurn = { playback.close() }
            playback.watched = { _ in _ = playback.title }
            if atTheEnd { playback.reachedEnd() }
            await playback.close()?.value
        }
        #expect(gone == nil)
    }

    /// Signed out while an episode played: the next can't open, refused or just slow.
    @Test(arguments: [false, true]) func theNextEpisodeAfterSigningOutClosesThePlayer(refused: Bool) async throws {
        let rig = await PhoneRig.ready()
        let client = try #require(rig.model.client)
        let playback = MacPlayback()
        playback.connectionPause = { _ in }
        playback.asksChurn = rig.model.asksChurn()
        rig.model.signOut()
        let release = AsyncStream<Void>.makeStream()
        if refused { rig.churn.answer("GET playback/items/j1", status: 401, body: Data()) }
        else { _ = rig.churn.suspend("GET playback/items/j1", until: release.stream) }
        var ended = 0
        playback.ended = {
            ended += 1
            playback.close()
            release.continuation.finish()
        }
        playback.lostConnection = { _ in Issue.record("Nobody to tell") }
        playback.failed = { Issue.record("Said \($0)") }
        await playback.start(PlayRequest(itemId: "j1", title: "Next"), client: client)
        #expect(ended == 1)
    }
    #endif

    /// One title's own trouble, while Churn answers, isn't "You're offline".
    @Test func aTitleThatTimesOutAloneSaysItCannotPlay() async throws {
        let rig = await PhoneRig.ready()
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        rig.churn.failure = .timedOut
        rig.churn.lose("GET playback/items/j1", times: 10)
        let client = try #require(rig.model.client)
        let request = PlayRequest(itemId: "j1", title: "Arrival")
        var said: [String] = []
        #if os(iOS)
        let session = ItemSession(request: request, client: client, offline: rig.model.offline, churnPosition: nil, coordinate: { _, _ in })
        session.lostConnection = { _ in Issue.record("Churn answers") }
        session.failed = { said.append($0) }
        await session.start(in: AVPlayerViewController())
        #else
        let playback = MacPlayback()
        playback.lostConnection = { _ in Issue.record("Churn answers") }
        playback.failed = { said.append($0) }
        await playback.start(request, client: client)
        #endif
        #expect(said.count == 1)
        #expect(rig.churn.requested("GET playback/items/j1"))
    }
}
