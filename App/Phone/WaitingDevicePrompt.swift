import ChurnAPI
import SwiftUI

extension View {
    /// Offers to sign in a TV that is showing its code, as this app's person.
    func signsInWaitingDevices() -> some View { modifier(WaitingDevicePrompt()) }
}

/// "Sign in Living Room TV?": shown when a TV (or another device) is waiting
/// to be signed in. Allowing asks for Face ID, Touch ID or the passcode first.
private struct WaitingDevicePrompt: ViewModifier {
    @Environment(PhoneModel.self) private var model

    func body(content: Content) -> some View {
        content
            .alert(
                Text("Sign in \(model.waitingDevice?.deviceName ?? "")?"),
                isPresented: Binding(
                    get: { model.waitingDevice != nil },
                    // Dismissed without an answer: not now.
                    set: { shown in if !shown, let device = model.waitingDevice { model.putOff(device) } }
                ),
                presenting: model.waitingDevice
            ) { device in
                Button("Sign In") { Task { await model.allow(device) } }
                    .keyboardShortcut(.defaultAction)
                Button("Don't Allow", role: .destructive) { Task { await model.deny(device) } }
                Button("Not Now", role: .cancel) { model.putOff(device) }
            } message: { device in
                Text(message(for: device))
            }
            .alert(
                Text("Couldn't Sign In"),
                isPresented: Binding(get: { model.deviceProblem != nil }, set: { if !$0 { model.deviceProblem = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: model.deviceProblem ?? "")
            }
    }

    private func message(for device: WaitingDevice) -> String {
        let code = device.code
        if let name = model.user?.name {
            return String(localized: "Check that it shows the code \(code). It will sign in as \(name).")
        }
        return String(localized: "Check that it shows the code \(code).")
    }
}
