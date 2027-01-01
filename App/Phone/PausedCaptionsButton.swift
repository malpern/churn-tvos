import ChurnPlayback
import UIKit

/// Captions on or off over a paused movie, for a stream saved on the device.
/// The player's own menu lists that stream's tracks but can't keep one without
/// its text selected (see `CaptionsDriver`), so it never says that captions are
/// on. This says how they are.
@MainActor
final class PausedCaptionsButton {
    let button = UIButton(configuration: .glass())
    private let preference: CaptionPreference.Access
    private var token: (any NSObjectProtocol)?
    private var paused = false
    private var appearing: Task<Void, Never>?

    /// - Parameter neighbor: what may already be down there; this goes above it.
    init(in view: UIView, above neighbor: UIView?, preference: CaptionPreference.Access) {
        self.preference = preference
        button.configuration?.imagePadding = 8
        button.configuration?.buttonSize = .large
        button.isHidden = true
        button.accessibilityLabel = String(localized: "Captions")
        button.addAction(UIAction { [weak self] _ in self?.toggle() }, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            button.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -20),
            neighbor.map { button.bottomAnchor.constraint(equalTo: $0.topAnchor, constant: -12) }
                // Level with Skip, clear of the player's own bar along the bottom.
                ?? button.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -110),
        ])
        token = preference.center.addObserver(forName: CaptionPreference.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.show() }
        }
        show()
    }

    func setPaused(_ paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        appearing?.cancel()
        guard paused else { return setHidden(true) }
        // Scrubbing and skipping pause for a moment too.
        appearing = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            guard let self, self.paused else { return }
            setHidden(false)
        }
    }

    func remove() {
        appearing?.cancel()
        token.map(preference.center.removeObserver)
        token = nil
        button.removeFromSuperview()
    }

    private func toggle() {
        var next = preference.get()
        next.on.toggle()
        preference.set(next)
        UISelectionFeedbackGenerator(view: button).selectionChanged()
        show()
    }

    private func show() {
        let on = preference.get().on
        button.configuration?.title = on ? String(localized: "Captions On") : String(localized: "Captions Off")
        button.configuration?.image = UIImage(systemName: on ? "captions.bubble.fill" : "captions.bubble")
        // What's written on it, for Voice Control.
        button.accessibilityUserInputLabels = [button.configuration?.title ?? "", String(localized: "Captions")]
        button.accessibilityValue = on ? String(localized: "On") : String(localized: "Off")
    }

    private func setHidden(_ hidden: Bool) {
        guard button.isHidden != hidden else { return }
        UIView.transition(with: button, duration: 0.25, options: .transitionCrossDissolve) {
            self.button.isHidden = hidden
        }
    }
}
