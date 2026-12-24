import ChurnAPI
import Foundation
import Testing
@testable import Churn

@Suite struct BrowseCollectionsTests {
    @Test func genresMergeAcrossFeedsWithoutRepeatingTitles() throws {
        let first = try title("Arrival", year: 2016, genres: ["Science Fiction", "Drama", " drama ", " "])
        let second = try title("Dune", year: 2021, genres: ["science fiction", "Adventure"])
        let genres = BrowseGenre.from([first, first, second])

        #expect(genres.map(\.name) == ["Adventure", "Drama", "Science Fiction"])
        #expect(genres.last?.results.map(\.title) == ["Arrival", "Dune"])
        #expect(genres[1].results.map(\.title) == ["Arrival"])
    }

    @Test func aShowWithTheSameNameOrAMovieRemakeDoesNotReplaceTheCuratedPick() throws {
        let remake = try title("The Thing", year: 2011)
        let series = try title("The Thing", year: 1982, kind: .series)
        let original = try title("THE THING", year: 1982)

        #expect(CuratedTitle("The Thing", 1982).match([remake, series, original], kind: .movie) == original)
        #expect(CuratedTitle("The Thing", 1982).match([remake, series], kind: .movie) == nil)
    }

    @Test func failedLookupsKeepTheOtherPicksInEditorialOrder() async throws {
        let arrival = try title("Arrival", year: 2016)
        let dune = try title("Dune", year: 2021)
        let shelf = CuratedShelf(title: "Science Fiction", kind: .movie, picks: [
            .init("Arrival", 2016), .init("Unknown", 2020), .init("Dune", 2021),
        ])

        let browse = try await CuratedBrowse.load([shelf]) { query in
            let result: SearchResult
            switch query {
            case "Arrival": result = arrival
            case "Dune": result = dune
            default: throw URLError(.timedOut)
            }
            return SearchResponse(query: query, results: [result], services: [])
        }

        #expect(browse.incomplete)
        #expect(browse.shelves.first?.results == [arrival, dune])
    }

    @Test(arguments: ["radarr", "sonarr", "neither"])
    func onlyAnUnreachableRelevantServiceMakesAnUnmatchedMovieRetryable(_ unreachable: String) async throws {
        let payload = Data("""
            {"query":"The Thing","results":[],
             "services":[{"id":"radarr","state":"\(unreachable == "radarr" ? "unreachable" : "ok")"},
                         {"id":"sonarr","state":"\(unreachable == "sonarr" ? "unreachable" : "ok")"}]}
            """.utf8)
        let response = try JSONDecoder().decode(SearchResponse.self, from: payload)
        let shelf = CuratedShelf(title: "Science Fiction", kind: .movie, picks: [.init("The Thing", 1982)])

        let browse = try await CuratedBrowse.load([shelf]) { _ in response }

        #expect(browse.shelves.isEmpty)
        #expect(browse.incomplete == (unreachable == "radarr"))
    }

    @Test func bestPictureCoversEveryCeremonyFrom1978Through2026() {
        let periods = [BestPicturePeriod.recent] + BestPicturePeriod.earlier
        let years = periods.flatMap { Array($0.years.reversed()) }
        let picks = periods.flatMap(\.picks)

        #expect(years == Array((1978...2026).reversed()))
        #expect(periods.allSatisfy { $0.years.count == $0.picks.count })
        #expect(Set(picks.map(\.name)).count == 49)
        #expect(picks.first == CuratedTitle("One Battle After Another", 2025))
        #expect(picks.last == CuratedTitle("Annie Hall", 1977))
        #expect(periods.first { $0.years.contains(2010) }?.picks.last == CuratedTitle("The Hurt Locker", 2008))
    }

    #if DEBUG
    @Test(arguments: [BrowseSection.bestPicture, .cultClassics, .series])
    func eachCuratedPageHasRealArtworkInTheDemo(section: BrowseSection) async throws {
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: DemoServer(artwork: true))
        let browse = try await CuratedBrowse.load(section.curatedShelves, search: client.search)
        let results = browse.shelves.flatMap(\.results)

        #expect(!results.isEmpty)
        #expect(results.allSatisfy { $0.imageUrl?.hasPrefix("https://") == true })
        #expect(results.allSatisfy { $0.kind == (section == .series ? .series : .movie) })
    }
    @Test func anEarlierBestPicturePageHasRealArtworkInTheDemo() async throws {
        let client = ChurnClient(baseURL: StubChurn.baseURL, transport: DemoServer(artwork: true))
        let period = try #require(BestPicturePeriod.earlier.last)
        let browse = try await CuratedBrowse.load([period.shelf], search: client.search)
        let result = try #require(browse.shelves.first?.results.first)
        #expect(result.title == "Annie Hall")
        #expect(result.imageUrl?.hasPrefix("https://image.tmdb.org/") == true)
    }
    #endif

    private func title(_ name: String, year: Int, kind: SearchResult.Kind = .movie,
                       genres: [String] = []) throws -> SearchResult {
        let data = try JSONSerialization.data(withJSONObject: [
            "key": "\(kind.rawValue):\(name):\(year)", "title": name,
            "year": year, "kind": kind.rawValue, "genres": genres,
        ])
        return try JSONDecoder().decode(SearchResult.self, from: data)
    }
}
