import ChurnAPI
import Foundation
import Testing

private final class ReportStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func onlyPinnedReportsRequireOneSessionCookie() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ReportStub.self]
    let host = UUID().uuidString.lowercased() + ".invalid"
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let client = ChurnClient(baseURL: URL(string: "https://" + host)!, transport: URLSessionTransport(session: session))
    let jar = try #require(session.configuration.httpCookieStorage)
    for path in ["/", "/api"] {
        let cookie = try #require(HTTPCookie(properties: [.domain:host, .path:path, .name:"churn_session", .value:UUID().uuidString]))
        jar.setCookie(cookie)
    }
    let cookies = try #require(jar.cookies(for: client.url("playback/items/a/stop")))
    #expect(cookies.count == 2)
    let report = PlaybackReport(positionTicks: 10, playSessionId: "s", mediaSourceId: "m", isPaused: false, playbackMethod: "hls")
    await #expect(throws: URLError.self) {
        try await client.report(itemId: "a", .stop, report, expectedCookie: cookies.first)
    }
    try await client.report(itemId: "a", .progress, report)
}
