import SwiftUI

@main
struct ChurnSpikeApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if model.signedIn {
                    LibraryView()
                } else {
                    SignInView()
                }
            }
            .environment(model)
            .task { await model.checkSession() }
        }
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
    @State private var busy = false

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
            Button(busy ? "Signing in…" : "Sign in") {
                busy = true
                Task {
                    await model.signIn(username: username, password: password)
                    password = ""
                    busy = false
                }
            }
            .disabled(busy || model.baseURL == nil || username.isEmpty || password.isEmpty)
            if let message = model.message {
                Text(message).foregroundStyle(.red).font(.callout)
            }
        }
        .frame(maxWidth: 900)
        .padding(80)
    }
}
