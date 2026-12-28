import ChurnAPI
import ChurnServerKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings ▸ Sharing: one switch, and any answer from the setup to change.
struct SharingSettings: View {
    @Environment(Cinema.self) private var cinema
    @Environment(\.openWindow) private var openWindow
    @State private var removing = false
    @State private var showsPassword = false
    @State private var opensAtLogin = false
    /// Nil until it's been added up.
    @State private var used: Int64?

    /// Shorter on a small screen, where it scrolls. The rest is the title and tabs.
    private var height: CGFloat { min(580, max(280, (NSScreen.main?.visibleFrame.height ?? 900) - 140)) }

    var body: some View {
        Form {
            if cinema.server.isSetUp { shared } else { offer }
        }
        .formStyle(.grouped)
        .frame(height: cinema.server.isSetUp ? height : nil)
        .onAppear {
            opensAtLogin = cinema.opensAtLogin
            if cinema.server.isSetUp { cinema.readOwner() }
        }
        .onDisappear { showsPassword = false }
        .task(id: cinema.server.isSetUp) {
            let folder = cinema.folder
            used = await Task.detached { folder.spaceUsed() }.value
        }
    }

    private var offer: some View {
        Section {
            LabeledContent {
                Button("Set Up…") {
                    cinema.startsAtFilms = true
                    cinema.inSetup = true
                    MainWindows.show(openWindow)
                }
                .disabled(!cinema.server.canShare)
            } label: {
                Text("Share films from this Mac")
                Text(cinema.server.canShare ? "Your iPhone, iPad and Apple TV can watch what’s on it, at home."
                     : HomeServer.Problem.notSupported.help)
            }
        } footer: {
            if cinema.server.canShare { Text("You don’t need this to watch from another Churn.").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var shared: some View {
        @Bindable var cinema = cinema
        Section {
            Toggle(isOn: Binding { cinema.sharing } set: { on in Task { await cinema.share(on) } }) {
                Text("Share films from this Mac")
                Text(cinema.server.says)
            }
            .disabled(cinema.server.state == .stopping)
            if case .problem(let problem) = cinema.server.state {
                LabeledContent(problem.help) { Button("Try Again") { Task { await cinema.retry() } } }
            } else if cinema.server.state == .on, cinema.cantSignIn {
                LabeledContent("This Mac couldn’t sign in to Churn, so it can’t let phones and TVs in.") {
                    Button("Try Again") { Task { await cinema.start() } }
                }
            }
        }
        Section {
            LabeledContent {
                Button("Change…") { if let url = cinema.chooseFolder() { Task { await cinema.move(to: url) } } }
            } label: {
                Text("Films")
                Text(verbatim: (cinema.filmsFolder.path as NSString).abbreviatingWithTildeInPath)
            }
            Picker(selection: $cinema.anyTime) {
                Text("Any time").tag(true)
                Text("Only while this Mac is awake").tag(false)
            } label: {
                Text("Available")
                Text(cinema.anyTime ? "This Mac stays awake while it’s plugged in. The screen still sleeps."
                     : "When this Mac sleeps, films on other screens stop.")
            }
            Toggle("Open Churn when you log in", isOn: $opensAtLogin)
                .onChange(of: opensAtLogin) { _, on in if on != cinema.opensAtLogin { cinema.opensAtLogin = on } }
        }
        Section {
            LabeledContent("Phones and TVs") {
                Button("Connect…") { openWindow(id: "connect") }.disabled(cinema.server.state != .on)
            }
            LabeledContent {
                Button("Invite…") { openWindow(id: "invite") }.disabled(cinema.server.state != .on)
            } label: {
                Text("Someone else at home")
                Text("They keep their own place in what they watch.")
            }
            LabeledContent("People and signed-in devices") {
                Button("Manage…") { NSWorkspace.shared.open(cinema.here) }.disabled(cinema.server.state != .on)
            }
        }
        if let owner = cinema.owner {
            Section {
                LabeledContent {
                    Button(showsPassword ? "Hide" : "Show") { showsPassword.toggle() }
                } label: {
                    Text("Watching in a browser")
                    Text("Sign in as \(owner.name), with a password Churn made for you.")
                }
                if showsPassword {
                    LabeledContent("Password") {
                        Text(verbatim: owner.password).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
            } footer: {
                if showsPassword {
                    Text("If you’ve changed it in the browser, use the new one.").foregroundStyle(.secondary)
                }
            }
        }
        Section {
            LabeledContent {
                Button("Stop Sharing and Delete…", role: .destructive) { removing = true }
            } label: {
                Text("Space used")
                Text(used.map { "\($0.formatted(.byteCount(style: .file))), not counting your films" } ?? "Adding it up…")
            }
        } footer: {
            Text(cinema.couldNotRemove ? "Churn couldn’t delete everything. Try again."
                 : "Your films stay where they are. To remove the app too, choose Churn ▸ Uninstall Churn.")
                .foregroundStyle(cinema.couldNotRemove ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .confirmationDialog("Stop sharing and delete its data?", isPresented: $removing) {
            Button("Delete", role: .destructive) { Task { await cinema.remove() } }
        } message: {
            Text("Your films stay where they are. Everyone’s sign-ins, settings and places in what they’re watching are deleted for good.")
        }
    }
}

/// The code that gets another screen in, during setup and any time after.
struct ConnectCode: View {
    @Environment(Cinema.self) private var cinema

    var body: some View {
        VStack(spacing: 12) {
            if cinema.door.passPath != nil, let code = QRCode.image(for: cinema.invitation.absoluteString) {
                Image(nsImage: code).interpolation(.none).resizable().frame(width: 168, height: 168)
                    .padding(12).background(.white, in: .rect(cornerRadius: 12))
                    .accessibilityLabel("Code that gets Churn for an iPhone or iPad and signs it in")
            } else {
                ProgressView().controlSize(.small).frame(width: 192, height: 192)
            }
            if let welcomed = cinema.door.welcomed {
                Label("\(welcomed.replacing("Churn on ", with: "")) is in. Scan again for another.", systemImage: "checkmark.circle.fill")
                    .symbolRenderingMode(.multicolor).transition(.opacity)
            } else {
                Text("On Apple TV, open Churn. It finds this Mac by itself.").foregroundStyle(.secondary)
            }
        }
        .animation(.easeOut(duration: 0.3), value: cinema.door.welcomed)
        .onAppear { cinema.door.showsPass = true; cinema.announce() }
        .onDisappear { cinema.door.showsPass = false }
        .frame(maxWidth: .infinity)
    }
}

struct ConnectView: View {
    @Environment(\.dismissWindow) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Connect a Phone or TV").font(.title2.bold())
                Text("Point your iPhone’s camera here. It gets the app and signs you in.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            ConnectCode()
            Button("Done") { dismiss(id: "connect") }.keyboardShortcut(.defaultAction)
        }
        .padding(28).frame(width: 380)
    }
}

enum QRCode {
    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage else { return nil }
        let picture = NSImage(size: output.extent.size)
        picture.addRepresentation(NSCIImageRep(ciImage: output))
        return picture
    }
}

extension View {
    /// Films dropped on the library go into the films folder; a link to a title opens it.
    func takesFilms() -> some View { modifier(TakesFilms()) }
}

private struct TakesFilms: ViewModifier {
    @Environment(Cinema.self) private var cinema
    @Environment(PhoneModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                if let link = urls.lazy.compactMap(DeepLink.init(url:)).first {
                    model.open(link)
                    return true
                }
                guard cinema.server.isSetUp, cinema.isWatchingHere else { return false }
                Task { await cinema.take(urls) }
                return true
            } isTargeted: { over = $0 && cinema.server.isSetUp && cinema.isWatchingHere }
            .overlay {
                if over {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(Color.lamp, lineWidth: 3).padding(6)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if let line {
                    Text(line).padding(.horizontal, 16).padding(.vertical, 9)
                        .glassEffect(in: .capsule).padding(20)
                        .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.3), value: line)
    }

    /// What the server or a drop has to say, if anything.
    private var line: String? {
        if let news = cinema.filmNews { return news }
        guard cinema.isWatchingHere else { return nil }
        switch cinema.server.state {
        case .starting: return "Starting your cinema…"
        case .updating: return "Updating your cinema…"
        case .problem(let problem): return "\(problem.title). \(problem.help)"
        default: return nil
        }
    }
}
