import AVFoundation
import CoreAudio

/// The projection booth heard during the first run: a projector through the
/// wall, a low room, and a focus ring. All of it is made here from noise and
/// sine waves; there are no recordings.
@MainActor @Observable
final class Booth {
    /// The person's choice, from the speaker button.
    var isOn: Bool { didSet { isOn ? enter() : hush() } }

    /// How loud each moment is. It steps back while someone reads about money.
    enum Moment {
        case opening, everyday, money, lightsUp, away
        var levels: (projector: Float, room: Float) {
            switch self {
            case .opening: (0, 0.03)
            case .everyday: (0.3, 0.022)
            case .money: (0.1, 0.014)
            case .lightsUp: (0, 0.01)
            case .away: (0, 0)
            }
        }
    }

    var moment = Moment.away { didSet { if isOn { enter() } } }

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let projector = AVAudioPlayerNode()
    @ObservationIgnored private let room = AVAudioPlayerNode()
    @ObservationIgnored private let once = AVAudioPlayerNode()
    @ObservationIgnored private var fade: Task<Void, Never>?
    @ObservationIgnored private var refused = false

    init() {
        // "Play user interface sound effects" off in System Settings is an answer already.
        isOn = UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Int != 0
    }

    func ring() { play(Sounds.ring) }
    func lightsUp() { play(Sounds.chord) }

    private func play(_ sound: [Float]) {
        guard isOn, engine?.isRunning == true, let buffer = Self.buffer(sound) else { return }
        once.scheduleBuffer(buffer)
        once.play()
    }

    private func enter() {
        guard engine != nil || moment != .away else { return }
        if engine == nil {
            // Somebody's music comes first.
            guard !refused, !Self.somethingIsPlaying else { refused = true; return isOn = false }
            start()
        }
        move(to: moment.levels)
    }

    private func hush() { move(to: (0, 0)) }

    private func start() {
        let engine = AVAudioEngine()
        for node in [projector, room, once] {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: Self.format)
        }
        (projector.volume, room.volume) = (0, 0)
        guard let ticks = Self.buffer(Sounds.projector), let hum = Self.buffer(Sounds.room),
              (try? engine.start()) != nil else { return }
        projector.scheduleBuffer(ticks, at: nil, options: .loops)
        room.scheduleBuffer(hum, at: nil, options: .loops)
        projector.play()
        room.play()
        self.engine = engine
    }

    /// Eases both sounds over about a second and a half.
    private func move(to levels: (projector: Float, room: Float)) {
        fade?.cancel()
        guard let engine else { return }
        fade = Task {
            for _ in 0..<60 {
                projector.volume += (levels.projector - projector.volume) * 0.09
                room.volume += (levels.room - room.volume) * 0.09
                try? await Task.sleep(for: .milliseconds(33))
                if Task.isCancelled { return }
            }
            (projector.volume, room.volume) = levels
            // Silence lets go of the speakers, once the last notes are over.
            guard levels == (0, 0) else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            engine.stop()
            self.engine = nil
        }
    }

    // MARK: The speakers

    private static let format = AVAudioFormat(standardFormatWithSampleRate: Sounds.rate, channels: 1)!

    private static func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return buffer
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

/// The waveforms themselves.
enum Sounds {
    static let rate = 44_100.0

    /// Eighteen pictures a second, each a claw and a softer shutter, heard
    /// through the booth's wall. Four seconds, looped.
    static let projector: [Float] = {
        var out = [Float](repeating: 0, count: Int(rate * 4))
        let beats = 144, step = Double(out.count) / Double(beats)
        for beat in 0..<beats {
            let soft = beat % 2 == 1
            let start = Int(Double(beat) * step + .random(in: -0.5...0.5) * rate * 0.002)
            let level = (soft ? 0.28 : 0.6) * Double.random(in: 0.85...1.15), tail = rate * (soft ? 0.004 : 0.007)
            for i in 0..<Int(tail * 7) where start + i >= 0 {
                out[(start + i) % out.count] += Float(.random(in: -1...1) * level * exp(-Double(i) / tail))
            }
        }
        return lowpass(out, 1500)
    }()

    /// A very low hum that breathes, like a big machine a few floors down.
    /// Eight seconds; every tone fits a whole number of times, so it loops.
    static let room: [Float] = {
        let count = Int(rate * 8), overlap = Int(rate)
        var brown = 0.0
        let noise = (0..<(count + overlap)).map { _ -> Double in
            brown = (brown + .random(in: -1...1) * 0.02) / 1.004
            return brown * 3
        }
        let out = (0..<count).map { i -> Float in
            let part = Double(i) / Double(overlap), t = Double(i) / rate
            var x = part < 1 ? noise[i] * part.squareRoot() + noise[count + i] * (1 - part).squareRoot() : noise[i]
            for (tone, level) in [(55.0, 0.16), (55.25, 0.12), (82.375, 0.07), (110.25, 0.035)] { x += level * sin(2 * .pi * tone * t) }
            return Float(x)
        }
        return lowpass(out, 190)
    }()

    /// A focus ring turning, three soft notches.
    static let ring: [Float] = {
        var out = [Float](repeating: 0, count: Int(rate * 0.2))
        for notch in 0..<3 {
            let start = Int(rate * 0.055 * Double(notch)), tone = 2300 + Double(notch) * 160
            for i in 0..<Int(rate * 0.03) {
                let t = Double(i) / rate
                out[start + i] += Float(0.05 * exp(-t / 0.004) * sin(2 * .pi * tone * t) * .random(in: 0.6...1))
            }
        }
        return out
    }()

    /// The lights coming up: four quiet notes, one after another.
    static let chord: [Float] = {
        (0..<Int(rate * 5.5)).map { i in
            var x = 0.0
            for (n, tone) in [130.8, 196, 261.6, 329.6].enumerated() {
                let t = Double(i) / rate - Double(n) * 0.12
                guard t > 0 else { continue }
                x += 0.032 * (t < 1.2 ? t / 1.2 : exp(-(t - 1.2) * 1.5)) * sin(2 * .pi * tone * t)
            }
            return Float(x * min(1, (5.5 - Double(i) / rate) * 4))
        }
    }()

    /// Twice through, so the end of a loop meets its beginning.
    private static func lowpass(_ x: [Float], _ cutoff: Double) -> [Float] {
        let k = Float(1 - exp(-2 * .pi * cutoff / rate))
        var a: Float = 0, b: Float = 0, out = x
        for _ in 0..<2 {
            for i in x.indices {
                a += k * (x[i] - a)
                b += k * (a - b)
                out[i] = b
            }
        }
        return out
    }
}
