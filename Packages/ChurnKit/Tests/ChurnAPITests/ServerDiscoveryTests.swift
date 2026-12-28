@testable import ChurnAPI
import Foundation
import Testing

/// A small pretend network: each URL either redirects, answers, or is unreachable.
private struct FakeNetwork: HTTPTransport {
    enum Reply: Sendable { case redirect(String), answer(Int, String) }
    let replies: [String: Reply]

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var url = request.url!
        var hops = 0
        while hops < 5, case let .redirect(to)? = replies[url.absoluteString] {
            url = URL(string: to)!
            hops += 1
        }
        guard case let .answer(status, body)? = replies[url.absoluteString] else { throw URLError(.cannotFindHost) }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private let churnMeta = #"{"api":{"versions":[1],"current":1},"features":["device-pairing","playback-client-tvos"]}"#
private let oldMeta = #"{"api":{"versions":[1],"current":1},"features":["device-pairing"]}"#

private func network(_ replies: [String: FakeNetwork.Reply]) -> ServerDiscovery {
    ServerDiscovery(transport: FakeNetwork(replies: replies))
}

@Suite struct FindingChurn {
    @Test func theTailnetNameRedirectsToTheHTTPSAddress() async {
        let found = await network([
            "http://churn": .redirect("https://churn.example.ts.net/"),
            "https://churn.example.ts.net/": .answer(200, "<html>"),
            "https://churn.example.ts.net/api/v1/meta": .answer(200, churnMeta),
        ]).find(ServerDiscovery.candidates(saved: nil, builtIn: nil))
        #expect(found == URL(string: "https://churn.example.ts.net"))
    }

    /// A sign on the network, or a link, says it's at home; it stays there.
    @Test func anAddressNobodyTypedCantLeadAway() async {
        let network = network([
            "http://mac.local:4000": .redirect("https://elsewhere.example/"),
            "https://elsewhere.example/": .answer(200, "<html>"),
            "https://elsewhere.example/api/v1/meta": .answer(200, churnMeta),
            "http://Real.local:4000": .answer(200, "<html>"),
            "http://Real.local:4000/api/v1/meta": .answer(200, churnMeta),
        ])
        #expect(await network.find([URL(string: "http://mac.local:4000")!], stayingPut: true) == nil)
        #expect(await network.find([URL(string: "http://Real.local:4000")!], stayingPut: true) != nil)
    }

    @Test func aBuiltInAddressComesFirst() async {
        let found = await network([
            "https://media.example.net": .answer(200, "<html>"),
            "https://media.example.net/api/v1/meta": .answer(200, churnMeta),
            "http://churn": .redirect("https://churn.example.ts.net/"),
            "https://churn.example.ts.net/": .answer(200, "<html>"),
            "https://churn.example.ts.net/api/v1/meta": .answer(200, churnMeta),
        ]).find(ServerDiscovery.candidates(saved: nil, builtIn: "media.example.net"))
        #expect(found == URL(string: "https://media.example.net"))
    }

    @Test func anUnreachableCandidateFallsThrough() async {
        let found = await network([
            "http://churn": .redirect("https://churn.example.ts.net/"),
            "https://churn.example.ts.net/": .answer(200, "<html>"),
            "https://churn.example.ts.net/api/v1/meta": .answer(200, churnMeta),
        ]).find(ServerDiscovery.candidates(saved: "old.example.net", builtIn: nil))
        #expect(found == URL(string: "https://churn.example.ts.net"))
    }

    @Test func somethingElseCalledChurnIsNotChurn() async {
        let found = await network([
            "http://churn": .answer(200, "<html>a printer</html>"),
            "http://churn/api/v1/meta": .answer(404, "not found"),
        ]).find(ServerDiscovery.candidates(saved: nil, builtIn: nil))
        #expect(found == nil)
    }

    @Test func aChurnTooOldForTheAppIsPassedOver() async {
        let found = await network([
            "http://churn": .redirect("https://churn.example.ts.net/"),
            "https://churn.example.ts.net/": .answer(200, "<html>"),
            "https://churn.example.ts.net/api/v1/meta": .answer(200, oldMeta),
        ]).find(ServerDiscovery.candidates(saved: nil, builtIn: nil))
        #expect(found == nil)
    }

    @Test func nothingAnswers() async {
        #expect(await network([:]).find(ServerDiscovery.candidates(saved: nil, builtIn: nil)) == nil)
    }
}

@Suite struct DiscoveryCandidates {
    @Test func savedThenBuiltInThenTheTailnetName() {
        let urls = ServerDiscovery.candidates(saved: "a.example.net", builtIn: "https://b.example.net/").map(\.absoluteString)
        #expect(urls == ["https://a.example.net", "https://b.example.net", "http://churn"])
    }

    @Test func noRepeatsAndNoBlanks() {
        let urls = ServerDiscovery.candidates(saved: "churn", builtIn: "  ").map(\.absoluteString)
        #expect(urls == ["https://churn", "http://churn", "http://churn:4000"])
    }

    @Test func onlyAHomeAddressIsAlsoTriedInTheOpen() {
        func typed(_ text: String) -> [String] { ServerDiscovery.typed(text).map(\.absoluteString) }
        #expect(typed("churn") == ["https://churn", "http://churn", "http://churn:4000"])
        #expect(typed("living-room.local") == ["https://living-room.local", "http://living-room.local", "http://living-room.local:4000"])
        #expect(typed("192.168.1.5:4000") == ["https://192.168.1.5:4000", "http://192.168.1.5:4000"])
        #expect(typed("172.31.0.9:80").count == 2)
        #expect(typed("http://churn") == ["http://churn"])
        // Never in the open where it could cross the internet.
        for far in ["churn.example.net", "8.8.8.8", "172.32.0.1", "10.example.net", "10.1.2.3.example.net", "local.example.net"] {
            #expect(typed(far) == ["https://\(far)"])
        }
    }
}
