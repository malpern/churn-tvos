@testable import ChurnAPI
import Foundation
import Testing

@Suite struct FictionCalendarTests {
    @Test(arguments: ["disabled", "pending", "ready", "stale", "unavailable"])
    func decodesCalendarStatus(_ status: String) throws {
        let data = Data(#"{"status":"\#(status)"}"#.utf8)
        let calendar = try JSONDecoder().decode(FictionCalendar.self, from: data)
        #expect(calendar.status.rawValue == status)
    }

    @Test func decodesTheSnapshotAndMatchesAnUnmappedSeriesByTitleAndYear() throws {
        let calendar = try decode(FictionCalendar.self, #"""
            {"status":"stale","date":"2026-12-25","snapshot":{"date":"2026-12-24",
              "fetchedAt":"2026-12-24T08:01:00.000Z","events":[
                {"id":"unmapped","month":12,"day":24,"kind":"series","title":"Example","sourceYear":2015,
                 "sourceURL":"https://thisdayinfiction.com/event/test/",
                 "posterUrl":"/api/search/images/sonarr?url=example","blurb":"The day one world changes."}
              ]}}
            """#)
        let snapshot = try #require(calendar.snapshot)
        let event = try #require(snapshot.events.first)
        let result = try result(key: "show", kind: "series", title: "Example", year: 2015)
        #expect(calendar.status == .stale)
        #expect(calendar.date == "2026-12-25")
        #expect(snapshot.date == "2026-12-24")
        #expect(event.tvdbId == nil)
        #expect(event.posterUrl == "/api/search/images/sonarr?url=example")
        #expect(event.blurb == "The day one world changes.")
        #expect(event.match(in: [result]) == result)
    }

    @Test func moviesRequireOneExactMatchForTheSameReleaseYear() throws {
        let event = try decode(FictionEvent.self, #"""
            {"id":"event","month":12,"day":24,"kind":"movie","title":"Movie Name","sourceYear":1988,
             "sourceURL":"https://thisdayinfiction.com/event/test/"}
            """#)
        let original = try result(key: "original", kind: "movie", title: "Movie Name", year: 1988)
        let remake = try result(key: "remake", kind: "movie", title: "Movie Name", year: 2015)
        let tie = try result(key: "tie", kind: "movie", title: "Movie Name", year: 1988)
        #expect(event.match(in: [remake]) == nil)
        #expect(event.match(in: [remake, original]) == original)
        #expect(event.match(in: [tie, original]) == nil)
    }

    @Test func serverSeriesMappingWinsWhenTheSourceListsTheEpisodeYear() throws {
        let event = try decode(FictionEvent.self, #"""
            {"id":"event","month":2,"day":13,"kind":"series","title":"Example","sourceYear":2010,
             "sourceURL":"https://thisdayinfiction.com/event/test/","tvdbId":42,"note":"Season 2, Episode 16"}
            """#)
        let show = try result(key: "show", kind: "series", title: "Example", year: 2009, tvdbId: 42)
        let unrelated = try result(key: "other", kind: "series", title: "Example", year: 2010, tvdbId: 88)
        #expect(event.match(in: [unrelated, show]) == show)
        #expect(event.match(in: [unrelated]) == nil)
        #expect(event.note == "Season 2, Episode 16")
    }

    private func result(key: String, kind: String, title: String, year: Int, tvdbId: Int? = nil) throws -> SearchResult {
        var json: [String: Any] = ["key": key, "kind": kind, "title": title, "year": year]
        if let tvdbId { json["tvdbId"] = tvdbId }
        return try JSONDecoder().decode(SearchResult.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
