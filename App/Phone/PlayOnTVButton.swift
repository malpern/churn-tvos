import ChurnAPI
import SwiftUI

/// "Play on Apple TV" beside Watch Together. It's there while an Apple TV on
/// this Wi-Fi has Churn open, or Churn can open itself on one through Home
/// Assistant, and once one has been used, always: then it says to open Churn
/// on the TV.
struct PlayOnTVButton: View {
    @Environment(PhoneModel.self) private var model
    let itemId: String

    var body: some View {
        if model.offersTV {
            Group {
                if model.tvChoices.count > 1 {
                    Menu { TVChoices(itemId: itemId) } label: { label }
                } else {
                    Button { model.playOnTV(itemId, model.tvChoices.first) } label: { label }
                }
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel(Text("Play on Apple TV"))
            .disabled(model.tvPlay?.busy == true)
        }
    }

    private var label: some View {
        ActionLabel(Text("Apple TV")) { Image(systemName: "appletv") }
    }
}

/// One button for each TV around.
struct TVChoices: View {
    @Environment(PhoneModel.self) private var model
    let itemId: String

    var body: some View {
        ForEach(model.tvChoices) { tv in
            Button { model.playOnTV(itemId, tv) } label: { Label { Text("Play on \(tv.name)") } icon: { Image(systemName: "appletv") } }
        }
    }
}

extension View {
    /// Says how it went, over whichever page asked.
    func showsTVPlay() -> some View { modifier(TVPlayBanner()) }
}

private struct TVPlayBanner: ViewModifier {
    @Environment(PhoneModel.self) private var model

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let status = model.tvPlay {
                HStack(spacing: 12) {
                    if status.busy { ProgressView() } else {
                        Image(systemName: status.worked ? "appletv.fill" : "exclamationmark.triangle.fill")
                    }
                    Text(verbatim: status.text).font(.subheadline.weight(.semibold))
                    if status.busy { Button("Cancel") { model.cancelTVPlay() }.font(.subheadline) }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal)
                // Clear of the tab bar, and of the Back button at the top.
                .padding(.bottom, 68)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("tv-play-status")
            }
        }
        .animation(.smooth, value: model.tvPlay)
        .onChange(of: model.tvPlay) { _, status in
            if let status { AccessibilityNotification.Announcement(status.text).post() }
        }
        .task(id: model.tvPlay) {
            guard let status = model.tvPlay, !status.busy else { return }
            try? await Task.sleep(for: .seconds(status.worked ? 3 : 6))
            if !Task.isCancelled, model.tvPlay == status { model.tvPlay = nil }
        }
    }
}
