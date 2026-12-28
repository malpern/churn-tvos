import Foundation

/// Finds Churn without anyone typing its address on the TV.
///
/// It tries, in order: the address this Apple TV used before; one built into
/// the app (`ChurnServer` in Info.plist, empty in the public repo); and the
/// short name `churn` on the tailnet. Tailscale resolves short names on its
/// devices, and Churn's tailnet node answers `http://churn` with a redirect to
/// its HTTPS address, so following the redirect gives the address to use.
/// A candidate counts only if `/api/v1/meta` says it's a Churn this app can use.
public struct ServerDiscovery: Sendable {
    let transport: any HTTPTransport
    let timeout: TimeInterval

    public init(transport: any HTTPTransport = URLSessionTransport(), timeout: TimeInterval = 5) {
        self.transport = transport
        self.timeout = timeout
    }

    /// Churn's usual name for its node on a tailnet.
    public static let tailnetName = "churn"

    /// What to try, most specific first, without repeats.
    public static func candidates(saved: String?, builtIn: String?) -> [URL] {
        var urls: [URL] = []
        for text in [saved, builtIn].compactMap({ $0 }) { urls += typed(text) }
        #if DEBUG
        // CHURN_NO_TAILNET=1: as on a network where nothing is called churn,
        // to try finding a Mac at home from a Mac that is on a tailnet.
        if ProcessInfo.processInfo.environment["CHURN_NO_TAILNET"] == "1" { return urls }
        #endif
        urls.append(URL(string: "http://\(tailnetName)")!)
        var seen = Set<URL>()
        return urls.filter { seen.insert($0).inserted }
    }

    /// The port a Churn answers on when nothing stands in front of it, as on a Mac.
    static let usualPort = 4000

    /// What someone typed: as given, and for an address that only means
    /// something at home, also over http. There a tailnet node redirects to its
    /// HTTPS address, and a Mac sharing films answers on Churn's own port.
    /// Anything that could be on the internet is only ever tried over HTTPS.
    public static func typed(_ text: String) -> [URL] {
        guard let url = ChurnClient.parseAddress(text) else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("://"), let host = url.host(), isAtHome(host) else { return [url] }
        var plain = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        plain.scheme = "http"
        var urls = [url, plain.url!]
        if plain.port == nil {
            plain.port = usualPort
            urls.append(plain.url!)
        }
        return urls
    }

    /// A bare name, a `.local` one, or a private IPv4 address.
    static func isAtHome(_ host: String) -> Bool {
        let host = host.lowercased()
        if host.contains(":") { return false }
        if !host.contains(".") || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else { return false }
        return a == 10 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b)) || (a == 169 && b == 254)
    }

    /// The first candidate that is a Churn this app can use, as its base URL.
    /// `stayingPut`: only where it was said to be. For an address nobody typed
    /// or chose (a sign on the network, a link): it was checked to be at home,
    /// and a redirect mustn't lead away from there.
    public func find(_ candidates: [URL], stayingPut: Bool = false) async -> URL? {
        for candidate in candidates {
            if Task.isCancelled { return nil }
            if let found = await resolve(candidate),
               !stayingPut || found.host()?.lowercased() == candidate.host()?.lowercased() { return found }
        }
        return nil
    }

    /// Follows any redirect from `candidate` and checks what it lands on.
    public func resolve(_ candidate: URL) async -> URL? {
        var request = URLRequest(url: candidate)
        request.timeoutInterval = timeout
        guard let (_, response) = try? await transport.send(request),
              let landed = response.url,
              let base = Self.base(of: landed) else { return nil }
        let client = ChurnClient(baseURL: base, transport: transport)
        guard let meta = try? await client.meta(), (try? Compatibility.check(meta)) != nil else { return nil }
        return base
    }

    /// Scheme, host and port only.
    static func base(of url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host != nil else { return nil }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}
