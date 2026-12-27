import AVFoundation
import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// Getting a trailer from a Churn of each test's own, up to where it plays.
@MainActor
@Suite struct TrailerTests {
    private let churn = StubChurn()
    private let movie = TrailerOf(kind: .movie, title: "Arrival", tmdbId: 7)

    private func session() -> TrailerSession {
        TrailerSession(movie, client: ChurnClient(baseURL: StubChurn.baseURL, transport: churn), askingEvery: .milliseconds(5))
    }

    private func answer(_ file: String, url: String? = nil) {
        var json: [String: Any] = ["state": "ok", "youtubeId": "abcdefghijk", "file": file]
        json["fileUrl"] = url
        churn.answer("POST trailers/movie/7", json)
    }

    private func playing(_ session: TrailerSession) -> String? {
        (session.player?.currentItem?.asset as? AVURLAsset)?.url.absoluteString
    }

    private func hasFailed(_ session: TrailerSession) -> Bool {
        if case .failed = session.stage { true } else { false }
    }

    @Test func aTrailerIsWaitedForThenPlays() async throws {
        answer("fetching")
        let session = session()
        let start = Task { await session.start() }
        while churn.requests.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(session.player == nil)
        #expect(!session.isMoving)
        answer("ready", url: "/api/trailers/file/abcdefghijk")
        await start.value
        #expect(playing(session) == "https://churn.test/api/trailers/file/abcdefghijk")
        session.stop()
        #expect(session.player == nil)
    }

    @Test(arguments: ["failed", "off"]) func oneThatCannotBeFetchedSaysSo(_ file: String) async {
        answer(file)
        let session = session()
        await session.start()
        #expect(hasFailed(session))
    }

    @Test func churnOutOfReachSaysSo() async {
        churn.offline = true
        let session = session()
        await session.start()
        #expect(hasFailed(session))
    }

    /// Closed while waiting: it stops asking, and there is nothing to report.
    @Test func closingWhileWaitingIsNotAFailure() async throws {
        answer("fetching")
        let session = session()
        let start = Task { await session.start() }
        while churn.requests.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        start.cancel()
        await start.value
        #expect(!hasFailed(session))
    }
}
