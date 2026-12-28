import AppKit
import ChurnServerKit

/// "Move Churn to Applications?", before anything else, when it's opened from
/// the disk image or Downloads.
@MainActor enum MoveToApplications {
    private static let declinedKey = "staysWhereItIs"
    private static var asked = false

    /// Asking that early uses up macOS's request to open a window, so after
    /// "Not Now" it's made again, as a click in the Dock would.
    static func openWindowIfAsked() {
        guard asked, !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
    }

    static func offer() {
        #if DEBUG
        // Trial builds run from anywhere, unless this is what's being tried:
        // `defaults write com.malpern.churn.mac offersMove -bool true`.
        guard UserDefaults.standard.bool(forKey: "offersMove") else { return }
        #endif
        guard !UserDefaults.standard.bool(forKey: declinedKey) else { return }
        let app = Bundle.main.bundleURL
        switch HomeInApplications().plan(for: app) {
        case .settled: return
        case .open(let place):
            guard ask("Churn is already in Applications", "Open that one instead. This copy can’t update itself from here.", "Open") else { return }
            open(place)
        case .copy(let place):
            guard ask("Move Churn to Applications?", "Churn can keep itself up to date there, and open when you log in.", "Move to Applications") else { return }
            do {
                try HomeInApplications.copy(app, to: place)
            } catch {
                let sorry = NSAlert()
                sorry.messageText = "Churn couldn’t move itself"
                sorry.informativeText = "Quit Churn, then drag it to your Applications folder in the Finder."
                sorry.runModal()
                return
            }
            // The download stays: moving it makes macOS ask to look in
            // Downloads. Opening it again leads to the one in Applications.
            open(place)
        }
    }

    private static func ask(_ title: String, _ more: String, _ yes: String) -> Bool {
        asked = true
        // Nothing has made the app object yet this early.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        NSApplication.shared.activate()
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, more)
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        let agreed = alert.runModal() == .alertFirstButtonReturn
        if !agreed, alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: declinedKey) }
        return agreed
    }

    /// Starts the one in Applications, and ends this one before it has begun.
    private static func open(_ place: URL) {
        let how = NSWorkspace.OpenConfiguration()
        how.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: place, configuration: how) { _, error in
            if error != nil { NSWorkspace.shared.activateFileViewerSelecting([place]) }
            exit(0)
        }
        // Nothing of this copy should start meanwhile.
        RunLoop.main.run(until: .now + 20)
        exit(0)
    }
}
