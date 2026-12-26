import Foundation

/// Churn's own settings page on the web, for admins. The iPhone, iPad and Mac
/// apps change most of it themselves; a TV can't, as anyone in the room can
/// use it, so it says where to go.
enum WebSettings {
    static func url(for server: URL) -> URL? {
        var text = server.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return URL(string: text + "/#/settings")
    }

    /// The address to show where there's nothing to tap, as on the TV.
    static func shortAddress(for server: URL) -> String? {
        url(for: server).map { $0.absoluteString.replacingOccurrences(of: "https://", with: "") }
    }
}
