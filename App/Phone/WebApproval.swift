import AuthenticationServices
import ChurnAPI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Churn's approve page in a Safari sheet. It shares Safari's cookies and
/// passkeys, so someone already signed in to Churn in Safari only taps
/// Approve. The page doesn't redirect back to the app; the sheet closes when
/// the pairing poll sees the approval (the task is cancelled), or when the
/// person closes it (`present` throws).
@MainActor
final class WebApproval: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<Void, any Error>?

    func present(_ url: URL) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                begin(url, continuation)
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    private func begin(_ url: URL, _ continuation: CheckedContinuation<Void, any Error>) {
        guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
        self.continuation = continuation
        // On the Mac, AuthenticationServices calls this from its own XPC queue,
        // not the main thread. Written inside this @MainActor class it would be
        // main-actor isolated, and Swift traps when it runs elsewhere, so it is
        // @Sendable (any thread) and hops to the main actor itself.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("churn")) { @Sendable [weak self] _, error in
            let failure: any Error = error ?? CancellationError()
            Task { @MainActor in self?.finish(failure) }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        if !session.start() { finish(ChurnError.notHTTP) }
    }

    /// The approval arrived (or signing in was abandoned): close the sheet.
    private func stop() {
        session?.cancel()
        finish(CancellationError())
    }

    private func finish(_ error: any Error) {
        session = nil
        continuation?.resume(throwing: error)
        continuation = nil
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if canImport(UIKit)
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            // A sheet is only started from a window on screen, so a scene is always there.
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? UIWindow(windowScene: scenes[0])
            #else
            // The window Sign In was clicked in.
            return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? NSWindow()
            #endif
        }
    }
}
