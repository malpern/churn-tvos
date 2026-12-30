import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// The made-up Churn the UI tests and the simulator use (CHURN_DEMO=1).
/// Each request takes a quarter of a second, so these stay few.
@MainActor
@Suite struct DemoServerTests {
    private func demoRig(_ transport: any HTTPTransport = DemoServer()) -> (PhoneModel, MemoryPairingStore) {
        let store = MemoryPairingStore()
        let model = PhoneModel(services: PhoneServices(
            transport: transport, store: store, defaults: freshDefaults(), cookies: MemoryCookieJar(),
            notices: FakeNotices(), activity: FakeActivity(),
            offline: OfflineLibrary(directory: freshFolder(), sessions: nil, artwork: StubChurn()),
            builtInServer: nil, demo: true, wait: { _ in try Task.checkCancellation() }))
        return (model, store)
    }

    /// iOS can start the app without a test's settings, and it must not then
    /// find the household's real Churn.
    @Test func aSimulatorUsesTheDemoUnlessToldNotTo() {
        #expect(Demo.isOn([:], simulator: true))
        #expect(Demo.isOn(["CHURN_DEMO": "1"], simulator: true))
        #expect(!Demo.isOn(["CHURN_DEMO": "0"], simulator: true))
        #expect(!Demo.isOn([:], simulator: false))
        #expect(Demo.isOn(["CHURN_DEMO": "1"], simulator: false))
    }

    @Test func theDemoSignsInAndShowsItsLibrary() async {
        let (model, store) = demoRig()
        await model.start()
        model.signIn(presenting: FakeApprovalPage())
        #expect(await eventually(.seconds(30)) { model.phase == .ready && !model.continueWatching.isEmpty })
        #expect(model.user?.name == "Sam")
        #expect(model.movies.map(\.name) == ["Arrival", "Paddington 2"])
        #expect(model.shows.map(\.name) == ["The Bear"])
        #expect(!model.continueWatching.isEmpty)
        #expect(store.saved == nil)
    }

    @Test func qualityFollowsTheHouseholdAndNotTheDevice() async throws {
        let server = DemoServer()
        let first = ChurnClient(baseURL: Demo.baseURL, token: "first", transport: server)
        let second = ChurnClient(baseURL: Demo.baseURL, token: "second", transport: server)
        #expect(try await first.downloadQuality() == .automatic)
        #expect(try await first.setDownloadQuality(.saveSpace) == .saveSpace)
        let list = try await second.showReleases(sonarrId: 7, season: 1)
        #expect(list.householdQuality == .saveSpace)
        #expect(list.bestWholeSeason(season: 1, episodeCount: 4, quality: .bestQuality) != nil)
        #expect(try await second.downloadQuality() == .saveSpace)
        #expect(try await second.setDownloadQuality(.bestQuality) == .bestQuality)
        #expect(try await first.movieReleases(movieId: 7).householdQuality == .bestQuality)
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
        let person = try await client.person("p137427")
        #expect(!recommended.results.isEmpty)
        #expect(discover.rows.map(\.id) == ["trending", "popular"])
        #expect(!learn.subjects.isEmpty && !learn.rows.isEmpty)
        #expect(subject.subject.id == "space")
        #expect(!similar.results.contains { $0.tmdbId == 438_631 })
        #expect(collection.collection?.results.count == 2)
        #expect(credits.crew.first?.name == "Denis Villeneuve")
        #expect(!credits.cast.isEmpty)
        #expect(person.library.first?.name == "Arrival")
        #expect(person.more.results.map(\.title) == ["Dune: Part Two", "Dune"])
    }

    @Test func theDemoHandsOutRealArtworkOnlyWhenAsked() async throws {
        let base = URL(string: "https://churn.demo.invalid")!
        let plain = try await ChurnClient(baseURL: base, token: "t", transport: DemoServer()).search("dune").results
        #expect(plain.allSatisfy { $0.imageUrl == nil })
        #expect(DemoServer().artworkURL(itemId: "j1", kind: .primary) == nil)

        let rich = DemoServer(artwork: true)
        let results = try await ChurnClient(baseURL: base, token: "t", transport: rich).search("dune").results
        #expect(results.allSatisfy { $0.imageUrl?.hasPrefix("https://image.tmdb.org/") == true })
        #expect(results.allSatisfy { !($0.overview ?? "").isEmpty })
        #expect(rich.artworkURL(itemId: "j1", kind: .backdrop)?.host == "image.tmdb.org")
        #expect(rich.artworkURL(itemId: "e202", kind: .primary)?.host == "artworks.thetvdb.com")
        let cast = try await ChurnClient(baseURL: base, token: "t", transport: rich).credits(itemId: "j2")
        #expect(cast.cast.first?.name == "Ben Whishaw")
        #expect(cast.cast.first?.imageUrl != nil)
    }

    @Test func gettingAMovieInTheDemoStartsADownload() async throws {
        let transport = OverlappingMovies()
        let (model, _) = demoRig(transport)
        await model.start()
		try #require(await model.signInHere(Demo.baseURL) { _ in })
		let client = try #require(model.client)
		let results = try await client.search("dune").results
        let dune = try #require(results.first { $0.title == "Dune" })
		let movies = try await client.search("oppenheimer").results
		let other = try #require(movies.first { $0.title == "Oppenheimer" })
		let first = Task { await model.get(dune) }
		await model.get(other)
		await first.value
		#expect(await transport.overlapped)
		let second = try #require(model.arrivals[other.key])
		#expect(second.started == true)
		#expect(second.arrId != model.arrivals[dune.key]?.arrId)
        let arrival = try #require(model.arrivals[dune.key])
        #expect(arrival.started == true)
        guard case .downloading = model.status(of: arrival) else {
            Issue.record("expected a download, got \(model.status(of: arrival))")
            return
        }
    }
}

/// Hold the first movie until the second request reaches the same transport.
private actor OverlappingMovies: HTTPTransport {
    private let demo = DemoServer()
    private let release = AsyncStream<Void>.makeStream()
    private var waiting = false
    private(set) var overlapped = false

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.httpMethod == "POST", request.url?.lastPathComponent == "requests" {
            if waiting {
                overlapped = true
                release.continuation.finish()
            } else {
                waiting = true
                let timer = Task { [release] in
                    try await Task.sleep(for: .seconds(15))
                    release.continuation.finish()
                }
                defer { timer.cancel(); waiting = false }
                for await _ in release.stream {}
                guard overlapped else { throw URLError(.timedOut) }
            }
        }
        return try await demo.send(request)
    }
}
