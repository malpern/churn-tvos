import SwiftUI
import UIKit

extension Brand {
    /// The phone's accent: the wordmark's peach in Dark Mode, a deeper amber
    /// in Light Mode, where peach on white can't be read.
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.878, blue: 0.761, alpha: 1)
            : UIColor(red: 0.66, green: 0.36, blue: 0.13, alpha: 1)
    })
    /// Text on a filled accent button.
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.067, green: 0.067, blue: 0.067, alpha: 1) : .white
    })
}

/// What this device is called in the app's sentences, "iPhone" or "iPad",
/// so an iPad isn't told to approve "this iPhone".
enum ThisDevice {
    @MainActor static var name: String { UIDevice.current.model }
}
