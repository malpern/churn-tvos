import Foundation
import Testing
@testable import ChurnAPI

@Suite struct LibraryBrowseTests {
    @Test func browsing() throws {
        let data = Data("""
        [
          {"id":"b","type":"Movie","name":"Béta","year":2004,"rating":9,"genres":["Family","Drama"],
           "addedBy":{"id":"me","name":"Sam"},"addedAt":"2026-11-22T00:46:36.389Z"},
          {"id":"a","type":"Movie","name":"Alpha","year":1998,"rating":10,"genres":["Drama"],
           "addedBy":{"id":"other","name":"Sam"},"addedAt":"2026-12-06T19:13:15Z"},
          {"id":"c","type":"Movie","name":"Classic"}
        ]
        """.utf8)
        let items = try JSONDecoder().decode([LibraryItem].self, from: data)
        var browse = LibraryBrowse()
        func ids() -> [String] { browse.results(in: items, userID: "me").map(\.id) }
        #expect(LibraryBrowse.genres(in: items) == ["Drama", "Family"])
        #expect(ids() == ["a", "b", "c"])
        browse.order = .year
        #expect(ids() == ["b", "a", "c"])
        browse.order = .rating
        #expect(ids() == ["a", "b", "c"])
        browse.order = .recent
        #expect(ids() == ["a", "b", "c"])
        browse.mine = true
        #expect(ids() == ["b"])
        #expect(browse.results(in: items, userID: nil).isEmpty)
        browse.genre = "Family"
        browse.query = " beta "
        #expect(ids() == ["b"])
        browse.genre = "Comedy"
        #expect(ids().isEmpty)
        browse = LibraryBrowse()
        browse.query = "Alpha"
        #expect(ids() == ["a"])
    }

    @Test func recentSortOrdersBothDateFormatsBeforeUnknownDates() throws {
        let items = try JSONDecoder().decode([LibraryItem].self, from: Data("""
        [
          {"id":"a","type":"Movie","name":"Alpha"},
          {"id":"b","type":"Movie","name":"Beta","addedAt":"unknown"},
          {"id":"c","type":"Movie","name":"Charlie","rating":9,"addedAt":"2026-12-06T19:13:15Z"},
          {"id":"d","type":"Movie","name":"Delta","rating":9,"addedAt":"2026-12-06T19:13:15.389Z"}
        ]
        """.utf8))
        var browse = LibraryBrowse()
        browse.order = .recent
        #expect(browse.results(in: items, userID: nil).map(\.id) == ["d", "c", "a", "b"])
        browse.order = .rating
        #expect(browse.results(in: items.reversed(), userID: nil).map(\.id) == ["c", "d", "a", "b"])
    }

    @Test func cachedSignInPreservesFiltersButChangingAccountsClearsThem() {
        var browse = LibraryBrowse()
        browse.query = "Movie"
        browse.accountChanged(from: nil)
        #expect(browse.query == "Movie")
        browse.accountChanged(from: "other")
        #expect(browse == LibraryBrowse())
    }

    @Test func aRefreshKeepsTheSelectedGenreAndClearingKeepsTheSort() {
        var browse = LibraryBrowse()
        browse.order = .rating
        browse.genre = "Drama"
        browse.mine = true
        browse.query = "Movie"
        #expect(LibraryBrowse.genres(in: [], including: browse.genre) == ["Drama"])
        browse.clearFilters()
        var expected = LibraryBrowse()
        expected.order = .rating
        #expect(browse == expected)
    }

    @Test func remainingTime() {
        func left(_ runtime: Int?, upNext: Bool = false) -> Int? {
            ContinueWatchingItem(id: "e", kind: .episode, title: "Series", episodeTitle: nil,
                                 seasonNumber: 1, episodeNumber: 4, seriesId: "s", positionTicks: 10_000_000,
                                 runtimeTicks: runtime, playedPercentage: 1, upNext: upNext, imageUrl: nil).minutesLeft
        }
        #expect(left(11_410_000_000) == 19)
        #expect(left(11_000_000) == 1)
        #expect(left(nil) == nil)
        #expect(left(10_000_000) == nil)
        #expect(left(11_410_000_000, upNext: true) == nil)
    }
}
