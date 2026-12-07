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
