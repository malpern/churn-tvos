#if os(iOS)
import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
@testable import Churn

/// Saving a whole season on this device from its ⋯ menu.
@MainActor
@Suite struct SeasonSavesTests {
    /// Five episodes: four in the library, the third still to be got.
    private static var show: [String: Any] {
        ["sonarrId": 7, "series": ["title": "Severance"], "defaultSeason": 1,
         "seasons": [["seasonNumber": 1, "name": "Season 1", "episodeCount": 5, "availableCount": 4]],
         "episodes": (1...5).map { n -> [String: Any] in
             var episode: [String: Any] = ["key": "k\(n)", "seasonNumber": 1, "episodeNumber": n, "title": "Part \(n)",
                                           "runtimeMinutes": 50, "availability": n == 3 ? "missing" : "jellyfin"]
             if n != 3 { episode["jellyfinId"] = "e\(n)" }
             return episode
         }]
    }

    private func answer(_ churn: StubChurn) {
        churn.answer("GET library/shows/jellyfin/j3", Self.show)
        for n in [1, 2, 4, 5] {
            churn.answer("GET playback/items/e\(n)", ["state": "ok", "item": [
                "id": "e\(n)", "name": "Part \(n)", "type": "Episode", "streamUrl": "/stream/e\(n).mp4", "playbackMethod": "direct",
                "quality": "medium", "subtitles": [] as [Any], "seriesName": "Severance", "seasonNumber": 1, "episodeNumber": n,
                "runtimeTicks": Ticks.ticks(3000),
            ] as [String: Any]])
        }
    }

    private func rig(free: Int64? = nil, saved: [OfflineTitle] = [], defaults: UserDefaults = freshDefaults()) async -> PhoneRig {
        let rig = PhoneRig(signedIn: household(), phoneDestination: false, availableBytes: free.map { bytes in { bytes } },
                           saved: saved, defaults: defaults)
        answer(rig.churn)
        rig.model.appIsActive = { true }
        await rig.model.start()
        return rig
    }

    private func season(_ rig: PhoneRig) async throws -> SeasonSaves {
        let getting = try #require(rig.model.showGetting(.jellyfin("j3")))
        await getting.load()
        return SeasonSaves(getting.episodes(in: 1), seriesId: "j3", getting: getting, model: rig.model)
    }

    private func underWay(_ rig: PhoneRig) -> [String] {
        rig.model.offline.shelf.titles.filter { if case .downloading = $0.state { true } else { false } }.map(\.id).sorted()
    }

    private func finish(_ id: String, _ rig: PhoneRig) throws {
        let file = rig.folder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        try Data([1]).write(to: file)
        rig.model.offline.fileArrived(id, at: file, response: nil)
        rig.model.offline.finished(id, error: nil)
    }

    @Test func aSeasonIsSavedTwoAtATimeInOrder() async throws {
        let rig = await rig()
        let saves = try await season(rig)
        // The third isn't in the library.
        #expect(saves.missing.map(\.id) == ["e1", "e2", "e4", "e5"])
        #expect(rig.model.saveSeason(saves.missing) == nil)
        #expect(await eventually { underWay(rig) == ["e1", "e2"] && rig.model.queuedEpisodes.map(\.id) == ["e4", "e5"] })

        try finish("e1", rig)
        #expect(await eventually { underWay(rig) == ["e2", "e4"] && rig.model.queuedEpisodes.map(\.id) == ["e5"] })
        let now = try await season(rig)
        #expect(now.saved == ["e1"] && now.moving == ["e2", "e4", "e5"] && now.missing.isEmpty)
    }

    /// One that fails gives up its place, and can be tried again from its row or the menu.
    @Test func aFailureDoesntHoldUpTheRest() async throws {
        let rig = await rig()
        rig.churn.answer("GET playback/items/e1", status: 500, ["error": ["code": "broken", "message": "No."]])
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        #expect(await eventually { underWay(rig) == ["e2", "e4"] })
        #expect(rig.model.offline.problems["e1"] != nil)
        #expect(try await season(rig).missing.map(\.id) == ["e1"])
    }

    @Test(arguments: [true, false]) func withNoAnswerTheyWait(offline: Bool) async throws {
        let rig = await rig()
        let saves = try await season(rig)
        if offline { rig.churn.offline = true }
        else { for n in [1, 2, 4, 5] { rig.churn.answer("GET playback/items/e\(n)", status: 502, body: Data()) } }
        #expect(rig.model.saveSeason(saves.missing) == nil)
        #expect(await eventually { rig.churn.requested("GET playback/items/e2") || rig.churn.requests.filter { $0 == "GET auth/session" }.count > 2 })
        #expect(rig.model.queuedEpisodes.count == 4 && rig.model.offline.problems.isEmpty && underWay(rig).isEmpty)

        rig.churn.offline = false
        answer(rig.churn)
        #expect(await eventually {
            rig.model.startQueuedEpisodes()
            return underWay(rig) == ["e1", "e2"]
        })
    }

    @Test func stoppingLeavesWhatWasSavedAndStartsNothingMore() async throws {
        let rig = await rig()
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        #expect(await eventually { underWay(rig) == ["e1", "e2"] })
        try finish("e1", rig)
        #expect(await eventually { underWay(rig) == ["e2", "e4"] })
        await rig.model.stopSaving(try await season(rig).moving)
        #expect(rig.model.queuedEpisodes.isEmpty && underWay(rig).isEmpty)
        #expect(try await season(rig).saved == ["e1"])
        await rig.model.removeSaved(["e1"])
        #expect(rig.model.offline.shelf.titles.isEmpty)
        #expect(!rig.churn.requested("GET playback/items/e5"))
    }

    @Test func aSeasonThatWontFitDoesntStart() async throws {
        // Four 50-minute episodes need about 8.4 GB, and 500 MB stays free.
        let rig = await rig(free: 8_000_000_000)
        let answer = try #require(rig.model.saveSeason(try await season(rig).missing))
        #expect(answer.needed == 8_400_000_000 && answer.free == 7_500_000_000)
        #expect(rig.model.queuedEpisodes.isEmpty && !rig.churn.requested("GET playback/items/e1"))
        let roomy = await self.rig(free: 9_000_000_000)
        #expect(roomy.model.saveSeason(try await season(roomy).missing) == nil)
    }

    @Test func theQueueOutlastsTheAppButNotTheAccount() async throws {
        let defaults = freshDefaults()
        let first = await rig(defaults: defaults)
        #expect(first.model.saveSeason(try await season(first).missing) == nil)
        #expect(await eventually { first.model.queuedEpisodes.map(\.id) == ["e4", "e5"] })
        let second = await rig(defaults: defaults)
        #expect(second.model.queuedEpisodes.map(\.id) == ["e4", "e5"])
        second.model.signOut()
        #expect(second.model.queuedEpisodes.isEmpty)
        #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("queuedEpisodes.") })
    }

    /// One file can hold two episodes: it is saved, counted and sized once.
    @Test func aDoubleEpisodeIsSavedOnce() async throws {
        let rig = await rig()
        var show = Self.show
        var episodes = show["episodes"] as! [[String: Any]]
        episodes[1]["jellyfinId"] = "e1"
        show["episodes"] = episodes
        rig.churn.answer("GET library/shows/jellyfin/j3", show)
        #expect(try await season(rig).missing.map(\.id) == ["e1", "e4", "e5"])
    }

    /// Its old failure isn't an answer to this request.
    @Test func oneThatFailedBeforeWaitsForAConnectionToo() async throws {
        let rig = await rig()
        let saves = try await season(rig).missing
        #expect(rig.model.saveSeason([saves[0]]) == nil)
        #expect(await eventually { underWay(rig) == ["e1"] })
        rig.model.offline.finished("e1", error: URLError(.badServerResponse))
        #expect(rig.model.offline.problem("e1") != nil)

        rig.churn.answer("GET playback/items/e1", status: 502, body: Data())
        let asked = rig.churn.requests.count
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        // Asked for twice: the first time didn't drop it.
        let tries = { rig.churn.requests.dropFirst(asked).count { $0 == "GET playback/items/e1" } }
        #expect(await eventually {
            if tries() < 2 { rig.model.startQueuedEpisodes() }
            return tries() == 2 && underWay(rig) == ["e2"]
        })
        #expect(rig.model.isQueued("e1"))
        #expect(try await season(rig).moving.contains("e1"))

        answer(rig.churn)
        #expect(await eventually {
            rig.model.startQueuedEpisodes()
            return underWay(rig) == ["e1", "e2"]
        })
    }

    @Test func oneChurnNeverAnswersForDoesntHoldUpTheRest() async throws {
        let rig = await rig()
        for n in [1, 2] { rig.churn.answer("GET playback/items/e\(n)", status: 504, body: Data()) }
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        #expect(await eventually {
            rig.model.startQueuedEpisodes()
            return underWay(rig) == ["e4", "e5"]
        })
        #expect(rig.model.offline.problem("e1") != nil && rig.model.offline.problem("e2") != nil)
        #expect(rig.model.queuedEpisodes.isEmpty)
    }

    /// The system wakes the app first and says which download ended after.
    @Test func wokenInTheBackgroundItWaitsToHearWhatEnded() async throws {
        let rig = await rig()
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        #expect(await eventually { underWay(rig) == ["e1", "e2"] && rig.model.queuedEpisodes.count == 2 })
        var done = false
        let woken = Task { await rig.model.continueSavingInBackground("files"); done = true }
        for _ in 0..<100 { await Task.yield() }
        #expect(!done)
        try finish("e1", rig)
        rig.model.offline.eventsDelivered("files")
        await woken.value
        #expect(underWay(rig) == ["e2", "e4"])
    }

    @Test func allowingMobileDataKeepsToTwo() async throws {
        let rig = await rig()
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        #expect(await eventually { underWay(rig) == ["e1", "e2"] && rig.model.queuedEpisodes.count == 2 })
        rig.model.offline.onCellular = true
        await rig.model.offline.allowCellular(true, client: rig.model.client)
        #expect(underWay(rig).isEmpty)
        rig.model.startQueuedEpisodes()
        #expect(await eventually { underWay(rig) == ["e1", "e2"] })
        #expect(rig.model.queuedEpisodes.map(\.id) == ["e4", "e5"])
    }

    @Test func removingOneThatFailedTakesItOutOfTheQueue() async throws {
        let rig = await rig()
        let saves = try await season(rig).missing
        #expect(rig.model.saveSeason([saves[2]]) == nil)
        #expect(await eventually { underWay(rig) == ["e4"] })
        rig.model.offline.finished("e4", error: URLError(.badServerResponse))
        #expect(rig.model.saveSeason(saves) == nil)
        #expect(await eventually { underWay(rig) == ["e1", "e2"] })
        await rig.model.removeDownload("e4")
        #expect(rig.model.queuedEpisodes.map(\.id) == ["e5"] && rig.model.offline.title("e4") == nil)
    }

    /// Before the queue's own request has gone out, or while it is waiting.
    @Test(arguments: [0, 1, 2, 5, 20]) func stoppedThenAskedForAgainItIsSaved(after steps: Int) async throws {
        let rig = await rig()
        #expect(rig.model.saveSeason([try await season(rig).missing[0]]) == nil)
        for _ in 0..<steps { await Task.yield() }
        await rig.model.removeDownload("e1")
        rig.model.download("e1", seriesId: "j3")
        #expect(await eventually { underWay(rig) == ["e1"] })
        #expect(rig.model.queuedEpisodes.isEmpty)
    }

    @Test(arguments: [0, 1, 2, 5, 20]) func stoppingOneBeingAskedForGivesItsPlaceToTheNext(after steps: Int) async throws {
        let rig = await rig()
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        for _ in 0..<steps { await Task.yield() }
        await rig.model.removeDownload("e1")
        #expect(await eventually { underWay(rig) == ["e2", "e4"] })
    }

    @Test func lateNewsIsNotForTheNextWake() async {
        let rig = await rig()
        let offline = rig.model.offline
        await offline.waitForEvents("files", atMost: .zero)
        offline.eventsDelivered("files")
        var done = false
        let next = Task { await offline.waitForEvents("files"); done = true }
        for _ in 0..<100 { await Task.yield() }
        #expect(!done)
        offline.eventsDelivered("files")
        await next.value
    }

    /// Or the next wake would stop waiting before hearing which download ended.
    @Test func whatWasSaidWhileOpenIsNotForTheNextWake() async {
        let rig = await rig()
        let offline = rig.model.offline
        offline.eventsDelivered("files")
        offline.wentToBackground()
        var done = false
        let woken = Task { await offline.waitForEvents("files"); done = true }
        for _ in 0..<100 { await Task.yield() }
        #expect(!done)
        offline.eventsDelivered("files")
        await woken.value
    }

    /// Churn is still getting it ready, which isn't a failure to answer.
    @Test func oneBeingPreparedAlreadyKeepsItsTurn() async throws {
        let rig = await rig()
        let first = try await season(rig).missing[0]
        let client = try #require(rig.model.client)
        let release = AsyncStream<Void>.makeStream()
        var asked = rig.churn.suspend("GET playback/items/e1", until: release.stream).makeAsyncIterator()
        let preparing = Task { await rig.model.offline.download("e1", seriesId: "j3", client: client) }
        _ = await asked.next()
        #expect(rig.model.saveSeason([first]) == nil)
        for _ in 0..<5 {
            rig.model.startQueuedEpisodes()
            for _ in 0..<100 { await Task.yield() }
        }
        #expect(rig.model.isQueued("e1") && rig.model.offline.problem("e1") == nil)
        release.continuation.finish()
        await preparing.value
        #expect(await eventually { underWay(rig) == ["e1"] && rig.model.queuedEpisodes.isEmpty })
    }

    /// Saved before Churn has repackaged it, a file can repeat its last seconds.
    private func gettingReady(_ id: String, _ churn: StubChurn, _ waiting: Bool = true) {
        var item: [String: Any] = ["id": id, "name": "Arrived", "type": "Movie", "streamUrl": "/stream/\(id).mp4", "playbackMethod": "direct",
                                   "quality": "medium", "subtitles": [] as [Any], "runtimeTicks": Ticks.ticks(3000)]
        if waiting { item["gettingReady"] = true }
        churn.answer("GET playback/items/\(id)", ["state": "ok", "item": item])
    }

    @Test func oneStillBeingMadeReadyWaitsWhileTheRestGoAhead() async throws {
        let rig = await rig()
        rig.model.notReadyPause = .milliseconds(20)
        gettingReady("e1", rig.churn)
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        #expect(await eventually { underWay(rig) == ["e2", "e4"] })
        #expect(rig.model.isQueued("e1") && rig.model.offline.problem("e1") == nil)

        try finish("e2", rig)
        #expect(await eventually { underWay(rig) == ["e4", "e5"] && rig.model.queuedEpisodes.map(\.id) == ["e1"] })
        try finish("e4", rig)
        gettingReady("e1", rig.churn, false)
        // Nothing else asks: it comes back to it by itself.
        #expect(await eventually { underWay(rig) == ["e1", "e5"] && rig.model.queuedEpisodes.isEmpty })
    }

    @Test func aMovieStillBeingMadeReadyIsSavedOnceItIs() async throws {
        let defaults = freshDefaults()
        let rig = await rig(defaults: defaults)
        rig.model.notReadyPause = .milliseconds(20)
        gettingReady("m1", rig.churn)
        await rig.model.download("m1", seriesId: nil)?.value
        #expect(rig.model.queuedEpisodes.map(\.title) == ["Arrived"])
        #expect(underWay(rig).isEmpty && rig.model.offline.problem("m1") == nil)

        gettingReady("m1", rig.churn, false)
        #expect(await eventually { underWay(rig) == ["m1"] && rig.model.queuedEpisodes.isEmpty })
    }

    private func gone(_ id: String, _ churn: StubChurn) {
        churn.answer("GET playback/items/\(id)", status: 404, ["error": ["code": "playback_item_not_found", "message": "Item not found"]])
    }

    /// As Jellyfin does it: the repackaged file is a new item, after a moment.
    @Test func anEpisodeWithANewIdOnceReadyIsFoundAgain() async throws {
        let rig = await rig()
        rig.model.notReadyPause = .milliseconds(20)
        gettingReady("e1", rig.churn)
        #expect(rig.model.saveSeason(Array(try await season(rig).missing.prefix(1))) == nil)
        #expect(await eventually { rig.churn.requested("GET playback/items/e1") })

        gone("e1", rig.churn)
        let looked = rig.churn.requests.filter { $0 == "GET library/shows/jellyfin/j3" }.count
        #expect(await eventually { rig.churn.requests.filter { $0 == "GET library/shows/jellyfin/j3" }.count > looked + 1 })
        #expect(rig.model.isQueued("e1") && rig.model.offline.problem("e1") == nil)

        var show = Self.show
        var episodes = try #require(show["episodes"] as? [[String: Any]])
        episodes[0]["jellyfinId"] = "new1"
        show["episodes"] = episodes
        gettingReady("new1", rig.churn, false)
        rig.churn.answer("GET library/shows/jellyfin/j3", show)
        #expect(await eventually { underWay(rig) == ["new1"] && rig.model.queuedEpisodes.isEmpty })
        #expect(rig.model.offline.problems.isEmpty)
    }

    @Test func aMovieWithANewIdOnceReadyIsFoundAgain() async throws {
        let rig = await rig()
        rig.model.notReadyPause = .milliseconds(20)
        gettingReady("m1", rig.churn)
        await rig.model.download("m1", seriesId: nil)?.value
        gone("m1", rig.churn)
        gettingReady("m2", rig.churn, false)
        rig.churn.answer("GET library", ["state": "ok", "items": [["id": "m2", "name": "Arrived", "type": "Movie"]]])
        #expect(await eventually { underWay(rig) == ["m2"] && rig.model.queuedEpisodes.isEmpty })
    }

    /// One with no show named mustn't become a movie of the same name.
    @Test func anEpisodeIsNeverFoundAmongTheMovies() async throws {
        let movie = try JSONDecoder().decode([ChurnAPI.LibraryItem].self, from: Data(#"[{"id":"m2","name":"Pilot","type":"Movie"}]"#.utf8))
        func queued(_ more: String) throws -> QueuedEpisode {
            try JSONDecoder().decode(QueuedEpisode.self, from: Data(#"{"id":"old","title":"Pilot"\#(more)}"#.utf8))
        }
        #expect(try queued(#","season":1,"number":1"#).found(in: movie) == nil)
        #expect(try queued("").found(in: movie)?.id == "m2")
        // Two of that name: neither is a safe guess.
        #expect(try queued("").found(in: movie + movie) == nil)
    }

    /// iOS gives a look in the background a few seconds, answer or not.
    @Test func aBackgroundLookDoesntWaitForOneThatNeverAnswers() async throws {
        let rig = await rig()
        let first = try await season(rig).missing[0]
        let never = AsyncStream<Void>.makeStream()
        var asked = rig.churn.suspend("GET playback/items/e1", until: never.stream).makeAsyncIterator()
        #expect(rig.model.saveSeason([first]) == nil)
        _ = await asked.next()
        await rig.model.phoneRefresh(until: .now + .seconds(1)) { true }
        #expect(rig.model.isQueued("e1"))
        never.continuation.finish()
        #expect(await eventually { underWay(rig) == ["e1"] })
    }

    @Test func oneThatIsReallyGoneIsGivenUpOn() async throws {
        let rig = await rig()
        rig.model.notReadyPause = .milliseconds(5)
        let first = try await season(rig).missing[0]
        gone("e1", rig.churn)
        #expect(rig.model.saveSeason([first]) == nil)
        #expect(await eventually { rig.model.queuedEpisodes.isEmpty })
        #expect(rig.model.offline.problem("e1") != nil)
    }

    @Test func oneStillBeingMadeReadyCanBeStopped() async throws {
        let rig = await rig()
        rig.model.notReadyPause = .milliseconds(20)
        for id in ["m1", "m2"] {
            gettingReady(id, rig.churn)
            await rig.model.download(id, seriesId: nil)?.value
        }
        await rig.model.removeDownload("m1")
        for id in ["m1", "m2"] { gettingReady(id, rig.churn, false) }
        #expect(await eventually { underWay(rig) == ["m2"] })
        #expect(rig.model.queuedEpisodes.isEmpty && rig.model.offline.title("m1") == nil)
    }

    @Test func signingOutWhileOneStartsLeavesNothing() async throws {
        let rig = await rig()
        #expect(rig.model.saveSeason(try await season(rig).missing) == nil)
        rig.model.signOut()
        for _ in 0..<100 { await Task.yield() }
        #expect(rig.model.queuedEpisodes.isEmpty && underWay(rig).isEmpty)
    }
}
#endif
