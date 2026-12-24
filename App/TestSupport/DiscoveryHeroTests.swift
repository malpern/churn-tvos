import ChurnAPI
import Foundation
import Testing
@testable import Churn

@Suite struct DiscoveryHeroTests {
    @Test func selectionUsesOnlyVisibleThemeTitlesAndPrefersWideArtwork() throws {
        let ordinary = try movie(1, title: "Poster Only", poster: "/images/poster.jpg")
        let hidden = try movie(872_585, title: "Oppenheimer")
        let wide = try movie(2_493, title: "The Princess Bride")
        let results = [ordinary, hidden, wide]

        let selected = DiscoveryFeature.select(from: results, library: [], hidden: [hidden.key])
        #expect(selected?.result == wide)
        #expect(DiscoveryFeature.select(from: results, library: [], hidden: [hidden.key, wide.key])?.result == ordinary)
        #expect(DiscoveryFeature.select(from: results, library: [], hidden: Set(results.map(\.key))) == nil)
    }

    @Test func aLibraryBackdropComesBeforeCuratedArtworkAndTheOriginalPoster() throws {
        let title = try movie(329_865, title: "Arrival", poster: "/images/arrival.jpg")
        let libraryData = try JSONSerialization.data(withJSONObject: StubChurn.library)
        let library = try JSONDecoder().decode([ChurnAPI.LibraryItem].self, from: libraryData)
        let feature = try #require(DiscoveryFeature.select(from: [title], library: library, hidden: []))
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: StubChurn())
        let ownedBackdrop = client.imageURL(itemId: "j1", kind: .backdrop, maxWidth: 1920)

        let artwork = feature.artwork(using: client, libraryBackdrop: ownedBackdrop)
        #expect(feature.libraryItem?.id == "j1")
        #expect(artwork.first == ownedBackdrop)
        #expect(artwork.last == client.resolve("/images/arrival.jpg"))
        let curated = try #require(artwork.dropFirst().first)
        #expect(curated.path == "/api/search/images/radarr")
        #expect(URLComponents(url: curated, resolvingAgainstBaseURL: false)?.queryItems?.first?.value ==
            "https://image.tmdb.org/t/p/w1280/8MUZz7oPXQftFTslZpRP3CVMOoq.jpg")
    }

    private func movie(_ id: Int, title: String, poster: String? = nil) throws -> SearchResult {
        var payload: [String: Any] = ["key": "movie:\(id)", "kind": "movie", "title": title, "tmdbId": id]
        if let poster { payload["imageUrl"] = poster }
        return try JSONDecoder().decode(SearchResult.self, from: JSONSerialization.data(withJSONObject: payload))
    }
}
