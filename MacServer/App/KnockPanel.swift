import AppKit
import ChurnServerKit
import SwiftUI

/// "iPhone wants to come in": floats over whatever the person is doing, without
/// taking the keyboard, and leaves by itself if the device gives up or is let
/// in from someone's phone.
@MainActor
final class KnockPanel {
    private let door: FrontDoor
    private var panel: NSPanel?

    init(door: FrontDoor) {
        self.door = door
        follow()
    }

    private func follow() {
        withObservationTracking { _ = door.guest } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.follow()
            }
        }
    }

    private func update() {
        panel?.close()
        panel = nil
        guard let guest = door.guest else { return }
        let view = Knock(guest: guest) { [door] letIn in Task { await door.answer(guest, letIn: letIn) } }
        let content = NSHostingController(rootView: view)
        content.safeAreaRegions = []  // no room for a title that isn't there
        let panel = NSPanel(contentViewController: content)
        panel.styleMask = [.titled, .nonactivatingPanel, .fullSizeContentView]
        panel.titlebarAppearsTransparent = true
        panel.title = "Churn Server"
        panel.titleVisibility = .hidden
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.center()
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel, notification: .windowCreated)
        self.panel = panel
    }
}

private struct Knock: View {
    let guest: FrontDoor.Guest
    let answer: (Bool) -> Void

    /// Phones call themselves "Churn on iPhone".
    private var device: String { guest.deviceName.replacing("Churn on ", with: "") }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
            VStack(spacing: 5) {
                Text("Let “\(device)” in?").font(.headline).multilineTextAlignment(.center)
                Text("Only if it’s yours and shows this code.").foregroundStyle(.secondary)
            }
            Text(verbatim: guest.code)
                .font(.system(size: 30, weight: .semibold, design: .monospaced)).tracking(4)
                .accessibilityLabel(guest.code.map(String.init).joined(separator: " "))
            // Neither is the default button: this can appear while someone types.
            HStack {
                Button { answer(false) } label: { Text("Don’t Allow").frame(maxWidth: .infinity) }
                    .buttonStyle(LampButton(quiet: true))
                Button { answer(true) } label: { Text("Allow").frame(maxWidth: .infinity) }
                    .buttonStyle(LampButton())
            }
        }
        .padding(24).frame(width: 320)
        .background(Color.panel).foregroundStyle(Color.ink).preferredColorScheme(.dark)
    }
}
