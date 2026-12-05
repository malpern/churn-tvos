import ChurnAPI
import Foundation
import Observation
import UIKit

/// What to play, and from where: `startSeconds` nil resumes, 0 starts over.
struct PlayRequest: Identifiable, Hashable {
    let itemId: String
    let title: String
    var startSeconds: Double?
    var id: String { itemId }
}

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case launching
        case connect
        case pairing(code: String, approveURL: URL?)
        case ready
    }

    var phase: Phase = .launching
    var address = UserDefaults.standard.string(forKey: "serverAddress") ?? ""
    var message: String?
    private(set) var client: ChurnClient?
    private(set) var user: AuthUser?

    var library: [LibraryItem] = []
    var continueWatching: [ContinueWatchingItem] = []
    var libraryProblem: String?
    var playing: PlayRequest?
    /// Home's Resume takes focus once, at launch; later visits to Home leave
    /// focus where the viewer put it.
    @ObservationIgnored var launchFocusGiven = false

    private let store = CredentialStore()
    private var pairingTask: Task<Void, Never>?

    var movies: [LibraryItem] { library.filter { $0.type == .movie } }
    var shows: [LibraryItem] { library.filter { $0.type == .series } }

    // MARK: Signing in

    func start() async {
        guard let saved = store.load() else {
            phase = .connect
            return
        }
        let client = ChurnClient(baseURL: saved.baseURL, token: saved.token)
        do {
            let session = try await client.session()
            guard session.authenticated else { throw ChurnError.http(status: 401, code: nil, message: nil) }
            await signIn(client, user: session.user)
        } catch let error as ChurnError where error.isUnauthorized {
            forget(saying: "This Apple TV was unpaired. Pair it again.")
        } catch {
            // Offline or the server is down: keep the pairing and try the library anyway.
            await signIn(client, user: nil)
        }
    }

    /// Checks the address is a Churn this app can use, then shows a code to approve.
    func connect() {
        message = nil
        guard let baseURL = ChurnClient.parseAddress(address) else {
            message = ChurnError.invalidAddress.localizedDescription
            return
        }
        UserDefaults.standard.set(address, forKey: "serverAddress")
        pairingTask?.cancel()
        pairingTask = Task {
            let client = ChurnClient(baseURL: baseURL)
            do {
                try Compatibility.check(try await client.meta())
                let start = try await client.startPairing(deviceName: UIDevice.current.name)
                phase = .pairing(code: start.code, approveURL: client.approveURL(start))
                let approved = try await client.waitForApproval(start)
                let signedIn = client.signedIn(with: approved.token)
                try store.save(Credential(baseURL: baseURL, token: approved.token))
                await signIn(signedIn, user: approved.user)
            } catch is CancellationError {
                return
            } catch {
                phase = .connect
                message = error.localizedDescription
            }
        }
    }

    func cancelPairing() {
        pairingTask?.cancel()
        pairingTask = nil
        phase = .connect
    }

    func signOut() {
        forget(saying: nil)
    }

    private func signIn(_ client: ChurnClient, user: AuthUser?) async {
        self.client = client
        self.user = user
        // AVPlayer can't send an Authorization header, so media requests are
        // signed in with Churn's session cookie instead.
        if let cookie = client.sessionCookie { HTTPCookieStorage.shared.setCookie(cookie) }
        // Load before showing Home, so Resume is there to take the focus.
        await refresh()
        if self.client != nil { phase = .ready }
    }

    private func forget(saying text: String?) {
        store.delete()
        if let client, let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) {
            cookies.filter { $0.name == "churn_session" }.forEach(HTTPCookieStorage.shared.deleteCookie)
        }
        client = nil
        user = nil
        library = []
        continueWatching = []
        playing = nil
        message = text
        phase = .connect
    }

    // MARK: Library

    func refresh() async {
        guard let client else { return }
        do {
            async let libraryResponse = client.library()
            async let resumeResponse = client.continueWatching()
            let (lib, resume) = try await (libraryResponse, resumeResponse)
            library = lib.items
            continueWatching = resume.items
            libraryProblem = lib.state == .ok ? nil : (lib.detail ?? "Churn can't read the library (\(lib.state.rawValue)).")
        } catch let error as ChurnError where error.isUnauthorized {
            forget(saying: "This Apple TV was unpaired. Pair it again.")
        } catch {
            libraryProblem = error.localizedDescription
        }
    }

    /// The saved position of a movie or episode, if it is in Continue watching.
    func resumeItem(for itemId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.id == itemId && $0.upNext != true && $0.positionTicks > 0 }
    }

    /// The episode to offer for a show: the one in progress or up next.
    func resumeItem(forSeries seriesId: String) -> ContinueWatchingItem? {
        continueWatching.first { $0.seriesId == seriesId }
    }

    func play(_ request: PlayRequest) { playing = request }

    func imageURL(_ itemId: String, _ kind: ChurnClient.ImageKind = .primary, width: Int) -> URL? {
        client?.imageURL(itemId: itemId, kind: kind, maxWidth: width)
    }
}

/// SwiftUI has its own `LibraryItem` (for Xcode's library); in this app the name means Churn's.
typealias LibraryItem = ChurnAPI.LibraryItem
