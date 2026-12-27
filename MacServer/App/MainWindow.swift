import ChurnServerKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// The first run, and later the page for connecting other screens.
struct MainWindow: View {
    enum Step: Int { case opening, films, signIn, focus, screens, done }

    let cinema: Cinema
    @State private var step: Step
    @State private var lit = false
    @State private var striking = false
    @State private var heroIn = false
    @State private var name = ""
    @State private var password = ""
    @State private var folderProblem: String?
    @State private var dropped: String?
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dismissWindow) private var dismissWindow
    /// Setup already done: this is only "Connect a Phone or TV".
    private let returning: Bool

    init(cinema: Cinema) {
        self.cinema = cinema
        #if DEBUG
        if let demo = Demo.step {
            returning = false
            _step = State(initialValue: demo)
            _name = State(initialValue: "Alex")
            return
        }
        #endif
        returning = cinema.server.isSetUp
        _step = State(initialValue: cinema.server.isSetUp ? .screens : .opening)
    }

    private var paneled: Bool { step != .opening && step != .done }
    private static let size = CGSize(width: 980, height: 600)
    private static let side: CGFloat = 440
    private static let titleBar: CGFloat = 32

    var body: some View {
        ZStack(alignment: .trailing) {
            Projection(lit: lit, striking: striking, focus: cinema.server.progress(returning: returning))
                .frame(width: paneled ? Self.size.width - Self.side : Self.size.width)
                .overlay(alignment: .bottom) { if step.rawValue < Step.screens.rawValue { status } }
                .frame(maxWidth: .infinity, alignment: .leading)
            if !paneled { hero.transition(.opacity) }
            if paneled {
                panel
                    .frame(width: Self.side)
                    .background(Color.panel)
                    .transition(still ? .opacity : .move(edge: .trailing))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.black)
        // The picture runs under the hidden title bar, all the way to the top.
        .ignoresSafeArea()
        .frame(width: Self.size.width, height: Self.size.height - Self.titleBar)
        .foregroundStyle(Color.ink)
        .tint(.lamp)
        .preferredColorScheme(.dark)
        .dropDestination(for: URL.self) { urls, _ in
            guard cinema.server.isSetUp else { return false }
            Task { dropped = await cinema.add(urls) ? "Added. It’ll be on your screens in a few seconds." : "That isn’t a film Churn can play." }
            return true
        }
        .task { await open() }
        #if DEBUG
        .task { if Demo.step == .focus { await Demo.run(cinema.server) } }
        #endif
    }

    private func go(_ next: Step) {
        withAnimation(still ? .easeOut(duration: 0.3) : .spring(duration: 0.55, bounce: 0)) { step = next }
    }

    // MARK: The opening

    /// The room is dark, the lamp strikes, a soft picture lands. Once, and a
    /// click skips it.
    private func open() async {
        guard step == .opening, !still else {
            withAnimation(.easeOut(duration: 0.4)) { lit = true; heroIn = true }
            return
        }
        try? await Task.sleep(for: .milliseconds(500))
        withAnimation(.timingCurve(0.2, 0.7, 0.1, 1, duration: 1.4)) { striking = true }
        try? await Task.sleep(for: .milliseconds(1000))
        withAnimation(.easeInOut(duration: 1.6)) { lit = true }
        try? await Task.sleep(for: .milliseconds(1000))
        withAnimation(.spring(duration: 0.9, bounce: 0)) { heroIn = true }
    }

    private var hero: some View {
        VStack(spacing: 8) {
            Spacer()
            if step == .opening {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
                Text("Your films, on every screen").font(.system(size: 36, weight: .bold)).tracking(-0.7)
                Text("Turn this Mac into a private cinema for your home.").font(.title3).opacity(0.9)
                Button("Set Up Churn") {
                    // The download uses up part of the wait during the questions.
                    cinema.server.getReady()
                    go(.films)
                }
                .buttonStyle(LampButton(large: true)).keyboardShortcut(.defaultAction).padding(.top, 14)
            } else {
                Text(name.isEmpty ? "Welcome to your cinema" : "Welcome to your cinema, \(name)")
                    .font(.system(size: 36, weight: .bold)).tracking(-0.7)
                Text(dropped ?? "Drop a film on this window to begin. Churn lives in the menu bar, starts with your Mac and keeps itself up to date.")
                    .font(.title3).opacity(0.9).multilineTextAlignment(.center).frame(maxWidth: 480)
                Button("Open Churn") { cinema.open(); dismissWindow(id: "main") }
                    .buttonStyle(LampButton(large: true)).keyboardShortcut(.defaultAction).padding(.top, 14)
            }
        }
        .padding(.bottom, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(heroIn ? 1 : 0)
        .offset(y: heroIn || still ? 0 : 10)
        .contentShape(.rect)
        .onTapGesture { withAnimation(.easeOut(duration: 0.3)) { lit = true; heroIn = true } }
    }

    @ViewBuilder private var status: some View {
        let progress = cinema.server.progress
        if paneled, progress > 0 {
            HStack(spacing: 10) {
                Text(progress >= 1 ? "Ready" : "Getting ready").font(.callout)
                ProgressView(value: progress).progressViewStyle(.linear).tint(.lamp)
                    .animation(still ? nil : .linear(duration: 0.4), value: progress)
            }
            .padding(24)
        }
    }

    // MARK: The questions

    @ViewBuilder private var panel: some View {
        Group {
            switch step {
            case .films: films
            case .signIn: signIn
            case .focus: focus
            default: screens
            }
        }
        .id(step)
        .transition(still ? .opacity : .asymmetric(insertion: .offset(x: 14).combined(with: .opacity), removal: .opacity.animation(.easeOut(duration: 0.1))))
    }

    private var films: some View {
        Page(title: "Where do your films live?",
             text: "Churn shows whatever you put here. Your films stay ordinary files in an ordinary folder.") {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(for: .folder)).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading) {
                    Text(cinema.filmsFolder.lastPathComponent)
                    Text(place(cinema.filmsFolder)).font(.callout).foregroundStyle(Color.soft)
                }
                Spacer()
                Button("Choose…", action: choose)
            }
            .padding(12).background(.white.opacity(0.05), in: .rect(cornerRadius: 11))
            Text(folderProblem ?? "The rest of your Mac stays out of Churn’s reach.")
                .font(.callout).foregroundStyle(Color.soft)
        } bar: {
            Button("Continue") {
                do { try cinema.settleFilms(); go(.signIn) }
                catch { folderProblem = "Churn can’t use that folder. Choose another one." }
            }
            .buttonStyle(LampButton()).keyboardShortcut(.defaultAction)
        }
    }

    private func place(_ url: URL) -> String {
        let parent = url.deletingLastPathComponent()
        return "In " + (FileManager.default.componentsToDisplay(forPath: parent.path)?.last ?? parent.lastPathComponent)
    }

    private func choose() {
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.canCreateDirectories = true
        open.prompt = "Use This Folder"
        open.message = "Choose the folder with your films. It can be on another drive."
        if open.runModal() == .OK, let url = open.url {
            folderProblem = nil
            cinema.use(url)
        }
    }

    private var signInReady: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && password.count >= 8
            && password == password.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var signIn: some View {
        Page(title: "Who’s watching?",
             text: "This sign-in is for Churn in your home. There’s no account with us.") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Your name").font(.callout).foregroundStyle(Color.soft)
                TextField("Your name", text: $name).textContentType(.username)
                Text("Password").font(.callout).foregroundStyle(Color.soft).padding(.top, 8)
                SecureField("At least 8 characters", text: $password).textContentType(.newPassword)
            }
            .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large)
            Text("You can add the rest of the household later, from any screen.")
                .font(.callout).foregroundStyle(Color.soft)
        } bar: {
            Button("Back") { go(.films) }.buttonStyle(.plain).foregroundStyle(Color.soft)
            Spacer()
            Button("Continue") {
                let person = name.trimmingCharacters(in: .whitespaces)
                name = person
                go(.focus)
                Task { [password] in await cinema.setUp(name: person, password: password) }
            }
            .buttonStyle(LampButton()).keyboardShortcut(.defaultAction).disabled(!signInReady)
        }
        .onAppear { if name.isEmpty { name = NSFullUserName().split(separator: " ").first.map(String.init) ?? "" } }
    }

    private var focus: some View {
        let server = cinema.server
        let on = server.state == .on
        return Group {
            if case .problem(let problem) = server.state {
                Page(title: problem.title, text: problem.help) {} bar: {
                    Button("Try Again") { Task { await cinema.retry() } }
                        .buttonStyle(LampButton()).keyboardShortcut(.defaultAction)
                }
            } else {
                Page(title: on ? "In focus" : "Bringing the picture into focus",
                     text: on ? "Your cinema is running."
                         : "A few minutes on a fast connection. You can close this window; Churn carries on in the menu bar.") {
                    VStack(alignment: .leading, spacing: 14) {
                        Check("Getting Churn", done: server.progress >= 0.2)
                        Check("Preparing your cinema", done: server.progress >= 0.95)
                        Check("Turning on the lamp", done: on)
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.05), in: .rect(cornerRadius: 11))
                } bar: {
                    Button("Continue") { password = ""; go(.screens) }
                        .buttonStyle(LampButton()).keyboardShortcut(.defaultAction).disabled(!on)
                }
            }
        }
        .animation(.easeOut(duration: 0.3), value: on)
    }

    private var screens: some View {
        Page(title: "Now your other screens",
             text: "Point your iPhone’s camera here. It gets the app and signs you in, with nothing to type.") {
            VStack(spacing: 12) {
                if let code = QRCode.image(for: cinema.invitation.absoluteString) {
                    Image(nsImage: code).interpolation(.none).resizable().frame(width: 168, height: 168)
                        .padding(12).background(.white, in: .rect(cornerRadius: 12))
                        .accessibilityLabel("Code that gets Churn for an iPhone or iPad and signs it in")
                }
                if let welcomed = cinema.door.welcomed {
                    Label("\(welcomed.replacing("Churn on ", with: "")) is in. Scan again for another.", systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor).transition(.opacity)
                } else {
                    Text(dropped ?? "On Apple TV, just open Churn. It finds this Mac by itself.")
                        .foregroundStyle(Color.soft)
                }
                Text(verbatim: "\(cinema.elsewhere.host() ?? ""):\(cinema.server.port)")
                    .font(.callout).foregroundStyle(Color.soft).textSelection(.enabled)
                    .help("Open this in any browser at home")
            }
            .animation(.easeOut(duration: 0.3), value: cinema.door.welcomed)
            .onAppear { cinema.door.showsPass = true; cinema.announce() }
            .onDisappear { cinema.door.showsPass = false }
            .frame(maxWidth: .infinity)
        } bar: {
            Button(returning ? "Done" : "Finish") {
                if returning { dismissWindow(id: "main") } else { heroIn = false; go(.done); arrive() }
            }
            .buttonStyle(LampButton()).keyboardShortcut(.defaultAction)
        }
    }

    /// The panel leaves, the picture fills the room, then the welcome.
    private func arrive() {
        withAnimation(.spring(duration: 0.9, bounce: 0).delay(still ? 0 : 0.5)) { heroIn = true }
    }
}

private extension HomeServer {
    func progress(returning: Bool) -> Double { returning ? 1 : progress }
}

/// One question: a title, a sentence, its controls, and the way on.
private struct Page<Content: View, Bar: View>: View {
    let title: String
    let text: String
    @ViewBuilder let content: Content
    @ViewBuilder let bar: Bar

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 25, weight: .bold)).tracking(-0.35)
                    .accessibilityAddTraits(.isHeader)
                Text(text).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            }
            content
            Spacer(minLength: 0)
            HStack { bar }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 14))
        .padding(.init(top: 56, leading: 32, bottom: 24, trailing: 32))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct Check: View {
    let text: String
    let done: Bool
    init(_ text: String, done: Bool) { (self.text, self.done) = (text, done) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dotted")
                .foregroundStyle(done ? Color.green : Color.soft)
                .contentTransition(.symbolEffect(.replace))
            Text(text).foregroundStyle(done ? Color.ink : Color.soft)
        }
        .animation(.easeOut(duration: 0.3), value: done)
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "Not yet")
    }
}

struct LampButton: ButtonStyle {
    var large = false
    /// The other choice beside a lit one.
    var quiet = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 16 : 14, weight: .semibold))
            .padding(.horizontal, large ? 28 : 18).frame(minHeight: large ? 44 : 32)
            .background(quiet ? .white.opacity(0.1) : Color.lamp, in: .rect(cornerRadius: large ? 11 : 8))
            .foregroundStyle(quiet ? Color.ink : Color(red: 0.165, green: 0.1, blue: 0.05))
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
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

#if DEBUG
/// CHURN_DEMO_STEP=3 (focus), 4 (screens) or 5 (done) opens that page with a
/// pretend server, to look at pages without setting anything up.
@MainActor private enum Demo {
    static let step = ProcessInfo.processInfo.environment["CHURN_DEMO_STEP"]
        .flatMap(Int.init).flatMap(MainWindow.Step.init)

    static func run(_ server: HomeServer) async {
        if ProcessInfo.processInfo.environment["CHURN_DEMO_PROBLEM"] != nil {
            return server.pretend(.problem(.offline), progress: 0.3)
        }
        for part in 0...100 {
            server.pretend(part == 100 ? .on : .settingUp, progress: Double(part) / 100)
            try? await Task.sleep(for: .milliseconds(150))
        }
    }
}
#endif
