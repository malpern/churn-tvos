import ChurnAPI
import ChurnServerKit
import SwiftUI

/// The first run. It looks for a Churn at home before asking anything, so
/// people who have one never hear about sharing; everyone else says where
/// their films are, and gets a cinema.
struct SetupView: View {
    enum Step { case opening, look, found, letIn, place, address, films, signIn, when, focus, notes, screens, done }

    @Environment(PhoneModel.self) private var model
    @Environment(Cinema.self) private var cinema
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.appearsActive) private var active
    @State private var step = Step.opening
    /// The films are on this Mac, rather than on another computer.
    @State private var hosting = true
    @State private var foundOne: URL?
    @State private var lit = false
    @State private var striking = false
    @State private var heroIn = false
    @State private var looking = false
    @State private var foundNone = false
    @State private var focused = false
    @State private var name = ""
    @State private var password = ""
    @State private var showsPassword = false
    /// Signing in again to the Churn this Mac runs itself.
    @State private var own = false
    private enum Field { case name, password, address }
    @FocusState private var typing: Field?
    @State private var folderProblem: String?
    @State private var addsClaude = false
    @State private var booth = Booth()
    @State private var approval = WebApproval()

    private var paneled: Bool { step != .opening && step != .done }

    private var path: [Step] {
        if foundOne != nil { return [.opening, .look, .found, .letIn, .done] }
        if !hosting { return [.opening, .look, .place, .address, .letIn, .done] }
        return [.opening, .look, .place, .films, .signIn, .when, .focus, .notes, .screens, .done]
    }

    /// Answers sharpen the picture first, then the real installation.
    private var sharpness: Double {
        if focused || step == .done || (step == .focus && ready) { return 1 }
        let end = path.firstIndex(of: hosting && foundOne == nil ? .focus : .done) ?? 1
        let at = path.firstIndex(of: step) ?? 0
        return min(0.94, 0.62 * min(1, Double(at) / Double(end)) + 0.32 * cinema.server.progress)
    }

    /// The server runs and this Mac is signed in to it.
    private var ready: Bool { cinema.server.state == .on && model.phase == .ready }

    var body: some View {
        GeometryReader { room in
            let side = min(460, room.size.width * 0.46)
            ZStack(alignment: .trailing) {
                Projection(lit: lit, striking: striking, focus: sharpness)
                    .frame(width: paneled ? room.size.width - side : room.size.width)
                    .overlay(alignment: .bottom) { status }
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !paneled { hero.transition(.opacity) }
                if paneled {
                    panel.frame(width: side).background(Color.panel)
                        .transition(still ? .opacity : .move(edge: .trailing))
                }
            }
            .overlay(alignment: .bottomLeading) { speaker }
        }
        .ignoresSafeArea()
        .frame(minWidth: 820, minHeight: 460)
        .background(.black)
        .foregroundStyle(Color.ink)
        .tint(.lamp)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .task { await open() }
        .onChange(of: model.phase) { _, phase in follow(phase) }
        .onChange(of: sharpness) { old, new in if new == 1, old < 1 { booth.ring() } }
        .onChange(of: active) { sound() }
        .onDisappear { booth.moment = .away }
        .sheet(isPresented: $addsClaude) { ExtraSheet(id: "claude") }
    }

    private func go(_ next: Step) {
        if let from = path.firstIndex(of: step), let to = path.firstIndex(of: next), to > from, sharpness < 1 { booth.ring() }
        if step == .focus { focused = true }
        heroIn = false
        withAnimation(still ? .easeOut(duration: 0.3) : .spring(duration: 0.55, bounce: 0)) { step = next }
        sound()
        if next == .done {
            cinema.openAtLoginFromNowOn()
            booth.lightsUp()
            withAnimation(.spring(duration: 0.9, bounce: 0).delay(still ? 0 : 0.5)) { heroIn = true }
        }
    }

    /// Quiet while the person is in another app.
    private func sound() {
        guard active else { return booth.moment = .away }
        booth.moment = switch step {
        case .opening: .away
        case .notes: .money
        case .done: .lightsUp
        default: .everyday
        }
    }

    /// The search and the sign-in move on by themselves.
    private func follow(_ phase: PhoneModel.Phase) {
        switch phase {
        case .signIn(let url):
            if [.look, .place].contains(step) { foundOne = url; go(.found) }
            if step == .address { foundOne = nil; go(.letIn) }
        case .ready:
            // Signed in to a Churn somewhere else, or by a link.
            if !hosting || foundOne != nil || step == .opening || step == .look { go(.done) }
        default: break
        }
    }

    // MARK: The opening

    /// The room is dark, the lamp strikes, a soft picture lands. A click skips it.
    private func open() async {
        cinema.inSetup = true
        if cinema.startsAtFilms {
            cinema.startsAtFilms = false
            cinema.server.getReady()
            (lit, step) = (true, .films)
            return sound()
        }
        if case .signIn(let url) = model.phase {
            // Signed out from elsewhere: straight to signing in again.
            foundOne = url
            (lit, step) = (true, .found)
            return
        }
        guard !still else {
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

    /// With this Mac's own key; without one, as on any other device.
    private func signInAgain() async {
        await cinema.signInHere()
        guard cinema.cantSignIn else { return finish() }
        own = true
        step = .address
        model.address = cinema.here.absoluteString
        await model.connect()
    }

    private var hero: some View {
        VStack(spacing: 8) {
            Spacer()
            if step == .opening {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
                headline("Your films, on every screen")
                Text("Watch what’s already at home, or share what’s on this Mac.").font(.title3).opacity(0.9)
                Button(cinema.server.isSetUp ? "Sign In on This Mac" : "Get Started") {
                    if cinema.server.isSetUp { Task { await signInAgain() } } else { go(.look) }
                }
                .buttonStyle(LampButton(large: true)).keyboardShortcut(.defaultAction).padding(.top, 14)
                .disabled(cinema.server.isSetUp && cinema.server.state != .on)
            } else {
                headline(name.isEmpty ? "Welcome to your cinema" : "Welcome to your cinema, \(name)")
                Text(welcome).font(.title3).opacity(0.9).multilineTextAlignment(.center).frame(maxWidth: 480)
                Button("Open Your Library") { finish() }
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

    private func headline(_ text: String) -> some View {
        Text(text).font(.system(size: 36, weight: .bold)).tracking(-0.7).accessibilityAddTraits(.isHeader)
    }

    private var welcome: String {
        guard hosting, foundOne == nil else { return "Everything there is ready to watch here." }
        let films = model.library.count
        return films > 0 ? "\(films) \(films == 1 ? "title is" : "titles are") ready to watch. Close the window whenever you like; other screens can keep watching."
            : "Drop a film on the window to begin. Close it whenever you like; other screens can keep watching."
    }

    private func finish() {
        password = ""
        booth.moment = .away
        cinema.inSetup = false
    }

    /// The page says what's wrong; the bar mustn't say it's getting there.
    private var stuck: Bool { if case .problem = cinema.server.state { true } else { false } }

    @ViewBuilder private var status: some View {
        let progress = cinema.server.progress
        if paneled, !focused, !own, progress > 0, !stuck {
            HStack(spacing: 10) {
                Text(ready ? "Ready" : "Getting ready").font(.callout)
                ProgressView(value: progress).progressViewStyle(.linear).tint(.lamp)
                    .animation(still ? nil : .linear(duration: 0.4), value: progress)
            }
            .padding(.init(top: 24, leading: 64, bottom: 24, trailing: 24))
        }
    }

    private var speaker: some View {
        Button { booth.isOn.toggle() } label: {
            Image(systemName: booth.isOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 32).contentShape(.circle)
        }
        .buttonStyle(.plain).foregroundStyle(Color.ink.opacity(0.75)).padding(18)
        .help(booth.isOn ? "Turn sound off" : "Turn sound on")
        .accessibilityLabel(booth.isOn ? "Turn sound off" : "Turn sound on")
        .opacity(paneled ? 1 : 0)
    }

    // MARK: The pages

    @ViewBuilder private var panel: some View {
        Group {
            switch step {
            case .look: look
            case .found: found
            case .letIn: letIn
            case .place: place
            case .address: address
            case .films: films
            case .signIn: signIn
            case .when: when
            case .focus: focus
            case .notes: notes
            default: screens
            }
        }
        .id(step)
        .transition(still ? .opacity : .asymmetric(insertion: .offset(x: 14).combined(with: .opacity), removal: .opacity.animation(.easeOut(duration: 0.1))))
    }

    private func back(_ to: Step) -> some View {
        Button("Back") { go(to) }.buttonStyle(.plain).foregroundStyle(Color.soft).keyboardShortcut(.cancelAction)
    }

    private func next(_ title: String = "Continue", _ act: @escaping () -> Void) -> some View {
        Button(title, action: act).buttonStyle(LampButton()).keyboardShortcut(.defaultAction)
    }

    private var look: some View {
        SetupPage(title: looking ? "Looking around…" : "See if Churn is already at home",
             text: "Churn looks on your home network for other computers that use it.") {
            Card {
                Text("Your Mac may ask if that’s OK")
                Text("Choose Allow. Churn only looks for other Churns, and nothing leaves your home.")
                    .font(.callout).foregroundStyle(Color.soft)
            }
            if looking { ProgressView().controlSize(.small) }
        } bar: {
            Button("Skip") { go(.place) }.buttonStyle(.plain).foregroundStyle(Color.soft)
            Spacer()
            next("Look Around") { looking = true }.disabled(looking)
        }
        .task(id: looking) {
            guard looking else { return }
            await model.look()
            // Four seconds of looking, not counting the Mac's own question.
            // Half a minute at most, in case they're off in another app.
            var left = 8, turns = 0
            while left > 0, turns < 60, step == .look, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                turns += 1
                if NSApp.isActive { left -= 1 }
            }
            looking = false
            foundNone = true
            if step == .look, !Task.isCancelled { go(.place) }
        }
    }

    private var foundName: String {
        guard let foundOne else { return "" }
        return HomeChurn.macName(foundOne) ?? "Churn"
    }

    private var found: some View {
        SetupPage(title: "There’s a Churn at home", text: "You can watch everything on it from this Mac.") {
            Card {
                Text(verbatim: foundName)
                Text(verbatim: foundOne?.host() ?? "").font(.callout).foregroundStyle(Color.soft)
            }
            problem
        } bar: {
            Button("Share films from this Mac instead") { foundOne = nil; hosting = true; cinema.server.getReady(); go(.films) }
                .buttonStyle(.plain).foregroundStyle(Color.soft)
            Spacer()
            next("Use This One") {
                cinema.server.neverMind()
                go(.letIn)
            }
        }
    }

    @ViewBuilder private var problem: some View {
        if let message = model.message {
            Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var letIn: some View {
        if own { signInHere } else { askToBeLetIn }
    }

    /// Nobody at another screen could let this Mac in to itself.
    private var signInHere: some View {
        SetupPage(title: "Sign in on this Mac", text: "With the name and password you chose for Churn.") {
            problem
        } bar: {
            Spacer()
            next("Sign In") { model.signIn(presenting: approval) }
        }
    }

    private var askToBeLetIn: some View {
        SetupPage(title: "Ask to be let in",
             text: "This code is showing at the other end, and on phones that already use it. Someone there only needs to press Allow.") {
            Group {
                if case .waitingForPhone(_, let code) = model.phase {
                    Text(verbatim: code).font(.system(size: 34, weight: .semibold, design: .monospaced)).tracking(4)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                } else if model.message == nil {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            problem
            if model.message != nil {
                Button("Ask Again") { model.signInFromPhone() }.buttonStyle(LampButton(quiet: true))
            }
        } bar: {
            back(foundOne == nil ? .address : .found)
            Spacer()
            Button("Sign In Myself") {
                model.stopWaitingForPhone()
                model.signIn(presenting: approval)
            }
            .buttonStyle(LampButton(quiet: true))
            .help("With your name or a passkey, in Churn’s own page")
        }
        .onAppear { model.signInFromPhone() }
        .onDisappear { model.stopWaitingForPhone() }
    }

    private var place: some View {
        SetupPage(title: "Where are your films?", text: foundNone ? "Churn didn’t find another Churn on your network." : "Churn can play them from this Mac, or from another computer at home.") {
            Picker("Where are your films?", selection: $hosting) {
                choice("On this Mac", "Or on a drive plugged in to it. Other devices at home can watch them too.").tag(true)
                choice("On another computer", "A home server or another Mac that already runs Churn.").tag(false)
            }
            .pickerStyle(.radioGroup).labelsHidden()
        } bar: {
            back(.look)
            Spacer()
            next {
                if hosting {
                    // The download uses up part of the wait during the questions.
                    cinema.server.getReady()
                    go(.films)
                } else {
                    cinema.server.neverMind()
                    go(.address)
                }
            }
        }
    }

    private func choice(_ title: String, _ detail: String) -> some View {
        let title = Text(title).font(.system(size: 14, weight: .medium))
        let detail = Text(detail).font(.callout).foregroundStyle(Color.soft)
        return Text("\(title)\n\(detail)")
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
    }

    private var address: some View {
        @Bindable var model = model
        return SetupPage(title: "Where is it?", text: "Check that it’s on, and on the same network as this Mac.") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Its address").font(.callout).foregroundStyle(Color.soft)
                TextField("Its address", text: $model.address, prompt: Text("living-room.local"))
                    .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large).autocorrectionDisabled()
                    .focused($typing, equals: .address)
            }
            problem
            Text("If you chose Don’t Allow, this Mac can’t reach others at home.")
                .font(.callout).foregroundStyle(Color.soft)
            Button("Open Local Network Settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
            }
            .buttonStyle(.link)
        } bar: {
            back(.place)
            Spacer()
            next(model.phase == .finding ? "Connecting…" : "Connect") { Task { await model.connect() } }
                .disabled(model.address.trimmingCharacters(in: .whitespaces).isEmpty || model.phase == .finding)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            typing = .address
        }
    }

    private var films: some View {
        SetupPage(title: "Which folder are they in?",
             text: "Churn shows whatever you put here. Your films stay ordinary files in an ordinary folder.") {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: folderExists ? cinema.filmsFolder.path : "/Library"))
                    .resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading) {
                    Text(verbatim: cinema.filmsFolder.lastPathComponent)
                    Text(verbatim: whereabouts).font(.callout).foregroundStyle(Color.soft)
                }
                Spacer()
                Button("Choose…") { if let url = cinema.chooseFolder() { folderProblem = nil; cinema.use(url) } }
            }
            .padding(12).background(.white.opacity(0.05), in: .rect(cornerRadius: 11))
            Text(folderProblem ?? "The rest of your Mac stays out of its reach. To find posters, Churn sends film titles to The Movie Database, never the films or your name.")
                .font(.callout).foregroundStyle(folderProblem == nil ? Color.soft : .orange)
                .fixedSize(horizontal: false, vertical: true)
            if let other = model.client?.baseURL.host(), !cinema.isWatchingHere {
                Text("Churn on this Mac will then show these films instead of the ones on \(other).")
                    .font(.callout).foregroundStyle(Color.soft)
            }
        } bar: {
            if model.phase == .ready {
                Button("Cancel") { finish() }.buttonStyle(.plain).foregroundStyle(Color.soft).keyboardShortcut(.cancelAction)
            } else { back(.place) }
            Spacer()
            next {
                do { try cinema.settleFilms(); go(.signIn) }
                catch { folderProblem = "Churn can’t use that folder. Choose another one." }
            }
        }
    }

    private var folderExists: Bool { FileManager.default.fileExists(atPath: cinema.filmsFolder.path) }

    private var whereabouts: String {
        let parent = cinema.filmsFolder.deletingLastPathComponent()
        let name = FileManager.default.componentsToDisplay(forPath: parent.path)?.last ?? parent.lastPathComponent
        return folderExists ? "In \(name)" : "A new folder in \(name)"
    }

    private var signInReady: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && password.count >= 8
            && password == password.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var signIn: some View {
        SetupPage(title: "Who’s watching?",
             text: "This sign-in is for Churn in your home. There’s no account with us.") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Your name").font(.callout).foregroundStyle(Color.soft)
                TextField("Your name", text: $name).textContentType(.username).accessibilityLabel("Your name")
                    .focused($typing, equals: .name).onSubmit { typing = .password }
                Text("Password").font(.callout).foregroundStyle(Color.soft).padding(.top, 8)
                HStack {
                    Group {
                        if showsPassword { TextField("At least 8 characters", text: $password).autocorrectionDisabled() }
                        else { SecureField("At least 8 characters", text: $password).textContentType(.newPassword) }
                    }
                    .accessibilityLabel("Password").focused($typing, equals: .password)
                    Button(showsPassword ? "Hide" : "Show") { showsPassword.toggle() }
                }
            }
            .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large)
            Text("You’ll need it in a browser or on someone else’s device, so save it in Passwords. You can add the rest of the household later.")
                .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        } bar: {
            back(.films)
            Spacer()
            next {
                name = name.trimmingCharacters(in: .whitespaces)
                go(.when)
                Task { [name, password] in await cinema.setUp(name: name, password: password) }
            }
            .disabled(!signInReady)
        }
        .task {
            if name.isEmpty { name = NSFullUserName().split(separator: " ").first.map(String.init) ?? "" }
            // Once the page is in place: a field sliding in can't take the cursor.
            try? await Task.sleep(for: .milliseconds(400))
            typing = name.isEmpty ? .name : .password
        }
        .onChange(of: showsPassword) { typing = .password }
    }

    private var when: some View {
        @Bindable var cinema = cinema
        return SetupPage(title: "When can other screens watch?", text: "Watching on this Mac works either way.") {
            Picker("When can other screens watch?", selection: $cinema.anyTime) {
                choice("Any time" + (Cinema.isPortable ? "" : " (suggested)"),
                       "This Mac stays awake while it’s plugged in. The screen still sleeps.").tag(true)
                choice("Only while this Mac is awake" + (Cinema.isPortable ? " (suggested)" : ""),
                       "It sleeps as it does now." + (Cinema.isPortable ? " Closing the lid stops sharing." : "")).tag(false)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            Text("Churn opens by itself when you log in, so films are there after a restart. You can change both in Settings.")
                .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        } bar: { next { go(.focus) } }
    }

    private var focus: some View {
        let server = cinema.server
        return Group {
            if case .problem(let problem) = server.state {
                SetupPage(title: problem.title, text: problem.help) {} bar: {
                    next("Try Again") { Task { await cinema.retry() } }
                }
            } else if cinema.cantSignIn {
                SetupPage(title: "Almost there", text: "Churn is running, but this Mac couldn’t sign in to it.") {} bar: {
                    next("Try Again") { Task { await cinema.retry() } }
                }
            } else {
                SetupPage(title: ready ? "In focus" : "Bringing the picture into focus",
                     text: ready ? "Your cinema is running."
                         : "A few minutes on a fast connection. You can close this window; Churn carries on.") {
                    Card {
                        Check("Getting Churn", done: server.progress >= 0.2)
                        Check("Preparing your cinema", done: server.progress >= 0.95)
                        Check("Turning on the lamp", done: ready)
                    }
                } bar: { next { go(.notes) }.disabled(!ready) }
            }
        }
        .animation(.easeOut(duration: 0.3), value: ready)
    }

    private var notes: some View {
        let on = model.extras["claude"]?.isOn == true
        return SetupPage(title: "Add film notes from AI?",
             text: "Optional, and most people can skip it. It uses Claude, a paid service from a company called Anthropic.") {
            Card {
                Cost("Notes on a film", "An introduction, what to look out for, what to watch next", "2 to 5¢ each")
                Cost("A guide to a director or genre", "A longer read, researched on the web", "About 50¢ each")
            }
            Text("**A typical month:** notes on 10 films and one guide, about $1. Churn stops at $5 a month unless you change it.")
                .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
            Text("**If you skip:** playing, searching, posters, trailers and everyday suggestions all still work. You can add it later in Settings.")
                .font(.callout).foregroundStyle(Color.soft).fixedSize(horizontal: false, vertical: true)
        } bar: {
            if !on {
                Button("Add Claude…") { addsClaude = true }.buttonStyle(LampButton(quiet: true))
                    .disabled(model.extras["claude"] == nil)
            }
            Spacer()
            next(on ? "Continue" : "Skip") { go(.screens) }
        }
        .task { await model.extras.load(model.client) }
    }

    private var screens: some View {
        SetupPage(title: "Now your other screens",
             text: "Point your iPhone’s camera here. It gets the app and signs you in, with nothing to type.") {
            ConnectCode()
        } bar: {
            Text("Also in the File menu").font(.callout).foregroundStyle(Color.soft)
            Spacer()
            next("Finish") { go(.done) }
        }
    }
}

/// One question: a title, a sentence, its controls, and the way on.
private struct SetupPage<Content: View, Bar: View>: View {
    let title: String
    let text: String
    @ViewBuilder let content: Content
    @ViewBuilder let bar: Bar

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.system(size: 25, weight: .bold)).tracking(-0.35)
                            .accessibilityAddTraits(.isHeader)
                        Text(text).foregroundStyle(Color.soft)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack { bar }.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.system(size: 14))
        .padding(.init(top: 56, leading: 32, bottom: 24, trailing: 32))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.05), in: .rect(cornerRadius: 11))
    }
}

private struct Cost: View {
    let title: String, detail: String, price: String
    init(_ title: String, _ detail: String, _ price: String) { (self.title, self.detail, self.price) = (title, detail, price) }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(Color.soft)
            }
            Spacer()
            Text(price).font(.callout.weight(.semibold)).foregroundStyle(Color.lamp).fixedSize()
        }
        .accessibilityElement(children: .combine)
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
