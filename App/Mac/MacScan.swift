import AppKit
import AVFoundation
import SwiftUI

/// The arrow keys in a player window, as Left and Right on the Apple TV remote.
/// While winding, Space plays from there and Escape goes back to where it was.
@MainActor
final class MacScanKeys {
    private let scan: FilmScan
    /// Waits to see whether a press becomes a hold. Not left to the keyboard's
    /// own repeat, which people slow down or turn off.
    private var holding: Task<Void, Never>?
    private var hasRepeated = false
    private let isDown: (UInt16) -> Bool
    private static let hold = Duration.milliseconds(300)

    init(_ scan: FilmScan, isDown: @escaping (UInt16) -> Bool = {
        CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0))
    }) {
        self.scan = scan
        self.isDown = isDown
    }

    func stop() {
        holding?.cancel()
        (holding, hasRepeated) = (nil, false)
    }

    /// Whether this was a key for skipping or winding, and has been dealt with.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if scan.isOn, flags.isEmpty {
            switch event.charactersIgnoringModifiers {
            case " ", "\r":
                if !event.isARepeat { scan.finish() }
                return true
            case "\u{1b}":
                scan.cancel()
                return true
            default: break
            }
        }
        guard let seconds = PlayerSeek.offset(key: event.specialKey, modifiers: event.modifierFlags) else { return false }
        let way: FilmScan.Way = seconds < 0 ? .back : .forward
        if scan.isOn {
            if !event.isARepeat { scan.press(way) }
            return true
        }
        if event.isARepeat {
            // Only of a press that was taken. Otherwise there was nothing to skip in.
            guard holding != nil else { return false }
            hasRepeated = true
            return true
        }
        // Before the skip that a hold also begins with.
        let start = scan.next
        stop()
        guard scan.skip(by: seconds) else { return false }
        let key = event.keyCode
        holding = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.hold)) != nil, let self, hasRepeated || isDown(key) else { return }
            scan.begin(way, from: start)
        }
        return true
    }
}

/// How far the presses have gone, and to when.
struct MacSkipView: View {
    let scan: FilmScan

    var body: some View {
        if let skipped = scan.skipped {
            HStack(spacing: 8) {
                Image(systemName: skipped.way == .forward ? "chevron.forward.2" : "chevron.backward.2")
                    .font(.body.weight(.bold))
                // The sign says which way too, for anyone who misses the arrow.
                Text(verbatim: "\(skipped.way == .forward ? "+" : "−")\(Int(abs(skipped.seconds)))")
                    .foregroundStyle(.white.opacity(0.75))
                Text(verbatim: PlayerSeek.clock(skipped.target) ?? "")
            }
            .font(.title2.monospacedDigit().weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.black.opacity(0.7), in: .capsule)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Which way the film is winding, how fast, and where it has got to.
struct MacScanView: View {
    let scan: FilmScan

    var body: some View {
        if let way = scan.way {
            VStack(spacing: 8) {
                // As on Apple TV: the time, which way, and how fast once it is faster.
                HStack(spacing: 8) {
                    Text(verbatim: PlayerSeek.clock(scan.position) ?? "")
                        .font(.title2.monospacedDigit().weight(.semibold))
                    Image(systemName: way == .forward ? "forward.circle" : "backward.circle")
                        .font(.title2.weight(.semibold))
                    // Keeps its place at the first speed, so nothing moves when it changes.
                    Text(verbatim: "\(scan.speed)")
                        .font(.title2.monospacedDigit().weight(.semibold))
                        .opacity(scan.speed > 1 ? 1 : 0)
                }
                ProgressView(value: scan.position, total: max(scan.duration, 1))
                    .frame(width: 260)
                    .tint(.white)
                Text("Space to play from here, Esc to go back")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(.black.opacity(0.7), in: .rect(cornerRadius: 16))
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(way == .forward ? Text("Fast-forwarding") : Text("Rewinding"))
            .accessibilityValue(Text(verbatim: PlayerSeek.clock(scan.position) ?? ""))
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}
