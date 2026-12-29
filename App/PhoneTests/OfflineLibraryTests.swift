import ChurnAPI
import ChurnPlayback
import Foundation
import Testing
@testable import Churn

/// The iPhone's downloads, with a folder of the test's own and no background
/// sessions: the session events are called directly, as the system would.
@MainActor
@Suite struct OfflineLibraryTests {
    let churn = StubChurn()
    let folder = freshFolder()
    let library: OfflineLibrary
    let client: ChurnClient

    init() {
        library = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        client = ChurnClient(baseURL: StubChurn.baseURL, token: "t", transport: churn)
    }

    /// Arrival, asked for and saved on the shelf as downloading.
    private func started(_ id: String = "j1", subtitles: [[String: Any]] = []) async {
        var answer = Fixture.playback(id)
        var item = answer["item"] as! [String: Any]
        item["subtitles"] = subtitles
        answer["item"] = item
        churn.answer("GET playback/items/\(id)", answer)
        await library.download(id, seriesId: nil, client: client)
    }

    private func file(named name: String, bytes: Int = 1_000) -> URL {
        let url = folder.appending(path: "incoming-\(name)")
        try? Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    @Test func failedRetryPreservesWiFiOnlyUntilRemoval() async {
        var starts = [Bool]()
        let shelf = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, startAutomaticTransfer: { _, wifi in
            starts.append(wifi)
            if starts.count == 2 { throw URLError(.cannotCreateFile) }
        })
        churn.answer("GET playback/items/j1", Fixture.playback())
        await shelf.allowCellular(true, client: client)
        await shelf.download("j1", seriesId: nil, client: client, automaticWiFi:true)
        shelf.finished("j1", error: URLError(.networkConnectionLost))
        await shelf.download("j1", seriesId:nil, client:client)
        #expect(shelf.title("j1")?.automaticWiFi == true)
        await shelf.download("j1", seriesId:nil, client:client)
        #expect(starts == [true,true,true])
    }

    @Test func unrecoverablePostersCannotStarveLaterTitles() async {
        let shelf = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, startAutomaticTransfer: { _,_ in })
        for id in ["j1", "j2", "j3", "j4"] {
            churn.answer("GET playback/items/" + id, Fixture.playback(id))
            await shelf.download(id, seriesId:nil, client:client, automaticWiFi:true)
        }
        let now = Date(timeIntervalSince1970: 1800000000)
        await shelf.resumeExtras(client, now:now) { true }
        #expect(shelf.shelf.titles.filter { $0.retryExtrasAfter != nil }.count == 3)
        let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        await reopened.resumeExtras(client, now:now.addingTimeInterval(7200)) { true }
        #expect(reopened.shelf.titles.filter { $0.retryExtrasAfter != nil }.count == 4)
    }

    @Test func aDownloadIsListedAsItStarts() async {
        await started()
        #expect(library.title("j1")?.name == "Arrival")
        #expect(library.title("j1")?.state == .downloading(progress: 0))
        #expect(library.downloadingCount == 1)
        #expect(library.problem("j1") == nil)
        #expect(library.playableURL("j1") == nil)
    }

    @Test func churnRefusingTheStreamIsAProblemOnTheButton() async {
        churn.answer("GET playback/items/j1", status: 500, ["error": ["code": "boom", "message": "No stream."]])
        await library.download("j1", seriesId: nil, client: client)
        #expect(library.title("j1") == nil)
        #expect(library.problem("j1") != nil)
    }

    @Test func tryingAgainClearsTheProblem() async {
        churn.answer("GET playback/items/j1", status: 500, ["error": ["code": "boom", "message": "No stream."]])
        await library.download("j1", seriesId: nil, client: client)
        await started()
        #expect(library.problem("j1") == nil)
    }

    @Test func thePosterAndCaptionsAreSavedWithIt() async {
        churn.answer("GET library/images/j1", "poster")
        churn.answer("GET playback/items/j1/subtitles/2", "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n")
        await started(subtitles: [["index": 2, "title": "English", "language": "eng", "url": "/api/v1/playback/items/j1/subtitles/2"]])
        #expect(library.artwork("j1") != nil)
        #expect(library.captions("j1")?.contains("Hello") == true)
    }

    @Test func progressIsKeptInWholePercents() async {
        await started()
        library.progressed("j1", 0.123)
        #expect(library.title("j1")?.state == .downloading(progress: 0.12))
        library.progressed("j1", 1.7)
        #expect(library.title("j1")?.state == .downloading(progress: 1))
        library.progressed("j1", -1)
        #expect(library.title("j1")?.state == .downloading(progress: 0))
    }

    @Test func progressAfterAFailureIsIgnored() async {
        await started()
        library.finished("j1", error: URLError(.networkConnectionLost))
        library.progressed("j1", 0.5)
        guard case .failed = library.title("j1")?.state else {
            Issue.record("expected the download to stay failed")
            return
        }
    }

    @Test func aFinishedFileIsMovedAndReady() async throws {
        await started()
        let response = HTTPURLResponse(url: URL(string: "https://churn.test/stream/j1.mp4")!, statusCode: 200,
                                       httpVersion: nil, headerFields: ["Content-Disposition": "attachment; filename=\"Arrival.mkv\""])
        library.fileArrived("j1", at: file(named: "a"), response: response)
        library.finished("j1", error: nil)
        let title = try #require(library.title("j1"))
        #expect(title.state == .ready)
        #expect(title.bytes ?? 0 > 0)
        let url = try #require(library.playableURL("j1"))
        #expect(url.lastPathComponent == "j1.mkv")
        #expect(url.path.hasPrefix(folder.path) || url.resolvingSymlinksInPath().path.hasPrefix(folder.resolvingSymlinksInPath().path))
        #expect(library.downloadingCount == 0)
    }

    @Test func aFileWithoutANameIsAnMP4() async throws {
        await started()
        library.fileArrived("j1", at: file(named: "b"), response: nil)
        library.finished("j1", error: nil)
        #expect(try #require(library.playableURL("j1")).pathExtension == "mp4")
    }

    @Test func anErrorAnswerFailsTheDownload() async {
        await started()
        let response = HTTPURLResponse(url: URL(string: "https://churn.test/x")!, statusCode: 403, httpVersion: nil, headerFields: nil)
        library.fileArrived("j1", at: file(named: "c"), response: response)
        library.finished("j1", error: nil)
        #expect(library.title("j1")?.state == .failed("Churn answered 403."))
        #expect(library.problem("j1") == "Churn answered 403.")
    }

    @Test func finishingWithNoFileFails() async {
        await started()
        library.finished("j1", error: nil)
        #expect(library.title("j1")?.state == .failed("The download didn't save."))
    }

    @Test(arguments: [URLError.Code.cancelled, .networkConnectionLost])
    func aStoppedTransferDeletesItsPartialPackage(_ code: URLError.Code) async throws {
        await started()
        let partial = try package("partial")
        defer { try? FileManager.default.removeItem(at: folder) }
        library.willSave("j1", at: partial)
        library.finished("j1", error: URLError(code))
        #expect(library.problem("j1") != nil)
        #expect(library.title("j1")?.path == nil)
        #expect(library.downloadingCount == 0)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test func aLatePackageLocationIsKeptThroughACancelAndRelaunch() async throws {
        await started()
        let partial = try package("late")
        defer { try? FileManager.default.removeItem(at: folder) }
        var saved = library.shelf
        // The person cancelled while the OS still listed a background task.
        try saved.update("j1") { $0.removalRequested = true }
        let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        let task = OfflineLibrary.taskDescription(for: try #require(reopened.title("j1")))
        reopened.reconcile(reopened.shelf.titles, running: [task])
        #expect(reopened.itemID(for: task) == "j1")
        reopened.willSave("j1", at: partial)
        reopened.nativeHLSFinished("j1", taskID: 1, error: URLError(.cancelled))
        #expect(reopened.title("j1") == nil)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(OfflineShelf(directory: folder).title("j1") == nil)
    }

    @Test func aFailedUnlinkKeepsThePackageRecordedUntilRetryCanCleanIt() async throws {
        await started()
        let partial = try package("denied")
        defer { try? FileManager.default.removeItem(at: folder) }
        library.willSave("j1", at: partial)
        let old = try #require(library.title("j1"))
        let blocked = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, deleteItem: { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        await blocked.remove("j1")
        #expect(blocked.problem("j1") != nil)
        #expect(blocked.title("j1")?.path == old.path)
        await blocked.download("j1", seriesId: nil, client: client)
        #expect(blocked.title("j1")?.downloadID == old.downloadID)
        #expect(OfflineShelf(directory: folder).title("j1")?.path == old.path)
        #expect(FileManager.default.fileExists(atPath: partial.path))

        let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        await reopened.download("j1", seriesId: nil, client: client)
        #expect(reopened.title("j1")?.state == .downloading(progress: 0))
        #expect(reopened.title("j1")?.downloadID != old.downloadID)
        #expect(reopened.itemID(for: OfflineLibrary.taskDescription(for: old)) == nil)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    /// The system can briefly refuse to delete a package it has just stopped.
    @Test func aPackageTheSystemBrieflyRefusesToDeleteIsDeleted() async throws {
        await started()
        let partial = try package("busy")
        defer { try? FileManager.default.removeItem(at: folder) }
        library.willSave("j1", at: partial)
        var refusals = 2
        let busy = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, deleteItem: {
            if refusals > 0 {
                refusals -= 1
                throw Self.notPermitted
            }
            try FileManager.default.removeItem(at: $0)
        })
        await busy.remove("j1")
        #expect(busy.title("j1") == nil)
        #expect(busy.problem("j1") == nil)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    @Test func aPackageThatCanNeverBeDeletedIsReportedAndKept() async throws {
        await started()
        let partial = try package("stuck")
        defer { try? FileManager.default.removeItem(at: folder) }
        library.willSave("j1", at: partial)
        let stuck = OfflineLibrary(directory: folder, sessions: nil, artwork: churn, deleteItem: { _ in throw Self.notPermitted })
        await stuck.remove("j1")
        #expect(stuck.problem("j1") != nil)
        #expect(stuck.title("j1")?.path != nil)
    }

    private static var notPermitted: CocoaError {
        CocoaError(.fileWriteNoPermission, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
    }

    @Test func reconnectCleansInterruptedFilesAndPreservesActiveAndCompletedDownloads() async throws {
        await started("j1")
        await started("j2")
        await started("j3")
        let interrupted = try package("interrupted")
        let active = try package("active")
        let complete = try package("complete")
        defer { try? FileManager.default.removeItem(at: folder) }
        library.willSave("j1", at: interrupted)
        library.willSave("j2", at: active)
        library.willSave("j3", at: complete)
        library.finished("j3", error: nil)

        let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        let activeTask = OfflineLibrary.taskDescription(for: try #require(reopened.title("j2")))
        reopened.reconcile(reopened.shelf.titles, running: [activeTask])
        reopened.deleteUntrackedPackage(at: complete)
        #expect(reopened.problem("j1") != nil)
        #expect(!FileManager.default.fileExists(atPath: interrupted.path))
        #expect(reopened.downloadingCount == 1)
        #expect(FileManager.default.fileExists(atPath: active.path))
        #expect(reopened.playableURL("j3") != nil)
    }

    @Test func aLateDirectDownloadAfterRemovalLeavesNoLocalCopy() async throws {
        await started()
        defer { try? FileManager.default.removeItem(at: folder) }
        await library.remove("j1")
        library.fileArrived("j1", at: file(named: "late"), response: nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "files/j1.mp4").path))
    }

    @Test func reconnectDeletesTheStagingFileOfAnInterruptedOrderedRetry() async throws {
        await started()
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = folder.appending(path: "files", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let destination = files.appending(path: "\(UUID().uuidString).mp4")
        let partial = OrderedHLSDownload.partialURL(for: destination)
        try Data([1]).write(to: partial)
        library.willSave("j1", at: destination)

        let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        reopened.reconcile(reopened.shelf.titles, running: [])
        #expect(reopened.problem("j1") != nil)
        #expect(reopened.title("j1")?.path == nil)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
    }

    private func package(_ name: String) throws -> URL {
        let url = folder.appending(path: "\(name).movpkg", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data([1]).write(to: url.appending(path: "segment.m4s"))
        return url
    }

    @Test func anHLSDownloadIsSavedWhereItWasPut() async throws {
        await started()
        let saved = folder.appending(path: "hls.movpkg", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2_000).write(to: saved.appending(path: "segment"))
        library.willSave("j1", at: saved)
        library.finished("j1", error: nil)
        #expect(library.title("j1")?.state == .ready)
        #expect(library.title("j1")?.bytes ?? 0 > 0)
        #expect(library.playableURL("j1") != nil)
    }

    @Test func eventsForAnUnknownTitleAreIgnored() {
        library.progressed("nope", 0.5)
        library.finished("nope", error: nil)
        library.fileArrived("nope", at: file(named: "d"), response: nil)
        #expect(library.shelf.titles.isEmpty)
    }

    @Test func removingDeletesTheFileAndWhatCameWithIt() async throws {
        churn.answer("GET library/images/j1", "poster")
        await started()
        library.fileArrived("j1", at: file(named: "e"), response: nil)
        library.finished("j1", error: nil)
        let url = try #require(library.playableURL("j1"))
        await library.remove("j1")
        #expect(library.title("j1") == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(library.artwork("j1") == nil)
    }

    @Test func removeAllEmptiesTheShelf() async {
        await started("j1")
        await started("j2")
        await library.removeAll()
        #expect(library.shelf.titles.isEmpty)
    }

    @Test func playedPositionsAreKeptUntilSent() async {
        await started()
        library.played("j1", positionTicks: 500, sent: false)
        #expect(library.shelf.unsent.map(\.id) == ["j1"])
        #expect(library.title("j1")?.positionTicks == 500)
        library.played("j1", positionTicks: 600, sent: true)
        #expect(library.shelf.unsent.isEmpty)
    }

    @Test func theShelfIsKeptInItsFolder() async {
        await started()
        let reopened = OfflineLibrary(directory: folder, sessions: nil, artwork: churn)
        #expect(reopened.title("j1")?.name == "Arrival")
    }

    @Test(arguments: [
        ("/.nofollow\(URL.homeDirectory.path)/Library/x.movpkg", "Library/x.movpkg"),
        ("\(URL.homeDirectory.path)/Documents/a.mp4", "Documents/a.mp4"),
        ("/elsewhere/a.mp4", "/elsewhere/a.mp4"),
    ])
    func pathsAreKeptRelativeToHome(_ path: String, _ expected: String) {
        #expect(OfflineLibrary.homeRelative(URL(filePath: path)) == expected)
    }
}

#if os(iOS)  // The Live Activity is iPhone and iPad only.
@MainActor
@Suite struct LiveActivityTests {
    typealias Item = OnItsWaySummary.Item
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func summary(_ items: [Item], more: Int = 0) -> OnItsWaySummary { OnItsWaySummary(items: items, more: more) }

    @Test func theSameTitlesAtTheSameStagesNeedNoUpdate() {
        let a = summary([Item(key: "a", title: "A", stage: .downloading, progress: 0.50, finishes: now, started: now)])
        let b = summary([Item(key: "a", title: "A", stage: .downloading, progress: 0.53, finishes: now.addingTimeInterval(30), started: now)])
        #expect(OnItsWayActivity.close(a, b))
    }

    @Test func aNewStageNeedsAnUpdate() {
        let a = summary([Item(key: "a", title: "A", stage: .downloading)])
        let b = summary([Item(key: "a", title: "A", stage: .importing)])
        #expect(!OnItsWayActivity.close(a, b))
    }

    @Test func progressMovingFivePercentNeedsAnUpdate() {
        let a = summary([Item(key: "a", title: "A", stage: .downloading, progress: 0.50)])
        let b = summary([Item(key: "a", title: "A", stage: .downloading, progress: 0.56)])
        #expect(!OnItsWayActivity.close(a, b))
    }

    @Test func anEstimateMovingAMinuteNeedsAnUpdate() {
        let a = summary([Item(key: "a", title: "A", stage: .downloading, finishes: now)])
        let b = summary([Item(key: "a", title: "A", stage: .downloading, finishes: now.addingTimeInterval(90))])
        #expect(!OnItsWayActivity.close(a, b))
    }

    @Test func otherTitlesOrMoreOfThemNeedAnUpdate() {
        let a = summary([Item(key: "a", title: "A", stage: .finding)])
        #expect(!OnItsWayActivity.close(a, summary([Item(key: "b", title: "B", stage: .finding)])))
        #expect(!OnItsWayActivity.close(a, summary([Item(key: "a", title: "A", stage: .finding)], more: 1)))
        #expect(!OnItsWayActivity.close(a, summary([Item(key: "a", title: "A", stage: .finding),
                                                    Item(key: "b", title: "B", stage: .finding)])))
    }

    @Test func datesAreNearWithinAMinute() {
        #expect(OnItsWayActivity.near(nil, nil))
        #expect(OnItsWayActivity.near(now, now.addingTimeInterval(59)))
        #expect(!OnItsWayActivity.near(now, now.addingTimeInterval(61)))
        #expect(!OnItsWayActivity.near(now, nil))
        #expect(!OnItsWayActivity.near(nil, now))
    }

    @Test func debugBuildsUseDevelopmentPushTokens() {
        #if DEBUG
        #expect(LiveActivityRegistration.Environment.thisBuild == .development)
        #else
        #expect(LiveActivityRegistration.Environment.thisBuild == .production)
        #endif
    }
}
#endif

@Suite struct DownloadTimeLeftTests {
    @Test(arguments: [(30, "1 min left"), (600, "10 min left"), (3_900, "1 hr, 5 min left")])
    func timeLeftReadsNaturally(_ seconds: Int, _ expected: String) {
        #expect(Arrival.Status.left(seconds) == expected)
    }
}
