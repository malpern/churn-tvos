import ChurnAPI
import Foundation
import Network

/// Looks for a Mac at home running Churn's server.
@MainActor
protocol HomeFinding: AnyObject {
    /// Called with each address found, on the main actor.
    var found: @MainActor (URL) -> Void { get set }
    func start()
    func stop()
}

/// The first time, iOS and tvOS ask whether Churn may look at the network, so
/// this goes on until stopped: the answer can take as long as it takes.
@MainActor
final class HomeFinder: HomeFinding {
    var found: @MainActor (URL) -> Void = { _ in }
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: HomeChurn.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let addresses = results.compactMap { result -> URL? in
                guard case let .bonjour(txt) = result.metadata else { return nil }
                return HomeChurn.address(txt[HomeChurn.addressKey])
            }
            MainActor.assumeIsolated { addresses.forEach { self?.found($0) } }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}

/// For tests and the demo: finds what it is told to.
@MainActor
final class NoHomeFinder: HomeFinding {
    var found: @MainActor (URL) -> Void = { _ in }
    private(set) var running = false
    func start() { running = true }
    func stop() { running = false }
}
