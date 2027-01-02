import Foundation
import Synchronization
import Testing
@testable import ChurnAPI

private let movie = try! JSONDecoder().decode(SearchResult.self, from: Data(
    #"{"key":"movie:438631","kind":"movie","title":"Dune","year":2021,"inLibrary":false,"tmdbId":438631}"#.utf8))

private func releases(_ state: String, fetchedAt: String = "2026-12-06T12:00:00.000Z", groups: String = "[]", detail: String? = nil) -> FakeTransport.Canned {
    let detailJSON = detail.map { #","detail":"\#($0)""# } ?? ""
    return ok(#"{"state":"\#(state)","fetchedAt":"\#(fetchedAt)","groups":\#(groups)\#(detailJSON),"refreshing":false}"#)
}

private func group(_ tier: Int, _ releases: [(String, Bool)]) -> String {
    let items = releases.map { #"{"id":"\#($0.0)","title":"r \#($0.0)","canGrab":\#($0.1),"seeders":10}"# }
    return #"{"tier":\#(tier),"label":"t\#(tier)","releases":[\#(items.joined(separator: ","))]}"#
}

private let added = ok(#"{"status":"added","service":"radarr","title":"Dune","id":42,"searching":true}"#)
private let grabbed = ok(#"{"status":"grabbed","title":"Dune"}"#)
private let noon = Date(timeIntervalSince1970: 1_796_558_400) // 2026-12-06T12:00:00Z

private func fetcher(_ transport: FakeTransport, now: Date = noon) -> MovieFetcher {
    MovieFetcher(client: ChurnClient(baseURL: base, token: "t", transport: transport),
                 patience: .seconds(10), sleep: { _ in }, now: { now })
}

private func paths(_ transport: FakeTransport) -> [String] {
    transport.requests.map { "\($0.httpMethod ?? "GET") \($0.url!.path)" }
}

@Suite struct GettingAMovie {
    @Test func oneTimeMovieChoiceReachesTheRequest() async throws {
        let groups = "[\(group(3, [("uhd", true)])),\(group(2, [("hd", true)]))]"
        let transport = FakeTransport([added, releases("ready", groups: groups), grabbed])
        _ = try await fetcher(transport).fetch(movie, quality: .saveSpace)
        let body = try #require(transport.requests.last?.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"releaseId":"hd"}"#)
    }

    @Test func requestsWaitsForTheSearchAndStartsTheBestRelease() async throws {
        let transport = FakeTransport([
            added,
            releases("searching"),
            releases("ready", groups: "[\(group(3, [("aaa", true)])),\(group(2, [("bbb", false), ("ccc", true)]))]"),
            grabbed,
        ])
        let steps = Mutex<[FetchStep]>([])
        let outcome = try await fetcher(transport).fetch(movie) { step in steps.withLock { $0.append(step) } }
        #expect(outcome == .started(movieId: 42))
        #expect(steps.withLock { $0 } == [.requesting, .finding, .starting])
        #expect(paths(transport) == [
            "POST /api/v1/requests",
            "GET /api/v1/library/movies/42/releases",
            "GET /api/v1/library/movies/42/releases",
            "POST /api/v1/library/movies/42/releases/grab",
        ])
        // 1080p before 4K, and the first one Churn can send.
        let body = try #require(transport.requests.last?.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"releaseId":"ccc"}"#)
    }

    @Test func noAnswerIsToldApartFromARefusal() {
        func unknown(_ error: any Error) -> Bool { ChurnClient.mayHaveHappened(despite: error) }
        #expect(unknown(URLError(.networkConnectionLost)) && unknown(URLError(.timedOut)))
        #expect(unknown(ChurnError.http(status: 502, code: "download_unconfirmed", message: nil)))
        #expect(!unknown(URLError(.notConnectedToInternet)) && !unknown(ChurnError.http(status: 502, code: "unreachable", message: nil)))
        #expect(!unknown(CancellationError()))
    }

    @Test func aCinemaCopyIsNotStartedUntilItWillDo() async throws {
        let only = releases("ready", groups: #"[{"tier":2,"label":"t","releases":[{"id":"ts","title":"Dune.1080p.HDTS.x264","canGrab":true,"seeders":500,"cam":true}]}]"#)
        let first = FakeTransport([added, only])
        #expect(try await fetcher(first).fetch(movie) == .cinemaOnly(movieId: 42))
        #expect(!paths(first).contains { $0.hasSuffix("/grab") })
        let second = FakeTransport([added, only, grabbed])
        #expect(try await fetcher(second).fetch(movie, cinema: true) == .started(movieId: 42))
        #expect(paths(second).last == "POST /api/v1/library/movies/42/releases/grab")
    }

    private let cinemaOnly = #"[{"tier":2,"label":"t","releases":[{"id":"ts","title":"Dune.1080p.HDTS.x264","canGrab":true,"seeders":500,"cam":true}]}]"#
    private let proper = #"[{"tier":2,"label":"t","releases":[{"id":"web","title":"Dune.1080p.WEB-DL.H.264","canGrab":true,"seeders":5,"cam":false}]}]"#

    @Test func anOldSearchIsRunAgainBeforeACinemaCopyIsTaken() async throws {
        let transport = FakeTransport([added, releases("ready", fetchedAt: "2026-11-01T12:00:00Z", groups: cinemaOnly),
                                       releases("ready", groups: proper), grabbed])
        #expect(try await fetcher(transport).fetch(movie, cinema: true) == .started(movieId: 42))
        #expect(paths(transport).contains("POST /api/v1/library/movies/42/releases/refresh"))
        #expect(paths(transport).last == "POST /api/v1/library/movies/42/releases/grab")
    }

    @Test func aFailedNewSearchKeepsTheCinemaCopyThatWillDo() async throws {
        let transport = FakeTransport([added, releases("ready", fetchedAt: "2026-11-01T12:00:00Z", groups: cinemaOnly),
                                       releases("error", detail: "Prowlarr is down."), grabbed])
        #expect(try await fetcher(transport).fetch(movie, cinema: true) == .started(movieId: 42))
    }

    @Test func lookingAgainSearchesHoweverNewTheLastSearchIs() async throws {
        let transport = FakeTransport([added, releases("ready", groups: cinemaOnly), releases("ready", groups: proper), grabbed])
        #expect(try await fetcher(transport).fetch(movie, again: true) == .started(movieId: 42))
        #expect(paths(transport).contains("POST /api/v1/library/movies/42/releases/refresh"))
    }

    @Test func stoppingADownloadAsksChurnTo() async throws {
        let transport = FakeTransport([ok(#"{"status":"cancelled","service":"radarr","queueRemoved":1}"#)])
        try await ChurnClient(baseURL: base, token: "t", transport: transport).cancelMovieDownload(movieId: 42)
        #expect(paths(transport) == ["DELETE /api/v1/library/movies/radarr/42/download"])
    }

    @Test func nothingToDownloadSaysSo() async throws {
        let transport = FakeTransport([added, releases("ready", detail: "No indexer returned a usable release.")])
        let outcome = try await fetcher(transport).fetch(movie)
        #expect(outcome == .noCopy(movieId: 42, detail: "No indexer returned a usable release."))
    }

    @Test func anOldEmptySearchIsRunAgain() async throws {
        let transport = FakeTransport([
            ok(#"{"status":"already_exists","service":"radarr","title":"Dune","id":42}"#),
            releases("ready", fetchedAt: "2026-11-01T12:00:00Z"),
            releases("searching"),
            releases("ready", groups: "[\(group(1, [("ddd", true)]))]"),
            grabbed,
        ])
        let outcome = try await fetcher(transport).fetch(movie)
        #expect(outcome == .started(movieId: 42))
        #expect(paths(transport)[2] == "POST /api/v1/library/movies/42/releases/refresh")
    }

    @Test func aRecentEmptySearchIsNotRunAgain() async throws {
        let transport = FakeTransport([added, releases("ready", fetchedAt: "2026-12-06T11:00:00Z")])
        #expect(try await fetcher(transport).fetch(movie) == .noCopy(movieId: 42, detail: nil))
        #expect(transport.requests.count == 2)
    }

    @Test func aSearchThatNeverFinishesGivesUp() async throws {
        let transport = FakeTransport([added] + Array(repeating: releases("searching"), count: 6))
        #expect(try await fetcher(transport).fetch(movie) == .noCopy(movieId: 42, detail: nil))
        #expect(transport.requests.count == 7) // the request, then 1 + 10 s / 2 s polls
    }

    @Test func aRefusedGrabIsAnError() async {
        let transport = FakeTransport([
            added,
            releases("ready", groups: "[\(group(2, [("eee", true)]))]"),
            .init(status: 507, body: #"{"error":{"code":"disk_share_full","message":"Your share of the disk is full."}}"#),
        ])
        await #expect(throws: ChurnError.http(status: 507, code: "disk_share_full", message: "Your share of the disk is full.")) {
            try await fetcher(transport).fetch(movie)
        }
    }
}

@Suite struct PickingForAppleTV {
    /// (title, seeders, GB)
    private func list(_ groups: [(Int, [(String, Int, Double)])], grabbable: Bool = true) throws -> ReleaseList {
        let json = groups.map { tier, releases in
            let items = releases.enumerated().map { i, r in
                #"{"id":"\#(tier)-\#(i)","title":"\#(r.0)","canGrab":\#(grabbable),"seeders":\#(r.1),"sizeBytes":\#(r.2 * 1e9),"protocol":"torrent"}"#
            }
            return #"{"tier":\#(tier),"label":"t","releases":[\#(items.joined(separator: ","))]}"#
        }
        return try JSONDecoder().decode(ReleaseList.self, from: Data(#"{"state":"ready","groups":[\#(json.joined(separator: ","))]}"#.utf8))
    }

    private let web4K = ("Dune.2021.2160p.WEB-DL.DV.HDR.DDP5.1.Atmos.H.265-GRP", 40, 18.0)
    private let web1080 = ("Dune.2021.1080p.WEB-DL.DDP5.1.H.264-GRP", 80, 7.0)

    /// Ones filmed in a cinema, as Churn marks them, beside proper ones.
    private func withCinema(_ cinema: [(Int, String)], proper: [(Int, String)] = []) throws -> ReleaseList {
        let groups = (cinema.map { ($0.0, $0.1, true) } + proper.map { ($0.0, $0.1, false) }).map { tier, title, cam in
            #"{"tier":\#(tier),"label":"t","releases":[{"id":"\#(title)","title":"\#(title)","canGrab":true,"seeders":500,"sizeBytes":4e9,"protocol":"torrent","cam":\#(cam)}]}"#
        }
        return try JSONDecoder().decode(ReleaseList.self, from: Data(#"{"state":"ready","groups":[\#(groups.joined(separator: ","))]}"#.utf8))
    }

    @Test(arguments: [(2, "Film.1080p.WEB-DL.DTS.x264"), (1, "Film.720p.WEB-DL.x264"), (0, "Film.DVDRip.XviD")])
    func aProperCopyBeatsOneFilmedInACinema(tier: Int, title: String) throws {
        let list = try withCinema([(3, "Film.2160p.HDTS.x265"), (2, "Film.1080p.HDTS.x264")], proper: [(tier, title)])
        #expect(list.best()?.title == title)
        #expect(list.best(cinema: true)?.title == title)
    }

    @Test func oneFilmedInACinemaIsOnlyTakenWhenAskedFor() throws {
        let list = try withCinema([(2, "Film.1080p.HDCAM.x264")])
        #expect(list.best() == nil)
        #expect(list.best(cinema: true)?.title == "Film.1080p.HDCAM.x264")
    }

    @Test func a4KWebReleaseOnA4KTV() throws {
        let l = try list([(2, [web1080]), (3, [web4K])])
        #expect(l.best(screen4K: true)?.title == web4K.0)
        #expect(l.best(screen4K: false)?.title == web1080.0)
    }

    @Test func noDolbyVisionDiscRemuxOrHuge4K() throws {
        let remux = ("Dune.2021.2160p.UHD.BluRay.REMUX.DV.HDR.HEVC.TrueHD.7.1-GRP", 90, 70.0)
        let huge = ("Dune.2021.2160p.BluRay.x265.HDR-GRP", 50, 55.0)
        #expect(try list([(2, [web1080]), (3, [remux, huge])]).best()?.title == web1080.0)
    }

    @Test func videoThatNeedsConvertingComesLast() throws {
        let av1 = ("Dune.2021.1080p.WEB.AV1.Opus-GRP", 300, 4.0)
        let tenBitH264 = ("Dune.2021.1080p.BluRay.10bit.x264-GRP", 200, 9.0)
        let h720 = ("Dune.2021.720p.WEB.h264-GRP", 30, 3.0)
        #expect(try list([(2, [av1, tenBitH264]), (1, [h720])]).best()?.title == h720.0)
    }

    @Test func dtsIsFineButPlainAudioFirst() throws {
        let dts = ("Dune.2021.1080p.BluRay.DTS-HD.MA.5.1.x264-GRP", 300, 12.0)
        #expect(try list([(2, [dts, web1080])]).best()?.title == web1080.0)
        #expect(try list([(2, [dts])]).best()?.title == dts.0)
    }

    @Test func aDeadSwarmIsPassedOver() throws {
        let dead4K = ("Dune.2021.2160p.WEB-DL.HDR.H.265-GRP", 3, 18.0)
        #expect(try list([(2, [web1080]), (3, [dead4K])]).best()?.title == web1080.0)
    }

    @Test func somethingRatherThanNothing() throws {
        let lonely = ("Dune.2021.1080p.WEB.AV1-GRP", 1, 4.0)
        #expect(try list([(2, [lonely])]).best()?.title == lonely.0)
        #expect(try list([(2, [lonely])], grabbable: false).best() == nil)
    }

    @Test func readsNamesTheWayChurnDoes() {
        #expect(AppleTVPick.playback("Show.S01.2160p.WEB.DV.H.265") == .direct)
        #expect(AppleTVPick.playback("Movie.1080p.BluRay.TrueHD.x264") == .audioConversion)
        #expect(AppleTVPick.playback("Movie.1080p.BluRay") == .unknown)
        #expect(AppleTVPick.playback("Movie.2160p.UHD.BluRay.REMUX.DV.HEVC") == .conversion)
        #expect(AppleTVPick.playback("Movie.1080p.XviD") == .conversion)
        #expect(AppleTVPick.playback("Movie.1080p.Hi10P.x264") == .conversion)
    }
}
