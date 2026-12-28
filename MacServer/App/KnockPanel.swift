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
        let view = Knock(guest: guest) { [door] letIn, owner in
            await door.answer(guest, letIn: letIn, for: owner)
        } people: { [door] in await door.people() }
        let content = NSHostingController(rootView: view)
        content.safeAreaRegions = []  // no room for a title that isn't there
        let panel = NSPanel(contentViewController: content)
        panel.styleMask = [.titled, .nonactivatingPanel, .fullSizeContentView]
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = NSColor(Color.panel)
        panel.title = "Churn"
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
    let answer: (Bool, FrontDoor.Owner) async -> Bool
    let people: () async -> [FrontDoor.Person]?

    @State private var household: [FrontDoor.Person]?
    /// Churn couldn't say who's at home yet.
    @State private var stillAsking = false
    @State private var whose = Whose()
    @State private var answering = false
    @State private var failed = false

    /// Phones call themselves "Churn on iPhone".
    private var device: String { guest.deviceName.replacing("Churn on ", with: "") }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
            VStack(spacing: 5) {
                Text("Let “\(device)” in?").font(.headline).multilineTextAlignment(.center)
                Text("Only if you know it and it shows this code.").foregroundStyle(.secondary)
            }
            Text(verbatim: guest.code)
                .font(.system(size: 30, weight: .semibold, design: .monospaced)).tracking(4)
                .accessibilityLabel(guest.code.map(String.init).joined(separator: " "))
            if let household {
                WhosePicker(title: "Who is it for?", people: household, allowsMe: true, whose: $whose)
            } else if stillAsking {
                Text("Finding out who’s at home…").font(.callout).foregroundStyle(.secondary)
            }
            if failed {
                Text(whose.isNew ? "That didn’t work. Try another name." : "That didn’t work. Try again.")
                    .font(.callout).foregroundStyle(.orange)
            }
            // Neither is the default button: this can appear while someone types.
            HStack {
                Button { reply(false) } label: { Text("Don’t Allow").frame(maxWidth: .infinity) }
                    .buttonStyle(LampButton(quiet: true))
                Button { reply(true) } label: { Text("Allow").frame(maxWidth: .infinity) }
                    .buttonStyle(LampButton()).disabled(whose.owner == nil)
            }
            .disabled(answering)
        }
        .padding(24).frame(width: 320)
        .background(Color.panel).foregroundStyle(Color.ink).tint(.lamp).preferredColorScheme(.dark)
        .task {
            // Until it's known there's no choice, so nothing can be allowed:
            // it mustn't quietly become whoever runs Churn's.
            while household == nil, !Task.isCancelled {
                household = await people()
                if household == nil {
                    stillAsking = true
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    private func reply(_ letIn: Bool) {
        (answering, failed) = (true, false)
        Task {
            guard let owner = letIn ? whose.owner : .me else { return answering = false }
            failed = await !answer(letIn, owner)
            if failed {
                household = await people() ?? household
                // Gone meanwhile. Never "Me" by itself: that would sign it in as whoever runs Churn.
                if case .person(let person) = whose.choice, household?.contains(person) != true { whose.choice = .someoneNew }
            }
            answering = false
        }
    }
}
