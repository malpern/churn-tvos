import ChurnPlayback
import SwiftUI

/// The captions setting as SwiftUI state, kept in step with the player and the
/// other controls that change it.
@MainActor @Observable
final class CaptionsChoice {
    static let shared = CaptionsChoice()
    private(set) var on = CaptionPreference.current.on
    @ObservationIgnored private var token: (any NSObjectProtocol)?

    private init() {
        token = NotificationCenter.default.addObserver(forName: CaptionPreference.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CaptionsChoice.shared.on = CaptionPreference.current.on }
        }
    }

    func set(_ on: Bool) {
        var next = CaptionPreference.current
        next.on = on
        CaptionPreference.current = next
    }

    var binding: Binding<Bool> { Binding(get: { self.on }, set: { self.set($0) }) }
}

/// Captions on or off for what plays next, under Play on a title page. iPhone's
/// player has no place for it; captions it draws follow this setting.
struct CaptionsButton: View {
    @State private var choice = CaptionsChoice.shared

    var body: some View {
        Menu {
            Picker("Captions", selection: choice.binding) {
                Label("Off", systemImage: "captions.bubble").tag(false)
                Label("On", systemImage: "captions.bubble.fill").tag(true)
            }
        } label: {
            Label(choice.on ? "Captions On" : "Captions Off",
                  systemImage: choice.on ? "captions.bubble.fill" : "captions.bubble")
                .frame(maxWidth: .infinity)
                .frame(height: 30)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityLabel(Text("Captions"))
        .accessibilityValue(Text(choice.on ? "On" : "Off"))
    }
}
