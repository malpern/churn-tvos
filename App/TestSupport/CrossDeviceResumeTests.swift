#if os(macOS) || targetEnvironment(simulator)
#if os(iOS)
import AVKit
import ChurnPlayback
import Synchronization
#endif
import ChurnAPI
import Foundation
import Testing
@testable import Churn

// The runner starts one loopback server and passes its address to all three
// test hosts. Each model has its own device token and no shared local state.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CHURN_RESUME_TEST_URL"] != nil))
struct CrossDeviceResumeTests {
    private static let seekSeconds = 8.5

    #if os(iOS)
    @Test(.timeLimit(.minutes(2)))
    func iPhoneReportsItsOfflineSeekWhenItReconnects() async throws {
        let fixture = try ResumeFixture(device: "iphone")
        let transport = DisconnectableTransport(network: fixture.network)
        let directory = freshFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OfflineLibrary(directory: directory, sessions: "Resume-\(fixture.run)", artwork: transport)
        let online = fixture.phoneModel(transport: transport, offline: library)

        do {
            await online.start()
            try #require(online.reachable)
            #expect(online.resumeItem(for: fixture.itemID) == nil)
            online.download(fixture.itemID, seriesId: nil)
            try #require(await eventually(.seconds(45)) {
                library.playableURL(fixture.itemID) != nil || library.problem(fixture.itemID) != nil
            }, "The holiday HLS package did not finish downloading.")
            let package = try #require(library.playableURL(fixture.itemID),
                                       Comment(rawValue: library.problem(fixture.itemID) ?? "No saved video."))
            #expect(package.isFileURL && package.pathExtension == "movpkg")

            transport.disconnect(true)
            let offline = OfflineLibrary(directory: directory, sessions: nil, artwork: transport)
            let playerModel = fixture.phoneModel(transport: transport, offline: offline)
            await playerModel.start()
            try #require(!playerModel.reachable)
            // Match PhoneApp: losing connectivity does not remove the pairing.
            let client = try #require(playerModel.client)
            try await watchAndSeek(offline, id: fixture.itemID, client: client)

            // Simulate the next launch while still offline. The queued stop
            // must survive both reopening the shelf and a failed delivery.
            let reopened = OfflineLibrary(directory: directory, sessions: nil, artwork: transport)
            let reconnecting = fixture.phoneModel(transport: transport, offline: reopened)
            await reconnecting.start()
            let queued = try #require(reopened.shelf.unsent.first)
            #expect(queued.id == fixture.itemID)
            Self.expectSeek(queued.positionTicks)
            let networkClient = ChurnClient(baseURL: fixture.baseURL, token: fixture.deviceToken,
                                            transport: fixture.network)
            #expect(try await networkClient.continueWatching().items.isEmpty)

            transport.disconnect(false)
            await reconnecting.refresh()
            #expect(reopened.shelf.unsent.isEmpty)
            #expect(reconnecting.resumeItem(for: fixture.itemID)?.positionTicks == queued.positionTicks)
            let reported = try await networkClient.continueWatching().items.first
            #expect(reported?.positionTicks == queued.positionTicks)
        } catch {
            await cleanUp(library, id: fixture.itemID)
            throw error
        }
        await cleanUp(library, id: fixture.itemID)
    }

    private func watchAndSeek(_ library: OfflineLibrary, id: String, client: ChurnClient) async throws {
        let controller = AVPlayerViewController()
        let session = ItemSession(request: PlayRequest(itemId: id, title: "Holiday Resume"),
                                  client: client, offline: library, churnPosition: nil, coordinate: { _, _ in })
        defer { session.close() }
        var failure: String?
        session.failed = { failure = $0 }
        await session.start(in: controller)
        try #require(failure == nil, Comment(rawValue: failure ?? "The saved package failed to play."))
        let player = try #require(controller.player)
        try #require(await eventually(.seconds(5)) { player.currentTime().seconds > 0.1 })
        player.pause()
        let seek = CMTime(seconds: Self.seekSeconds, preferredTimescale: 600)
        try #require(await player.seek(to: seek, toleranceBefore: .zero, toleranceAfter: .zero))
        session.close()
        try #require(await eventually(.seconds(5)) {
            guard let position = library.shelf.unsent.first?.positionTicks else { return false }
            return abs(position - Ticks.ticks(Self.seekSeconds)) < Ticks.ticks(0.1)
        }, "Closing offline must queue the player's seek position.")
    }

    private func cleanUp(_ library: OfflineLibrary, id: String) async {
        await library.remove(id)
        _ = await eventually(.seconds(5)) { library.title(id) == nil }
    }
    #else
    @Test(.timeLimit(.minutes(1)))
    func continueWatchingShowsTheReportedOfflineSeek() async throws {
        #if os(macOS)
        let fixture = try ResumeFixture(device: "mac")
        #else
        let fixture = try ResumeFixture(device: "tvos")
        #endif
        let directory = freshFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        #if os(macOS)
        let offline = OfflineLibrary(directory: directory, sessions: nil, artwork: fixture.network)
        let model = fixture.phoneModel(transport: fixture.network, offline: offline)
        #else
        let model = AppModel(services: AppServices(
            transport: fixture.network, store: fixture.pairing, defaults: freshDefaults(),
            cookies: MemoryCookieJar(), homeCache: HomeCache(folder: directory), topShelf: nil,
            reloadTopShelf: {}, builtInServer: nil, screen4K: { false }))
        #endif

        await model.start()
        try #require(model.phase == .ready)
        #expect(model.continueWatching.map(\.id) == [fixture.itemID])
        let resume = try #require(model.resumeItem(for: fixture.itemID))
        Self.expectSeek(resume.positionTicks)
    }
    #endif

    private static func expectSeek(_ ticks: Int) {
        #expect(abs(ticks - Ticks.ticks(seekSeconds)) < Ticks.ticks(0.1))
    }
}

@MainActor
private struct ResumeFixture {
    let run: String
    let baseURL: URL
    let device: String
    let network: URLSessionTransport
    var itemID: String { "holiday-\(run)" }
    var deviceToken: String { "\(run)-\(device)" }

    init(device: String) throws {
        let environment = ProcessInfo.processInfo.environment
        let address = try #require(environment["CHURN_RESUME_TEST_URL"])
        let url = try #require(URL(string: address))
        try #require(url.scheme == "http" && url.host == "127.0.0.1" && url.port != nil)
        baseURL = url
        run = try #require(environment["CHURN_RESUME_TEST_RUN"])
        self.device = device
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.connectionProxyDictionary = [:]
        network = URLSessionTransport(session: URLSession(configuration: configuration))
    }

    var pairing: MemoryPairingStore {
        var household = Household(baseURL: baseURL)
        household.add(PairedPerson(userId: run, name: "Offline Resume Viewer", token: deviceToken))
        return MemoryPairingStore(household)
    }

    #if !os(tvOS)
    func phoneModel(transport: any HTTPTransport, offline: OfflineLibrary) -> PhoneModel {
        PhoneModel(services: PhoneServices(
            transport: transport, store: pairing, defaults: freshDefaults(), cookies: MemoryCookieJar(),
            notices: FakeNotices(), activity: FakeActivity(), offline: offline, spotlight: nil))
    }
    #endif
}

#if os(iOS)
/// Disconnect just the iPhone client. The fixture is still reachable by the
/// other devices, and the paired phone client stays disconnected while offline.
private final class DisconnectableTransport: HTTPTransport {
    private let network: URLSessionTransport
    private let offline = Mutex(false)

    init(network: URLSessionTransport) { self.network = network }

    func disconnect(_ value: Bool) { offline.withLock { $0 = value } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if offline.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
        return try await network.send(request)
    }
}
#endif
#endif
