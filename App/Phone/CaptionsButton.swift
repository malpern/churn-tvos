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

/// Captions on or off for what plays next, under Play on a title page: a tap
/// turns them on or off. iPhone's player has no place for it; captions it
/// draws follow this setting.
struct CaptionsButton: View {
    @State private var choice = CaptionsChoice.shared

    var body: some View {
        Button {
            choice.set(!choice.on)
        } label: {
            ActionLabel(choice.on ? Text("Captions On") : Text("Captions Off"), highlighted: choice.on) {
                Image(systemName: choice.on ? "captions.bubble.fill" : "captions.bubble")
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .sensoryFeedback(.selection, trigger: choice.on)
        .accessibilityLabel(Text("Captions"))
        .accessibilityValue(Text(choice.on ? "On" : "Off"))
        .accessibilityAddTraits(choice.on ? .isSelected : [])
    }
}

/// A secondary action under Play: a round glass button with a short caption
/// beneath, sharing a row with the others.
struct ActionLabel<Icon: View>: View {
    let title: Text
    var highlighted = false
    let icon: Icon

    init(_ title: Text, highlighted: Bool = false, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.highlighted = highlighted
        self.icon = icon()
    }

    var body: some View {
        VStack(spacing: 6) {
            icon
                .font(.title3)
                .foregroundStyle(highlighted ? Brand.accent : .primary)
                .frame(width: 54, height: 54)
                .glassEffect(.regular.interactive(), in: .circle)
            title
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(width: 84)
        .contentShape(.rect)
    }
}
