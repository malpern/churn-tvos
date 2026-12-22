import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
@testable import Churn

@MainActor
@Suite struct OfflineStorageTests {
    @Test func lowStorageWaitsForConsentAndOffersTheOldestEligibleCopies() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }

        await rig.download(protecting: "playing")
        let prompt = try #require(rig.library.storagePrompt)
        #expect(prompt.request.title == "Arrival")
        #expect(prompt.requiredBytes == 1_200_000_000)
        #expect(prompt.removals.map(\.id) == ["oldest", "second"])
        #expect(rig.library.title("new") == nil)
        #expect(rig.library.playableURL("oldest") != nil)
        #expect(rig.churn.requests == ["GET playback/items/new"])

        rig.library.dismissStoragePrompt()
        await rig.library.makeRoom(prompt, client: rig.client, protecting: "playing")
        #expect(rig.library.title("new") == nil)
        #expect(rig.library.playableURL("oldest") != nil)
    }

    @Test func confirmingRemovesOnlyTheListedCopiesAndStartsTheDownload() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        await rig.download(protecting: "playing")

        let prompt = try #require(rig.library.storagePrompt)
        await rig.library.makeRoom(prompt, client: rig.client, protecting: "playing")

        #expect(rig.library.storagePrompt == nil)
        #expect(rig.library.title("new")?.state == .downloading(progress: 0))
        #expect(rig.library.title("oldest") == nil)
        #expect(rig.library.title("second") == nil)
        #expect(rig.library.playableURL("newer") != nil)
        #expect(rig.library.playableURL("playing") != nil)
        #expect(rig.library.playableURL("unsynced") != nil)
        #expect(rig.library.title("failed") != nil)
        #expect(rig.churn.requests.filter { $0 == "GET playback/items/new" }.count == 2)
        #expect(!rig.churn.requests.contains { $0.hasPrefix("DELETE ") })
    }

    @Test func aChangeInFreeSpaceRequiresFreshConsent() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        await rig.download(protecting: "playing")
        let first = try #require(rig.library.storagePrompt)

        rig.capacity.base = 200_000_000
        await rig.library.makeRoom(first, client: rig.client, protecting: "playing")
        let second = try #require(rig.library.storagePrompt)
        #expect(first.id != second.id)
        #expect(second.removals.map(\.id) == ["oldest", "second", "newer"])
        #expect(rig.library.playableURL("oldest") != nil)
        #expect(rig.library.title("new") == nil)
    }

    @Test func adviceIsShownWhenOldDownloadsCannotMakeEnoughRoom() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        rig.capacity.base = 0

        await rig.download(protecting: "playing")

        let prompt = try #require(rig.library.storagePrompt)
        #expect(prompt.removals.isEmpty)
        #expect(rig.library.playableURL("oldest") != nil)
        #expect(rig.library.title("new") == nil)
    }

    @Test func spaceFreedElsewhereAvoidsDeletingAnApprovedCopy() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        await rig.download(protecting: "playing")
        let prompt = try #require(rig.library.storagePrompt)

        rig.capacity.base = 1_300_000_000
        await rig.library.makeRoom(prompt, client: rig.client, protecting: "playing")

        #expect(rig.library.playableURL("oldest") != nil)
        #expect(rig.library.title("new")?.state == .downloading(progress: 0))
    }

    @Test func concurrentDownloadsReserveTheirRemainingSpace() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        rig.capacity.base = 1_500_000_000
        await rig.download()
        #expect(rig.library.title("new")?.state == .downloading(progress: 0))

        rig.answer("another")
        await rig.library.download("another", seriesId: nil, client: rig.client)

        let prompt = try #require(rig.library.storagePrompt)
        #expect(prompt.availableBytes == 800_000_000)
        #expect(rig.library.title("another") == nil)
    }

    @Test func anotherBlockedRequestShowsAnErrorWhileTheFirstPromptIsOpen() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        await rig.download()
        let first = try #require(rig.library.storagePrompt)
        rig.answer("another")

        await rig.library.download("another", seriesId: nil, client: rig.client)

        #expect(rig.library.storagePrompt?.id == first.id)
        #expect(rig.library.problem("another") == first.failureMessage)
        #expect(rig.library.title("another") == nil)
    }

    @Test(arguments: [0 as Int64?, nil])
    func anHLSRetryDoesNotStartWithoutConfirmedSpace(remainingBytes: Int64?) async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        rig.capacity.base = 1_500_000_000
        await rig.download()
        rig.capacity.base = remainingBytes

        let url = try #require(rig.client.resolve("/api/playback/items/new/hls.m3u8"))
        rig.library.finishHLS("new", manifest: url, client: rig.client,
                              error: NSError(domain: "CoreMediaErrorDomain", code: -12938))

        let expected = remainingBytes == nil
            ? String(localized: "Churn couldn't check the available storage.")
            : OfflineStorage.failureMessage(CocoaError(.fileWriteOutOfSpace))
        #expect(rig.library.problem("new") == expected)
        #expect(rig.churn.requests.filter { $0 == "GET playback/items/new" }.count == 1)
        #expect(rig.library.playableURL("new") == nil)
    }

    @Test func anUnavailableCapacityReadingDoesNotStartADownload() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        rig.capacity.base = nil

        await rig.download()

        let prompt = try #require(rig.library.storagePrompt)
        #expect(prompt.availableBytes == nil)
        #expect(prompt.removals.isEmpty)
        #expect(rig.library.title("new") == nil)
    }

    @MainActor
    private final class Rig {
        @MainActor final class Capacity {
            var base: Int64? = 600_000_000
            var files: [URL: Int64] = [:]

            var available: Int64? {
                base.map { initial in
                    files.reduce(initial) { total, entry in
                        FileManager.default.fileExists(atPath: entry.key.path) ? total : total + entry.value
                    }
                }
            }
        }

        let folder = freshFolder()
        let churn = StubChurn()
        let capacity = Capacity()
        let library: OfflineLibrary
        let client: ChurnClient

        init() throws {
            var shelf = OfflineShelf(directory: folder)
            for (index, id) in ["playing", "unsynced", "failed", "oldest", "second", "newer"].enumerated() {
                let item = try decode(PlaybackItem.self, Self.item(id))
                var title = OfflineTitle(item: item, seriesId: nil, addedAt: Date(timeIntervalSince1970: Double(index)))
                if id == "failed" {
                    title.state = .failed("interrupted")
                } else {
                    let file = folder.appending(path: id + ".mp4")
                    try Data([1]).write(to: file)
                    title.state = .ready
                    title.path = OfflineLibrary.homeRelative(file)
                    title.bytes = id == "newer" ? 400_000_000 : 350_000_000
                    capacity.files[file] = title.bytes
                    title.unsent = id == "unsynced"
                }
                try shelf.add(title)
            }
            library = OfflineLibrary(directory: folder, sessions: nil, artwork: churn,
                                     availableBytes: { [capacity] in capacity.available })
            client = ChurnClient(baseURL: StubChurn.baseURL, token: "storage-fixture", transport: churn)
            answer("new")
        }

        private static func item(_ id: String) -> [String: Any] {
            [
                "id": id, "name": "Arrival", "type": "Movie", "playbackMethod": "hls",
                "streamUrl": "/api/playback/items/\(id)/hls.m3u8",
                "quality": "medium", "runtimeTicks": Ticks.ticks(1_000), "subtitles": [],
            ]
        }

        func answer(_ id: String) {
            churn.answer("GET playback/items/\(id)", ["state": "ok", "item": Self.item(id)])
        }

        func download(protecting id: String? = nil) async {
            await library.download("new", seriesId: nil, client: client, protecting: id)
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
