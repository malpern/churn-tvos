import ChurnAPI
import SwiftUI
import UIKit

/// "What to Notice" over the paused film on iPhone and iPad. It is there only
/// while the film is paused, opens beside itself when tapped, and goes when
/// the film goes on.
@MainActor
final class NoticeButton: NSObject, UIPopoverPresentationControllerDelegate {
    let button = UIButton(configuration: .glass())
    private let notes: TitleNotesRequest
    private let tmdbId: Int
    private let client: ChurnClient
    private weak var controller: UIViewController?
    private weak var reading: UIViewController?
    private var tasks: [Task<Void, Never>] = []
    private var appearing: Task<Void, Never>?
    private(set) var paused = false

    init(in controller: UIViewController, tmdbId: Int, client: ChurnClient, notes: TitleNotesRequest = TitleNotesRequest()) {
        self.controller = controller
        self.tmdbId = tmdbId
        self.client = client
        self.notes = notes
        super.init()
        button.configuration?.title = String(localized: "What to Notice")
        button.configuration?.buttonSize = .large
        button.isHidden = true
        button.addAction(UIAction { [weak self] _ in self?.open() }, for: .primaryActionTriggered)
        button.translatesAutoresizingMaskIntoConstraints = false
        guard let view = controller.view else { return }
        view.addSubview(button)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            // Level with Skip, clear of the player's own bar along the bottom.
            button.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -110),
        ])
        tasks.append(Task { [weak self, notes] in
            await notes.follow(tmdbId: tmdbId, client: client)
            self?.update()
        })
    }

    func setPaused(_ paused: Bool) {
        guard paused != self.paused else { return }
        self.paused = paused
        appearing?.cancel()
        guard paused else {
            reading?.dismiss(animated: true)
            return update()
        }
        // Scrubbing and skipping pause for a moment too.
        appearing = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            self?.update()
        }
    }

    func remove() {
        paused = false
        appearing?.cancel()
        tasks.forEach { $0.cancel() }
        reading?.dismiss(animated: false)
        button.removeFromSuperview()
    }

    private func update() {
        let hidden = !(paused && notes.isWorthOffering)
        guard button.isHidden != hidden else { return }
        UIView.transition(with: button, duration: 0.25, options: .transitionCrossDissolve) {
            self.button.isHidden = hidden
        }
    }

    private func open() {
        guard let controller, reading == nil else { return }
        if notes.canAsk {
            tasks.append(Task { [notes, tmdbId, client] in await notes.ask(tmdbId: tmdbId, client: client) })
        }
        // An iPhone on its side is too short for them one above another.
        let columns = controller.traitCollection.verticalSizeClass == .compact
        let width = columns ? min(680, controller.view.bounds.width - 160) : 360
        let host = UIHostingController(rootView: Reading(notes: notes, columns: columns) { _ in })
        host.rootView = Reading(notes: notes, columns: columns) { [weak host] height in
            host?.preferredContentSize = CGSize(width: width, height: height)
        }
        host.preferredContentSize = CGSize(width: width, height: 120)
        host.modalPresentationStyle = .popover
        // A bright card would glare over a film in a dark room.
        host.overrideUserInterfaceStyle = .dark
        host.popoverPresentationController?.sourceView = button
        // Above the button, clear of the player's time bar.
        host.popoverPresentationController?.permittedArrowDirections = .down
        host.popoverPresentationController?.delegate = self
        reading = host
        controller.present(host, animated: true)
    }

    // Beside the button on an iPhone too, with the film still in view.
    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    private struct Reading: View {
        let notes: TitleNotesRequest
        let columns: Bool
        let resized: (CGFloat) -> Void

        var body: some View {
            ScrollView {
                PlayerNotes(request: notes, columns: columns)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resized($0) }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
