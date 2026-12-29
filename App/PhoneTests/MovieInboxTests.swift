#if os(iOS)
import Foundation
import ChurnAPI
import ChurnPlayback
import Testing
@testable import Churn

private func signalPair() -> (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation) {
    AsyncStream<Void>.makeStream()
}

@MainActor private extension PhoneRig {
    var shelf: OfflineLibrary { model.offline }
    func useWiFi() { model.downloadWiFi = true }
    func poll() async { await model.checkQueuedDownloads() }
    func restore() async { await model.restoreBackgroundSession() }

    func offerPlayback() { churn.answer("GET playback/items/j1", Fixture.playback()) }

    func seedVideo(_ base: URL = StubChurn.baseURL) async {
        let client = ChurnClient(baseURL: base, token: "old", transport: churn)
        offerPlayback()
        await model.offline.download("j1", seriesId: nil, client: client)
    }

    func saveMovie() async throws {
        await seedVideo()
        let source = folder.appending(path: UUID().uuidString + ".mp4")
        try Data([1]).write(to:source)
        shelf.fileArrived("j1", at:source, response:HTTPURLResponse(url:StubChurn.baseURL,statusCode:200,httpVersion:nil,headerFields:nil))
        shelf.finished("j1",error:nil)
        try #require(shelf.playableURL("j1") != nil)
        shelf.played("j1", positionTicks: 120000000, sent: false)
    }

    static func restored() async -> PhoneRig {
        let rig = PhoneRig(signedIn:household())
        await rig.restore()
        return rig
    }
    func revoke() { churn.answer("GET auth/session", status:401, [:] as [String:String]) }
    func playbackOutage() { churn.answer("GET playback/items/j1", status:503, [:] as [String:String]) }
    func offerMovie(phone: String = "p") {
        churn.answer("POST iphone-downloads/inbox", ["phoneId": phone, "requests": [["id": "one", "itemId": "j1"]]])
    }
}

extension OfflineLibraryTests {
    @Test func failedRetryPreservesWiFiOnlyUntilRemoval() async {
        var starts = [Bool]()
        let shelf = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, startAutomaticTransfer: { _, wifi in
            starts.append(wifi)
            if starts.count == 2 { throw URLError(.cannotCreateFile) }
        })
        churn.answer("GET playback/items/j1", Fixture.playback())
        await shelf.allowCellular(true, client: client)
        await shelf.download("j1", seriesId: nil, client: client, automaticWiFi:true)
        shelf.finished("j1", error: URLError(.networkConnectionLost))
        await shelf.download("j1", seriesId:nil, client:client)
        #expect(shelf.title("j1")?.automaticWiFi == true)
        await shelf.download("j1", seriesId:nil, client:client)
        #expect(starts == [true,true,true])
    }

    @Test func unrecoverablePostersCannotStarveLaterTitles() async {
        let shelf = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, startAutomaticTransfer: { _,_ in })
        for id in ["j1", "j2", "j3", "j4"] {
            churn.answer("GET playback/items/" + id, Fixture.playback(id))
            await shelf.download(id, seriesId:nil, client:client, automaticWiFi:true)
        }
        let now = Date(timeIntervalSince1970: 1800000000)
        await shelf.resumeExtras(client, now:now) { true }
        #expect(shelf.shelf.titles.filter { $0.retryExtrasAfter != nil }.count == 3)
        let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        await reopened.resumeExtras(client, now:now.addingTimeInterval(7200)) { true }
        #expect(reopened.shelf.titles.filter { $0.retryExtrasAfter != nil }.count == 4)
    }
}

@MainActor @Suite struct MovieInboxTests {
    @Test func automaticTransfersExcludeLowDataMode() {
        let base = URLSessionConfiguration.ephemeral
        base.allowsConstrainedNetworkAccess = true
        #expect(!OfflineLibrary.wifiOnly(base).allowsConstrainedNetworkAccess)
    }

    let inbox = "POST iphone-downloads/inbox"

    @Test func receivingWhileOfflinePreservesManualDownloadError() async throws {
        let rig = await PhoneRig.ready()
        let client = try #require(rig.model.client)
        rig.playbackOutage()
        await rig.shelf.download("j1", seriesId: nil, client: client)
        try #require(rig.shelf.problems["j1"] != nil)
        rig.offerMovie()
        await rig.poll()
        #expect(rig.shelf.problems["j1"] != nil)
        await rig.model.dismissTransfer(try #require(rig.model.movieInbox.first))
        #expect(rig.shelf.problems["j1"] != nil)
    }

    @Test func shortBackgroundChecksGiveEachQueueAnIndependentTurn() async {
        let model = await PhoneRig.ready().model
        for expected in [1, 2, 3, 1] {
            #expect(model.backgroundOrder([1, 2, 3], queue: "episodes", background: true).first == expected)
            #expect(model.backgroundOrder([1, 2, 3], queue: "movies", background: true).first == expected)
            #expect(model.backgroundOrder([1, 2, 3], queue: "movies", background: false).first == 1)
        }
    }

    @Test func onlyMoviesOnWiFiAndCellularSettingCannotRestartThem() async throws {
        let rig = await PhoneRig.ready()
        let model = rig.model
        let offline = model.offline
        rig.churn.answer(inbox, ["phoneId": "phone", "requests": [
            ["id": "one", "itemId": "j1"], ["id": "two", "itemId": "j3"], ["id": "three", "itemId": "unknown"]
        ]])
        rig.offerPlayback()
        await offline.allowCellular(true, client: model.client)
        await model.checkQueuedDownloads()
        #expect(model.movieInbox.count == 3)
        #expect(!rig.churn.requested("GET playback/items/j1"))
        model.downloadWiFi = true
        await model.checkQueuedDownloads()
        let movie = try #require(offline.title("j1"))
        #expect(movie.wifiOnly == true)
        #expect(movie.automaticWiFi == true)
        #expect(!rig.churn.requested("GET playback/items/j3"))
        #expect(!rig.churn.requested("GET playback/items/unknown"))
        #expect(rig.churn.body(of: inbox)?["received"] as? [String] == ["one"])
        offline.onCellular = true
        await offline.allowCellular(true, client: model.client)
        #expect(offline.title("j1")?.downloadID == movie.downloadID)
        await model.checkQueuedDownloads()
        #expect(offline.title("j1")?.downloadID == movie.downloadID)
        model.signOut()
        #expect(model.movieInbox.isEmpty)
    }

    @Test func retryingAFailedTransferPreservesWiFiOnly() async throws {
        let rig = await PhoneRig.ready()
        let model = rig.model
        let client = try #require(model.client)
        rig.offerPlayback()
        await model.offline.allowCellular(true, client: client)
        await model.offline.download("j1", seriesId: nil, client: client, automaticWiFi: true)
        model.offline.finished("j1", error: ChurnError.invalidAddress)
        #expect(!model.offline.hasTransferOrCopy("j1"))
        await model.offline.download("j1", seriesId: nil, client: client)
        #expect(model.offline.hasTransferOrCopy("j1"))
        #expect(model.offline.title("j1")?.wifiOnly == true)
        #expect(rig.churn.restricted("GET playback/items/j1"))
    }

    @Test func losingWiFiWhilePreparingDoesNotRequireManualRetry() async {
        let rig = await PhoneRig.ready()
        rig.offerMovie()
        rig.offerPlayback()
        rig.churn.lose("GET playback/items/j1")
        rig.useWiFi()
        await rig.poll()
        #expect(rig.shelf.problems["j1"] == nil)
        #expect(rig.model.failedRequests.isEmpty)
        await rig.poll()
        #expect(rig.shelf.hasTransferOrCopy("j1"))
    }

    @Test func offlineCancellationSurvivesFailedLogout() async throws {
        let rig = await PhoneRig.ready()
        let request = ["phoneId":"p", "requests":[["id":"one","itemId":"j1"]]] as [String:Any]
        rig.churn.answer(inbox, request)
        await rig.poll()
        let entry = try #require(rig.model.movieInbox.first)
        rig.churn.answer(inbox, status:503, [:] as [String:String])
        rig.churn.answer("POST auth/logout", status:503, [:] as [String:String])
        await rig.model.dismissTransfer(entry)
        rig.model.signOut()
        let next = PhoneRig(signedIn: household(), defaults: rig.defaults)
        await next.model.start()
        next.churn.answer(inbox, request)
        next.model.downloadWiFi = true
        await next.model.checkQueuedDownloads()
        #expect(next.churn.body(of: inbox)?["received"] as? [String] == ["one"])
        #expect(!next.churn.requested("GET playback/items/j1"))
    }

    @Test func delayedCleanupWaitsForForegroundWhenTimeIsLimited() async {
        let gate = signalPair()
        defer { gate.continuation.finish() }
        let rig = PhoneRig(signedIn: household(), reconnecting: Task { for await _ in gate.stream {} })
        rig.defaults.set(true, forKey: "offlineCleanupRequired")
        await rig.model.phoneRefresh(until: .now.advanced(by: .seconds(8))) { true }
        #expect(rig.model.phase == .launching)
        #expect(rig.defaults.bool(forKey: "offlineCleanupRequired"))
    }

    @Test func expiredRefreshDoesNotStartAccountCleanup() async {
        let rig = PhoneRig(signedIn: household())
        rig.defaults.set(true, forKey: "offlineCleanupRequired")
        await rig.model.phoneRefresh(until: .now) { true }
        #expect(rig.model.phase == .launching)
        #expect(rig.defaults.bool(forKey: "offlineCleanupRequired"))
        #expect(!rig.model.downloadWiFi)
    }

    @Test func cancellationWhileWaitingNeverStartsTheMovie() async throws {
        let rig = await PhoneRig.ready()
        rig.offerMovie(phone:"phone")
        await rig.poll()
        let entry = try #require(rig.model.movieInbox.first)
        await rig.model.dismissTransfer(entry)
        #expect(rig.model.movieInbox.isEmpty)
        #expect(rig.churn.body(of: inbox)?["received"] as? [String] == ["one"])
        #expect(!rig.churn.requested("GET playback/items/j1"))
    }

    @Test func failedMovieWaitsForRetryAcrossColdLaunch() async {
        let rig = await PhoneRig.ready()
        let response = ["phoneId": "phone", "requests": [["id": "one", "itemId": "j1"]]] as [String: Any]
        rig.useWiFi()
        rig.churn.answer(inbox, response)
        rig.playbackOutage()
        await rig.poll()
        #expect(rig.shelf.problems["j1"] != nil)
        let next = PhoneRig(signedIn: household(), defaults: rig.defaults)
        await next.model.start()
        next.churn.answer(inbox, response)
        next.churn.answer("GET playback/items/j1", Fixture.playback())
        next.model.downloadWiFi = true
        await next.model.checkQueuedDownloads()
        #expect(!next.churn.requested("GET playback/items/j1"))
    }

    @Test(.timeLimit(.minutes(1))) func cancelledArtworkDoesNotLoseSubtitles() async throws {
        let art = PausedArtwork()
        let rig = PhoneRig(signedIn: household(), artwork: art)
        await rig.model.start()
        rig.useWiFi()
        rig.offerMovie(phone:"phone")
        var reply = Fixture.playback()
        var item = try #require(reply["item"] as? [String: Any])
        item["subtitles"] = [["index": 2, "title": "English", "language": "eng", "url": "/api/v1/playback/items/j1/subtitles/2"]]
        reply["item"] = item
        rig.churn.answer("GET playback/items/j1", reply)
        rig.churn.answer("GET playback/items/j1/subtitles/2", "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n")
        let poll = Task { await rig.poll() }
        for await _ in art.started.stream { break }
        let transfer = try #require(rig.shelf.title("j1")?.downloadID)
        poll.cancel()
        art.resume.continuation.finish()
        await poll.value
        await rig.poll()
        #expect(rig.shelf.title("j1")?.downloadID == transfer)
        #expect(rig.churn.restricted("GET playback/items/j1/subtitles/2"))
        #expect(rig.shelf.captions("j1")?.contains("Hello") == true)
    }

    @Test(.timeLimit(.minutes(1))) func cancellationDuringArtworkConsumesTheRequest() async throws {
        let art = PausedArtwork()
        let rig = PhoneRig(signedIn: household(), artwork: art)
        await rig.model.start()
        rig.useWiFi()
        rig.offerMovie(phone:"phone")
        rig.offerPlayback()
        let poll = Task { await rig.poll() }
        for await _ in art.started.stream { break }
        let removed = rig.model.movieInbox.isEmpty
        await rig.shelf.remove("j1")
        art.resume.continuation.finish()
        await poll.value
        #expect(removed)
        #expect(rig.churn.body(of: inbox)?["received"] as? [String] == ["one"])
    }

    @Test func backgroundRestorationMustValidateOnForegroundEvenWithoutAnInbox() async {
        let rig = await PhoneRig.restored()
        rig.revoke()
        await rig.model.becameActive()
        #expect(rig.model.client == nil)
        #expect(rig.store.load() == nil)
    }

    @Test func cachedRequestWaitsForFreshConfirmation() async {
        let rig = await PhoneRig.ready()
        rig.offerMovie()
        await rig.poll()
        rig.churn.answer(inbox, status: 503, [:] as [String: String])
        rig.offerPlayback()
        rig.useWiFi()
        await rig.poll()
        #expect(!rig.shelf.hasTransferOrCopy("j1"))
        rig.churn.answer(inbox,["phoneId":"p","requests":[]] as [String:Any])
        await rig.poll()
        #expect(rig.model.movieInbox.isEmpty)
        #expect(!rig.shelf.hasTransferOrCopy("j1"))
    }

    @Test func oldLogoutCannotUseTheNextPersonsCookie() async throws {
        let rig = await PhoneRig.ready()
        let client = try #require(rig.model.client)
        let other = client.signedIn(with: "next")
        rig.cookies.setCookie(try #require(other.sessionCookie))
        rig.churn.answer("POST auth/logout", [:] as [String:String])
        try await client.signOutPhone()
        #expect(rig.churn.cookieFree("POST auth/logout"))
    }

    @Test(arguments:[true,false]) func interruptedCleanupFinishesBeforeRestoringTheNextSession(paired:Bool) async throws {
        let rig = PhoneRig(signedIn: paired ? household() : nil)
        await rig.seedVideo()
        try #require(rig.shelf.title("j1") != nil)
        rig.defaults.set(true, forKey: "offlineCleanupRequired")
        if paired { await rig.restore() } else { await rig.model.start() }
        #expect(rig.shelf.title("j1") == nil)
        #expect(!rig.defaults.bool(forKey: "offlineCleanupRequired"))
    }

    @Test func revokedSessionClearsSavedTransfers() async throws {
        let rig = PhoneRig(signedIn: household())
        let saved = TopShelfSnapshot(inProgress: [.init(id: "j2", title: "Paddington 2", subtitle: nil, progress: 0.5,
                                                        pageId: "j2", imageItemId: "j2", imageKind: "Backdrop")],
                                     upNext: [])
        try rig.widgets.save(saved)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: rig.churn)
        rig.offerPlayback()
        await rig.shelf.download("j1", seriesId: nil, client: client)
        try #require(rig.shelf.hasTransferOrCopy("j1"))
        rig.revoke()
        await rig.model.start()
        #expect(rig.widgets.load() == .empty)
        #expect(rig.notices.clears > 0)
        #expect(!rig.shelf.hasTransferOrCopy("j1"))
    }

    @Test func sendsTheSelectedMoviesToOnePhone() async throws {
        let rig = await PhoneRig.ready()
        let client = try #require(rig.model.client)
        rig.churn.answer("GET iphone-downloads", ["phones": [["id": "one", "name": "iPhone"]]])
        let phones = try await client.downloadPhones()
        #expect(phones.map(\.id) == ["one"])
        rig.churn.answer("POST iphone-downloads", status: 204, [:] as [String: String])
        try await client.queueMovies(["j1", "j2"], on: "one")
        let body = rig.churn.body(of: "POST iphone-downloads")
        #expect(body?["phoneId"] as? String == "one")
        #expect(body?["itemIds"] as? [String] == ["j1", "j2"])
    }
}

@MainActor @Suite struct EpisodeSaveTests {
    private let library = "GET library/shows/jellyfin/j3"
    private let grab = "POST library/shows/sonarr/7/releases/grab"

    private func show(_ id: Int = 7, ready: Bool = false, number: Int = 1, status:String? = nil) -> [String: Any] {
        var episode: [String: Any] = ["key": "e", "title": "Pilot", "seasonNumber": 28, "episodeNumber": number,
                                      "airDate": "2020-01-01", "availability": ready ? "jellyfin" : "missing"]
        if let status { episode["download"] = ["status":status,"progress":90] }
        if ready { episode["jellyfinId"] = "ep" }
        return ["sonarrId": id, "series": ["title": "Show"],
                "seasons": [["seasonNumber": 28, "name": "Season 28", "episodeCount": 1, "availableCount": ready ? 1 : 0]],
                "episodes": [episode]]
    }

    private func request(rejected: Bool = false, fromSearch: Bool = false) async throws -> PhoneRig {
        let rig = await PhoneRig.ready()
        rig.churn.answer(library, show())
        let release: [String: Any] = ["id": "one", "title": "Show.S28E01.1080p.WEB-DL.x264", "canGrab": true,
                                      "seeders": 40, "sizeBytes": 2000000000, "mappedEpisodeCount": 1, "searchSeasonNumber": 28]
        rig.churn.answer("GET library/shows/sonarr/7/releases", ["state": "ready", "fetchedAt": "2026-12-06T11:00:00.000Z",
                                                                  "groups": [["tier": 2, "label": "1080p", "releases": [release]]]])
        rig.churn.answer(grab, status: rejected ? 502 : 204, [:] as [String: String])
        let source: ShowGetting.Source
        if fromSearch {
            let result = try JSONDecoder().decode(SearchResult.self, from: Data(#"{"key":"show","kind":"series","title":"Localized","tvdbId":400001}"#.utf8))
            source = .search(result)
            rig.churn.answer("POST requests", ["status": "added", "title": "Localized", "id": 7])
            rig.churn.answer("GET library/shows/sonarr/7", show())
        } else {
            source = .jellyfin("j3")
        }
        let getting = try #require(rig.model.showGetting(source))
        await getting.load()
        let episode = try #require(getting.detail?.episodes.first)
        await rig.model.getAndSave(episode, getting: getting, seriesId: fromSearch ? nil : "j3")
        try #require(rig.churn.requested(grab))
        return rig
    }

    @Test(arguments:["cancelled","failed","expired","account"]) func abandonedEpisode(_ reason:String) async throws {
        let rig = try await request()
        rig.useWiFi()
        if reason == "account" {
            var person = StubChurn.sam
            person["id"]="other"
            rig.churn.answer("GET auth/session",["authenticated":true,"user":person])
            _ = rig.churn.suspend("GET activity")
        } else if reason == "expired" {
            var record = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(rig.model.episodeSaves)) as? [[String:Any]])
            record[0]["expires"] = 0
            let key = try #require(rig.defaults.dictionaryRepresentation().keys.first { $0.hasPrefix("episodeSaves.") })
            rig.defaults.set(try JSONSerialization.data(withJSONObject:record),forKey:key)
            rig.model.restoreEpisodeSaves()
        } else {
            rig.churn.answer(library,show(status:reason))
            await rig.poll()
        }
        rig.churn.answer(library,show(ready:true))
        rig.churn.answer("GET playback/items/ep",Fixture.playback("ep"))
        await rig.model.checkQueuedDownloads(until:.now + .seconds(20))
        #expect(!rig.churn.requested("GET playback/items/ep"))
        #expect(rig.model.episodeSaves.isEmpty)
    }

    @Test func revokedBeforeEpisodeArrives() async throws {
        let rig = try await request()
        rig.useWiFi()
        rig.churn.answer(library, show(ready: true))
        rig.churn.answer("GET auth/session", ["authenticated":false])
        await rig.poll()
        #expect(!rig.churn.requested("GET playback/items/ep"))
        #expect(rig.store.saved == nil)
    }

    @Test func savesOnlyTheRequestedEpisodeAfterImportOnWiFi() async throws {
        let rig = try await request()
        let model = rig.model
        let pending = try #require(model.episodeSaves.first)
        model.restoreEpisodeSaves()
        #expect(model.episodeSaves.first?.id == pending.id)
        rig.churn.answer("GET playback/items/ep", Fixture.playback("ep"))
        rig.churn.answer(library, show(ready: true))
        await model.checkQueuedDownloads()
        model.downloadWiFi = true
        for detail in [show(status:"warning"), show(), show(8, ready: true), show(ready: true, number: 2)] {
            rig.churn.answer(library, detail)
            await model.checkQueuedDownloads()
        }
        #expect(!rig.churn.requested("GET playback/items/ep"))
        await model.offline.allowCellular(true, client: model.client)
        rig.churn.answer(library, show(ready: true))
        await model.checkQueuedDownloads()
        let title = try #require(model.offline.title("ep"))
        #expect(title.wifiOnly == true)
        #expect(model.episodeSaves.isEmpty)
        model.restoreEpisodeSaves()
        await model.checkQueuedDownloads()
        #expect(rig.churn.requests.filter { $0 == "GET playback/items/ep" }.count == 1)
    }

    @Test func importedSearchResultUsesTVDBEvenWithADifferentTitle() async throws {
        let rig = try await request(fromSearch: true)
        rig.churn.answer(library, show(ready: true))
        rig.churn.answer("GET playback/items/ep", Fixture.playback("ep"))
        rig.useWiFi()
        await rig.poll()
        #expect(rig.shelf.hasTransferOrCopy("ep"))
    }

    @Test(.timeLimit(.minutes(1))) func knownEpisodeDoesNotWaitForMissingSeries() async throws {
        let rig = try await request()
        let known = try #require(rig.model.episodeSaves.first)
        let pending = PhoneModel.EpisodeSave(id: UUID(), show: 10, seriesId: nil, tvdbId: nil, name: "Other", season: 1, number: 1)
        rig.defaults.set(try JSONEncoder().encode([pending, known]), forKey: "episodeSaves.\(StubChurn.baseURL.absoluteString).sam")
        rig.model.restoreEpisodeSaves()
        try #require(rig.model.episodeSaves.count == 2)
        rig.churn.answer(library, show(ready: true))
        rig.churn.answer("GET playback/items/ep", Fixture.playback("ep"))
        let started = rig.churn.suspend("GET library")
        rig.useWiFi()
        let task = Task { await rig.poll() }
        for await _ in started { break }
        for await _ in rig.transferStarted.stream { break }
        let saved = rig.shelf.hasTransferOrCopy("ep")
        task.cancel()
        await task.value
        #expect(saved)
    }

    @Test func replacementEpisodeGetsItsOwnAttempt() async throws {
        let rig = try await request()
        rig.useWiFi()
        rig.churn.answer(library, show(ready: true))
        rig.churn.answer("GET playback/items/ep", status: 503, [:] as [String: String])
        await rig.poll()
        try #require(!rig.model.failedRequests.isEmpty)
        var replacement = show(ready: true)
        var episodes = try #require(replacement["episodes"] as? [[String: Any]])
        episodes[0]["jellyfinId"] = "replacement"
        replacement["episodes"] = episodes
        rig.churn.answer(library, replacement)
        rig.churn.answer("GET playback/items/replacement", Fixture.playback("replacement"))
        await rig.poll()
        #expect(rig.shelf.hasTransferOrCopy("replacement"))
    }

    @Test(arguments: [true, false]) func followsReimportAfterSeriesIdentifierChanges(sameShow: Bool) async throws {
        let rig = try await request()
        rig.churn.answer(library, sameShow ? show() : show(8, ready: true))
        rig.churn.answer("GET library", ["state": "ok", "items": [["id": "replacement", "type": "Series", "name": "Show"]]])
        rig.churn.answer("GET library/shows/jellyfin/replacement", show(ready: true))
        rig.churn.answer("GET playback/items/ep", Fixture.playback("ep"))
        rig.useWiFi()
        await rig.poll()
        await rig.poll()
        #expect(rig.shelf.hasTransferOrCopy("ep"))
    }

    @Test(.timeLimit(.minutes(1))) func deadlineDuringPlaybackLookupKeepsTheQueue() async throws {
        let rig = try await request()
        rig.churn.answer(library, show(ready: true))
        let playback = "GET playback/items/ep"
        rig.churn.answer(playback, Fixture.playback("ep"))
        let started = rig.churn.suspend(playback)
        rig.useWiFi()
        await rig.model.checkQueuedDownloads(until: .now.advanced(by: .seconds(60))) { _ in
            for await _ in started { return }
        }
        #expect(rig.churn.requested(playback))
        #expect(!rig.shelf.hasTransferOrCopy("ep"))
        #expect(rig.model.episodeSaves.count == 1)
        #expect(rig.shelf.problems["ep"] == nil)
    }

    @Test func expiredBackgroundBudgetLeavesEpisodeForNextPass() async throws {
        let rig = try await request()
        rig.churn.answer(library, show(ready: true))
        rig.useWiFi()
        await rig.model.checkQueuedDownloads(until: .now.advanced(by: .seconds(-1)))
        #expect(!rig.churn.requested("GET playback/items/ep"))
        #expect(rig.model.episodeSaves.count == 1)
    }

    @Test func rejectedRequestNeverQueuesAPhoneCopy() async throws {
        let rig = try await request(rejected: true)
        #expect(rig.model.episodeSaves.isEmpty)
    }

    @Test func cancellingThePhoneCopyLeavesLibraryAlone() async throws {
        let rig = try await request()
        let pending = try #require(rig.model.episodeSaves.first)
        rig.model.cancelSave(pending.id)
        rig.model.restoreEpisodeSaves()
        #expect(rig.model.episodeSaves.isEmpty)
        #expect(!rig.churn.requests.contains { $0.hasPrefix("DELETE") })
    }

    @Test func signingOutClearsTheQueue() async throws {
        let rig = try await request()
        #expect(rig.model.episodeSaves.count == 1)
        rig.model.signOut()
        #expect(rig.model.episodeSaves.isEmpty)
    }
}

private final class PausedArtwork: HTTPTransport {
    let started = signalPair()
    let resume = signalPair()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        started.continuation.yield(())
        for await _ in resume.stream { break }
        throw URLError(.cancelled)
    }
}

private struct TimingOutArtwork: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.timedOut)
    }
}

@MainActor @Suite struct PhoneQueueRecoveryTests {
    let inbox = "POST iphone-downloads/inbox"

    @Test(.timeLimit(.minutes(1))) func revokedSessionWaitsForReconnectionBeforeRemovingCopies() async {
        let gate = signalPair()
        let signal = signalPair()
        let rig = PhoneRig(signedIn: household(), reconnecting: Task { for await _ in gate.stream {} })
        rig.shelf.onReconnectWait = { signal.continuation.finish() }
        rig.revoke()
        var ended = false
        let launch = Task {
            await rig.model.start()
            ended = true
            signal.continuation.finish()
        }
        for await _ in signal.stream {}
        #expect(!ended)
        #expect(rig.store.saved == nil)
        gate.continuation.finish()
        await launch.value
        #expect(ended)
        #expect(rig.model.client == nil)
    }

    @Test func blockedRemovalKeepsTheNextPairingForRetry() async throws {
        var denied = true
        let rig = PhoneRig(signedIn: household(), deleteItem: { url in
            if denied { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        })
        defer { try? FileManager.default.removeItem(at: rig.folder) }
        await rig.seedVideo()
        let folder = rig.folder.appending(path: "old.movpkg", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        rig.shelf.willSave("j1", at: folder)
        rig.defaults.set(true, forKey: "offlineCleanupRequired")
        for _ in 0..<2 {
            await rig.model.start()
            #expect(rig.store.saved != nil)
            #expect(rig.model.phase == .launching)
            #expect(rig.model.client == nil)
        }
        denied = false
        await rig.model.start()
        #expect(rig.model.phase == .ready)
        #expect(rig.shelf.title("j1") == nil)
    }

    @Test(.timeLimit(.minutes(1))) func foregroundJoinsDelayedBackgroundOpening() async {
        let gate = signalPair()
        let wait = Task { for await _ in gate.stream {} }
        let rig = PhoneRig(signedIn: household(), reconnecting: wait)
        rig.defaults.set(true, forKey: "offlineCleanupRequired")
        var ready = false
        rig.model.onceReady { ready = true }
        let entered = signalPair()
        rig.shelf.onReconnectWait = { entered.continuation.finish() }
        let background = Task { await rig.restore() }
        for await _ in entered.stream {}
        let started = signalPair()
        var activated = false
        let activation = Task {
            started.continuation.finish()
            await rig.model.becameActive()
            activated = true
        }
        for await _ in started.stream {}
        #expect(!activated)
        #expect(!ready)
        gate.continuation.finish()
        await rig.model.start()
        await background.value
        await activation.value
        #expect(ready)
        #expect(rig.churn.requested("GET auth/session"))
        #expect(rig.churn.requested("GET library"))
    }

    @Test(.timeLimit(.minutes(1))) func signedOutDuringFailedResumeStopsAllLookups() async {
        let rig = await PhoneRig.restored()
        // A revoked pairing now stops before indexing. Sign out during resume after a valid lookup.
        let indexed = signalPair()
        rig.spotlight.didUpdate = { indexed.continuation.finish() }
        let suspended = rig.churn.suspend("GET library/resume")
        let refresh = Task { await rig.model.refresh() }
        for await _ in suspended { break }
        for await _ in indexed.stream {}
        await Task.yield()
        rig.model.signOut()
        refresh.cancel()
        await refresh.value
        #expect(!rig.churn.requested("GET apple-tvs"))
        #expect(rig.model.movies.isEmpty)
    }

    @Test func coldBackgroundRefreshCannotRunActionsForARevokedSession() async {
        let rig = PhoneRig(signedIn: household())
        rig.revoke()
        var ran = false
        rig.model.onceReady { ran = true }
        _ = await rig.model.checkInBackground()
        #expect(!ran)
        await rig.model.becameActive()
        #expect(!ran)
        #expect(rig.model.phase != .ready)
    }

    @Test func refreshRecoversTransientValidationWithoutAnotherActivation() async {
        let rig = await PhoneRig.restored()
        rig.churn.lose("GET auth/session")
        var count = 0
        rig.model.onceReady { count += 1 }
        await rig.model.becameActive()
        #expect(rig.churn.requested("GET library"))
        #expect(count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func refreshJoinsForegroundValidation() async {
        let rig = PhoneRig(signedIn: household())
        let gate = signalPair()
        let started = rig.churn.suspend("GET auth/session", until: gate.stream)
        let foreground = Task { await rig.model.start() }
        for await _ in started { break }
        let entered = signalPair()
        let refresh = Task {
            entered.continuation.finish()
            await rig.model.phoneRefresh(until:.now.advanced(by:.seconds(30))) { true }
        }
        for await _ in entered.stream {}
        gate.continuation.finish()
        await foreground.value
        await refresh.value
        #expect(rig.churn.requested(inbox))
        #expect(rig.churn.requested("GET activity"))
    }

    @Test func artworkTimeoutDoesNotBlockLaterCaptions() async throws {
        let rig = PhoneRig(signedIn: household(), artwork: TimingOutArtwork())
        await rig.model.start()
        let shelf = rig.model.offline
        let client = try #require(rig.model.client?.wifiOnly)
        for id in ["j1","j2"] {
            var reply = Fixture.playback(id)
            var item = try #require(reply["item"] as? [String: Any])
            item["subtitles"] = [["index":2,"title":"English","language":"eng","url":"/api/v1/playback/items/"+id+"/subtitles/2"]]
            reply["item"] = item
            rig.churn.answer("GET playback/items/"+id, reply)
            await shelf.download(id,seriesId:nil,client:client,automaticWiFi:true)
        }
        rig.churn.answer("GET playback/items/j2/subtitles/2", "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n")
        await shelf.resumeExtras(client) { true }
        #expect(shelf.title("j1")?.retryExtrasAfter != nil)
        #expect(shelf.captions("j2")?.contains("Hello") == true)
    }

    @Test(.timeLimit(.minutes(1))) func interruptedLookupRotatesAcrossRelaunch() async throws {
        let rig = await PhoneRig.ready()
        let shelf = rig.model.offline
        let client = try #require(rig.model.client?.wifiOnly)
        for id in ["j1","j2"] {
            var reply = Fixture.playback(id)
            var item = try #require(reply["item"] as? [String: Any])
            item["subtitles"] = [["index":2,"title":"English","language":"eng","url":"/api/v1/playback/items/"+id+"/subtitles/2"]]
            reply["item"] = item
            rig.churn.answer("GET playback/items/"+id, reply)
            await shelf.download(id,seriesId:nil,client:client,automaticWiFi:true)
        }
        let first = try #require(shelf.shelf.titles.first?.id)
        let next = first == "j1" ? "j2" : "j1"
        do {
            let started = rig.churn.suspend("GET playback/items/"+first)
            let task = Task { await shelf.resumeExtras(client) { true } }
            for await _ in started { break }
            task.cancel()
            await task.value
        }
        rig.churn.answer("GET playback/items/"+next+"/subtitles/2", "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n")
        let reopened = OfflineLibrary(directory: rig.folder, sessions:nil, artwork:rig.churn)
        let started = rig.churn.suspend("GET playback/items/"+first)
        let task = Task { await reopened.resumeExtras(client) { true } }
        for await _ in started { break }
        task.cancel()
        await task.value
        #expect(reopened.captions(next)?.contains("Hello") == true)
    }

    @Test func scheduledArrivalsStopOnlyAfterSuccessfulEmptyResult() async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.lose("GET activity")
        #expect(await rig.model.checkScheduledArrivals())
        rig.churn.answer("GET activity", ["items":[] as [Any]])
        #expect(!(await rig.model.checkScheduledArrivals()))
    }

    @Test func signedOutStopsScheduledChecks() async {
        let rig = PhoneRig()
        #expect(await !rig.model.checkScheduledArrivals())
        #expect(!rig.model.shouldScheduleRefresh)
    }

    @Test func offlineActivationReleasesLocalPlaybackOnly() async throws {
        let rig = await PhoneRig.restored()
        try await rig.saveMovie()
        rig.churn.offline = true
        rig.model.open(.play(itemId:"j2"))
        rig.model.open(.play(itemId:"j1"))
        await rig.model.becameActive()
        #expect(rig.model.playing?.itemId == "j1")
        #expect(rig.model.playing?.startSeconds == nil)
        rig.churn.offline = false
        await rig.model.refresh()
        #expect(rig.model.playing?.itemId == "j1")
        #expect(rig.model.playCount == 1)
    }

    @Test func offlineColdStartResumesSavedShortcut() async throws {
        let rig = PhoneRig(signedIn: household())
        try await rig.saveMovie()
        rig.churn.offline = true
        rig.model.onceReady(local: { rig.model.playSaved("j1") }) {
            if let item = rig.model.library.first(where: { $0.id == "j1" }) { rig.model.playOrOpen(item) }
        }
        await rig.model.start()
        #expect(rig.model.playing?.itemId == "j1")
        #expect(rig.model.playing?.startSeconds == nil)
    }

    @Test func unlockBetweenReadsDoesNotLosePairing() async {
        let rig = PhoneRig(signedIn:household())
        rig.store.lockOnce = true
        await rig.model.start()
        #expect(rig.model.phase == .launching)
        await rig.model.becameActive()
        #expect(rig.model.phase == .ready)
    }

    @Test(arguments:[true,false]) func restoredPairingCannotTakeAnotherOwnersCopies(background:Bool) async throws {
        let rig = PhoneRig(signedIn:household())
        rig.defaults.set(["https://other.test","sam"],forKey:"offlineOwner")
        await rig.seedVideo()
        try #require(rig.shelf.title("j1") != nil)
        if background { await rig.restore() }
        else { await rig.model.start() }
        #expect(rig.model.phase != .ready)
        #expect(rig.model.needsDownloadDecision)
        #expect(rig.defaults.stringArray(forKey:"offlineOwner") == ["https://other.test","sam"])
    }

    @Test func damagedCredentialsAreNotALockedPhone() async {
        let rig = PhoneRig()
        rig.store.damaged = true
        await rig.model.start()
        #expect(!rig.model.waitingForUnlock)
        #expect(rig.model.message != nil)
        #expect(rig.store.deletes == 0)
    }

    @Test(arguments:[true,false]) func rejectsDifferentSessionAccount(background:Bool) async {
        let rig = PhoneRig(signedIn:household())
        var person = StubChurn.sam
        person["id"] = "other"
        rig.churn.answer("GET auth/session",["authenticated":true,"user":person])
        if background {
            await rig.restore()
            await rig.model.becameActive()
        } else { await rig.model.start() }
        #expect(rig.model.phase != .ready)
        #expect(rig.model.user == nil)
    }

    @Test func demoNeverMarksProductionForCleanup() async {
        let rig = PhoneRig(demo:true)
        rig.model.signOut()
        #expect(!rig.defaults.bool(forKey:"offlineCleanupRequired"))
    }

    @Test func cancellingFailedRemovalKeepsOwnerGuard() async throws {
        let rig = PhoneRig(signedIn:household(),deleteItem:{ _ in throw CocoaError(.fileWriteNoPermission) })
        defer { try? FileManager.default.removeItem(at:rig.folder) }
        await rig.seedVideo()
        let folder = rig.folder.appending(path:"private.movpkg",directoryHint:.isDirectory)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        rig.shelf.willSave("j1",at:folder)
        rig.defaults.set(["old","account"],forKey:"offlineOwner")
        await rig.model.start()
        await rig.model.removePreviousDownloads()
        try #require(rig.model.needsDownloadDecision)
        rig.model.keepPreviousDownloads()
        #expect(!rig.defaults.bool(forKey:"offlineCleanupRequired"))
        #expect(rig.store.saved == nil)
        #expect(rig.defaults.stringArray(forKey:"offlineOwner") == ["old","account"])
    }

    @Test func interruptedLogout() async {
        final class Snapshot: UserDefaults, @unchecked Sendable {
            let restart = freshDefaults()
            override func set(_ value: Bool, forKey key: String) {
                super.set(value,forKey:key)
                if key == "offlineCleanupRequired" {
                    restart.set(bool(forKey:"locallySignedOut"),forKey:"locallySignedOut")
                    restart.set(value,forKey:key)
                }
            }
        }
        let defaults = Snapshot(suiteName:UUID().uuidString)!
        let rig = PhoneRig(signedIn:household(),defaults:defaults)
        await rig.model.start()
        rig.model.signOut()
        let next = PhoneRig(signedIn:household(),defaults:defaults.restart)
        await next.model.start()
        #expect(next.model.client == nil)
    }

    @Test func offlineLogoutSurvivesFailedKeychainDelete() async {
        let rig = await PhoneRig.ready()
        rig.churn.offline = true
        rig.store.failsToDelete = true
        rig.model.signOut()
        let next = PhoneRig(signedIn:rig.store.saved,defaults:rig.defaults)
        next.store.failsToDelete = true
        next.churn.offline = true
        await next.model.restoreBackgroundSession()
        #expect(next.model.client == nil)
        await next.model.start()
        #expect(next.model.phase != .ready)
        #expect(!next.model.hasPhoneRegistration)
    }

    @Test func mismatchCannotSendPositionsOrIndexLibrary() async throws {
        let rig = await PhoneRig.restored()
        let client = try #require(rig.model.client)
        rig.churn.answer("GET playback/items/j1",Fixture.playback())
        await rig.shelf.download("j1",seriesId:nil,client:client)
        rig.shelf.played("j1",positionTicks:500,sent:false)
        var person = StubChurn.sam
        person["id"] = "other"
        rig.churn.answer("GET auth/session",["authenticated":true,"user":person])
        _ = await rig.model.checkBackgroundArrivals()
        #expect(!rig.churn.requested("POST playback/items/j1/stop"))
        #expect(rig.spotlight.updates.isEmpty)
    }

    @Test func requiresIdentityBeforeRegisteringServices() async {
        let rig = await PhoneRig.restored()
        #expect(rig.push.registered == 0)
        #expect(rig.cookies.all.isEmpty)
        await rig.model.becameActive()
        #expect(rig.push.registered > 0)
        #expect(!rig.cookies.all.isEmpty)
    }

    @Test func missingIdentityCannotPersistAProvisionalAccount() async throws {
        let rig = PhoneRig()
        rig.model.phase = .signIn(StubChurn.baseURL)
        rig.churn.answer("POST tv/pair/start",Fixture.pairing())
        rig.churn.answer("GET tv/pair/ABC123",["status":"approved","token":"t"])
        rig.churn.answer("GET auth/session",["authenticated":true])
        rig.model.signIn(presenting:FakeApprovalPage())
        try #require(await eventually { rig.model.phase == .ready || rig.model.message != nil })
        #expect(rig.store.saved == nil)
        rig.churn.answer("GET auth/session",["authenticated":true,"user":StubChurn.sam])
        rig.model.signIn(presenting:FakeApprovalPage())
        #expect(await eventually { rig.store.saved?.current?.userId == "sam" })
    }

    @Test func coldOfflineLinksWaitForReconnection() async {
        let rig = PhoneRig(signedIn:household())
        rig.churn.offline = true
        rig.model.open(.play(itemId:"j1"))
        rig.model.open(.title(itemId:"j3"))
        await rig.model.start()
        #expect(rig.model.playing == nil)
        rig.churn.offline = false
        await rig.model.becameActive()
        #expect(rig.model.playing?.itemId == "j1")
        #expect(rig.model.destination != nil)
    }

    @Test func unreachableServerUsesLocalAlertFallback() async throws {
        let rig = PhoneRig(signedIn:household())
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at:.now)
        list.add(try decode(Fixture.severance), at:.now)
        rig.defaults.set(try JSONEncoder().encode(list),forKey:"arrivals.sam")
        await rig.restore()
        rig.notices.deliveryFailed = true
        rig.churn.answer("GET library",["state":"ok","items":[Fixture.duneInLibrary]])
        _ = await rig.model.checkBackgroundArrivals()
        rig.notices.deliveryFailed = false
        rig.churn.answer("GET library",["state":"ok","items":[Fixture.duneInLibrary,["id":"j7","name":"Severance","type":"Series","tvdbId":371980]]])
        rig.churn.answer("POST ready-alerts/claim",status:503,[:] as [String:String])
        _ = await rig.model.checkBackgroundArrivals()
        #expect(rig.notices.allPosted.count == 2)
        #expect(rig.notices.allPosted.contains { $0.key == Fixture.duneKey })
    }

    private var ownerInvite: Invitation {
        Invitation(url: URL(string:"churn://connect?server=http://Alexs-Mac-mini.local:4000&pass=one-time")!)!
    }

    @Test func cancellingConflictAllowsOriginalOwnerToReturn() async throws {
        let rig = PhoneRig(signedIn:household())
        await rig.seedVideo(ownerInvite.server)
        rig.defaults.set([ownerInvite.server.absoluteString,"sam"],forKey:"offlineOwner")
        await rig.model.start()
        try #require(rig.model.needsDownloadDecision)
        rig.model.keepPreviousDownloads()
        rig.churn.answer("POST tv/pair/start",Fixture.pairing())
        rig.churn.answer("POST tv/pair/ABC123/use-invite",[:] as [String:Any])
        rig.churn.answer("GET tv/pair/ABC123",Fixture.approved)
        rig.model.accept(ownerInvite)
        #expect(await eventually { rig.model.phase == .ready })
        #expect(rig.store.saved?.baseURL == ownerInvite.server)
        #expect(rig.shelf.title("j1") != nil)
    }

    @Test func invitationDuringRevocationKeepsNewFlow() async {
        let gate = signalPair()
        let signal = signalPair()
        let rig = PhoneRig(signedIn:household(),reconnecting:Task { for await _ in gate.stream {} })
        rig.shelf.onReconnectWait = { signal.continuation.finish() }
        rig.revoke()
        let launch=Task { await rig.model.start(); signal.continuation.finish() }
        for await _ in signal.stream {}
        let hold = signalPair()
        _ = rig.churn.suspend("POST tv/pair/start",until:hold.stream)
        rig.model.accept(ownerInvite)
        #expect(await eventually { rig.churn.requested("POST tv/pair/start") })
        gate.continuation.finish()
        await launch.value
        #expect(rig.model.phase == .finding)
        hold.continuation.finish()
    }

    @Test(arguments:[true,false]) func missingRestoredUserWaitsForIdentity(background:Bool) async {
        let rig = PhoneRig(signedIn:household())
        rig.churn.answer("GET auth/session",["authenticated":true])
        if background {
            await rig.restore()
            rig.churn.answer("GET activity", ["items":[Fixture.downloading()]])
            _ = await rig.model.checkBackgroundArrivals()
            #expect(rig.model.downloads.items.isEmpty)
        } else { await rig.model.start() }
        await rig.model.refresh()
        #expect(!rig.churn.requested("GET library"))
        #expect(rig.store.deletes == 0)
        rig.churn.answer("GET auth/session",["authenticated":true,"user":StubChurn.sam])
        await rig.model.becameActive()
        #expect(rig.churn.requested("GET library"))
    }

    @Test func provisionalIdentityKeepsSavedVideos() async throws {
        let provisional = UUID().uuidString
        let rig = PhoneRig(signedIn: household([(provisional,"")], current: provisional))
        await rig.seedVideo()
        try #require(rig.shelf.title("j1") != nil)
        rig.churn.answer("GET auth/session", ["authenticated": true, "user": StubChurn.sam])
        await rig.model.start()
        #expect(rig.model.phase != .ready)
        #expect(rig.shelf.title("j1") != nil)
        #expect(!rig.defaults.bool(forKey:"offlineCleanupRequired"))
        #expect(rig.defaults.stringArray(forKey:"offlineOwner") == nil)
    }

    @Test func offlineColdLaunchOpensDownloads() async {
        let rig = PhoneRig(signedIn:household())
        rig.churn.offline = true
        rig.model.showOnItsWay()
        await rig.model.start()
        #expect(rig.model.destination == .onItsWay)
    }

    @Test func deferredActionSurvivesLibraryFailure() async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.answer("GET library", status:503, [:])
        var runs = 0
        rig.model.onceReady { runs += 1 }
        await rig.model.start()
        #expect(runs == 0)
        rig.churn.answer("GET library", ["state":"ok","items":[Fixture.duneInLibrary]])
        await rig.model.refresh()
        #expect(runs == 1)
    }

    @Test(arguments:[true,false]) func lockedPhoneRestoresAfterUnlock(background: Bool) async {
        let rig = PhoneRig(signedIn: household())
        rig.store.pairingTemporarilyUnavailable = true
        await rig.model.start()
        #expect(rig.model.phase == .launching)
        #expect(rig.model.shouldScheduleRefresh)
        #expect(rig.model.client == nil)
        rig.store.pairingTemporarilyUnavailable = false
        if background { await rig.restore() }
        await rig.model.becameActive()
        #expect(!rig.model.waitingForUnlock)
        #expect(rig.model.phase == .ready)
        #expect(rig.store.deletes == 0)
    }

    @Test(arguments:[true,false]) func newPairingCannotInheritUnownedVideos(remove:Bool) async throws {
        let rig = PhoneRig()
        await rig.seedVideo()
        try #require(rig.shelf.title("j1") != nil)
        rig.model.phase = .signIn(StubChurn.baseURL)
        rig.churn.answer("POST tv/pair/start", Fixture.pairing())
        rig.churn.answer("GET tv/pair/ABC123", Fixture.approved)
        rig.model.signIn(presenting: FakeApprovalPage())
        try #require(await eventually { rig.model.phase == .ready || rig.model.phase == .launching })
        try #require(rig.model.needsDownloadDecision)
        #expect(rig.store.saved == nil)
        var played = false
        rig.model.onceReady { played = true }
        if remove { await rig.model.removePreviousDownloads() }
        else { rig.model.keepPreviousDownloads() }
        #expect((rig.shelf.title("j1") == nil) == remove)
        #expect(rig.model.phase == .address)
        if remove {
            rig.churn.answer("POST tv/pair/ABC123/use-invite",[:] as [String:Any])
            rig.model.accept(ownerInvite)
            try #require(await eventually { rig.model.phase == .ready })
            await rig.model.refresh()
            #expect(!played)
        }
    }

    @Test func scheduledRefreshSurvivesUnavailablePairingStore() async {
        let rig = PhoneRig()
        rig.store.pairingTemporarilyUnavailable = true
        await rig.restore()
        #expect(rig.model.phase == .launching)
        #expect(rig.model.shouldScheduleRefresh)
    }

    @Test(.timeLimit(.minutes(1))) func interruptedSubtitleRetryCanResumeImmediately() async throws {
        let rig = await PhoneRig.ready()
        rig.useWiFi()
        rig.offerMovie(phone:"phone")
        var reply = Fixture.playback()
        var item = try #require(reply["item"] as? [String: Any])
        item["subtitles"] = [["index": 2, "title":"English", "language":"eng", "url":"/api/v1/playback/items/j1/subtitles/2"]]
        reply["item"] = item
        rig.churn.answer("GET playback/items/j1", reply)
        await rig.poll()
        let shelf = rig.model.offline
        try #require(shelf.title("j1")?.pendingCaptions == true)
        let client = try #require(rig.model.client?.wifiOnly)
        let started = rig.churn.suspend("GET playback/items/j1")
        let task = Task { await shelf.resumeExtras(client) { true } }
        for await _ in started { break }
        task.cancel()
        await task.value
        rig.churn.answer("GET playback/items/j1/subtitles/2", "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n")
        await shelf.resumeExtras(client) { true }
        #expect(shelf.captions("j1")?.contains("Hello") == true)
    }

    @Test func arrivalKeepsRefreshScheduledWhenPairingIsUnavailable() async throws {
        let rig = PhoneRig(signedIn: household())
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: .now)
        rig.defaults.set(try JSONEncoder().encode(list), forKey: "arrivals.sam")
        await rig.restore()
        try #require(rig.model.activeCount == 1)
        rig.defaults.set(true, forKey: "offlineCleanupRequired")
        await rig.model.phoneRefresh(until: .now) { true }
        #expect(rig.model.shouldScheduleRefresh)
    }

    @Test(arguments:[false,true]) func queueLookupAfterOfflineLaunch(background:Bool) async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.offline = true
        rig.model.open(.play(itemId:"j1"))
        await rig.model.start()
        rig.churn.offline = false
        rig.useWiFi()
        rig.offerMovie()
        await rig.model.checkQueuedDownloads(until:background ? .now + .seconds(10) : nil)
        #expect(!rig.model.library.isEmpty)
        #expect(rig.model.playCount == (background ? 0 : 1))
        await rig.model.refresh()
        #expect(rig.model.playCount == 1)
    }

    @Test func manualRefreshAfterOfflineActivationReleasesLinks() async {
        let rig = await PhoneRig.restored()
        var count = 0
        rig.model.onceReady { count += 1 }
        rig.churn.offline = true
        await rig.model.becameActive()
        #expect(count == 0)
        rig.churn.offline = false
        await rig.model.refresh()
        #expect(count == 1)
    }

    @Test func idleRefreshDiscoversARequestFromAnotherDevice() async {
        let rig = await PhoneRig.restored()
        rig.churn.answer("GET activity", ["items":[Fixture.downloading()]])
        await rig.model.phoneRefresh(until: .now.advanced(by: .seconds(10)))
        #expect(rig.model.activeCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func cancelledMovieCannotStartAfterPreparation() async throws {
        let rig = await PhoneRig.ready()
        rig.useWiFi()
        rig.offerMovie()
        rig.offerPlayback()
        let gate = signalPair()
        defer { gate.continuation.finish() }
        let suspended = rig.churn.suspend("GET playback/items/j1", until: gate.stream)
        let poll = Task { await rig.poll() }
        for await _ in suspended { break }
        let request = try #require(rig.model.movieInbox.first)
        await rig.model.dismissTransfer(request)
        #expect(rig.model.movieInbox.isEmpty)
        gate.continuation.finish()
        await poll.value
        #expect(!rig.shelf.hasTransferOrCopy("j1"))
    }

    @Test func idleRefreshFindsCompletedRemoteRequest() async {
        let rig = await PhoneRig.restored()
        rig.churn.answer("GET activity", ["items":[] as [Any]])
        rig.churn.answer("GET library", ["state":"ok", "items":StubChurn.library + [Fixture.duneInLibrary]])
        rig.model.lastLibraryCheck = .distantPast
        await rig.model.phoneRefresh(until: .now.advanced(by: .seconds(10)))
        #expect(rig.churn.requested("GET library/requested"))
        #expect(rig.model.movies.contains { $0.name == "Dune" })
    }

    @Test(.timeLimit(.minutes(1))) func slowInboxCannotAuthorizeStaleMovies() async {
        let rig = await PhoneRig.ready()
        rig.offerMovie()
        await rig.poll()
        rig.useWiFi()
        rig.offerPlayback()
        let started = rig.churn.suspend(inbox)
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        let outer = signalPair()
        defer { outer.continuation.finish() }
        await rig.model.checkQueuedDownloads(until: deadline) { instant in
            if instant == deadline { for await _ in outer.stream {} }
            else { for await _ in started { break } }
        }
        #expect(!rig.shelf.hasTransferOrCopy("j1"))
        rig.churn.answer(inbox,["phoneId":"p","requests":[]] as [String:Any])
        await rig.poll()
        #expect(rig.model.movieInbox.isEmpty)
        #expect(!rig.shelf.hasTransferOrCopy("j1"))
    }

    @Test(.timeLimit(.minutes(1))) func manualLookupCannotFinishWhileSignOutWaits() async throws {
        let gate = signalPair()
        defer { gate.continuation.finish() }
        let rig = PhoneRig(signedIn:household(), reconnecting: Task { for await _ in gate.stream {} })
        await rig.model.start()
        let client = try #require(rig.model.client)
        let release = signalPair()
        rig.churn.answer("GET playback/items/j1",Fixture.playback())
        let started = rig.churn.suspend("GET playback/items/j1",until:release.stream)
        let task = Task { await rig.shelf.download("j1",seriesId:nil,client:client) }
        for await _ in started { break }
        rig.model.signOut()
        release.continuation.finish()
        await task.value
        #expect(rig.shelf.title("j1") == nil)
    }

    @Test func offlineRelaunchCanCancelMovie() async throws {
        let rig = await PhoneRig.ready()
        rig.offerMovie()
        await rig.poll()
        try #require(rig.model.movieInbox.count == 1)
        let cold = PhoneRig(signedIn: household(), defaults: rig.defaults)
        cold.churn.offline = true
        await cold.model.start()
        let movie = try #require(cold.model.movieInbox.first)
        await cold.model.dismissTransfer(movie)
        let online = PhoneRig(signedIn: household(), defaults: rig.defaults)
        online.churn.answer(inbox,["phoneId":"p","requests":[["id":"one","itemId":"j1"]]])
        await online.model.start()
        await online.model.checkQueuedDownloads()
        #expect(online.model.movieInbox.isEmpty)
        #expect(online.churn.body(of:inbox)?["received"] as? [String] == ["one"])
    }

    @Test(.timeLimit(.minutes(1))) func expirationReleasesWidgetWaiter() async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.answer("GET library/resume",["state":"ok","items":[Fixture.resume("j1")]])
        let gate = signalPair()
        let started = rig.churn.suspend("GET library/images/j1",until:gate.stream)
        await rig.model.start()
        for await _ in started { break }
        let waiter = Task { await rig.model.widgetsSaved() }
        waiter.cancel()
        let watchdog = Task {
            try? await Task.sleep(for:.seconds(3))
            if !Task.isCancelled { Issue.record("Widget waiter ignored expiration") }
            gate.continuation.finish()
        }
        await waiter.value
        watchdog.cancel()
        await watchdog.value
        await rig.model.widgetsSaved()
    }

    @Test func repeatedStaleSnapshotCannotReviveCancellation() async throws {
        let rig = await PhoneRig.ready()
        rig.offerMovie()
        await rig.poll()
        let request = try #require(rig.model.movieInbox.first)
        await rig.model.dismissTransfer(request)
        rig.useWiFi()
        for _ in 0..<3 { await rig.poll() }
        #expect(!rig.churn.requested("GET playback/items/j1"))
        #expect(rig.model.movieInbox.isEmpty)
        #expect(rig.churn.body(of:inbox)?["received"] as? [String] == ["one"])
    }

    @Test(.timeLimit(.minutes(1))) func suspendedArrivalIsBoundedAndRemainsScheduled() async {
        let rig = await PhoneRig.ready()
        let gate = signalPair()
        let started = rig.churn.suspend("GET activity",until:gate.stream)
        let refresh = Task { await rig.model.phoneRefresh(until:.now) }
        for await _ in started { break }
        let timeout = Task {
            try? await Task.sleep(for:.seconds(6))
            if !Task.isCancelled { Issue.record("arrival exceeded its reserved budget") }
            gate.continuation.finish()
        }
        await refresh.value
        timeout.cancel()
        await timeout.value
        #expect(rig.model.shouldScheduleRefresh)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true,false]) func pendingNotificationRespectsAccountAndScheduling(signOut: Bool) async throws {
        let rig = PhoneRig(signedIn: household())
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: .now)
        rig.defaults.set(try JSONEncoder().encode(list), forKey:"arrivals.sam")
        await rig.restore()
        rig.churn.answer("GET library", ["state":"ok","items":StubChurn.library + [Fixture.duneInLibrary]])
        let gate = signalPair()
        let started = signalPair()
        rig.notices.deliveryFailed = !signOut
        rig.notices.prepare = {
            started.continuation.finish()
            for await _ in gate.stream {}
        }
        let refresh = Task { _ = await rig.model.checkBackgroundArrivals() }
        for await _ in started.stream {}
        if signOut { rig.model.signOut() }
        gate.continuation.finish()
        await refresh.value
        #expect(rig.notices.allPosted.isEmpty)
        #expect(rig.model.activeCount == 0)
        #expect(rig.model.hasArrivalWork == !signOut)
    }

    @Test(.timeLimit(.minutes(1)),arguments:[200,401,403]) func viewedOrRevokedClaimSuppressesTheAlert(status:Int) async throws {
        let rig = PhoneRig(signedIn:household())
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: .now)
        rig.defaults.set(try JSONEncoder().encode(list), forKey:"arrivals.sam")
        await rig.restore()
        rig.churn.answer("GET library", ["state":"ok","items":StubChurn.library + [Fixture.duneInLibrary]])
        let gate = signalPair()
        rig.churn.answer("POST ready-alerts/claim",status:status,["keys":[Fixture.duneKey]])
        let started = rig.churn.suspend("POST ready-alerts/claim",until:gate.stream)
        let task = Task { _ = await rig.model.checkBackgroundArrivals() }
        for await _ in started { break }
        if status == 200 { rig.model.didOpenArrivals() }
        gate.continuation.finish()
        await task.value
        await rig.model.refresh()
        #expect(rig.notices.allPosted.isEmpty)
        #expect(!rig.model.hasArrivalWork)
    }

    @Test(.timeLimit(.minutes(1))) func tabletLogoutSkipsPhoneDestination() async {
        let rig = PhoneRig(signedIn:household(),phoneDestination:false)
        await rig.model.start()
        let gate = signalPair()
        defer { gate.continuation.finish() }
        let started = rig.churn.suspend("DELETE sign-in-alerts",until:gate.stream)
        rig.model.signOut()
        for await _ in started { break }
        #expect(!rig.churn.requested("POST auth/logout"))
    }

    @Test(.timeLimit(.minutes(1)),arguments:[0,1,2]) func cancelledClaimSurvivesRelaunchExactlyOnce(mode:Int) async throws {
        let denied = mode==1, granted = mode==2
        let defaults = freshDefaults()
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: .now)
        defaults.set(try JSONEncoder().encode(list), forKey: "arrivals.sam")
        await rig.restore()
        let response = ["state":"ok","items":StubChurn.library + [Fixture.duneInLibrary]] as [String:Any]
        rig.churn.answer("GET library", response)
        rig.churn.answer("POST ready-alerts/claim", status:granted ? 200 : 503, ["keys":[Fixture.duneKey]])
        let started = rig.churn.suspend("POST ready-alerts/claim",completed:granted)
        let task = Task { await rig.model.phoneRefresh(until:.now.advanced(by:.seconds(90))) }
        for await _ in started { break }
        task.cancel()
        await task.value
        #expect(rig.notices.allPosted.isEmpty)
        let next = PhoneRig(signedIn:household(),defaults:defaults)
        if denied || granted { next.churn.answer("POST ready-alerts/claim",["keys":[String]()]) }
        next.churn.answer("GET library", response)
        await next.model.start()
        await next.model.refresh()
        #expect(next.notices.allPosted.map(\.key) == (denied ? [] : [Fixture.duneKey]))
    }

    @Test(.timeLimit(.minutes(1))) func backgroundRevocationDoesNotWaitForCleanup() async {
        let gate = signalPair()
        let rig = PhoneRig(signedIn:household(),reconnecting:Task { for await _ in gate.stream {} })
        await rig.restore()
        rig.revoke()
        let began = signalPair()
        rig.shelf.onReconnectWait = { began.continuation.finish() }
        var returned = false
        let refresh = Task {
            _ = await rig.model.checkBackgroundArrivals()
            returned = true
            began.continuation.finish()
        }
        for await _ in began.stream {}
        #expect(rig.store.saved == nil)
        refresh.cancel()
        let timeout = Task {
            try? await Task.sleep(for:.seconds(2))
            if !Task.isCancelled { gate.continuation.finish(); Issue.record("refresh still waiting for cleanup") }
        }
        await refresh.value
        timeout.cancel()
        gate.continuation.finish()
        await timeout.value
        #expect(returned)
    }

    @Test(.timeLimit(.minutes(1))) func slowPostersYieldToTextDelivery() async {
        for _ in 0..<2 {
            let gate = signalPair()
            let started = signalPair()
            let bytes = await ReadyNotifications.posterBytes {
                started.continuation.finish()
                for await _ in gate.stream {}
                return Data([1])
            } expire: {
                for await _ in started.stream {}
            }
            #expect(bytes == nil)
            gate.continuation.finish()
        }
    }

    @Test(.timeLimit(.minutes(1))) func logoutDoesNotWaitForPushCleanup() async {
        let rig = await PhoneRig.ready()
        let gate = signalPair()
        defer { gate.continuation.finish() }
        let push = rig.churn.suspend("DELETE live-activity",until:gate.stream)
        rig.churn.lose("POST auth/logout")
        rig.churn.answer("POST auth/logout",status:204,[:] as [String:String])
        rig.model.signOut()
        for await _ in push { break }
        let attempted = await eventually { rig.churn.requests.filter { $0 == "POST auth/logout" }.count == 2 }
        #expect(attempted)
    }

    @Test(arguments:[true,false]) func monitorWinsOverOlderProbe(_ wifi:Bool) async {
        let rig = await PhoneRig.ready()
        await rig.model.phoneRefresh(until:.now + .seconds(8)) {
            rig.model.downloadWiFi = wifi
            return !wifi
        }
        #expect(rig.model.downloadWiFi == wifi)
    }

    @Test func expiredPathBudgetStillDeliversArrival() async throws {
        let rig = PhoneRig(signedIn: household())
        var list = ArrivalList()
        list.add(try decode(Fixture.dune), at: .now)
        rig.defaults.set(try JSONEncoder().encode(list), forKey: "arrivals.sam")
        await rig.restore()
        rig.churn.answer("GET library", ["state":"ok","items":StubChurn.library + [Fixture.duneInLibrary]])
        await rig.model.phoneRefresh(until: .now)
        #expect(rig.notices.allPosted.map(\.key) == [Fixture.duneKey])
        #expect(!rig.churn.requested(inbox))
    }

    @Test(.timeLimit(.minutes(1))) func revokedForegroundPairingForgetsQueuedActions() async {
        let rig = PhoneRig(signedIn: household())
        rig.revoke()
        var ran = false
        rig.model.onceReady { ran = true }
        await rig.model.start()
        let ready = signalPair()
        rig.model.onceReady { ready.continuation.finish() }
        var person = StubChurn.sam
        person["id"] = "other"
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":person])
        rig.churn.answer("POST tv/pair/start", Fixture.pairing())
        rig.churn.answer("GET tv/pair/ABC123", ["status":"approved","token":"next","user":person])
        rig.model.signIn(presenting: FakeApprovalPage())
        for await _ in ready.stream {}
        #expect(rig.store.saved?.current?.userId == "other")
        #expect(!ran)
    }

    @Test(.timeLimit(.minutes(1))) func oldInboxDoesNotBlockNewAccount() async throws {
        let rig = await PhoneRig.ready()
        let oldSession = rig.model.signOuts
        let oldClient = try #require(rig.model.client)
        let gate = signalPair()
        defer { gate.continuation.finish() }
        let started = rig.churn.suspend(inbox, until:gate.stream)
        let old = Task { await rig.poll() }
        for await _ in started { break }
        rig.model.signOut()
        rig.model.phase = .signIn(StubChurn.baseURL)
        let ready = signalPair()
        rig.model.onceReady { ready.continuation.finish() }
        var person = StubChurn.sam
        person["id"] = "other"
        rig.churn.answer("GET auth/session", ["authenticated":true,"user":person])
        rig.churn.answer("POST tv/pair/start", Fixture.pairing())
        rig.churn.answer("GET tv/pair/ABC123", ["status":"approved","token":"next","user":person])
        rig.model.signIn(presenting: FakeApprovalPage())
        for await _ in ready.stream {}
        #expect(rig.store.saved?.current?.userId == "other")
        rig.churn.answer(inbox, ["phoneId":"next","requests":[["id":"new","itemId":"j1"]]])
        await rig.poll()
        #expect(rig.model.movieInbox.first?.id == "new")
        let before = rig.churn.requests.count
        rig.defaults.set(["private-receipt"], forKey:"phoneMovieReceipts.\(StubChurn.baseURL.absoluteString).other")
        #expect(!(await rig.model.refreshInbox(oldClient, session:oldSession)))
        #expect(!rig.churn.requests.dropFirst(before).contains(inbox))
        #expect(rig.churn.body(of:inbox)?["received"] as? [String] != ["private-receipt"])
        gate.continuation.finish()
        await old.value
        #expect(rig.model.movieInbox.first?.id == "new")
    }

    @Test func coldQueueNeedsItsOwnLibrarySnapshot() async {
        let defaults = freshDefaults()
        let first = PhoneRig(signedIn: household(), defaults: defaults)
        await first.model.start()
        let pending = ["phoneId":"p","requests":[["id":"one","itemId":"fresh"]]] as [String:Any]
        first.churn.answer(inbox,pending)
        first.model.downloadWiFi = true
        await first.model.checkQueuedDownloads()
        let next = PhoneRig(signedIn: household(), defaults: defaults)
        await next.model.restoreBackgroundSession()
        next.churn.answer(inbox,pending)
        next.model.downloadWiFi = true
        next.churn.answer("GET library", ["state":"ok","items":[["id":"fresh","type":"Movie","name":"Fresh"]]])
        next.churn.answer("GET playback/items/fresh",Fixture.playback("fresh"))
        await next.model.checkQueuedDownloads()
        #expect(next.model.offline.hasTransferOrCopy("fresh"))
    }

    @Test func consecutiveColdChecksSkipRecentLibraryOnCellular() async {
        let defaults = freshDefaults()
        let first = PhoneRig(signedIn: household(), defaults: defaults)
        await first.model.phoneRefresh(until: .now.advanced(by:.seconds(8))) { false }
        #expect(first.churn.requested("GET library"))
        let next = PhoneRig(signedIn: household(), defaults: defaults)
        await next.model.phoneRefresh(until: .now.advanced(by:.seconds(8))) { false }
        #expect(next.churn.requested(inbox))
        #expect(next.churn.requested("GET activity"))
        #expect(!next.churn.requested("GET library"))
    }

    @Test func backgroundRevocationClearsSessionEvenIfInboxIsDown() async {
        let rig = PhoneRig(signedIn: household())
        rig.churn.answer(inbox,status:503, [:] as [String:String])
        rig.revoke()
        await rig.model.phoneRefresh(until:.now.advanced(by:.seconds(8)))
        #expect(rig.model.phase != .ready)
        #expect(rig.store.saved == nil)
        #expect(rig.model.client == nil)
    }

    @Test func missingMoviesAndEpisodesShareOneLookupAndBackOff() async throws {
        let rig = await PhoneRig.ready()
        let pending = PhoneModel.EpisodeSave(id: UUID(), show: 10, seriesId: nil, tvdbId: nil, name: "Other", season: 1, number: 1)
        rig.defaults.set(try JSONEncoder().encode([pending]), forKey: "episodeSaves.\(StubChurn.baseURL.absoluteString).sam")
        rig.model.restoreEpisodeSaves()
        rig.useWiFi()
        rig.churn.answer(inbox, ["phoneId":"p","requests":[["id":"one","itemId":"new"]]])
        let reads = { rig.churn.requests.filter { $0 == "GET library" }.count }
        let before = reads()
        for _ in 0..<3 { await rig.poll() }
        #expect(reads() == before + 1)
        rig.churn.answer(inbox, ["phoneId":"p","requests":[["id":"two","itemId":"new2"]]])
        await rig.poll()
        #expect(reads() == before + 2)
    }

    @Test func failedPreparationRetiresWithExpiredMovie() async {
        let rig = await PhoneRig.ready()
        let response = ["phoneId": "phone", "requests": [["id": "one", "itemId": "j1"]]] as [String: Any]
        rig.useWiFi()
        rig.churn.answer(inbox, response)
        rig.playbackOutage()
        await rig.poll()
        #expect(rig.shelf.problems["j1"] != nil)
        rig.churn.answer(inbox, ["phoneId": "phone", "requests": [] as [[String: String]]])
        await rig.poll()
        #expect(rig.shelf.problems["j1"] == nil)
        #expect(rig.model.failedRequests["one"] == nil)
    }

    @Test func recentlyOpenedIdlePhoneChecksForRevocation() async {
        let rig = await PhoneRig.ready()
        let before = rig.churn.requests.filter { $0 == "GET library" }.count
        rig.churn.answer("GET activity", ["items":[] as [Any]])
        rig.churn.answer(inbox, status:503, [:] as [String:String])
        rig.revoke()
        await rig.model.phoneRefresh(until:.now.advanced(by:.seconds(8)))
        #expect(rig.churn.requests.filter { $0 == "GET library" }.count == before)
        #expect(rig.store.saved == nil)
    }

    @Test func recentLibraryStillChecksForRevocationOnAnIdlePhone() async {
        let defaults = freshDefaults()
        let first = PhoneRig(signedIn: household(), defaults: defaults)
        await first.model.start()
        let rig = PhoneRig(signedIn: household(), defaults: defaults)
        rig.churn.answer("GET activity",["items":[] as [Any]])
        rig.churn.answer(inbox,status:503, [:] as [String:String])
        rig.revoke()
        await rig.model.phoneRefresh(until:.now.advanced(by:.seconds(8)))
        #expect(!rig.churn.requested("GET library"))
        #expect(rig.store.saved == nil)
    }

    @Test func failedLookupCanRetryOnNextPass() async {
        let rig = await PhoneRig.ready()
        rig.useWiFi()
        rig.churn.answer(inbox, ["phoneId":"p","requests":[["id":"one","itemId":"new"]]])
        rig.churn.lose("GET library")
        await rig.poll()
        rig.churn.answer("GET library", ["state":"ok","items":[["id":"new","type":"Movie","name":"New"]]])
        rig.churn.answer("GET playback/items/new",Fixture.playback("new"))
        await rig.poll()
        #expect(rig.shelf.hasTransferOrCopy("new"))
    }

    @Test func fullInboxSnapshotRetiresExpiredRequests() async {
        let rig = await PhoneRig.ready()
        rig.offerMovie()
        await rig.poll()
        #expect(rig.model.movieInbox.count == 1)
        rig.churn.answer(inbox, ["phoneId":"p","requests":[] as [[String:String]]])
        rig.useWiFi()
        await rig.poll()
        #expect(rig.model.movieInbox.isEmpty)
        #expect(!rig.churn.requested("GET playback/items/j1"))
    }

    @Test func foregroundFinishesInterruptedFirstLook() async {
        let rig = await PhoneRig.restored()
        var ready = false
        rig.model.onceReady { ready = true }
        await rig.model.becameActive()
        #expect(ready)
        #expect(rig.churn.requested("GET library"))
    }

    @Test func idlePhoneChecksInboxAndActivityWithoutLoadingLibrary() async {
        let rig = PhoneRig(signedIn: household())
        rig.model.lastLibraryCheck = .now
        await rig.restore()
        await rig.model.phoneRefresh(until: .now.advanced(by: .seconds(10)))
        #expect(rig.churn.requested(inbox))
        #expect(!rig.churn.requested("GET library"))
        #expect(rig.churn.requested("GET activity"))
    }

    @Test func coldBackgroundLaunchChecksInboxWithoutAWindow() async {
        let rig = PhoneRig(signedIn: household())
        rig.offerMovie()
        await rig.restore()
        #expect(!rig.churn.requested("GET library"))
        await rig.poll()
        #expect(rig.model.phase == .ready)
        #expect(rig.model.movieInbox.first?.id == "one")
    }

    @Test func cancelledEpisodeCannotStartAfterPlaybackLookup() async throws {
        let rig = await PhoneRig.ready()
        rig.offerPlayback()
        let client = try #require(rig.model.client)
        await rig.shelf.download("j1", seriesId: "j3", client: client, automaticWiFi: true, stillRequested: { false })
        #expect(!rig.shelf.hasTransferOrCopy("j1"))
    }

    @Test func revocationWhileOpenSignsOut() async throws {
        let rig = await PhoneRig.ready()
        rig.offerMovie()
        await rig.poll()
        try #require(!rig.model.movieInbox.isEmpty)
        rig.churn.answer(inbox, status: 401, [:] as [String: String])
        await rig.poll()
        #expect(rig.model.client == nil)
        #expect(rig.model.movieInbox.isEmpty)
        #expect(rig.model.downloadPhoneCode == nil)
    }

    @Test func failedPreparationDoesNotBlockANewRequest() async throws {
        let rig = await PhoneRig.ready()
        rig.useWiFi()
        rig.offerMovie()
        rig.playbackOutage()
        await rig.poll()
        try #require(rig.shelf.problems["j1"] != nil)
        rig.offerPlayback()
        rig.churn.answer(inbox, ["phoneId": "p", "requests": [["id": "two", "itemId": "j1"]]])
        await rig.poll()
        #expect(rig.shelf.hasTransferOrCopy("j1"))
    }

    @Test(.timeLimit(.minutes(1))) func knownMovieStartsWhileMissingLibraryEntryWaits() async {
        let rig = await PhoneRig.ready()
        rig.useWiFi()
        rig.churn.answer(inbox, ["phoneId": "p", "requests": [["id": "one", "itemId": "new"], ["id": "two", "itemId": "j1"]]])
        rig.offerPlayback()
        let started = rig.churn.suspend("GET library")
        let task = Task { await rig.poll() }
        for await _ in started { break }
        for await _ in rig.transferStarted.stream { break }
        let saved = rig.shelf.hasTransferOrCopy("j1")
        task.cancel()
        await task.value
        #expect(saved)
    }

    @Test func refreshesTheLibraryForANewMovie() async {
        let rig = await PhoneRig.ready()
        rig.useWiFi()
        rig.churn.answer(inbox, ["phoneId": "p", "requests": [["id": "one", "itemId": "fresh"]]])
        rig.churn.answer("GET library", ["state": "ok", "items": StubChurn.library + [["id": "fresh", "type": "Movie", "name": "Fresh"]]])
        rig.churn.answer("GET playback/items/fresh", Fixture.playback("fresh"))
        await rig.poll()
        #expect(rig.shelf.hasTransferOrCopy("fresh"))
        #expect(rig.churn.restricted("GET library"))
    }

    @Test func failedRetryDoesNotRepeatOnEveryPoll() async throws {
        let rig = await PhoneRig.ready()
        let client = try #require(rig.model.client)
        rig.useWiFi()
        rig.offerPlayback()
        await rig.shelf.download("j1", seriesId: nil, client: client, automaticWiFi: true)
        rig.shelf.finished("j1", error: ChurnError.invalidAddress)
        rig.offerMovie()
        rig.playbackOutage()
        await rig.poll()
        await rig.poll()
        #expect(rig.shelf.problems["j1"] != nil)
        #expect(rig.churn.requests.filter { $0 == "GET playback/items/j1" }.count == 2)
    }

    @Test func missingSessionDoesNotConsumeRequest() async {
        let churn = StubChurn()
        let directory = freshFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory, sessions: nil, artwork: churn)
        let client = ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn)
        churn.answer("GET playback/items/j1", Fixture.playback())
        var accepted = false
        await offline.download("j1", seriesId: nil, client: client, automaticWiFi: true, didStart: { accepted = true })
        #expect(!accepted)
        #expect(!offline.hasTransferOrCopy("j1"))
        #expect(offline.problems["j1"] != nil)
    }
}
#endif
