import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// The made-up Churn the UI tests and the simulator use (CHURN_DEMO=1).
/// Each request takes a quarter of a second, so these stay few.
@MainActor
@Suite struct DemoServerTests {
    private func demoRig() -> (PhoneModel, MemoryPairingStore) {
        let store = MemoryPairingStore()
        let model = PhoneModel(services: PhoneServices(
            transport: DemoServer(), store: store, defaults: freshDefaults(), cookies: MemoryCookieJar(),
            notices: FakeNotices(), activity: FakeActivity(),
            offline: OfflineLibrary(directory: freshFolder(), sessions: nil, artwork: StubChurn()),
            builtInServer: nil, demo: true, wait: { _ in try Task.checkCancellation() }))
        return (model, store)
    }

    @Test func theDemoSignsInAndShowsItsLibrary() async {
        let (model, store) = demoRig()
        await model.start()
        model.signIn(presenting: FakeApprovalPage())
        #expect(await eventually(.seconds(10)) { model.phase == .ready && !model.continueWatching.isEmpty })
        #expect(model.user?.name == "Sam")
        #expect(model.movies.map(\.name) == ["Arrival", "Paddington 2"])
        #expect(model.shows.map(\.name) == ["The Bear"])
        #expect(!model.continueWatching.isEmpty)
        #expect(store.saved == nil)
    }

    @Test func theDemoAnswersEveryDiscoveryCall() async throws {
        let client = ChurnClient(baseURL: URL(string: "https://churn.demo.invalid")!, token: "demo-token", transport: DemoServer())
        let recommended = try await client.recommendations()
        let discover = try await client.discover()
        let learn = try await client.learn()
        let subject = try await client.learnSubject("space")
        let similar = try await client.similar(tmdbId: 438_631)
        let collection = try await client.collection(tmdbId: 438_631)
        let credits = try await client.credits(itemId: "j1")
        let person = try await client.person("p3")
        #expect(!recommended.results.isEmpty)
        #expect(discover.rows.map(\.id) == ["trending", "popular"])
        #expect(!learn.subjects.isEmpty && !learn.rows.isEmpty)
        #expect(subject.subject.id == "space")
        #expect(!similar.results.contains { $0.tmdbId == 438_631 })
        #expect(collection.collection?.results.count == 2)
        #expect(credits.crew.first?.name == "Denis Villeneuve")
        #expect(person.library.first?.name == "Arrival")
    }

    @Test func gettingAMovieInTheDemoStartsADownload() async throws {
        let (model, _) = demoRig()
        await model.start()
        model.signIn(presenting: FakeApprovalPage())
        #expect(await eventually(.seconds(10)) { model.phase == .ready })
        let results = try await model.client!.search("dune").results
        let dune = try #require(results.first { $0.title == "Dune" })
        await model.get(dune)
        let arrival = try #require(model.arrivals[dune.key])
        #expect(arrival.started == true)
        guard case .downloading = model.status(of: arrival) else {
            Issue.record("expected a download, got \(model.status(of: arrival))")
            return
        }
    }
}
