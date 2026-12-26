import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// What this person means to watch, the same in every app.
@MainActor @Suite struct WatchLaterTests {
    private let churn = StubChurn()
    private let list = WatchLater()
    private var client: ChurnClient { ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn) }

    private func answer(_ route: String, _ ids: Int...) {
        churn.answer(route, ["items": ids.map {
            ["key": "movie:\($0)", "kind": "movie", "title": "Film \($0)", "tmdbId": $0, "inLibrary": false, "available": false]
        }])
    }
    private func library() async throws -> [SearchResult] { try await client.library().items.map(SearchResult.init) }

    @Test func anOlderChurnOffersNothing() async throws {
        let film = try #require(try await library().first)
        await list.load(client)
        #expect(!list.offers(film))
        answer("GET watch-later")
        await list.load(client)
        #expect(list.offers(film))
    }

    @Test func aTitleChurnCannotIdentifyIsNotOffered() async throws {
        churn.answer("GET library", ["state": "ok", "items": [["id": "x", "name": "Home Video", "type": "Movie"]]])
        answer("GET watch-later")
        await list.load(client)
        #expect(!list.offers(try #require(try await library().first)))
    }

    @Test func aTitleIsSavedAtOnceWithWhatItsCardNeeds() async throws {
        answer("GET watch-later", 5)
        answer("PUT watch-later/movie/329865", 329_865, 5)
        await list.load(client)
        let film = try #require(try await library().first)
        let saving = list.toggle(film)
        #expect(list.titles?.map(\.key) == ["movie:329865", "movie:5"])
        await saving.value
        #expect(list.has(film) && list.unsaved == nil)
        #expect(churn.body(of: "PUT watch-later/movie/329865")?["title"] as? String == "Arrival")
        #expect(churn.body(of: "PUT watch-later/movie/329865")?["tmdbId"] as? Int == 329_865)
    }

    @Test func aShowGoesByItsOwnNumber() async throws {
        answer("GET watch-later")
        answer("PUT watch-later/series/400001")
        await list.load(client)
        await list.toggle(try #require(try await library().last)).value
        #expect(churn.requests.last == "PUT watch-later/series/400001")
    }

    @Test func aChangeThatCannotBeSavedGoesBackAndSaysSo() async throws {
        answer("GET watch-later", 5)
        await list.load(client)
        let film = try #require(try await library().first)
        await list.toggle(film).value
        #expect(list.titles?.map(\.key) == ["movie:5"])
        #expect(list.unsaved == film)
    }

    /// The second change's starting point held the first, which Churn never saved.
    @Test func twoChangesThatCannotBeSavedBothGoBack() async throws {
        answer("GET watch-later", 5)
        await list.load(client)
        let titles = try await library()
        let (film, show) = (try #require(titles.first), try #require(titles.last))
        list.toggle(film)
        await list.toggle(show).value
        #expect(list.titles?.map(\.key) == ["movie:5"])
        #expect(list.unsaved == show)
    }

    @Test func anEarlierFailureIsSaidEvenWhenALaterChangeIsSaved() async throws {
        answer("GET watch-later")
        answer("PUT watch-later/series/400001", 5)
        await list.load(client)
        let titles = try await library()
        let film = try #require(titles.first)
        list.toggle(film)
        await list.toggle(try #require(titles.last)).value
        #expect(list.titles?.map(\.key) == ["movie:5"])
        #expect(list.unsaved == film)
    }

    @Test func theLastPressIsTheOneKept() async throws {
        answer("GET watch-later")
        answer("PUT watch-later/movie/329865", 329_865)
        answer("DELETE watch-later/movie/329865")
        await list.load(client)
        let film = try #require(try await library().first)
        list.toggle(film)
        await list.toggle(film).value
        #expect(!list.has(film))
        #expect(churn.requests.suffix(2) == ["PUT watch-later/movie/329865", "DELETE watch-later/movie/329865"])
    }
}
