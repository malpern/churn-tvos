@testable import ChurnAPI
import Foundation
import Testing

@Suite struct StoriesTests {
    private func story() throws -> Story {
        try JSONDecoder().decode(Story.self, from: Data(#"""
            {"id":"s","title":"Lamps","source":{"name":"Gazette","date":"2026-12-05"},"libraryState":"ok",
             "blocks":[
               {"type":"heading","text":"One"},
               {"type":"text","text":"Words"},
               {"type":"image","imageUrl":"/a","caption":"A lamp"},
               {"type":"video","somethingNew":1},
               {"type":"titles","titles":["movie:33"]}],
             "titles":[{"key":"movie:33","kind":"movie","title":"The Lamp","tmdbId":33,"inLibrary":false}],
             "mentioned":["movie:33","movie:404"]}
            """#.utf8))
    }

    @Test func readsEachBlockAndSkipsOnesItDoesNotKnow() throws {
        #expect(try story().blocks == [
            .heading("One"), .text("Words"), .image(path: "/a", caption: "A lamp", credit: nil), .unknown, .titles(["movie:33"]),
        ])
    }

    /// A missing or changed field costs that block, not the story around it.
    @Test(arguments: [
        #"{"type":"image"}"#, #"{"type":"heading","text":5}"#, #"{"type":"titles","titles":"movie:33"}"#, #"{}"#, #""words""#,
    ])
    func skipsABlockItCannotRead(_ block: String) throws {
        let story = try JSONDecoder().decode(Story.self, from: Data(#"""
            {"id":"s","title":"Lamps","titles":[],"mentioned":[],
             "blocks":[{"type":"text","text":"Before"},\#(block),{"type":"text","text":"After"}]}
            """#.utf8))
        #expect(story.blocks == [.text("Before"), .unknown, .text("After")])
    }

    @Test func leavesOutTitlesTheServerDidNotSend() throws {
        let story = try story()
        #expect(story.titles(for: story.mentioned).map(\.title) == ["The Lamp"])
    }

    @Test func linksOnlyWhereTheyLeadSomewhere() throws {
        let story = try story()
        let text = story.styled("**See** [Lamp](movie:33), [Lost](movie:404), [web](https://example.com/), [bad](javascript:x)")
        #expect(String(text.characters) == "See Lamp, Lost, web, bad")
        #expect(text.runs.compactMap(\.link?.absoluteString) == ["movie:33", "https://example.com/"])
        #expect(text.runs.first?.inlinePresentationIntent == .stronglyEmphasized)
        #expect(story.title(at: try #require(URL(string: "movie:33")))?.title == "The Lamp")
        #expect(story.title(at: try #require(URL(string: "https://example.com/"))) == nil)
    }

    /// An older app drops a link it doesn't know, and an older server sends none.
    @Test func aNameLinksToAStoryTheServerSent() throws {
        let story = try JSONDecoder().decode(Story.self, from: Data(#"""
            {"id":"s","title":"Lamps","titles":[],"mentioned":[],"blocks":[],"stories":[{"id":"ada","title":"Ada"}]}
            """#.utf8))
        let text = story.styled("[Ada](story:ada) and [Bo](story:bo)")
        #expect(text.runs.compactMap(\.link?.absoluteString) == ["story:ada"])
        #expect(story.summary(at: try #require(URL(string: "story:ada")))?.title == "Ada")
        #expect(story.summary(at: try #require(URL(string: "movie:33"))) == nil)
    }

    /// Only films it recommends count, and a server that can't say says nothing.
    @Test(arguments: [("ok", true, 2), ("ok", false, nil), ("unavailable", true, nil)] as [(String, Bool, Int?)])
    func countsTheFilmsThatAreHere(_ state: String, _ available: Bool, _ here: Int?) throws {
        let titles = (1...4).map {
            #"{"key":"movie:\#($0)","kind":"movie","title":"T","tmdbId":\#($0),"inLibrary":true,"available":\#(available && $0 != 3)}"#
        }.joined(separator: ",")
        let story = try JSONDecoder().decode(Story.self, from: Data(#"""
            {"id":"s","title":"Lamps","titles":[\#(titles)],"mentioned":["movie:4"],"libraryState":"\#(state)",
             "blocks":[{"type":"titles","titles":["movie:1","movie:2"]},{"type":"titles","titles":["movie:2","movie:3"]}]}
            """#.utf8))
        #expect(story.onHand?.here == here)
        #expect(story.onHand?.of == here.map { _ in 3 })
    }

    @Test func splitsParagraphsOnBlankLines() {
        #expect(Story.paragraphs("One\nstill one\n\n \nTwo\n") == ["One\nstill one", "Two"])
    }

    /// Films arriving between blocks must not rename the ones already read:
    /// on a TV the one in focus would lose it.
    @Test func partsKeepTheirNamesWhenFilmsArrive() throws {
        func names(_ blocks: String) throws -> [String] {
            let story = #"{"id":"g","title":"G","titles":[],"mentioned":[],"blocks":[\#(blocks)]}"#
            return try JSONDecoder().decode(Story.self, from: Data(story.utf8)).parts.map(\.id)
        }
        let a = #"{"type":"heading","text":"A"},{"type":"text","text":"One"}"#
        let b = #"{"type":"heading","text":"B"},{"type":"text","text":"Two"}"#
        let films = #"{"type":"titles","titles":["movie:1"]}"#
        let before = try names("\(a),\(b)")
        let after = try names("\(a),\(films),\(b),\(films)")
        #expect(after.filter(before.contains) == before)
        #expect(Set(after).count == after.count)
    }

    @Test func aGuideThatComesWithChurnGoesByItsFilms() throws {
        let some = Data(#"{"guides":[{"id":"heist-films","title":"Heist films","films":[{"title":"Heat","imageUrl":"/a"}]}],"ideas":[],"groups":[]}"#.utf8)
        let catalogue = try JSONDecoder().decode(GuideCatalogue.self, from: some)
        #expect(catalogue.guides.first?.films?.map(\.title) == ["Heat"])
        #expect(!catalogue.isEmpty)
    }

    @Test func aSubjectHasRowsOfFilmsAndSomewhereToGoNext() throws {
        func title(_ id: Int) -> String { #"{"key":"movie:\#(id)","kind":"movie","title":"T\#(id)","tmdbId":\#(id)}"# }
        let some = Data(#"""
            {"films":{"id":"cult-films","title":"Cult films","subtitle":"Midnight regulars.","imageUrl":"/a","mentioned":[],
              "titles":[\#(title(1)),\#(title(2)),\#(title(3))],
              "blocks":[{"type":"heading","text":"Start Here"},{"type":"titles","titles":["movie:2","movie:1"]},
                        {"type":"heading","text":"Stranger Still"},{"type":"titles","titles":["movie:3"]}]},
             "related":[{"state":"ready","id":"giallo","title":"Giallo","imageUrl":"/b"}]}
            """#.utf8)
        let page = try JSONDecoder().decode(GuideFilms.self, from: some)
        let rows = try #require(page.films?.rows)
        #expect(rows.map(\.title) == ["Start Here", "Stranger Still"])
        #expect(rows.map { $0.films.map(\.title) } == [["T2", "T1"], ["T3"]])
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(page.related.first?.imageUrl == "/b")
        #expect(try JSONDecoder().decode(GuideFilms.self, from: Data(#"{"related":[]}"#.utf8)).films == nil)
    }

    @Test func aMovieLeadsToGuidesAndStories() throws {
        let some = Data(#"{"guides":[{"id":"heist-films","title":"Heist films"}],"stories":[{"id":"ada","title":"Ada"}]}"#.utf8)
        let reading = try JSONDecoder().decode(MovieReading.self, from: some)
        #expect(reading.guides.map(\.id) == ["heist-films"])
        #expect(reading.stories.map(\.id) == ["ada"])
    }

    @Test func anOlderChurnListsOnlyItsFinishedGuides() throws {
        let old = Data(#"{"guides":[{"id":"film-noir","title":"Film noir"}]}"#.utf8)
        let catalogue = try JSONDecoder().decode(GuideCatalogue.self, from: old)
        #expect(catalogue.guides.map(\.id) == ["film-noir"])
        #expect(catalogue.ideas.isEmpty && catalogue.groups.isEmpty && !catalogue.isEmpty)
        #expect(try JSONDecoder().decode(GuideCatalogue.self, from: Data(#"{"guides":[]}"#.utf8)).isEmpty)
    }

    @Test func aGuideInAStateFromANewerChurnAsksForNothing() throws {
        let offer = Data(#"{"state":"dreaming","id":"film-noir","title":"Film noir"}"#.utf8)
        #expect(try JSONDecoder().decode(GuideOffer.self, from: offer).state == .ok)
        #expect(try JSONDecoder().decode(Guide.self, from: offer).state == .off)
    }
}
