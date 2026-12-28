@testable import ChurnAPI
import Foundation
import Synchronization
import Testing

@Suite struct TrailersTests {
    private final class Transport: HTTPTransport {
        let requests = Mutex<[URLRequest]>([])
        let body: String
        init(_ body: String) { self.body = body }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.withLock { $0.append(request) }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        var sent: [String] { requests.withLock { $0.map { "\($0.httpMethod ?? "GET") \($0.url!.path)?\($0.url!.query ?? "")" } } }
    }

    private func client(_ transport: Transport) -> ChurnClient {
        ChurnClient(baseURL: URL(string: "https://churn.test")!, token: "t", transport: transport)
    }

    @Test func asksByKindAndByWhateverIsKnownOfTheTitle() async throws {
        let transport = Transport(#"{"state":"ok","youtubeId":"abcdefghijk","file":"ready","fileUrl":"/api/trailers/file/abcdefghijk"}"#)
        let churn = client(transport)
        let found = try await churn.trailer(of: TrailerOf(kind: .movie, title: "A", tmdbId: 7))
        #expect(found.youtubeId == "abcdefghijk")
        #expect(found.file == .ready)
        #expect(found.fileUrl == "/api/trailers/file/abcdefghijk")
        _ = try await churn.askForTrailer(of: TrailerOf(kind: .series, title: "B", tmdbId: nil, itemId: "s1"))
        _ = try await churn.fetchTrailerEarly(of: TrailerOf(kind: .movie, title: "A", tmdbId: 7))
        #expect(transport.sent == ["GET /api/v1/trailers/movie/7?", "POST /api/v1/trailers/show/0?itemId=s1&wait=1",
                                   "POST /api/v1/trailers/movie/7?early=1"])
    }

    @Test func aTitleWithoutATrailerHasNothingToPlay() async throws {
        let none = try await client(Transport(#"{"state":"none","youtubeId":null,"file":"off"}"#))
            .trailer(of: TrailerOf(kind: .movie, title: "A", tmdbId: 7))
        #expect(none.youtubeId == nil)
    }

    /// There is still YouTube when a newer Churn says something new.
    @Test func anUnknownFileStateLeavesYouTube() throws {
        let answer = Data(#"{"state":"ok","youtubeId":"abcdefghijk","file":"dreaming"}"#.utf8)
        #expect(try JSONDecoder().decode(Trailer.self, from: answer).file == .off)
    }

    @Test func aSwitchIsTurnedOn() async throws {
        let transport = Transport(#"{"connections":[{"id":"trailers","name":"YouTube","adds":"Trailers","detail":"D","note":"N","state":"connected","methods":["switch"],"suggest":false}]}"#)
        let changed = try await client(transport).turnOn("trailers")
        #expect(changed.first?.isSwitch == true)
        #expect(changed.first?.isOn == true)
        #expect(transport.sent == ["POST /api/v1/settings/connections/trailers/on?"])
    }
}
