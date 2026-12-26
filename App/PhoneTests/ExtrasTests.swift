import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// The optional accounts, against a demo Churn of each test's own.
@MainActor
@Suite struct ExtrasTests {
    private let client = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: DemoServer())

    @Test func aTitlePageMentionsOneExtraAtATimeUntilToldNotTo() async throws {
        let extras = Extras()
        await extras.load(client)
        #expect(extras.suggestion(for: .movie)?.id == "mdblist")
        try await extras.change { try await client.stopSuggesting("mdblist") }
        #expect(extras.suggestion(for: .movie)?.id == "claude")
        // Claude suggests movies only, so a show has nothing left to mention.
        #expect(extras.suggestion(for: .series) == nil)
    }

    @Test func connectingMakesPagesLookAgain() async throws {
        let extras = Extras()
        await extras.load(client)
        let before = extras.revision
        try await extras.change { try await client.connect("mdblist", apiKey: "k") }
        #expect(extras["mdblist"]?.isOn == true)
        #expect(extras.revision > before)
    }

    /// Trailers need no account, only a switch.
    @Test func trailersAreTurnedOffAndOnAgain() async throws {
        let extras = Extras()
        await extras.load(client)
        #expect(extras["trailers"]?.isSwitch == true)
        try await extras.change { try await client.disconnect("trailers") }
        #expect(extras["trailers"]?.isOn == false)
        try await extras.change { try await client.turnOn("trailers") }
        #expect(extras["trailers"]?.isOn == true)
    }

    @Test func aRefusedKeyChangesNothing() async throws {
        let extras = Extras()
        await extras.load(client)
        await #expect(throws: ChurnError.self) {
            try await extras.change { try await client.connect("claude", apiKey: "wrong") }
        }
        #expect(extras["claude"]?.state == .off)
    }

    /// The only extra that costs money stays off until someone switches it on.
    @Test func claudeIsOffAfterItsKeyIsAdded() async throws {
        let extras = Extras()
        try await extras.change { try await client.connect("claude", apiKey: "k") }
        #expect(extras["claude"]?.state == .connected)
        #expect(extras["claude"]?.isOn == false)
        try await extras.change { try await client.setAI(enabled: true, monthlyLimitCents: 1000) }
        #expect(extras["claude"]?.isOn == true)
        #expect(extras["claude"]?.ai?.monthlyLimitCents == 1000)
    }

    @Test func limitsKeepOneSetElsewhere() {
        #expect(ExtraPage.limits(including: 750) == [200, 500, 750, 1000, 2000, 5000])
        #expect(ExtraPage.limits(including: 500) == [200, 500, 1000, 2000, 5000])
    }

    @Test func claudeIsAskedOnlyWhenSomeoneAsks() async {
        let request = FilmIdeasRequest()
        await request.load(tmdbId: 1, client: client)
        #expect(request.isOffered)
        #expect(request.answer?.ideas.isEmpty == true)
        await request.ask(tmdbId: 1, client: client)
        #expect(request.answer?.ideas.isEmpty == false)
        #expect(request.problem == nil)
    }

    /// Answers about the first title only when told to, as a slow server would.
    private final class SlowFirst: HTTPTransport {
        private let (gate, open) = AsyncStream<Void>.makeStream()
        private let (reached, reach) = AsyncStream<Void>.makeStream()
        private let demo = DemoServer()
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if request.url?.lastPathComponent == "1" {
                reach.yield()
                for await _ in gate { break }
            }
            return try await demo.send(request)
        }
        func waitUntilAsked() async { for await _ in reached { break } }
        func answer() { open.yield() }
    }

    @Test func aSlowAnswerNeverLandsOnTheNextMovie() async {
        let slow = SlowFirst()
        let client = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: slow)
        let request = FilmIdeasRequest()
        let first = Task { await request.ask(tmdbId: 1, client: client) }
        await slow.waitUntilAsked()
        #expect(request.asking)
        await request.load(tmdbId: 2, client: client)
        #expect(!request.asking)
        slow.answer()
        await first.value
        // The second movie can still be asked about, and shows nothing of the first's.
        #expect(request.isOffered)
        #expect(request.answer?.ideas.isEmpty == true)
    }

    @Test func criticsOfTheLastTitleLeaveAtOnce() async {
        let slow = SlowFirst()
        let client = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: slow)
        let request = RatingsRequest()
        await request.load(.movie, tmdbId: 2, client: client)
        #expect(request.ratings != nil)
        let next = Task { await request.load(.movie, tmdbId: 1, client: client) }
        await slow.waitUntilAsked()
        #expect(request.ratings == nil)
        slow.answer()
        await next.value
        #expect(request.ratings != nil)
    }
}

/// The introduction to a movie, against a demo Churn of each test's own.
@MainActor
@Suite struct TitleNotesTests {
    private let client = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: DemoServer())

    @Test func isWrittenOnlyWhenAskedAndFollowedToItsEnd() async throws {
        let request = TitleNotesRequest(pause: {})
        await request.follow(tmdbId: 1, client: client)
        #expect(request.isOffered && request.canAsk && !request.writing)
        #expect(request.notes?.why == nil)
        await request.ask(tmdbId: 1, client: client)
        #expect(request.notes?.state == .ok)
        #expect(request.notes?.notice.count == 3)
        #expect(request.watched && !request.canAsk && !request.writing)
        // Whoever opens the page next has it at once, without it fading in.
        let next = TitleNotesRequest(pause: {})
        await next.follow(tmdbId: 1, client: client)
        #expect(next.notes?.state == .ok)
        #expect(!next.watched)
    }

    @Test func joinsNotesSomeoneElseAskedFor() async throws {
        _ = try await client.askForTitleNotes(tmdbId: 1)
        let request = TitleNotesRequest(pause: {})
        await request.follow(tmdbId: 1, client: client)
        #expect(request.notes?.state == .ok)
        #expect(request.watched)
    }

    @Test func neverShowsOneFilmsNotesOnAnother() async throws {
        let request = TitleNotesRequest(pause: {})
        await request.follow(tmdbId: 1, client: client)
        await request.ask(tmdbId: 1, client: client)
        await request.follow(tmdbId: 2, client: client)
        #expect(request.notes?.why == nil)
        #expect(request.canAsk && !request.watched)
    }

    @Test func aChurnThatStopsAnsweringSaysSoAndCanBeAskedAgain() async throws {
        let request = TitleNotesRequest(pause: {})
        let gone = ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: Unreachable())
        await request.follow(tmdbId: 1, client: gone)
        // An older or unreachable Churn: nothing is offered.
        #expect(!request.isOffered)
        await request.ask(tmdbId: 1, client: gone)
        #expect(request.notes?.state == .unavailable)
        #expect(request.canAsk && request.problem != nil)
    }

    @Test func thePlayerOffersOnlyWhatIsThereOrCanBeAskedFor() async throws {
        let request = TitleNotesRequest(pause: {})
        #expect(!request.isWorthOffering)
        await request.follow(tmdbId: 1, client: client)
        #expect(request.isWorthOffering)
        await request.ask(tmdbId: 1, client: client)
        #expect(request.isWorthOffering && request.notes?.notice.isEmpty == false)
        for state in ["off", "unsourced", "limit", "refused"] {
            let request = TitleNotesRequest(pause: {})
            await request.follow(tmdbId: 1, client: ChurnClient(baseURL: Demo.baseURL, token: "demo-token", transport: Answering(state: state)))
            #expect(!request.isWorthOffering, "\(state)")
        }
    }

    private struct Answering: HTTPTransport {
        let state: String
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            (Data(#"{"state":"\#(state)","notice":[],"cameFrom":[],"ledTo":[]}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private struct Unreachable: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.cannotConnectToHost) }
    }
}
