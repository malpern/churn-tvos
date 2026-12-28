import AVKit
import SwiftUI

/// Holding Left or Right on the remote winds a film that is sent as it is, with
/// its picture. Apple's own winding would show one still picture and a moving
/// clock (see FilmScan). A film the server converts keeps Apple's.
@MainActor
final class TVWinding: NSObject, UIGestureRecognizerDelegate {
    private let scan: FilmScan
    /// Nothing to wind behind the next episode's offer, or with others watching
    /// too: every step would move their film as well.
    private let isAllowed: () -> Bool
    private var presses: [UIGestureRecognizer] = []
    private weak var view: UIView?
    private weak var controller: AVPlayerViewController?

    init(_ scan: FilmScan, isAllowed: @escaping () -> Bool) {
        self.scan = scan
        self.isAllowed = isAllowed
    }

    func attach(to controller: AVPlayerViewController) {
        guard view == nil, let view = controller.view else { return }
        self.view = view
        self.controller = controller
        for (way, button) in [(FilmScan.Way.back, UIPress.PressType.leftArrow), (.forward, .rightArrow)] {
            let hold = Hold { [weak self] in self?.scan.begin(way) }
            add(hold, button)
            add(Tap { [weak self] in self?.scan.press(way) }, button)
        }
        add(Tap { [weak self] in self?.scan.finish() }, .select, .playPause)
        add(Tap { [weak self] in self?.scan.cancel() }, .menu)
        followTheScan()

        guard let overlay = controller.contentOverlayView else { return }
        let hosting = UIHostingController(rootView: TVScanView(scan: scan))
        hosting.view.backgroundColor = .clear
        hosting.view.isUserInteractionEnabled = false
        hosting.view.frame = overlay.bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.addChild(hosting)
        overlay.addSubview(hosting.view)
        hosting.didMove(toParent: controller)
    }

    /// Winding pauses the film, and Apple's timeline would come up for that,
    /// under this one and stuck at where it paused.
    private func followTheScan() {
        withObservationTracking {
            controller?.showsPlaybackControls = !scan.isOn
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTheScan() }
        }
    }

    private func add(_ press: UIGestureRecognizer, _ buttons: UIPress.PressType...) {
        press.allowedPressTypes = buttons.map { NSNumber(value: $0.rawValue) }
        press.delegate = self
        view?.addGestureRecognizer(press)
        presses.append(press)
    }

    // MARK: Taking turns with Apple's controls

    func gestureRecognizerShouldBegin(_ press: UIGestureRecognizer) -> Bool {
        // Everything but a hold belongs to Apple's controls until the film winds.
        accepts(press)
    }

    func gestureRecognizer(_ press: UIGestureRecognizer, shouldReceive event: UIPress) -> Bool {
        accepts(press)
    }

    private func accepts(_ press: UIGestureRecognizer) -> Bool {
        press is Hold ? Self.acceptsHold(winding: scan.isOn, allowed: isAllowed(), onButton: isOnAButton) : scan.isOn
    }

    static func acceptsHold(winding: Bool, allowed: Bool, onButton: Bool) -> Bool {
        !winding && allowed && !onButton
    }

    /// Apple's controls wait to hear that a press isn't ours.
    func gestureRecognizer(_ press: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        !presses.contains(other)
    }

    /// In the row of buttons, Left and Right go from one to the next.
    private var isOnAButton: Bool {
        guard let view, let focused = UIFocusSystem.focusSystem(for: view)?.focusedItem else { return false }
        return focused is UIControl || focused is UICollectionViewCell
    }

    private final class Hold: UILongPressGestureRecognizer {
        private let action: () -> Void

        init(_ action: @escaping () -> Void) {
            self.action = action
            super.init(target: nil, action: nil)
            minimumPressDuration = 0.4
            addTarget(self, action: #selector(changed))
        }

        @objc private func changed() { if state == .began { action() } }
    }

    private final class Tap: UITapGestureRecognizer {
        private let action: () -> Void

        init(_ action: @escaping () -> Void) {
            self.action = action
            super.init(target: nil, action: nil)
            addTarget(self, action: #selector(tapped))
        }

        @objc private func tapped() { action() }
    }
}

/// As Apple's timeline looks while winding: where it has got to, which way, and
/// a number once it is faster.
struct TVScanView: View {
    let scan: FilmScan

    var body: some View {
        ZStack(alignment: .bottom) {
            if let way = scan.way {
                LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 340)
                VStack(alignment: .leading, spacing: 14) {
                    GeometryReader { line in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(.white.opacity(0.35))
                            Rectangle().fill(.white)
                                .frame(width: line.size.width * scan.position / max(scan.duration, 1))
                        }
                    }
                    .frame(height: 10)
                    .clipShape(.capsule)
                    HStack(spacing: 12) {
                        Text(verbatim: PlayerSeek.clock(scan.position) ?? "")
                        Image(systemName: way == .forward ? "forward.circle" : "backward.circle")
                        if scan.speed > 1 { Text(verbatim: "\(scan.speed)") }
                        Spacer()
                        Text(verbatim: "-" + (PlayerSeek.clock(max(0, scan.duration - scan.position)) ?? ""))
                    }
                    .font(.callout.monospacedDigit().weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 90)
                .padding(.bottom, 70)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(way == .forward ? Text("Fast-forwarding") : Text("Rewinding"))
                .accessibilityValue(Text(verbatim: PlayerSeek.clock(scan.position) ?? ""))
                .accessibilityIdentifier("winding")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.2), value: scan.isOn)
    }
}
