import ChurnAPI
import Foundation
import Testing
@testable import Churn

@Suite struct DiscoveryFeedsTests {
    @Test func onlyExplainVisibleSuggestions() async throws {
        let api = StubChurn()
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: api)
        api.answer("GET recommendations/movies", [
            "state": "ok", "results": [Fixture.dune],
            "because": [["tmdbId": 438631, "title": "Arrival"]]
        ] as [String: Any])
        let response = try await client.recommendations()
        #expect(response.explanation(hiding: [])?.contains("Arrival") == true)
        #expect(response.explanation(hiding: [Fixture.duneKey]) == nil)
    }

    @Test func trendingSurvivesAnUnavailableRecommendationsFeed() async throws {
        let api = StubChurn()
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: api)
        api.answer("GET discover/movies", ["state": "ok", "rows": [
            ["id": "trending", "title": "Trending", "results": [Fixture.dune]] as [String: Any],
        ]])

        let shelves = try await DiscoverShelves().reloaded(using: client)

        #expect(shelves.discover?.rows.first?.results.first?.title == "Dune")
        #expect(shelves.recommended == nil)
        #expect(shelves.problem != nil)
    }

    @Test func recommendationsSurviveAnUnavailableTrendingFeed() async throws {
        let api = StubChurn()
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: api)
        api.answer("GET recommendations/movies", ["state": "ok", "results": [Fixture.dune]] as [String: Any])

        let shelves = try await DiscoverShelves().reloaded(using: client)

        #expect(shelves.recommended?.results.first?.title == "Dune")
        #expect(shelves.recommended?.explanation(hiding: []) == nil)
        #expect(shelves.discover == nil)
        #expect(shelves.problem != nil)
    }

    @Test func discoveryCanRecoverWhenBothFeedsInitiallyFail() async throws {
        let api = StubChurn()
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: api)

        let failed = try await DiscoverShelves().reloaded(using: client)
        #expect(failed.discover == nil)
        #expect(failed.recommended == nil)
        #expect(failed.problem != nil)

        api.answer("GET recommendations/movies", ["state": "ok", "results": [] as [Any]] as [String: Any])
        api.answer("GET discover/movies", ["state": "ok", "rows": [
            ["id": "trending", "title": "Trending", "results": [Fixture.dune]] as [String: Any],
        ]])
        let recovered = try await failed.reloaded(using: client)
        #expect(recovered.problem == nil)
        #expect(recovered.discover?.rows.first?.results.first?.title == "Dune")
    }

    @Test func refreshRetainsLastGoodRecommendationsUntilTheFeedRecovers() async throws {
        let api = StubChurn()
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: api)
        api.answer("GET recommendations/movies", ["state": "ok", "results": [Fixture.dune]] as [String: Any])
        api.answer("GET discover/movies", ["state": "ok", "rows": [] as [Any]] as [String: Any])
        let loaded = try await DiscoverShelves().reloaded(using: client)

        api.forget("GET recommendations/movies")
        let failed = try await loaded.reloaded(using: client)
        #expect(failed.recommended?.results.first?.title == "Dune")
        #expect(failed.problem != nil)

        api.answer("GET recommendations/movies", ["state": "ok", "results": [] as [Any]] as [String: Any])
        let recovered = try await failed.reloaded(using: client)
        #expect(recovered.recommended?.results.isEmpty == true)
        #expect(recovered.problem == nil)
    }
}
