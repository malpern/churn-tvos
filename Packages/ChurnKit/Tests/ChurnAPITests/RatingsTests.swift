@testable import ChurnAPI
import Foundation
import Synchronization
import Testing

@Suite struct RatingsTests {
    private final class Transport: HTTPTransport {
        let requests = Mutex<[URLRequest]>([])
        let body: String
        init(_ body: String) { self.body = body }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.withLock { $0.append(request) }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func client(_ transport: Transport) -> ChurnClient {
        ChurnClient(baseURL: URL(string: "https://churn.test")!, token: "t", transport: transport)
    }

    @Test func aTitleNobodyHasRatedIsEmpty() throws {
        #expect(try JSONDecoder().decode(TitleRatings.self, from: Data(#"{"reviews":[],"sources":[]}"#.utf8)).isEmpty)
    }

    /// The apps hand these to the system to open, so only web pages count.
    @Test(arguments: ["javascript:alert(1)", "churn://title/1", "tel:123", "not a page", ""])
    func aReviewOpensOnlyWebPages(_ address: String) {
        let review = TitleRatings.Review(text: "Good", author: "A", publication: nil, url: address)
        #expect(review.link == nil)
        #expect(TitleRatings.Review(text: "Good", author: "A", publication: "B", url: "https://example.com/1").link != nil)
    }

    @Test func asksByKind() async throws {
        let transport = Transport(#"{"critics":{"score":79,"fresh":true},"split":"critics","reviews":[],"sources":[]}"#)
        let ratings = try await client(transport).ratings(.series, tmdbId: 7)
        #expect(ratings.critics?.score == 79)
        #expect(ratings.split == .critics)
        #expect(transport.requests.withLock { $0.first?.url?.path } == "/api/v1/ratings/show/7")
    }

    @Test func aStateFromANewerChurnOffersNothing() throws {
        #expect(try JSONDecoder().decode(FilmIdeas.self, from: Data(#"{"state":"dreaming","ideas":[]}"#.utf8)).state == .off)
    }

    @Test func readsNotesStillBeingWritten() async throws {
        let transport = Transport(#"""
            {"state":"writing","why":"A patient film.","notice":[{"heading":"The lamp","text":"Watch it."}],"cameFrom":[],"ledTo":[]}
            """#)
        let notes = try await client(transport).askForTitleNotes(tmdbId: 7)
        #expect(notes.state == .writing)
        #expect(notes.why == "A patient film.")
        #expect(notes.notice.map(\.heading) == ["The lamp"])
        #expect(notes.source == nil)
        let sent = try #require(transport.requests.withLock { $0.first })
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.path == "/api/v1/title-notes/7")
    }

    @Test func notesInAStateFromANewerChurnOfferNothing() throws {
        let answer = Data(#"{"state":"dreaming","notice":[],"cameFrom":[],"ledTo":[]}"#.utf8)
        #expect(try JSONDecoder().decode(TitleNotes.self, from: answer).state == .off)
    }

    /// An extra in a state this app doesn't know must not hide the others.
    @Test func anExtraInANewStateLeavesTheOthers() async throws {
        let transport = Transport(#"""
            {"connections":[
              {"id":"new","name":"New","adds":"A","detail":"D","note":"N","state":"pending","methods":["key"],"suggest":false},
              {"id":"mdblist","name":"MDBList","adds":"A","detail":"D","note":"N","state":"connected","methods":["key"],"suggest":false}]}
            """#)
        #expect(try await client(transport).connections().map(\.state) == [.off, .connected])
    }

    @Test func handsOverAKeyAndReadsWhatChanged() async throws {
        let transport = Transport(#"""
            {"connections":[{"id":"claude","name":"Claude","adds":"S","detail":"D","note":"N","state":"connected",
              "methods":["key","carrier-pigeon"],"suggest":false,"ai":{"enabled":false,"monthlyLimitCents":500,"spentCents":1.5}}]}
            """#)
        let list = try await client(transport).connect("claude", apiKey: "k")
        // Connected, but AI stays off until someone switches it on.
        #expect(list.first?.state == .connected)
        #expect(list.first?.isOn == false)
        let sent = try #require(transport.requests.withLock { $0.first })
        #expect(sent.httpMethod == "PUT")
        #expect(sent.url?.path == "/api/v1/settings/connections/claude")
        #expect(sent.httpBody.map { String(decoding: $0, as: UTF8.self) } == #"{"apiKey":"k"}"#)
    }
}
