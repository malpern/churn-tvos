import ChurnAPI
import ChurnPlayback
import Testing
@testable import Churn

@MainActor @Suite struct MovieInboxTests {
    let inbox = "POST iphone-downloads/inbox"

    @Test func onlyMoviesOnWiFiAndCellularSettingCannotRestartThem() async throws {
        let rig = await PhoneRig.ready()
        let model = rig.model
        let offline = model.offline
        rig.churn.answer(inbox, ["phoneId": "phone", "requests": [
            ["id": "one", "itemId": "j1"], ["id": "two", "itemId": "j3"], ["id": "three", "itemId": "unknown"]
        ]])
        rig.churn.answer("GET playback/items/j1", Fixture.playback())
        await offline.allowCellular(true, client: model.client)
        await model.checkMovieInbox()
        #expect(model.movieInbox.count == 3)
        #expect(!rig.churn.requested("GET playback/items/j1"))
        model.downloadWiFi = true
        await model.checkMovieInbox()
        let movie = try #require(offline.title("j1"))
        #expect(movie.wifiOnly == true)
        #expect(movie.fromMac == true)
        #expect(!rig.churn.requested("GET playback/items/j3"))
        #expect(!rig.churn.requested("GET playback/items/unknown"))
        #expect(rig.churn.body(of: inbox)?["received"] as? [String] == ["one"])
        offline.onCellular = true
        await offline.allowCellular(true, client: model.client)
        #expect(offline.title("j1")?.downloadID == movie.downloadID)
        await model.checkMovieInbox()
        #expect(offline.title("j1")?.downloadID == movie.downloadID)
        model.signOut()
        #expect(model.movieInbox.isEmpty)
    }

    @Test func retryingAFailedTransferPreservesWiFiOnly() async throws {
        let rig = await PhoneRig.ready()
        let model = rig.model
        let client = try #require(model.client)
        rig.churn.answer("GET playback/items/j1", Fixture.playback())
        await model.offline.allowCellular(true, client: client)
        await model.offline.download("j1", seriesId: nil, client: client, fromMac: true)
        model.offline.finished("j1", error: ChurnError.invalidAddress)
        #expect(!model.offline.hasTransferOrCopy("j1"))
        await model.offline.download("j1", seriesId: nil, client: client)
        #expect(model.offline.hasTransferOrCopy("j1"))
        #expect(model.offline.title("j1")?.wifiOnly == true)
    }

    @Test func cancellationWhileWaitingNeverStartsTheMovie() async throws {
        let rig = await PhoneRig.ready()
        rig.churn.answer(inbox, ["phoneId": "phone", "requests": [["id": "one", "itemId": "j1"]]])
        await rig.model.checkMovieInbox()
        let entry = try #require(rig.model.movieInbox.first)
        await rig.model.dismissTransfer(entry)
        #expect(rig.model.movieInbox.isEmpty)
        #expect(rig.churn.body(of: inbox)?["received"] as? [String] == ["one"])
        #expect(!rig.churn.requested("GET playback/items/j1"))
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
