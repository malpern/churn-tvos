import AppKit
import AVFoundation
import SwiftUI

/// The arrow keys, as Left and Right on the Apple TV remote. A press skips ten
/// seconds, and each further one adds ten. Holding it winds the film on or
/// back, and it keeps going after the key is let go: the same arrow again goes
/// faster, the other turns round. Space plays from there; Escape goes back to
/// where it was.
@MainActor @Observable
final class MacScan {
    enum Way: Double { case back = -1, forward = 1 }

    /// What presses have added up to, shown the moment a key goes down rather
    /// than when the film gets there.
    struct Skip: Equatable {
        var seconds: Double
        var target: Double
        var way: Way { seconds < 0 ? .back : .forward }
    }

    /// Seconds of film to a second, for each of the three speeds.
    static let speeds = [10.0, 30, 60]

    /// Which way it is winding; nil when it isn't.
    private(set) var way: Way?
    private(set) var speed = 1
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var skipped: Skip?

    @ObservationIgnored private let player: AVPlayer
    /// Whether the picture follows. Not for a film the server converts as it
    /// plays: that would begin again at every step.
    @ObservationIgnored var showsPicture = true
    /// Where it was before, to go back to.
    @ObservationIgnored private var origin = 0.0
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var winding: Task<Void, Never>?
    @ObservationIgnored private var isFindingPicture = false
    /// Where a skip still on its way will land, so quick presses add up.
    @ObservationIgnored private var landing: Double?
    @ObservationIgnored private var going: Task<Void, Never>?
    @ObservationIgnored private var forgetting: Task<Void, Never>?
    /// How long the server is given to see whether another press follows,
    /// before it is asked to begin again somewhere else.
    private static let settle = Duration.milliseconds(250)
    /// Near enough for a picture on the way.
    private static let near = CMTime(seconds: 5, preferredTimescale: 600)
    /// How long the last skip is still shown, and added to, once it has landed.
    private static let linger = Duration.milliseconds(900)

    /// Waits to see whether a press becomes a hold. Not left to the keyboard's
    /// own repeat, which people slow down or turn off.
    @ObservationIgnored private var holding: Task<Void, Never>?
    @ObservationIgnored private var hasRepeated = false
    @ObservationIgnored private let isDown: (UInt16) -> Bool
    private static let hold = Duration.milliseconds(300)

    init(player: AVPlayer, isDown: @escaping (UInt16) -> Bool = {
        CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0))
    }) {
        self.player = player
        self.isDown = isDown
    }

    var isOn: Bool { way != nil }
    /// Where the person is in the film: not where they are only looking.
    var place: Double? { isOn ? origin : nil }

    /// Skips, or moves along while winding.
    @discardableResult
    func skip(by seconds: Double) -> Bool {
        if isOn {
            move(by: seconds)
            return true
        }
        guard let item = player.currentItem, item.status == .readyToPlay,
              let target = PlayerSeek.target(position: landing ?? player.currentTime().seconds, offset: seconds,
                                             duration: item.duration.seconds) else { return false }
        let before = skipped.flatMap { ($0.seconds < 0) == (seconds < 0) ? $0.seconds : nil } ?? 0
        skipped = Skip(seconds: before + seconds, target: target)
        forgetting?.cancel()
        landing = target
        // A press while the film is on its way only moves where it is going.
        if going == nil || !isQuick(target, in: item) { go(on: item) }
        return true
    }

    /// Whether the film can be there at once: it plays as it is, or this part has already come.
    private func isQuick(_ seconds: Double, in item: AVPlayerItem) -> Bool {
        showsPicture || item.loadedTimeRanges.contains {
            $0.timeRangeValue.containsTime(CMTime(seconds: seconds, preferredTimescale: 600))
        }
    }

    /// Goes to where the presses lead, one seek at a time.
    private func go(on item: AVPlayerItem) {
        going?.cancel()
        going = Task { [weak self] in
            if let self, let landing, !isQuick(landing, in: item) {
                guard (try? await Task.sleep(for: Self.settle)) != nil else { return }
            }
            while let self, let target = landing, !Task.isCancelled {
                let time = CMTime(seconds: target, preferredTimescale: 600)
                if isQuick(target, in: item) {
                    // In 4K the exact moment takes a third of a second to find, and a
                    // picture near it a hundredth. So the picture moves with the key.
                    _ = await player.seek(to: time, toleranceBefore: Self.near, toleranceAfter: Self.near)
                    guard !Task.isCancelled else { return }
                    guard landing == target else { continue }
                }
                _ = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled else { return }
                if landing == target { landed() }
            }
        }
    }

    private func landed() {
        landing = nil
        going = nil
        forgetting = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.linger)) != nil else { return }
            self?.skipped = nil
        }
    }

    private func forgetSkip() {
        going?.cancel()
        forgetting?.cancel()
        (going, landing, skipped) = (nil, nil, nil)
    }

    /// Only for a film whose length is known. `origin` is where Escape goes back
    /// to, if not here. A test winds it by hand.
    @discardableResult
    func begin(_ way: Way, from origin: Double? = nil, byItself: Bool = true) -> Bool {
        guard !isOn, let item = player.currentItem, item.status == .readyToPlay else { return false }
        let (length, now) = (item.duration.seconds, landing ?? player.currentTime().seconds)
        guard length.isFinite, length > 0, now.isFinite else { return false }
        (self.way, speed, duration, position) = (way, 1, length, now)
        self.origin = origin ?? now
        forgetSkip()
        wasPlaying = player.timeControlStatus != .paused
        player.pause()
        guard byItself else { return true }
        winding = Task { [weak self] in
            let clock = ContinuousClock()
            var last = clock.now
            while (try? await Task.sleep(for: .milliseconds(50))) != nil {
                let now = clock.now
                self?.wind(for: (now - last) / .seconds(1))
                last = now
            }
        }
        return true
    }

    /// Another press while winding: faster, and then slow again; or the other way.
    func press(_ way: Way) {
        guard isOn else { return }
        speed = way == self.way ? speed % Self.speeds.count + 1 : 1
        self.way = way
    }

    func wind(for seconds: Double) {
        guard let way else { return }
        move(by: way.rawValue * Self.speeds[speed - 1] * seconds)
        // Back at the beginning there is nothing to wait for. At the end it
        // waits, so nothing is counted as watched.
        if way == .back, position <= 0 { finish() }
    }

    private func move(by seconds: Double) {
        position = min(max(0, position + seconds), max(0, duration - 1))
        showPicture()
    }

    /// The nearest picture that is quick to find, one at a time.
    private func showPicture() {
        guard showsPicture, !isFindingPicture else { return }
        isFindingPicture = true
        Task {
            _ = await player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                                  toleranceBefore: Self.near, toleranceAfter: Self.near)
            isFindingPicture = false
        }
    }

    /// Stops here.
    func finish(playing: Bool = true) {
        guard isOn else { return }
        land(at: position, playing: playing)
    }

    /// Back to where it was, as it was.
    func cancel() {
        guard isOn else { return }
        land(at: origin, playing: wasPlaying)
    }

    /// Somewhere chosen another way, as on Control Center's timeline. Winding had
    /// paused the film, so it goes on from there if it was playing.
    func go(to seconds: Double) {
        land(at: seconds, playing: isOn && wasPlaying)
    }

    private func land(at seconds: Double, playing: Bool) {
        stop()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if playing { player.play() }
    }

    /// Lets go, leaving the player as it is.
    func stop() {
        holding?.cancel()
        winding?.cancel()
        winding = nil
        forgetSkip()
        way = nil
    }

    // MARK: Keys

    /// Whether this was a key for skipping or winding, and has been dealt with.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if isOn, flags.isEmpty {
            switch event.charactersIgnoringModifiers {
            case " ", "\r":
                if !event.isARepeat { finish() }
                return true
            case "\u{1b}":
                cancel()
                return true
            default: break
            }
        }
        guard let seconds = PlayerSeek.offset(key: event.specialKey, modifiers: event.modifierFlags) else { return false }
        let way: Way = seconds < 0 ? .back : .forward
        if isOn {
            if !event.isARepeat { press(way) }
            return true
        }
        if event.isARepeat {
            hasRepeated = true
            return true
        }
        // Before the skip that a hold also begins with.
        let start = landing ?? player.currentTime().seconds
        guard skip(by: seconds) else { return false }
        let key = event.keyCode
        hasRepeated = false
        holding?.cancel()
        holding = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.hold)) != nil, let self, hasRepeated || isDown(key) else { return }
            begin(way, from: start)
        }
        return true
    }
}

/// How far the presses have gone, and to when.
struct MacSkipView: View {
    let scan: MacScan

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
    let scan: MacScan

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
