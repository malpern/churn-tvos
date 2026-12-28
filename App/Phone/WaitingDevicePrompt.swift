import ChurnAPI
import SwiftUI

/// Whose device it is.
enum DeviceOwner: Hashable {
    case me, person(DevicePerson), someoneNew(String)
}

extension View {
    /// Offers to sign in a TV that is showing its code, as this app's person.
    func signsInWaitingDevices() -> some View { modifier(WaitingDevicePrompt()) }
}

/// "Sign in Living Room TV?": shown when a TV (or another device) is waiting
/// to be signed in. Allowing asks for Face ID, Touch ID or the passcode first.
private struct WaitingDevicePrompt: ViewModifier {
    @Environment(PhoneModel.self) private var model
    /// The device whose person is being chosen.
    @State private var choosing: WaitingDevice?

    func body(content: Content) -> some View {
        content
            .alert(
                Text("Sign in \(model.waitingDevice?.deviceName ?? "")?"),
                // Every way out is a button, which answers (Escape is Not Now).
                isPresented: Binding(get: { model.waitingDevice != nil && choosing == nil }, set: { _ in }),
                presenting: model.waitingDevice
            ) { device in
                if model.household != nil {
                    // Two equal answers: as whoever runs Churn, a child's
                    // phone could let others in.
                    Button("It's Mine") { model.allow(device) }
                    Button("It's for Someone Else…") { choosing = device }
                } else {
                    Button("Sign In") { model.allow(device) }
                        .keyboardShortcut(.defaultAction)
                }
                Button("Don't Allow", role: .destructive) { model.deny(device) }
                Button("Not Now", role: .cancel) { model.putOff(device) }
            } message: { device in
                Text(message(for: device))
            }
            .sheet(item: $choosing) { device in
                WhoseDevice(device: device, people: model.household ?? []) { owner in
                    if let owner { model.allow(device, for: owner) } else { model.putOff(device) }
                    choosing = nil
                }
                .interactiveDismissDisabled()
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
        let check: String
        if let name = model.user?.name {
            check = String(localized: "Check that it shows the code \(code). It will sign in as \(name).")
        } else {
            check = String(localized: "Check that it shows the code \(code).")
        }
        guard model.isNearby(device) else { return check }
        return String(localized: "It's on this Wi-Fi.") + " " + check
    }
}

/// Someone who's here already, or someone new, who only needs a name.
private struct WhoseDevice: View {
    let device: WaitingDevice
    let people: [DevicePerson]
    /// Nil if they changed their mind.
    let done: (DeviceOwner?) -> Void
    @State private var name = ""

    private var newName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Whoever has the name being typed.
    private var known: DevicePerson? {
        people.first { $0.name.compare(newName, options: .caseInsensitive) == .orderedSame }
    }

    var body: some View {
        NavigationStack {
            Form {
                if !people.isEmpty {
                    Section("Already Here") {
                        ForEach(people) { person in
                            Button { done(.person(person)) } label: { Text(verbatim: person.name) }
                        }
                    }
                }
                Section {
                    TextField("Name", text: $name)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button("Sign In", action: add).disabled(newName.isEmpty)
                } header: {
                    Text("Someone New")
                } footer: {
                    if let known {
                        Text("\(known.name) is already here. This will be another of their devices.")
                    } else {
                        Text("They get their own suggestions, and their own place in what they watch.")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Who is \(device.deviceName) for?"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
            }
        }
        #if os(macOS)
        .frame(width: 400, height: 380)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private func add() {
        // Whoever has the name already, rather than a second one of them.
        if let known {
            done(.person(known))
        } else if !newName.isEmpty { done(.someoneNew(newName)) }
    }
}
