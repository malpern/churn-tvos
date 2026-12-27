import Sparkle
import SwiftUI

/// New versions of the app, which bring the matching server with them.
@MainActor
final class Updates {
    /// Builds without an update key are for trying out, and stay as they are.
    private let controller: SPUStandardUpdaterController?

    init(bundle: Bundle = .main) {
        let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        controller = key.isEmpty ? nil : SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var available: Bool { controller != nil }
    func check() { controller?.checkForUpdates(nil) }
}

struct UpdateButton: View {
    let updates: Updates
    var body: some View {
        Button("Check for Updates…") { updates.check() }.disabled(!updates.available)
    }
}
