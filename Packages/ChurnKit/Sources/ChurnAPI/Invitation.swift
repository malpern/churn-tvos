import Foundation

/// What "Open Churn" on the Get Churn page hands over: which Churn, and a pass
/// that signs this one device in, once. The page comes from the code Churn's
/// Mac app shows.
///
///     churn://connect?server=http://mini.local:4000&pass=…
public struct Invitation: Equatable, Sendable {
    public let server: URL
    public let pass: String

    public init?(url: URL) {
        guard url.scheme == DeepLink.scheme, url.host() == "connect",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let text = items.first(where: { $0.name == "server" })?.value,
              let named = URL(string: text), ["http", "https"].contains(named.scheme), named.user() == nil,
              let server = ServerDiscovery.base(of: named),
              let pass = items.first(where: { $0.name == "pass" })?.value, !pass.isEmpty else { return nil }
        self.server = server
        self.pass = pass
    }
}

/// A Mac at home running Churn's server, as it says on the network (Bonjour).
public enum HomeChurn {
    /// Also in each app's Info.plist (NSBonjourServices).
    public static let serviceType = "_churn._tcp"
    /// The TXT record's key for the address.
    public static let addressKey = "url"

    /// Only an address on this network counts: anyone on it can put up a sign,
    /// and it mustn't lead anywhere else.
    public static func address(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), ["http", "https"].contains(url.scheme),
              url.user() == nil, url.host()?.lowercased().hasSuffix(".local") == true else { return nil }
        return ServerDiscovery.base(of: url)
    }

    /// "Alexs Mac mini", from "Alexs-Mac-mini.local". Nil for a Churn that
    /// isn't a Mac at home.
    public static func macName(_ server: URL) -> String? {
        guard let host = server.host(), host.lowercased().hasSuffix(".local") else { return nil }
        return host.dropLast(6).replacingOccurrences(of: "-", with: " ")
    }
}
