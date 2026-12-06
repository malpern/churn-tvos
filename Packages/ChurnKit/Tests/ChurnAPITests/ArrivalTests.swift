import Foundation
import Testing
@testable import ChurnAPI

private func result(_ kind: SearchResult.Kind = .movie, id: Int = 1, title: String = "Dune") -> SearchResult {
    SearchResult(key: kind == .movie ? "movie:\(id)" : "series:\(id)", kind: kind, title: title, year: 2021,
                 overview: nil, imageUrl: nil, inLibrary: false, available: false,
                 tmdbId: kind == .movie ? id : nil, tvdbId: kind == .series ? id : nil, genres: nil)
}

private func download(_ status: Download.Status, _ progress: Double = 0) -> Download {
    Download(key: "d", kind: .movie, title: "Dune", tmdbId: 1, tvdbId: nil, status: status, progress: progress, timeLeft: "00:12:30")
}

private let day: TimeInterval = 86_400
private let t0 = Date(timeIntervalSince1970: 1_796_000_000)

@Suite struct ArrivalStatus {
    private let movie = Arrival(result(), at: t0)

    @Test func theLibraryWins() {
        #expect(movie.status(step: .finding, download: download(.downloading, 50), inLibrary: true) == .ready)
    }

    @Test func whatTheAppIsDoingComesBeforeChurnsDownload() {
        #expect(movie.status(step: .starting, download: nil, inLibrary: false) == .fetching(.starting))
    }

    @Test func aDownloadShowsItsProgress() {
        #expect(movie.status(step: nil, download: download(.downloading, 42), inLibrary: false)
                == .downloading(progress: 0.42, secondsLeft: 750))
        #expect(movie.status(step: nil, download: download(.queued), inLibrary: false) == .waiting)
        #expect(movie.status(step: nil, download: download(.importing, 100), inLibrary: false) == .importing)
        #expect(movie.status(step: nil, download: download(.warning), inLibrary: false) == .attention)
    }

    @Test func readsChurnsTimeLeft() {
        #expect(Download.seconds(fromClock: "01:02:03") == 3723)
        #expect(Download.seconds(fromClock: "soon") == nil)
    }

    @Test func aProblemCanBeRetried() {
        var stuck = movie
        stuck.problem = .noCopy("No indexer returned a usable release.")
        let status = stuck.status(step: nil, download: nil, inLibrary: false)
        #expect(status == .noCopy("No indexer returned a usable release."))
        #expect(status.canRetry)
    }

    @Test func aShowIsRequestedUntilSeasonsArePicked() {
        let show = Arrival(result(.series, id: 9), at: t0)
        #expect(show.status(step: nil, download: nil, inLibrary: false) == .requested)
    }
}

@Suite struct ArrivalLists {
    @Test func askingAgainMovesItToTheFrontAndClearsTheProblem() {
        var list = ArrivalList()
        list.add(result(id: 1), at: t0)
        list.add(result(id: 2), at: t0)
        list.update("movie:1") { $0.problem = .failed("x") }
        list.add(result(id: 1), at: t0 + 60)
        #expect(list.items.map(\.key) == ["movie:1", "movie:2"])
        #expect(list["movie:1"]?.problem == nil)
    }

    @Test func arrivingIsReportedOnce() {
        var list = ArrivalList()
        list.add(result(id: 1), at: t0)
        list.add(result(id: 2), at: t0)
        let first = list.arrived({ $0.tmdbId == 1 }, at: t0 + day)
        #expect(first.map(\.key) == ["movie:1"])
        #expect(list.arrived({ $0.tmdbId == 1 }, at: t0 + 2 * day).isEmpty)
        #expect(list.unseenReady.map(\.key) == ["movie:1"])
    }

    @Test func pruningDropsWatchedAndOldTitles() {
        var list = ArrivalList()
        list.add(result(id: 1), at: t0)                    // ready, watched
        list.add(result(id: 2), at: t0)                    // ready four days ago
        list.add(result(id: 3), at: t0)                    // ready yesterday
        list.add(result(id: 4), at: t0 - 31 * day)         // never arrived
        list.add(result(id: 5), at: t0 - 2 * day)          // still on its way
        list.arrived({ [1, 2].contains($0.tmdbId) }, at: t0 - 4 * day)
        list.arrived({ $0.tmdbId == 3 }, at: t0 - day)
        list.update("movie:1") { $0.seen = true }
        list.prune(at: t0)
        #expect(Set(list.items.map(\.key)) == ["movie:3", "movie:5"])
    }

    @Test func survivesBeingSaved() throws {
        var list = ArrivalList()
        list.add(result(.series, id: 7, title: "The Bear"), at: t0)
        list.update("series:7") { $0.problem = .noCopy(nil) }
        let copy = try JSONDecoder().decode(ArrivalList.self, from: JSONEncoder().encode(list))
        #expect(copy == list)
    }
}
