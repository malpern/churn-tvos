import Foundation

extension String {
    /// Over why something won't play. A link or Siri can ask for a title
    /// before anything knows its name.
    static func cannotPlay(_ title: String) -> String {
        title.isEmpty ? String(localized: "Can't play this") : String(localized: "Can't play \(title)")
    }
}
