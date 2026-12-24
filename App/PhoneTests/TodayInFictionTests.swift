import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// When Today in Fiction opens a title directly, and where Downloads opens.
@Suite struct TodayInFictionTests {
    private func event(_ id: String = "e1") throws -> FictionEvent {
        try JSONDecoder().decode(FictionEvent.self, from: Data(#"""
            {"id":"\#(id)","month":12,"day":24,"kind":"movie","title":"Example","sourceYear":2015,
             "sourceURL":"https://thisdayinfiction.com/","blurb":"Why today."}
            """#.utf8))
    }

    private func result(_ kind: String, inLibrary: Bool = false) throws -> SearchResult {
        try JSONDecoder().decode(SearchResult.self, from: Data(#"""
            {"key":"\#(kind):1","kind":"\#(kind)","title":"Example","year":2015,"genres":[],
             "inLibrary":\#(inLibrary),"available":false}
            """#.utf8))
    }

    @Test func aLoneMovieOpensDirectlyWithItsEvent() throws {
        let only = FictionDestination(only: [try event()], result: try result("movie"), item: nil, hidden: [])
        #expect(only?.event.blurb == "Why today.")
    }

    @Test func severalEventsKeepTheCalendar() throws {
        let events = [try event("e1"), try event("e2")]
        #expect(FictionDestination(only: events, result: try result("movie"), item: nil, hidden: []) == nil)
    }

    @Test func aTitleMarkedNotInterestedDoesNotOpen() throws {
        let movie = try result("movie")
        #expect(FictionDestination(only: [try event()], result: movie, item: nil, hidden: [movie.key]) == nil)
    }

    /// Opening a show's page adds it to Churn, which should be someone's choice.
    @Test func aShowOpensDirectlyOnlyWhenChurnHasIt() throws {
        #expect(FictionDestination(only: [try event()], result: try result("series"), item: nil, hidden: []) == nil)
        #expect(FictionDestination(only: [try event()], result: try result("series", inLibrary: true),
                                   item: nil, hidden: []) != nil)
    }

    #if os(iOS)
    @Test(arguments: [
        // Saved titles, nothing on its way: what's here.
        (DownloadSection.onItsWay, true, false, true, DownloadSection.onDevice),
        // No connection: what plays without one.
        (.onItsWay, false, false, false, .onDevice),
        // Both have something: where they left it.
        (.onItsWay, false, false, true, .onItsWay),
        (.onDevice, false, false, true, .onDevice),
        // Nothing saved here, something on its way.
        (.onDevice, false, true, true, .onItsWay),
        // Nothing anywhere: where they left it.
        (.onItsWay, true, true, true, .onItsWay),
    ])
    func downloadsOpensOnASectionWithSomethingInIt(from: DownloadSection, queueIsEmpty: Bool, deviceIsEmpty: Bool,
                                                   reachable: Bool, expected: DownloadSection) {
        #expect(from.opening(queueIsEmpty: queueIsEmpty, deviceIsEmpty: deviceIsEmpty, reachable: reachable) == expected)
    }
    #endif
}
