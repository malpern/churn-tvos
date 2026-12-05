import SwiftUI

@main
struct ChurnSpikeApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if model.signedIn, let auto = AutoPlay.fromLaunchArguments() {
                    PlayerScreen(target: PlayTarget(id: auto.itemId, title: auto.itemId), quality: auto.quality, askTvos: auto.tvos,
                                 scenario: Scenario.fromLaunchArguments())
                } else if model.signedIn {
                    LibraryView()
                } else {
                    SignInView()
                }
            }
            .environment(model)
            .task {
                model.restoreDeviceToken()
                await model.checkSession()
            }
        }
    }
}

/// `-autoplay <itemId> [-autoquality max|high|medium|low] [-autoclient tvos]`
/// opens the player straight away, so a probe can run from `simctl launch`
/// without driving the focus engine.
struct AutoPlay {
    let itemId: String
    let quality: String
    let tvos: Bool

    static func fromLaunchArguments() -> AutoPlay? {
        let args = UserDefaults.standard  // -key value launch arguments land here, unpersisted
        guard let id = args.string(forKey: "autoplay"), !id.isEmpty else { return nil }
        return AutoPlay(itemId: id, quality: args.string(forKey: "autoquality") ?? "max",
                        tvos: args.string(forKey: "autoclient") == "tvos")
    }
}

@Observable
final class AppModel {
    var baseURLString = UserDefaults.standard.string(forKey: "baseURL") ?? ""
    var signedIn = false
    var userName: String?
    var message: String?

    /// The address typed on the sign-in screen, if it is a usable http(s) URL.
    var baseURL: URL? {
        guard let url = URL(string: baseURLString.trimmingCharacters(in: .whitespaces)),
              url.scheme == "http" || url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    var client: ChurnClient { ChurnClient(baseURL: baseURL ?? URL(string: "http://localhost")!) }

    @MainActor
    func checkSession() async {
        do {
            let session = try await client.session()
            signedIn = session.user != nil
            userName = session.user?.name
        } catch {
            message = "Session check failed: \(error.localizedDescription)"
        }
    }

    /// The code and address to show while waiting for someone to approve.
    var pairing: (code: String, approveURL: String)?

    @MainActor
    func restoreDeviceToken() {
        if let token = UserDefaults.standard.string(forKey: "deviceToken") { client.useDeviceToken(token) }
    }

    @MainActor
    func pair() async {
        UserDefaults.standard.set(baseURLString, forKey: "baseURL")
        message = nil
        do {
            let start = try await client.startPairing(deviceName: "Churn Spike (Simulator)")
            pairing = (start.code, client.url(start.approvePath).absoluteString)
            while true {
                try await Task.sleep(for: .seconds(max(start.pollIntervalSeconds, 2)))
                let status = try await client.pairingStatus(code: start.code, pollToken: start.pollToken)
                if status.status == "pending" { continue }
                pairing = nil
                guard status.status == "approved", let token = status.token else {
                    message = "Pairing was denied."
                    return
                }
                UserDefaults.standard.set(token, forKey: "deviceToken")
                client.useDeviceToken(token)
                await checkSession()
                return
            }
        } catch {
            pairing = nil
            message = "Pairing failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    func signIn(username: String, password: String) async {
        UserDefaults.standard.set(baseURLString, forKey: "baseURL")
        do {
            _ = try await client.login(username: username, password: password)
            await checkSession()
            if !signedIn { message = "Signed in, but the session check says no user." }
        } catch {
            message = "Sign-in failed: \(error.localizedDescription)"
        }
    }
}

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @State private var username = ""
    @State private var password = ""
    @State private var signingIn = false
    @State private var waitingForApproval = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 24) {
            Text("Churn Spike").font(.largeTitle)
            TextField("Churn address, e.g. https://churn.example.ts.net", text: $model.baseURLString)
                .textContentType(.URL)
            TextField("Jellyfin username", text: $username)
                .textContentType(.username)
            SecureField("Password", text: $password)
                .textContentType(.password)
            Button(signingIn ? "Signing in…" : "Sign in") {
                signingIn = true
                Task {
                    await model.signIn(username: username, password: password)
                    password = ""
                    signingIn = false
                }
            }
            .disabled(signingIn || waitingForApproval || model.baseURL == nil || username.isEmpty || password.isEmpty)
            Button(waitingForApproval ? "Waiting for approval…" : "Pair this Apple TV") {
                waitingForApproval = true
                Task {
                    await model.pair()
                    waitingForApproval = false
                }
            }
            .disabled(signingIn || waitingForApproval || model.baseURL == nil)
            if let pairing = model.pairing {
                VStack(alignment: .leading, spacing: 8) {
                    Text(pairing.code).font(.system(size: 64, weight: .bold, design: .monospaced))
                    Text("Approve it in churn: \(pairing.approveURL)").font(.callout)
                }
            }
            if let message = model.message {
                Text(message).foregroundStyle(.red).font(.callout)
            }
        }
        .frame(maxWidth: 900)
        .padding(80)
    }
}
