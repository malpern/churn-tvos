import ChurnAPI
import Foundation
import Testing

private func decode<T: Decodable>(_ json: String, as _: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func library(_ items: [(String, Int?)]) throws -> [LibraryItem] {
    let rows = items.enumerated().map { i, item in
        #"{"id":"j\#(i)","name":"\#(item.0)","type":"Movie","year":\#(item.1.map(String.init) ?? "null")}"#
    }
    return try decode("[\(rows.joined(separator: ","))]")
}

private func results(_ items: [(String, Int?)]) throws -> [SearchResult] {
    let rows = items.enumerated().map { i, item in
        #"{"key":"r\#(i)","kind":"movie","service":"radarr","title":"\#(item.0)","year":\#(item.1.map(String.init) ?? "null"),"inLibrary":false}"#
    }
    return try decode("[\(rows.joined(separator: ","))]")
}

@Suite struct Searching {
    @Test func libraryFirstThenWhatIsNotInIt() throws {
        let lib = try library([("Amélie", 2001), ("Alien", 1979), ("Heat", 1995)])
        let found = try results([("Amelie", 2001), ("Alien", 1979), ("Aliens", 1986)])
        let matches = SearchMatches(query: "  ALI ", library: lib, results: found)
        #expect(matches.inLibrary.map(\.name) == ["Alien"])
        // Amélie and Alien are in the library, so only Aliens is left.
        #expect(matches.elsewhere.map(\.title) == ["Aliens"])
    }

    @Test func accentsAndCaseDoNotMatter() throws {
        let matches = SearchMatches(query: "ame", library: try library([("Amélie", 2001)]), results: [])
        #expect(matches.inLibrary.map(\.name) == ["Amélie"])
    }

    @Test func sameTitleAnotherYearIsNotTheLibraryOne() throws {
        let matches = SearchMatches(query: "dune", library: try library([("Dune", 2021)]),
                                    results: try results([("Dune", 1984)]))
        #expect(matches.elsewhere.map(\.year) == [1984])
    }

    @Test func emptyQueryMatchesNothingInTheLibrary() throws {
        let matches = SearchMatches(query: " ", library: try library([("Heat", 1995)]), results: [])
        #expect(matches.inLibrary.isEmpty)
    }

    @Test(arguments: ["a", " b ", String(repeating: "x", count: 121)])
    func tooShortOrLongNeverReachesTheServer(_ query: String) async throws {
        let fake = FakeTransport([])
        let response = try await ChurnClient(baseURL: URL(string: "https://churn.example.net")!, token: "t",
                                             transport: fake).search(query)
        #expect(response.results.isEmpty)
        #expect(fake.requests.isEmpty)
    }

    @Test func searchAsksChurnWithTheTrimmedQuery() async throws {
        let fake = FakeTransport([ok(#"{"query":"heat","searchedAt":"x","results":[],"services":[{"id":"radarr","state":"ok","count":0}]}"#)])
        let response = try await ChurnClient(baseURL: URL(string: "https://churn.example.net")!, token: "t",
                                             transport: fake).search(" heat ")
        let url = try #require(fake.requests.first?.url)
        #expect(url.absoluteString == "https://churn.example.net/api/v1/search?q=heat")
        #expect(response.services.first?.state == "ok")
    }
}

@Suite struct People {
    let base = URL(string: "https://churn.example.net")!
    func person(_ id: String, _ token: String = UUID().uuidString) -> PairedPerson {
        PairedPerson(userId: id, name: id.capitalized, token: token)
    }

    @Test func theOnlyPersonIsWatchingWithoutBeingChosen() {
        let home = Household(baseURL: base, people: [person("ann")])
        #expect(home.current?.userId == "ann")
    }

    @Test func withSeveralNobodyIsWatchingUntilChosen() {
        var home = Household(baseURL: base, people: [person("ann"), person("ben")])
        #expect(home.current == nil)
        home.choose("ben")
        #expect(home.current?.userId == "ben")
        home.choose("nobody")
        #expect(home.current?.userId == "ben")
    }

    @Test func pairingAgainReplacesTheOldTokenAndChoosesThem() {
        var home = Household(baseURL: base, people: [person("ann", "old"), person("ben")], currentId: "ben")
        home.add(person("ann", "new"))
        #expect(home.people.filter { $0.userId == "ann" }.map(\.token) == ["new"])
        #expect(home.current?.userId == "ann")
    }

    @Test func removingWhoIsWatchingAsksAgain() {
        var home = Household(baseURL: base, people: [person("ann"), person("ben"), person("cy")], currentId: "ann")
        home.remove("ann")
        #expect(home.people.map(\.userId) == ["ben", "cy"])
        #expect(home.current == nil)
    }

    @Test func anOldUnnamedPairingIsNamedFromTheSession() throws {
        var home = Household(baseURL: base, people: [PairedPerson(userId: "", name: "", token: "tok")])
        let user = try decode(#"{"id":"u1","name":"Ann","isAdmin":false}"#, as: AuthUser.self)
        home.identify(token: "tok", as: user)
        #expect(home.people == [PairedPerson(userId: "u1", name: "Ann", token: "tok")])
        #expect(home.current?.name == "Ann")
    }

    @Test func savesAndLoads() throws {
        let home = Household(baseURL: base, people: [person("ann"), person("ben")], currentId: "ben")
        let copy = try JSONDecoder().decode(Household.self, from: JSONEncoder().encode(home))
        #expect(copy == home)
    }
}
