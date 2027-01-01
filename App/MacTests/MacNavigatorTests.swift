import ChurnAPI
import Foundation
import Testing
@testable import Churn

@MainActor
@Suite struct MacNavigatorTests {
    private let movie = item(["id": "j1", "name": "Arrival", "type": "Movie"])
    private let show = item(["id": "j3", "name": "The Bear", "type": "Series"])

    private static func item(_ json: [String: Any]) -> ChurnAPI.LibraryItem {
        try! JSONDecoder().decode(ChurnAPI.LibraryItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func startsAtHomeWithNothingOpen() {
        let nav = MacNavigator()
        #expect(nav.current == .home)
        #expect(nav.paths.isEmpty)
    }

    @Test func shortcutsFollowTheSidebarOrder() {
        #expect(MacNavigator.Section.allCases.map(\.key) == ["1", "2", "3", "4", "5", "6"])
        #expect(MacNavigator.Section.allCases.first == .home)
    }

    @Test func showingFindPutsTheCursorThere() {
        let nav = MacNavigator()
        nav.show(.movies)
        #expect(nav.focusFind == 0)
        nav.show(.find)
        #expect(nav.current == .find)
        #expect(nav.focusFind == 1)
    }

    @Test func seeAllOpensTheGridEvenIfTheSidebarRemembersADetailPage() {
        let nav = MacNavigator()
        nav.show(.movies)
        nav.open(movie)
        nav.show(.home)
        nav.show(.movies)
        #expect(nav.paths[.movies] == [.title(movie)])
        nav.show(.home)
        nav.show(.movies, fromRoot: true)
        #expect(nav.current == .movies)
        #expect(nav.path(for: .movies).wrappedValue.isEmpty)
    }

    @Test func openingAddsToTheSectionShowing() {
        let nav = MacNavigator()
        nav.show(.movies)
        nav.open(movie)
        nav.open(movie)
        #expect(nav.paths[.movies] == [.title(movie)])
        nav.open(show)
        #expect(nav.paths[.movies] == [.title(movie), .title(show)])
        #expect(nav.paths[.home] == nil)
    }

    @Test func openingFromOnItsWayGoesHome() {
        let nav = MacNavigator()
        nav.show(.onItsWay)
        nav.open(movie)
        #expect(nav.current == .home)
        #expect(nav.paths[.home] == [.title(movie)])
    }

    /// A show nobody has chosen seasons of was a dead end: its tile did nothing.
    @Test func aShowOnItsWayOpensThePageItsSeasonsAreGotOn() throws {
        let json = #"{"kind":"series","arrId":7,"title":"Severance","tvdbId":371980,"available":false}"#
        let asked = try JSONDecoder().decode(RequestedItem.self, from: Data(json.utf8))
        let severance = Arrival(asked, at: .now)
        let page = try #require(Page.show(severance, in: [movie, show]))
        #expect(page == .show(ShowRoute(result: severance.result)))
        #expect(severance.result.tvdbId == 371_980)

        let nav = MacNavigator()
        nav.show(.onItsWay)
        nav.open(page)
        #expect(nav.current == .home)
        #expect(nav.paths[.home] == [page])
    }

    /// Its page would only say it couldn't be added.
    @Test func aDownloadNotMatchedToAShowYetOpensNothing() throws {
        let json = #"{"key":"b","kind":"series","title":"Some.Show.S01","arrId":9,"status":"downloading","progress":4}"#
        let download = try JSONDecoder().decode(Download.self, from: Data(json.utf8))
        #expect(Page.show(Arrival(download, at: .now), in: [movie, show]) == nil)
    }

    @Test func aShowPartlyInTheLibraryOpensTheLibrarysPage() throws {
        let owned = Self.item(["id": "j7", "name": "Severance", "type": "Series", "tvdbId": 371_980])
        let json = #"{"kind":"series","arrId":7,"title":"Severance","tvdbId":371980,"available":false}"#
        let arrival = Arrival(try JSONDecoder().decode(RequestedItem.self, from: Data(json.utf8)), at: .now)
        #expect(Page.show(arrival, in: [movie, owned]) == .title(owned))
    }

    @Test func eachSectionKeepsItsPages() {
        let nav = MacNavigator()
        nav.open(movie)
        nav.show(.shows)
        nav.open(show)
        nav.show(.home)
        #expect(nav.path(for: .home).wrappedValue == [.title(movie)])
        nav.popToTop()
        #expect(nav.paths[.home] == [])
        #expect(nav.paths[.shows] == [.title(show)])
    }

    @Test func goingToADestination() {
        let nav = MacNavigator()
        nav.go(.search("dune"))
        #expect(nav.current == .find)
        #expect(nav.query == "dune")
        nav.go(.onItsWay)
        #expect(nav.current == .onItsWay)
        nav.go(.page(show))
        #expect(nav.current == .home)
        #expect(nav.paths[.home] == [.title(show)])
    }
}
