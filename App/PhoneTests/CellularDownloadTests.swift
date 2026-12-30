import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
@testable import Churn

/// Downloads wait for Wi-Fi unless the viewer allows cellular.
@MainActor
@Suite struct CellularDownloadTests {
    private let churn = StubChurn()
    private var client: ChurnClient { ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn) }

    /// No sessions, so nothing really downloads: each stays under way.
    private func library(_ defaults: UserDefaults? = nil) -> (OfflineLibrary, URL) {
        churn.answer("GET playback/items/j1", Fixture.playback())
        let folder = freshFolder()
        return (OfflineLibrary(directory: folder, sessions: nil, artwork: churn, defaults: defaults), folder)
    }

    @Test func cellularIsOffUntilChosenAndThenRemembered() async {
        let defaults = freshDefaults()
        let (first, folder) = library(defaults)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!first.allowsCellular)
        await first.allowCellular(true, client: nil)
        let (second, other) = library(defaults)
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(second.allowsCellular)
        await second.allowCellular(false, client: nil)
        #expect(!library(defaults).0.allowsCellular)
    }

    @Test func wifiOnlySessionsStayOffMobileDataAndWait() {
        let base = URLSessionConfiguration.background(withIdentifier: "test.\(UUID().uuidString)")
        base.allowsConstrainedNetworkAccess = false
        let wifi = OfflineLibrary.wifiOnly(base)
        #expect(!wifi.allowsCellularAccess && !wifi.allowsExpensiveNetworkAccess && !wifi.allowsConstrainedNetworkAccess)
        #expect(wifi.waitsForConnectivity)
        #expect(wifi.identifier == base.identifier)
        // The one it came from is left as it was.
        #expect(base.allowsCellularAccess && base.allowsExpensiveNetworkAccess)
    }

    @Test func aDownloadKeepsTheChoiceItStartedWith() async throws {
        let (library, folder) = library()
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.download("j1", seriesId: nil, client: client)
        let title = try #require(library.title("j1"))
        #expect(title.wifiOnly == true)
        #expect(!library.isWaitingForWiFi(title))
        library.onCellular = true
        #expect(library.isWaitingForWiFi(title))

        await library.remove("j1")
        await library.allowCellular(true, client: client)
        await library.download("j1", seriesId: nil, client: client)
        let allowed = try #require(library.title("j1"))
        #expect(allowed.wifiOnly == false && !library.isWaitingForWiFi(allowed))
    }

    @Test func signOutInvalidatesCellularRestart() async throws {
        let (library, folder) = library()
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.download("j1", seriesId: "s1", client: client)
        library.onCellular = true
        await library.allowCellular(true, client: client)
        library.prepareSignOut()
        await library.finishSignOut()
        await library.scheduledRestart?.value
        #expect(library.shelf.titles.isEmpty)
        #expect(churn.requests.filter { $0 == "GET playback/items/j1" }.count == 1)
    }

    @Test func allowingCellularStartsWhatWasWaiting() async throws {
        let (library, folder) = library()
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.download("j1", seriesId: "s1", client: client)
        let waiting = try #require(library.title("j1"))
        library.onCellular = true
        await library.allowCellular(true, client: client)
        #expect(await eventually { library.title("j1")?.wifiOnly == false })
        let started = try #require(library.title("j1"))
        #expect(started.downloadID != waiting.downloadID)
        #expect(started.seriesId == "s1")
        #expect(library.downloadingCount == 1)
    }

    /// On Wi-Fi it's already moving: starting again would lose its progress.
    @Test func allowingCellularLeavesADownloadOnWiFiAlone() async throws {
        let (library, folder) = library()
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.download("j1", seriesId: nil, client: client)
        let before = try #require(library.title("j1"))
        await library.allowCellular(true, client: client)
        #expect(library.title("j1")?.downloadID == before.downloadID)
        #expect(churn.requests.filter { $0 == "GET playback/items/j1" }.count == 1)
    }

    @Test func stoppingAWaitingDownloadDoesntStartItAgain() async {
        let (library, folder) = library()
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.download("j1", seriesId: nil, client: client)
        library.onCellular = true
        await library.remove("j1")
        await library.allowCellular(true, client: client)
        #expect(library.title("j1") == nil)
        #expect(churn.requests.filter { $0 == "GET playback/items/j1" }.count == 1)
    }
}
