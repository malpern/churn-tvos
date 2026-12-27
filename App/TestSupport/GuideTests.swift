import ChurnAPI
import Foundation
import Synchronization
import Testing
@testable import Churn

/// A guide being followed and asked for, against a demo Churn of each test's own.
@MainActor
@Suite struct GuideTests {
    private let client = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: DemoServer())

    @Test func pressingHasItWrittenAndFollowedToItsEnd() async {
        let request = GuideRequest(pressed: true, pause: {})
        await request.follow("film-noir", client: client)
        #expect(request.guide?.state == .ok)
        #expect(request.guide?.story?.titles.isEmpty == false)
        #expect(request.watched && !request.writing && !request.failed)
        #expect(request.pieces > 6)
    }

    /// A guide costs money, so opening its page any other way must not write one.
    @Test func onlyAPressHasOneWritten() async {
        let request = GuideRequest(pressed: false, pause: {})
        await request.follow("film-noir", client: client)
        #expect(request.guide?.state == .ready)
        #expect(!request.writing && !request.watched)
        request.press()
        await request.follow("film-noir", client: client)
        #expect(request.guide?.state == .ok)
    }

    @Test func comingBackToThePageAsksForNothingAgain() async {
        let asked = Mutex(0)
        let counting = Relay { request in
            if request.httpMethod == "POST" { asked.withLock { $0 += 1 } }
            return #"{"state":"unavailable","id":"film-noir","title":"Film noir"}"#
        }
        let request = GuideRequest(pressed: true, pause: {})
        let client = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: counting)
        await request.follow("film-noir", client: client)
        await request.follow("film-noir", client: client)
        #expect(asked.withLock { $0 } == 1)
        #expect(request.guide?.state == .unavailable)
    }

    @Test func aFinishedGuideIsThereWithoutFadingIn() async {
        let request = GuideRequest(pressed: false, pause: {})
        await request.follow("lighthouse-noir", client: client)
        #expect(request.guide?.state == .ok)
        #expect(!request.watched)
    }

    /// Losing touch keeps what was already read.
    @Test func aChurnThatStopsAnsweringSaysSo() async {
        let answers = Mutex(2)
        let fading = Relay { _ in
            guard answers.withLock({ $0 -= 1; return $0 >= 0 }) else { throw URLError(.cannotConnectToHost) }
            return #"{"state":"writing","id":"film-noir","title":"Film noir","story":{"id":"film-noir","title":"Film noir","blocks":[{"type":"text","text":"One."}],"titles":[],"mentioned":[]}}"#
        }
        let request = GuideRequest(pressed: true, pause: {})
        await request.follow("film-noir", client: ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: fading))
        #expect(request.failed)
        #expect(request.guide?.story != nil)
    }

    /// What is written moves from the ideas to the finished ones.
    @Test func browsingShowsWhatIsWrittenAndWhatIsNot() async throws {
        let before = try await client.guides()
        #expect(before.groups.map(\.title) == ["Genres", "Movements", "Countries", "Filmmaking"])
        #expect(before.ideas.contains { $0.id == "film-noir" && $0.state == .ready })
        let request = GuideRequest(pressed: true, pause: {})
        await request.follow("film-noir", client: client)
        let after = try await client.guides()
        #expect(!after.ideas.contains { $0.id == "film-noir" })
        #expect(after.groups.first?.subjects.first { $0.id == "film-noir" }?.state == .ok)
    }

    @Test func aSubjectNothingElseFitsIsStillAnAnswer() async throws {
        let answer = try await client.search("film noir")
        let matches = SearchMatches(query: "film noir", library: LibraryTitles(), response: answer)
        #expect(matches.guide?.title == "Film noir")
        #expect(matches.guide?.state == .ready)
        #expect(!matches.isEmpty)
    }

    private struct Relay: HTTPTransport {
        let answer: @Sendable (URLRequest) throws -> String
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            (Data(try answer(request).utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}
