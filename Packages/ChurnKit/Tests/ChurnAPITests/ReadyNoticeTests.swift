@testable import ChurnAPI
import Foundation
import Testing

@Suite struct ReadyNoticeTests {
    func arrival(_ kind: SearchResult.Kind, _ id: Int, _ title: String) -> Arrival {
        let result = SearchResult(key: "\(kind == .movie ? "movie" : "series"):\(id)", kind: kind, title: title,
                                  year: 2024, overview: nil, imageUrl: "/img/\(id)", inLibrary: false,
                                  available: false, tmdbId: kind == .movie ? id : nil,
                                  tvdbId: kind == .series ? id : nil, genres: nil)
        return Arrival(result, at: Date(timeIntervalSince1970: 0))
    }

    @Test func namedForTheTitleWithItsPoster() {
        let notice = ReadyNotice(arrival(.movie, 7, "Dune"))
        #expect(notice.title == "Dune")
        #expect(notice.body == "Ready to watch.")
        #expect(notice.imageUrl == "/img/7")
        #expect(notice.key == "movie:7")
    }

    @Test func aShowToo() {
        let notice = ReadyNotice(arrival(.series, 9, "Severance"))
        #expect(notice.title == "Severance")
        #expect(notice.key == "series:9")
    }

    @Test func oneIdPerTitleThatLeadsBackToIt() {
        let dune = ReadyNotice(arrival(.movie, 7, "Dune"))
        let up = ReadyNotice(arrival(.movie, 8, "Up"))
        #expect(dune.id != up.id)
        #expect(dune.id == ReadyNotice(arrival(.movie, 7, "Dune")).id)
        #expect(ReadyNotice.key(fromId: dune.id) == "movie:7")
        #expect(ReadyNotice.key(fromId: "something-else") == nil)
    }

    /// The payload is what Churn's `ready-alerts.ts` sends.
    @Test func aPushFromChurnAndANoticePostedHereNameTheirTitle() {
        let push: [AnyHashable: Any] = ["aps": ["thread-id": "ready"], "churnReady": ["key": "movie:329865"]]
        #expect(ReadyNotice.key(id: "8E1B-from-apple", userInfo: push) == "movie:329865")
        #expect(ReadyNotice.key(id: "ready.series:403294", userInfo: [:]) == "series:403294")
        let signIn: [AnyHashable: Any] = ["churnSignIn": ["code": "123456"]]
        #expect(ReadyNotice.key(id: "churn-sign-in-123456", userInfo: signIn) == nil)
        #expect(ReadyNotice.key(id: "x", userInfo: ["churnReady": "movie:1"]) == nil)
    }
}
