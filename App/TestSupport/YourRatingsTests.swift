import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
@testable import Churn

/// This person's ratings and the one question, the same in every app.
@MainActor @Suite struct YourRatingsTests {
    private let churn = StubChurn()
    private let ratings = YourRatings(pause: .zero)
    private var client: ChurnClient { ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn) }

    private func library() async throws -> [ChurnAPI.LibraryItem] { try await client.library().items }
    private func list(_ entries: [String: Any]...) -> [String: Any] { ["ratings": entries] }
    private func arrival(_ verdict: String? = nil) -> [String: Any] {
        var entry: [String: Any] = ["kind": "movie", "tmdbId": 329_865]
        entry["verdict"] = verdict
        return entry
    }

    @Test func anOlderChurnShowsNoThumbs() async throws {
        let film = try #require(try await library().first)
        await ratings.load(client)
        #expect(!ratings.canRate(film))
        churn.answer("GET your-ratings", list())
        await ratings.load(client)
        #expect(ratings.canRate(film))
    }

    @Test func aTitleChurnCannotIdentifyHasNoThumbs() async throws {
        churn.answer("GET your-ratings", list())
        await ratings.load(client)
        let show = try #require(try await library().last)
        #expect(show.tmdbId == nil && !ratings.canRate(show))
    }

    @Test func aThumbShowsAtOnceAndGoesBackIfItCannotBeSaved() async throws {
        churn.answer("GET your-ratings", list(arrival("liked")))
        await ratings.load(client)
        let film = try #require(try await library().first)
        let saving = ratings.rate(film, .loved)
        #expect(ratings.verdict(for: film) == .loved)
        await saving.value
        #expect(ratings.verdict(for: film) == .liked)
        #expect(ratings.unsaved == film.id)

        churn.answer("PUT your-ratings/movie/329865", list(arrival("loved")))
        await ratings.rate(film, .loved).value
        #expect(ratings.verdict(for: film) == .loved)
        #expect(ratings.unsaved == nil)
        #expect(churn.body(of: "PUT your-ratings/movie/329865")?["verdict"] as? String == "loved")
    }

    @Test func theLastThumbPressedIsTheOneKept() async throws {
        churn.answer("GET your-ratings", list())
        churn.answer("PUT your-ratings/movie/329865", list(arrival("liked")))
        churn.answer("DELETE your-ratings/movie/329865", list(arrival()))
        await ratings.load(client)
        let film = try #require(try await library().first)
        ratings.rate(film, .liked)
        await ratings.rate(film, nil).value
        #expect(ratings.verdict(for: film) == nil)
        #expect(churn.requests.suffix(2) == ["PUT your-ratings/movie/329865", "DELETE your-ratings/movie/329865"])
    }

    @Test func aFilmIsAskedAboutOnceAndChurnRemembers() async throws {
        churn.answer("GET your-ratings", list())
        churn.answer("POST your-ratings/movie/329865/asked", list(arrival()))
        await ratings.load(client)
        let items = try await library()
        ratings.watched(.movie("j1"))
        await ratings.ask(in: items) { false }
        #expect(ratings.asking?.id == "j1")
        #expect(churn.requested("POST your-ratings/movie/329865/asked"))

        // Watched again: Churn says they were asked before.
        ratings.doneAsking()
        churn.answer("GET your-ratings", list(arrival()))
        ratings.watched(.movie("j1"))
        await ratings.ask(in: items) { false }
        #expect(ratings.asking == nil)
    }

    @Test(.timeLimit(.minutes(1))) func ratingItAnywhereAnswersTheQuestion() async throws {
        churn.answer("GET your-ratings", list())
        await ratings.load(client)
        let items = try await library()
        ratings.watched(.movie("j1"))
        await ratings.ask(in: items) { false }
        let film = try #require(ratings.asking)
        // Couldn't be saved: it stays, to try again.
        await ratings.rate(film, .liked).value
        #expect(ratings.asking == film && ratings.unsaved == film.id)
        churn.answer("PUT your-ratings/movie/329865", list(arrival("liked")))
        await ratings.rate(film, .liked).value
        while ratings.asking != nil { await Task.yield() }
    }

    @Test func ratedOnAnotherDeviceMeanwhileIsNotAsked() async throws {
        churn.answer("GET your-ratings", list())
        await ratings.load(client)
        churn.answer("GET your-ratings", list(arrival("loved")))
        ratings.watched(.movie("j1"))
        await ratings.ask(in: try await library()) { false }
        #expect(ratings.asking == nil)
    }

    @Test func theQuestionWaitsWhileSomethingElsePlays() async throws {
        churn.answer("GET your-ratings", list())
        await ratings.load(client)
        let items = try await library()
        ratings.watched(.movie("j1"))
        // Something stopped early since doesn't forget it.
        ratings.watched(nil)
        await ratings.ask(in: items) { true }
        #expect(ratings.asking == nil)
        await ratings.ask(in: items) { false }
        #expect(ratings.asking?.id == "j1")
    }

    @Test func nothingIsAskedOfAnOlderChurnOrTheNextPerson() async throws {
        await ratings.load(client)
        ratings.watched(.movie("j1"))
        await ratings.ask(in: try await library()) { false }
        #expect(ratings.asking == nil)

        churn.answer("GET your-ratings", list())
        ratings.watched(.movie("j1"))
        ratings.clear()
        await ratings.load(client)
        await ratings.ask(in: try await library()) { false }
        #expect(ratings.asking == nil)
    }
}
