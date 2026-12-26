import ChurnAPI
import Foundation
import Testing

/// The server's search-help.test.ts has the same examples; keep them the same.
@Suite struct TitleMatchTests {
    private func rank(_ query: String, _ title: String) -> Int? {
        TitleMatch.rank(TitleMatch.words(query), in: TitleMatch.words(title))
    }
    private func slips(_ query: String, _ title: String) -> Int? {
        TitleMatch.slips(TitleMatch.words(query), from: TitleMatch.words(title))
    }

    @Test(arguments: [
        ("spiderman", "Spider-Man: Homecoming"), ("spider man", "Spider-Man"), ("walle", "WALL·E"), ("wall-e", "WALL·E"),
        ("schindlers list", "Schindler’s List"), ("rocky 2", "Rocky II"), ("rocky two", "Rocky II"), ("rocky ii", "Rocky II"),
        ("rocky 5", "Rocky V"), ("oceans 11", "Ocean's Eleven"), ("godfather", "The Godfather"),
        ("the lord of rings", "The Lord of the Rings"), ("fast & furious", "Fast and Furious"),
        ("lord of teh rings", "The Lord of the Rings"), ("samurai seven", "Seven Samurai"), ("amelie", "Amélie"),
        ("seven", "Se7en"), ("the", "The The"), ("M", "M"), ("ali", "Alien"), ("七人", "七人の侍"),
        // Half typed, a number is still a word.
        ("thr", "Three Billboards Outside Ebbing, Missouri"),
        ("te", "Ten Things I Hate About You"),
        ("ten", "Tenet"),
        ("sev", "Seven"),
        ("on", "One Flew Over the Cuckoo's Nest"),
        ("ocean's ele", "Ocean's Eleven"),
        ("rocky i", "Rocky II"),
        ("twelve monk", "12 Monkeys"),
        ("3 bill", "Three Billboards"),
    ])
    func finds(_ query: String, _ title: String) { #expect(rank(query, title) != nil) }

    @Test(arguments: [("heat", "The Atom"), ("paddington 3", "Paddington 2"), ("", "Heat"), ("the god", "Go, Dog. Go!"), ("one", "1917"), ("rocky 2", "Rocky III")])
    func doesNotFind(_ query: String, _ title: String) { #expect(rank(query, title) == nil) }

    @Test func theTitleItselfIsFirst() {
        #expect([rank("it", "It"), rank("it", "It Follows"), rank("follows", "It Follows")] == [0, 1, 2])
    }

    @Test(arguments: [
        ("padington", "Paddington 2", 1), ("incepton", "Inception", 1), ("shawshenk", "The Shawshank Redemption", 1),
        ("brakeing bad", "Breaking Bad", 2), ("dunkrik", "Dunkirk", 1), ("brave hart", "Braveheart", 1),
    ])
    func isClose(_ query: String, _ title: String, _ expected: Int) { #expect(slips(query, title) == expected) }

    @Test(arguments: [("dun", "Dan"), ("heat", "Meat"), ("incepton", "Interception Point"), ("my home movies", "Home Alone")])
    func isNotClose(_ query: String, _ title: String) { #expect(slips(query, title) == nil) }
}

@Suite struct SearchHelpTests {
    private func library(_ names: String...) throws -> LibraryTitles {
        let items = names.enumerated().map { ["id": "\($0.offset)", "name": $0.element, "type": "Movie"] }
        return LibraryTitles(try JSONDecoder().decode([LibraryItem].self, from: JSONSerialization.data(withJSONObject: items)))
    }
    private func answer(_ extra: [String: Any]) throws -> SearchResponse {
        let body: [String: Any] = ["query": "q", "results": [] as [Any], "services": [] as [Any]]
        return try JSONDecoder().decode(SearchResponse.self, from: JSONSerialization.data(withJSONObject: body.merging(extra) { $1 }))
    }

    @Test func aTypoShowsTheLibrarysOwnTitleInsteadOfAsking() throws {
        let titles = try library("Paddington 2", "Paddington", "Heat")
        let found = SearchMatches(query: "padington", library: titles, response: try answer(["didYouMean": "Paddington"]))
        #expect(found.inLibrary.isEmpty)
        #expect(found.closest.map(\.name) == ["Paddington 2", "Paddington"])
        #expect(found.didYouMean == nil)
    }

    @Test func aTypoForSomethingElseAsks() throws {
        let found = SearchMatches(query: "incepton", library: try library("Heat"), response: try answer(["didYouMean": "Inception"]))
        #expect(found.didYouMean == "Inception")
        #expect(found.closest.isEmpty && !found.isEmpty)
        // It is offered once, in words that say why.
        #expect(found.suggestions.isEmpty)
    }

    /// Until Churn answers, a real title could look like a slip.
    @Test func nothingIsCalledCloseBeforeChurnAnswers() throws {
        #expect(SearchMatches(query: "padington", library: try library("Paddington"), response: nil).isEmpty)
    }

    @Test func anOlderChurnStillWorks() throws {
        let found = SearchMatches(query: "padington", library: try library("Paddington"), response: try answer([:]))
        #expect(found.closest.map(\.name) == ["Paddington"])
        #expect(found.people.isEmpty && !found.peopleFirst)
    }

    @Test func suggestionsAreTheLibrarysThenWellKnownOnesOnceEach() throws {
        let found = SearchMatches(query: "padd", library: try library("Paddington 2"),
                                  response: try answer(["completions": ["Paddington", "Paddington 2", "Padd"]]))
        #expect(found.suggestions == ["Paddington 2", "Paddington"])
    }

    @Test func theBestFitInTheLibraryIsFirst() throws {
        let found = SearchMatches(query: "it", library: try library("Of Its Time", "It Follows", "It"), response: nil)
        #expect(found.inLibrary.map(\.name) == ["It", "It Follows", "Of Its Time"])
    }

    @Test func someoneIsFirstWhenTheirNameWasTyped() throws {
        let found = SearchMatches(query: "miyazaki", library: try library("Heat"), response: try answer([
            "people": [["id": "tmdb-608", "name": "Hayao Miyazaki"]], "peopleFirst": true,
        ]))
        #expect(found.peopleFirst)
        #expect(found.people.map(\.id) == ["tmdb-608"])
    }
}
