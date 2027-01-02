import ChurnAPI
import Foundation
import Observation
import Synchronization
import Testing
@testable import Churn

@MainActor
@Suite struct PhoneLibraryTests {
    @Test(.timeLimit(.minutes(1))) func oneDownloadTimerAcrossPagesAndForegroundChanges() async throws {
        let rig = await PhoneRig.ready()
        let root = UUID(), page = UUID()
        let before = rig.churn.requests.count
        func checks() -> Int {
            rig.churn.requests.dropFirst(before).filter { $0 == "GET activity" }.count
        }

        // Advance one ten-second interval at a time without waiting on a real clock.
        var ticks: [AsyncStream<Void>.Continuation] = []
        rig.model.downloadPause = { duration in
            #expect(duration == .seconds(10))
            let tick = AsyncStream<Void>.makeStream()
            ticks.append(tick.continuation)
            for await _ in tick.stream { break }
        }
        defer {
            rig.model.watchDownloads(root, active: false)
            rig.model.watchDownloads(page, active: false)
            for tick in ticks { tick.finish() }
        }
        rig.model.watchDownloads(root, active: true)
        rig.model.watchDownloads(page, active: true)
        try #require(await eventually { ticks.count == 1 })
        #expect(checks() == 1)

        // Closing one view leaves the other's timer intact.
        rig.model.watchDownloads(root, active: false)
        ticks[0].finish()
        try #require(await eventually { ticks.count == 2 })
        #expect(checks() == 2)

        // A newly opened page gets a prompt refresh and replaces the sleeping timer.
        rig.model.watchDownloads(root, active: true)
        try #require(await eventually { ticks.count == 3 })
        ticks[1].finish()
        #expect(checks() == 3)
        rig.model.watchDownloads(page, active: false)
        rig.model.watchDownloads(root, active: false)
        ticks[2].finish()
        rig.model.watchDownloads(root, active: true)
        try #require(await eventually { ticks.count == 4 })
        #expect(checks() == 4)
    }

    @Test(.timeLimit(.minutes(1))) func refreshStartsBothLibraryReadsTogether() async {
        let rig = await PhoneRig.ready()
        let release = AsyncStream<Void>.makeStream()
        let library = rig.churn.suspend("GET library", until: release.stream)
        let second = AsyncStream<Void>.makeStream()
        rig.churn.answer("GET library/resume", ["state": "ok", "items": [Fixture.resume("j1")]])
        let resume = rig.churn.suspend("GET library/resume", until: second.stream)
        let refresh = Task { await rig.model.refresh() }
        defer {
            release.continuation.finish()
            second.continuation.finish()
            refresh.cancel()
        }
        for await _ in library { break }
        for await _ in resume { break }
        #expect(!Task.isCancelled)
        release.continuation.finish()
        second.continuation.finish()
        await refresh.value
        #expect(rig.model.continueWatching.map(\.id) == ["j1"])
    }

    @Test func refreshLoadsContinueWatching() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library/resume", ["state": "ok", "items": [Fixture.resume("j1"), Fixture.resume("e1", series: "j3")]])
        await rig.model.refresh()
        #expect(rig.model.continueWatching.map(\.id) == ["j1", "e1"])
    }

    @Test func aFailedLookKeepsWhatWasShown() async {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        await rig.model.refresh()
        #expect(rig.model.reachable == false)
        #expect(rig.model.library.count == 3)
        rig.churn.offline = false
        await rig.model.refresh()
        #expect(rig.model.reachable)
    }

    @Test func comingBackAfterAWhileReloadsTheLibrary() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        rig.model.lastLibraryCheck = .now - PhoneModel.reloadOnReturnAfter - 1
        await rig.model.becameActive()
        #expect(rig.model.library.count == 4)
    }

    @Test func comingBackAtOnceDoesNotReload() async {
        let rig = await PhoneRig.ready()
        let before = rig.churn.requests.filter { $0 == "GET library" }.count
        await rig.model.becameActive()
        #expect(rig.churn.requests.filter { $0 == "GET library" }.count == before)
    }

    @Test func comingBackSignedOutDoesNothing() async {
        let rig = PhoneRig()
        await rig.model.becameActive()
        #expect(rig.churn.requests.isEmpty)
    }

    /// The tab bar's badge comes from what's on its way, so saying it changed draws the whole
    /// app again, and a menu someone has open loses their tap.
    @Test func askingAboutDownloadsAgainLeavesTheScreensAlone() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET activity", ["items": [Fixture.downloading(progress: 50)]])
        await rig.model.refreshDownloads()
        let changes = Mutex(0)
        func watch() {
            withObservationTracking {
                _ = (rig.model.arrivals, rig.model.downloads, rig.model.activeCount)
            } onChange: { changes.withLock { $0 += 1 } }
        }
        watch()
        await rig.model.refreshDownloads()
        #expect(changes.withLock { $0 } == 0)
        // One that has moved on is still shown.
        rig.churn.answer("GET activity", ["items": [Fixture.downloading(progress: 60)]])
        await rig.model.refreshDownloads()
        #expect(changes.withLock { $0 } == 1)
    }

    @Test func openForAWhileReloadsWithNothingOnItsWay() async {
        let rig = await PhoneRig.ready()
        await rig.model.refreshDownloads()
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        rig.model.lastLibraryCheck = .now - PhoneModel.libraryMaxAge - 1
        await rig.model.refreshDownloads()
        #expect(rig.model.library.count == 4)
    }

    @Test func refreshBeforeSigningInDoesNothing() async {
        let rig = PhoneRig()
        await rig.model.refresh()
        #expect(rig.churn.requests.isEmpty)
    }

    @Test func openedOfflineItLearnsWhoIsSignedInLater() async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.offline = true
        await rig.model.start()
        #expect(rig.model.user == nil)
        rig.churn.offline = false
        await rig.model.refresh()
        #expect(rig.model.user?.name == "Sam")
    }

    @Test func resumeOffersOnlyAPartWatchedTitle() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET library/resume", ["state": "ok", "items": [
            Fixture.resume("j1", ticks: 500),
            Fixture.resume("j2", ticks: 0),
            Fixture.resume("e2", series: "j3", ticks: 0, upNext: true),
        ]])
        await rig.model.refresh()
        #expect(rig.model.resumeItem(for: "j1")?.positionTicks == 500)
        #expect(rig.model.resumeItem(for: "j2") == nil)
        #expect(rig.model.resumeItem(for: "e2") == nil)
        #expect(rig.model.resumeItem(for: "nope") == nil)
        #expect(rig.model.resumeItem(forSeries: "j3")?.id == "e2")
        #expect(rig.model.resumeItem(forSeries: "j1") == nil)
    }

    @Test func playSetsWhatIsPlaying() {
        let rig = PhoneRig()
        rig.model.play(PlayRequest(itemId: "j1", title: "Arrival", startSeconds: 0))
        #expect(rig.model.playing?.itemId == "j1")
        #expect(rig.model.playing?.startSeconds == 0)
    }

    @Test func imagesComeFromChurn() async {
        let rig = await PhoneRig.ready()
        #expect(rig.model.image("/posters/a.jpg")?.absoluteString == "https://churn.test/posters/a.jpg")
        #expect(rig.model.image(nil) == nil)
        #expect(rig.model.image("j1", width: 300)?.host() == "churn.test")
        #expect(PhoneRig().model.image("/posters/a.jpg") == nil)
    }

    @Test func positionsWatchedOfflineGoToChurnFirst() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET playback/items/j1", Fixture.playback("j1"))
        await rig.model.offline.download("j1", seriesId: nil, client: rig.model.client!)
        rig.model.offline.played("j1", positionTicks: 4_000, sent: false)
        rig.churn.answer("POST playback/items/j1/stop", [:] as [String: Any])
        await rig.model.refresh()
        #expect(rig.churn.requested("POST playback/items/j1/stop"))
        #expect(rig.model.offline.shelf.unsent.isEmpty)
    }

    @Test func anUnsentPositionStaysUnsentIfChurnRefuses() async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET playback/items/j1", Fixture.playback("j1"))
        await rig.model.offline.download("j1", seriesId: nil, client: rig.model.client!)
        rig.model.offline.played("j1", positionTicks: 4_000, sent: false)
        await rig.model.refresh()
        #expect(rig.model.offline.shelf.unsent.map(\.id) == ["j1"])
    }

    @Test func theLiveActivityTokenGoesToChurn() async {
        let rig = await PhoneRig.ready()
        await rig.activity.tokenChanged(Data([1, 2, 3]))
        #expect(rig.churn.requested("POST live-activity"))
    }
}

@MainActor
@Suite struct PhoneGettingTests {
    private func movie() throws -> SearchResult { try decode(Fixture.dune) }
    private func show() throws -> SearchResult { try decode(Fixture.severance) }

    private func readyToFetch() async -> PhoneRig {
        let rig = await PhoneRig.ready()
        rig.churn.answer("POST requests", Fixture.added)
        rig.churn.answer("GET library/movies/42/releases", Fixture.releases)
        rig.churn.answer("POST library/movies/42/releases/grab", ["status": "grabbed", "title": "Dune"])
        return rig
    }

    @Test func gettingAMovieStartsItsDownload() async throws {
        let rig = await readyToFetch()
        let dune = try movie()
        await rig.model.get(dune)
        let arrival = try #require(rig.model.arrivals[Fixture.duneKey])
        #expect(arrival.started == true)
        #expect(arrival.arrId == 42)
        #expect(arrival.problem == nil)
        #expect(rig.model.outcome?.succeeded == true)
        #expect(rig.model.fetchSteps.isEmpty)
        #expect(rig.churn.requested("POST library/movies/42/releases/grab"))
        #expect(rig.model.status(of: arrival) == .starting)
        #expect(rig.model.activeCount == 1)
        #expect(await eventually { rig.notices.asked == 1 })
        #expect(rig.activity.shown.last?.moving != nil)
    }

    @Test func gettingAShowAddsIt() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.answer("POST requests", ["status": "added", "service": "sonarr", "title": "Severance", "id": 7])
        let severance = try show()
        await rig.model.get(severance)
        let arrival = try #require(rig.model.arrivals[severance.key])
        #expect(rig.model.status(of: arrival) == .requested)
        #expect(!rig.churn.requests.contains { $0.contains("releases") })
    }

    @Test func noCopyIsKeptWithTheReason() async throws {
        let rig = await readyToFetch()
        rig.churn.answer("GET library/movies/42/releases", Fixture.noReleases)
        let dune = try movie()
        await rig.model.get(dune)
        let arrival = try #require(rig.model.arrivals[Fixture.duneKey])
        #expect(rig.model.status(of: arrival) == .noCopy("Nothing found."))
        #expect(rig.model.outcome?.succeeded == false)
        #expect(rig.model.canGet(dune))
    }

    @Test func aCinemaCopyWaitsForSomeoneToSayItWillDo() async throws {
        let rig = await readyToFetch()
        rig.churn.answer("GET library/movies/42/releases", ["state": "ready", "groups": [[
            "tier": 2, "label": "1080p", "releases": [["id": "ts", "title": "Dune.1080p.HDTS.x264", "canGrab": true, "seeders": 500, "cam": true]],
        ]]])
        let dune = try movie()
        await rig.model.get(dune)
        #expect(rig.model.status(of: dune) == .cinemaOnly)
        #expect(rig.model.canGet(dune))
        #expect(!rig.churn.requested("POST library/movies/42/releases/grab"))
        await rig.model.get(dune, cinema: true)
        #expect(rig.churn.requested("POST library/movies/42/releases/grab"))
        #expect(rig.model.status(of: dune) == .starting)
    }

    private func downloading(_ status: String = "downloading") -> [String: Any] {
        ["key": "d1", "kind": "movie", "title": "Dune", "tmdbId": 438_631, "movieId": 42, "status": status, "progress": 30]
    }

    @Test(arguments: ["downloading", "queued", "warning"])
    func aDownloadCanBeStoppedAndGotAgain(status: String) async throws {
        let rig = await readyToFetch()
        let dune = try movie()
        await rig.model.get(dune)
        #expect(!rig.model.canStop(try #require(rig.model.arrivals[Fixture.duneKey])))
        rig.churn.answer("GET activity", ["items": [downloading(status)]])
        await rig.model.refreshDownloads()
        let arrival = try #require(rig.model.arrivals[Fixture.duneKey])
        #expect(rig.model.canStop(arrival))
        rig.churn.answer("DELETE library/movies/radarr/42/download", ["status": "cancelled", "service": "radarr", "queueRemoved": 0, "downloadClientRemoved": 1])
        #expect(await stop(arrival, rig, leaving: []) == nil)
        #expect(rig.churn.requested("DELETE library/movies/radarr/42/download"))
        #expect(rig.model.status(of: dune) == .notStarted)
        #expect(rig.model.canGet(dune))
    }

    private static let delete = "DELETE library/movies/radarr/42/download"

    /// Stops it, with these downloads left in Churn from the moment it's told.
    private func stop(_ arrival: Arrival, _ rig: PhoneRig, leaving left: [[String: Any]]) async -> String? {
        let release = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend(Self.delete, until: release.stream)
        let stopping = Task { await rig.model.stop(arrival) }
        for await _ in asked { break }
        rig.churn.answer("GET activity", ["items": left])
        release.continuation.finish()
        return await stopping.value
    }

    /// The answer was lost, so only Churn's list can say.
    @Test(arguments: [true, false]) func aLostAnswerToStoppingIsNotARefusal(stopped: Bool) async throws {
        let rig = await readyToFetch()
        let dune = try movie()
        await rig.model.get(dune)
        rig.churn.answer("GET activity", ["items": [downloading()]])
        await rig.model.refreshDownloads()
        rig.churn.failure = .networkConnectionLost
        rig.churn.lose(Self.delete)
        let arrival = try #require(rig.model.arrivals[Fixture.duneKey])
        let said = await stop(arrival, rig, leaving: stopped ? [] : [downloading()])
        #expect((said == nil) == stopped)
        #expect(rig.model.canStop(arrival) == !stopped)
        #expect(!stopped || rig.model.status(of: dune) == .notStarted)
    }

    @Test func aLostAnswerToADownloadIsNotAFailure() async throws {
        let rig = await readyToFetch()
        let dune = try movie()
        rig.churn.failure = .networkConnectionLost
        rig.churn.lose(Self.grab)
        await rig.model.get(dune)
        #expect(rig.model.status(of: dune) == .starting)
        #expect(rig.model.arrivals[Fixture.duneKey]?.problem == nil && rig.model.outcome == nil)
        #expect(grabs(rig) == 1)
    }

    @Test func aDownloadThatCantBeStoppedSaysWhyAndStays() async throws {
        let rig = await readyToFetch()
        await rig.model.get(try movie())
        rig.churn.answer("GET activity", ["items": [downloading()]])
        await rig.model.refreshDownloads()
        rig.churn.answer("DELETE library/movies/radarr/42/download", status: 500, ["error": ["code": "boom", "message": "Radarr is down."]])
        let arrival = try #require(rig.model.arrivals[Fixture.duneKey])
        #expect(await rig.model.stop(arrival) == "Radarr is down.")
        #expect(rig.model.canStop(arrival))
        // Being added to the library is past stopping.
        rig.churn.answer("GET activity", ["items": [downloading("importing")]])
        await rig.model.refreshDownloads()
        #expect(!rig.model.canStop(arrival))
        // Nor does it look stopped.
        #expect(await rig.model.stop(arrival) != nil)
    }

    /// Gets Dune, cut off at `route` by the phone being put away.
    private func cutOff(at route: String) async throws -> PhoneRig {
        let rig = await readyToFetch()
        let dune = try movie()
        let release = AsyncStream<Void>.makeStream()
        rig.churn.failure = .networkConnectionLost
        rig.churn.lose(route)
        let asked = rig.churn.suspend(route, until: release.stream)
        let getting = Task { await rig.model.get(dune, quality: .saveSpace) }
        for await _ in asked { break }
        rig.model.wentToBackground()
        release.continuation.finish()
        await getting.value
        #expect(rig.model.status(of: dune) == (route == Self.grab ? .starting : .fetching(.finding)))
        #expect(rig.model.outcome == nil)
        return rig
    }

    private static let grab = "POST library/movies/42/releases/grab"
    private func grabs(_ rig: PhoneRig) -> Int { rig.churn.requests.filter { $0 == Self.grab }.count }

    @Test func gettingCutOffWithThePhoneAwayIsCarriedOnWith() async throws {
        let rig = try await cutOff(at: "GET library/movies/42/releases")
        #expect(grabs(rig) == 0)
        await rig.model.refreshDownloads()
        #expect(await eventually { rig.model.arrivals[Fixture.duneKey]?.started == true })
        #expect(grabs(rig) == 1)
        #expect(rig.model.arrivals[Fixture.duneKey]?.unfinished == nil)
    }

    @Test func oneThatArrivedMeanwhileIsNotGotAgain() async throws {
        let rig = try await cutOff(at: "GET library/movies/42/releases")
        // The library this app knows is from before it arrived.
        rig.churn.answer("GET library", ["state": "ok", "items": [["id": "j9", "type": "Movie", "name": "Dune", "tmdbId": 438_631]]])
        await rig.model.refreshDownloads()
        #expect(rig.model.library.contains { $0.id == "j9" })
        #expect(rig.model.fetchSteps.isEmpty)
        #expect(rig.model.arrivals[Fixture.duneKey]?.unfinished == nil)
        #expect(grabs(rig) == 0)
    }

    @Test func nothingIsCarriedOnWithUntilTheLibraryAnswers() async throws {
        let rig = try await cutOff(at: "GET library/movies/42/releases")
        rig.churn.answer("GET library", status: 500, ["error": ["code": "boom", "message": "Down."]])
        await rig.model.refreshDownloads()
        #expect(rig.model.fetchSteps.isEmpty)
        #expect(rig.model.arrivals[Fixture.duneKey]?.unfinished != nil)
        #expect(grabs(rig) == 0)
    }

    @Test func oneChurnMayHaveStartedIsNotStartedAgain() async throws {
        let rig = try await cutOff(at: Self.grab)
        #expect(grabs(rig) == 1)
        await rig.model.refreshDownloads()
        #expect(rig.model.status(of: try movie()) == .starting)
        #expect(rig.model.fetchSteps.isEmpty)
        #expect(grabs(rig) == 1)
    }

    @Test func signingOutStopsGettingBeforeItStartsADownload() async throws {
        let rig = await readyToFetch()
        let dune = try movie()
        let release = AsyncStream<Void>.makeStream()
        let asked = rig.churn.suspend("GET library/movies/42/releases", until: release.stream)
        let getting = Task { await rig.model.get(dune) }
        for await _ in asked { break }
        let key = try #require(rig.defaults.dictionaryRepresentation().keys.first { $0.hasPrefix("arrivals.") })
        rig.model.signOut()
        release.continuation.finish()
        await getting.value
        #expect(grabs(rig) == 0)
        #expect(rig.model.fetchSteps.isEmpty)
        let saved = try JSONDecoder().decode(ArrivalList.self, from: try #require(rig.defaults.data(forKey: key)))
        #expect(saved.items.allSatisfy { $0.unfinished == nil })
    }

    @Test func withDownloadsOffACutOffRequestDoesNotKeepReloadingTheLibrary() async throws {
        let rig = try await cutOff(at: "GET library/movies/42/releases")
        rig.churn.answer("GET auth/session", ["authenticated": true, "user": StubChurn.sam, "downloads": false])
        await rig.model.becameActive()
        #expect(!rig.model.canDownload)
        func reads() -> Int { rig.churn.requests.filter { $0 == "GET library" }.count }
        await rig.model.refreshDownloads()
        let before = reads()
        await rig.model.refreshDownloads()
        await rig.model.refreshDownloads()
        #expect(reads() == before)
        #expect(grabs(rig) == 0)
    }

    /// Churn may no longer know this phone as the app opens, before the list is loaded.
    @Test func beingSignedOutAtLaunchKeepsTheListButCarriesNothingOn() async throws {
        let rig = PhoneRig(signedIn: household())
        var ready = Arrival(try show(), at: .now)
        ready.readyAt = .now
        var cut = Arrival(try movie(), at: .now)
        cut.unfinished = .init(quality: nil, cinema: false, askedAt: .now)
        rig.defaults.set(try JSONEncoder().encode(ArrivalList([ready, cut])), forKey: "arrivals.sam")
        rig.churn.answer("GET auth/session", status: 401, ["error": ["code": "unauthorized", "message": "Sign in."]])
        rig.model.appIsActive = { true }
        await rig.model.start()
        #expect(rig.model.phase != .ready)
        let saved = try JSONDecoder().decode(ArrivalList.self, from: try #require(rig.defaults.data(forKey: "arrivals.sam")))
        #expect(saved.items.map(\.key) == [ready.key, cut.key])
        #expect(saved.items.allSatisfy { $0.unfinished == nil })
    }

    @Test func aMovieOnItsWayOpensItsPage() throws {
        let arrival = Arrival(try movie(), at: .now)
        #expect(Page.movie(arrival, in: []) == .movie(arrival.result))
        let item: LibraryItem = try decode(["id": "j9", "type": "Movie", "name": "Dune", "tmdbId": 438_631])
        #expect(Page.movie(arrival, in: [item]) == .title(item))
    }

    @Test func aFailureIsKeptAndCanBeTriedAgain() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.answer("POST requests", status: 500, ["error": ["code": "boom", "message": "Radarr is down."]])
        let dune = try movie()
        await rig.model.get(dune)
        let arrival = try #require(rig.model.arrivals[Fixture.duneKey])
        let failed = try #require(rig.model.outcome)
        #expect(!failed.succeeded)
        // Failing again is felt again.
        await rig.model.get(dune)
        #expect(rig.model.outcome != failed && rig.model.outcome?.succeeded == false)
        guard case .failed = rig.model.status(of: arrival) else {
            Issue.record("expected a failure, got \(rig.model.status(of: arrival))")
            return
        }
        #expect(rig.model.canGet(dune))
    }

    @Test func aSecondPressWhileFetchingDoesNothing() async throws {
        let rig = await readyToFetch()
        let dune = try movie()
        async let first: Void = rig.model.get(dune)
        async let second: Void = rig.model.get(dune)
        _ = await (first, second)
        #expect(rig.churn.requests.filter { $0 == "POST requests" }.count == 1)
    }

    @Test func gettingNeedsASignIn() async throws {
        let rig = PhoneRig()
        await rig.model.get(try movie())
        #expect(rig.model.arrivals.items.isEmpty)
        #expect(rig.churn.requests.isEmpty)
    }

    @Test func whatCanBeGot() throws {
        let rig = PhoneRig()
        #expect(rig.model.canGet(try movie()))
        var owned = Fixture.dune
        owned["inLibrary"] = true
        owned["available"] = true
        #expect(!rig.model.canGet(try decode(owned)))
        // Asked for but never downloaded: worth asking again.
        owned["available"] = false
        #expect(rig.model.canGet(try decode(owned)))
        var showOwned = Fixture.severance
        showOwned["inLibrary"] = true
        #expect(!rig.model.canGet(try decode(showOwned)))
    }

    @Test func aDownloadInChurnShowsOnASearchResult() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET activity", ["items": [Fixture.downloading(progress: 50)]])
        await rig.model.refreshDownloads()
        let dune = try movie()
        #expect(rig.model.status(of: dune) == .downloading(progress: 0.5, secondsLeft: 600))
        #expect(!rig.model.canGet(dune))
        var other = Fixture.dune
        other["tmdbId"] = 1
        other["key"] = "movie:1"
        #expect(rig.model.status(of: try decode(SearchResult.self, other)) == nil)
    }
}

@MainActor
@Suite struct PhoneOnItsWayTests {
    /// Dune, asked for on this iPhone and saved for Sam.
    private func savedArrival(in defaults: UserDefaults, requestedAt: Date = .now) throws {
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: requestedAt)
        defaults.set(try JSONEncoder().encode(list), forKey: "arrivals.sam")
    }

    @Test func whatWasAskedForIsSavedPerPerson() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.answer("POST requests", status: 500, ["error": ["code": "boom", "message": "No."]])
        await rig.model.get(try decode(Fixture.dune))
        let data = try #require(rig.defaults.data(forKey: "arrivals.sam"))
        let saved = try JSONDecoder().decode(ArrivalList.self, from: data)
        #expect(saved[Fixture.duneKey] != nil)
    }

    /// A Churn with no way to download says so; one that doesn't say always could.
    @Test(arguments: [(false, false), (true, true), (nil, true)] as [(Bool?, Bool)])
    func gettingIsOfferedOnlyWhereChurnDownloads(says: Bool?, offered: Bool) async throws {
        let rig = PhoneRig(signedIn: household())
        var session: [String: Any] = ["authenticated": true, "user": ["id": "sam", "name": "Sam", "isAdmin": false]]
        session["downloads"] = says
        rig.churn.answer("GET auth/session", session)
        await rig.model.start()
        #expect(rig.model.phase == .ready)
        #expect(rig.model.canDownload == offered)
        #expect(rig.model.canGet(try decode(Fixture.dune)) == offered)
    }

    @Test func savedArrivalsLoadAtLaunch() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults)
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        await rig.model.start()
        #expect(rig.model.arrivals[Fixture.duneKey] != nil)
        #expect(rig.model.activeCount == 1)
    }

    @Test func anotherPersonsArrivalsAreNotLoaded() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults)
        let rig = PhoneRig(signedIn: household([("alex", "Alex")], current: "alex"), defaults: defaults)
        rig.churn.answer("GET auth/session", ["authenticated": true, "user": ["id": "alex", "name": "Alex", "isAdmin": false]])
        await rig.model.start()
        #expect(rig.model.arrivals.items.isEmpty)
    }

    @Test func nothingIsReadyUntilChurnsDownloadsAreKnown() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults)
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        await rig.model.start()
        #expect(rig.model.arrivals[Fixture.duneKey]?.readyAt == nil)
        #expect(rig.notices.allPosted.isEmpty)

        await rig.model.refreshDownloads()
        #expect(rig.model.arrivals[Fixture.duneKey]?.readyAt != nil)
        #expect(rig.notices.allPosted.map(\.key) == [Fixture.duneKey])
        #expect(rig.model.activeCount == 0)
        // The Live Activity ends, saying what arrived.
        #expect(rig.activity.shown.last?.moving == nil)
        #expect(rig.activity.shown.last?.arrived != nil)
    }

    @Test func stillDownloadingIsNotReadyEvenIfInTheLibrary() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults)
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        rig.churn.answer("GET activity", ["items": [Fixture.downloading(progress: 80)]])
        await rig.model.start()
        await rig.model.refreshDownloads()
        #expect(rig.model.arrivals[Fixture.duneKey]?.readyAt == nil)
        #expect(rig.notices.allPosted.isEmpty)
        #expect(rig.activity.shown.last?.moving != nil)
    }

    @Test func aReadyNoticeIsPostedOnce() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults)
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        await rig.model.start()
        await rig.model.refreshDownloads()
        await rig.model.refresh()
        await rig.model.refresh()
        #expect(rig.notices.allPosted.count == 1)
    }

    @Test func signingOutDuringTheClaimSuppressesThePreviousAccountsNotice() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults)
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        rig.churn.answer("GET library", ["state":"ok", "items":StubChurn.library + [Fixture.duneInLibrary]])
        let route = "POST ready-alerts/claim"
        rig.churn.answer(route, ["keys":[Fixture.duneKey]])
        await rig.model.start()
        let release = AsyncStream<Void>.makeStream()
        _ = rig.churn.suspend(route, until:release.stream)
        let refresh = Task { await rig.model.refreshDownloads() }
        let requested = await eventually { rig.churn.requested(route) }
        rig.model.signOut()
        release.continuation.finish()
        await refresh.value
        #expect(requested)
        #expect(rig.notices.allPosted.isEmpty)
    }

    @Test func whatChurnAlreadyPushedIsNotSaidAgain() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults)
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        rig.churn.answer("POST ready-alerts/claim", ["keys": [String]()])
        await rig.model.start()
        await rig.model.refreshDownloads()
        #expect(rig.churn.requested("POST ready-alerts/claim"))
        #expect(rig.model.arrivals[Fixture.duneKey]?.readyAt != nil)
        #expect(rig.notices.allPosted.isEmpty)
    }

    @Test func aTappedNoticeOpensTheTitleOrOnItsWay() async throws {
        let rig = PhoneRig(signedIn: household())
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        // Tapped before the app has loaded, as on a cold launch.
        rig.model.openReady(Fixture.duneKey)
        #expect(rig.model.destination == nil)
        await rig.model.start()
        guard case let .page(item) = rig.model.destination else { Issue.record("No page opened"); return }
        #expect(item.tmdbId.map { "movie:\($0)" } == Fixture.duneKey)
        rig.model.openReady("movie:1")
        #expect(rig.model.destination == .onItsWay)
    }

    @Test func downloadsChurnStartedElsewhereAppear() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET activity", ["items": [Fixture.downloading()]])
        await rig.model.refreshDownloads()
        // Known only once Churn's requests are known too: the next look.
        await rig.model.refresh()
        #expect(rig.model.arrivals.items.map(\.title) == ["Dune"])
        #expect(rig.model.activeCount == 1)
    }

    @Test func aMovieFromAnotherDeviceFinishesBetweenLibraryChecks() async throws {
        let rig = await PhoneRig.ready()
        let dune = try decode(SearchResult.self, Fixture.dune)
        rig.churn.answer("GET library/requested", ["items": [
            ["kind": "movie", "arrId": 42, "title": "Dune", "tmdbId": 438_631, "available": false]
        ]])
        await rig.model.refresh()
        rig.churn.answer("GET activity", ["items": [Fixture.downloading(progress: 100, status: "importing")]])
        await rig.model.refreshDownloads()
        let reads = { rig.churn.requests.filter { $0 == "GET library" }.count }

        // Activity ends just after a library read. The next answer still lags behind.
        let before = reads()
        rig.churn.answer("GET activity", ["items": [] as [Any]])
        await rig.model.refreshDownloads()
        #expect(reads() == before + 1)
        #expect(rig.model.status(of: dune) == .importing)
        #expect(!rig.model.canGet(dune))
        #expect(rig.model.activeCount == 1)
        #expect(rig.notices.allPosted.isEmpty)
        await rig.model.refreshDownloads()
        #expect(reads() == before + 1)

        rig.model.lastLibraryCheck = .now - 21
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        await rig.model.refreshDownloads()
        #expect(rig.model.status(of: dune) == .ready)
        #expect(rig.model.activeCount == 0)
        #expect(rig.notices.allPosted.map(\.key) == [Fixture.duneKey])
        #expect(!rig.churn.requested("POST requests"))
    }

    @Test func aFinishingDownloadWaitsBeforeLookingAgain() async throws {
        let rig = await readyToGetDune()
        rig.churn.answer("GET activity", ["items": [Fixture.downloading(progress: 100, status: "importing")]])
        let looksBefore = rig.churn.requests.filter { $0 == "GET library" }.count
        await rig.model.refreshDownloads()
        // Checked under 20 seconds ago: not yet.
        #expect(rig.churn.requests.filter { $0 == "GET library" }.count == looksBefore)
    }

    private func readyToGetDune() async -> PhoneRig {
        let rig = await PhoneRig.ready()
        rig.churn.answer("POST requests", Fixture.added)
        rig.churn.answer("GET library/movies/42/releases", Fixture.releases)
        rig.churn.answer("POST library/movies/42/releases/grab", ["status": "grabbed", "title": "Dune"])
        await rig.model.get(try! decode(Fixture.dune))
        return rig
    }

    @Test func oldArrivalsArePruned() async throws {
        let defaults = freshDefaults()
        try savedArrival(in: defaults, requestedAt: .now.addingTimeInterval(-ArrivalList.keepWaiting - 60))
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        await rig.model.start()
        #expect(rig.model.arrivals.items.isEmpty)
    }

    @Test func theDemoSavesNoArrivals() async throws {
        let rig = PhoneRig(signedIn: household(), demo: true)
        rig.model.phase = .signIn(StubChurn.baseURL)
        rig.churn.answer("POST tv/pair/start", Fixture.pairing())
        rig.churn.answer("GET tv/pair/ABC123", Fixture.approved)
        rig.model.signIn(presenting: FakeApprovalPage())
        #expect(await eventually { rig.model.phase == .ready })
        rig.churn.answer("POST requests", status: 500, ["error": ["code": "boom", "message": "No."]])
        await rig.model.get(try decode(Fixture.severance))
        #expect(rig.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("arrivals.") })
    }
}

@MainActor
@Suite struct PhoneBackgroundTests {
    @Test func withoutASignInThereIsNothingToCheck() async {
        let rig = PhoneRig()
        #expect(await rig.model.checkInBackground() == false)
        #expect(rig.churn.requests.isEmpty)
    }

    @Test func aBackgroundLaunchSignsInAndLooks() async throws {
        let defaults = freshDefaults()
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: .now)
        defaults.set(try JSONEncoder().encode(list), forKey: "arrivals.sam")
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        #expect(await rig.model.checkInBackground() == true)
        #expect(rig.model.phase == .ready)
        #expect(rig.churn.requested("GET activity"))
		// Verify the account before exposing any saved queue.
		#expect(rig.churn.requests.first == "GET auth/session")
    }

    @Test(arguments:[403,404,408]) func interruptedVerification(_ status:Int) async {
        let rig = await PhoneRig.ready()
        rig.churn.answer("GET auth/session",status:status,[:])
        await rig.model.becameActive()
        #expect(rig.model.phase == .ready)
        #expect(rig.model.mustVerify)
        #expect(!rig.model.library.isEmpty)
    }

    @Test func nothingOnItsWayMeansNoMoreChecks() async {
        let rig = PhoneRig(signedIn: household())
        #expect(await rig.model.checkInBackground() == false)
    }

    @Test func itArrivingInTheBackgroundIsAnnounced() async throws {
        let defaults = freshDefaults()
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: .now)
        defaults.set(try JSONEncoder().encode(list), forKey: "arrivals.sam")
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [Fixture.duneInLibrary]])
        #expect(await rig.model.checkInBackground() == false)
        #expect(rig.notices.allPosted.map(\.key) == [Fixture.duneKey])
    }

    @Test func theDemoNeverChecksInTheBackground() async {
        let rig = PhoneRig(signedIn: household(), demo: true)
        #expect(await rig.model.checkInBackground() == false)
    }
}
