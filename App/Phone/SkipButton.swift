import ChurnPlayback
import UIKit

/// Skip Intro, Skip Recap and Skip Credits over the iPhone's and iPad's
/// player. The TV has a place for these in its own controls
/// (`contextualActions`); iOS has none, so this sits on top of the player,
/// above its transport bar, and shows only while there is something to skip.
@MainActor
final class SkipButton {
    let button = UIButton(configuration: .glass())
    private(set) var action: SkipAction?
    private let skip: (SkipAction) -> Void

    init(in view: UIView, skip: @escaping (SkipAction) -> Void) {
        self.skip = skip
        button.configuration?.image = UIImage(systemName: "forward.end.fill")
        button.configuration?.imagePlacement = .trailing
        button.configuration?.imagePadding = 8
        button.configuration?.buttonSize = .large
        button.isHidden = true
        button.addAction(UIAction { [weak self] _ in
            guard let self, let action else { return }
            UIImpactFeedbackGenerator(style: .light, view: button).impactOccurred()
            self.skip(action)
        }, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            // Clear of the player's own bar along the bottom.
            button.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -110),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 20),
        ])
    }

    func show(_ next: SkipAction?) {
        guard next != action else { return }
        action = next
        if let next { button.configuration?.title = next.title }
        guard button.isHidden != (next == nil) else { return }
        UIView.transition(with: button, duration: 0.25, options: .transitionCrossDissolve) {
            self.button.isHidden = next == nil
        }
    }

    func remove() {
        action = nil
        button.removeFromSuperview()
    }
}
