import AVFoundation
import CoreAudio

/// The first run's music, as for a silent film: a projector starts, someone at
/// a piano tries a few notes, and the tune comes together as the picture does.
/// Each piece is heard once, and there is quiet in between.
///
/// The projector is a Mayafot Mikra 62, recorded by Carlosjvives (CC BY 4.0);
/// the music was written for Churn.
@MainActor @Observable
final class Booth {
    enum Cue: String {
        case opening, first = "question-1", second = "question-2", third = "question-3", fourth = "question-4"
        case growing, theme
    }

    /// The person's choice, from the speaker button.
    var isOn: Bool { didSet { settle() } }
    /// Quiet while the person is in another app.
    var isAway = false { didSet { settle() } }

    @ObservationIgnored private var cue: Cue?
    @ObservationIgnored private var played: Set<Cue> = []
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var pausing: Task<Void, Never>?
    @ObservationIgnored private var checked = false

    init() {
        // "Play user interface sound effects" off in System Settings is an answer already.
        isOn = UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Int != 0
    }

    /// Goes on to the next piece, or to silence.
    func play(_ next: Cue?) {
        guard next != cue else { return }
        cue = next
        pausing?.cancel()
        if let old = player {
            player = nil
            old.setVolume(0, fadeDuration: 1.2)
            Task {
                try? await Task.sleep(for: .seconds(1.3))
                old.stop()
            }
        }
        settle()
    }

    /// Plays, or goes quiet and keeps its place.
    private func settle() {
        pausing?.cancel()
        guard isOn, !isAway else {
            guard let player else { return }
            player.setVolume(0, fadeDuration: 0.6)
            pausing = Task {
                try? await Task.sleep(for: .seconds(0.7))
                if !Task.isCancelled { player.pause() }
            }
            return
        }
        if player == nil, let cue, !played.contains(cue) {
            if !checked {
                checked = true
                // Somebody's music comes first.
                guard !Self.somethingIsPlaying else { return isOn = false }
            }
            played.insert(cue)
            guard let url = Bundle.main.url(forResource: cue.rawValue, withExtension: "m4a") else { return }
            player = try? AVAudioPlayer(contentsOf: url)
            player?.play()
        } else if let player, player.currentTime > 0 {
            player.play()
            player.setVolume(1, fadeDuration: 0.6)
        }
    }

    /// Whether any app is using the speakers.
    private static var somethingIsPlaying: Bool {
        var device = AudioDeviceID(), running: UInt32 = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }
}
