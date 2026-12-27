import AVFoundation
import SwiftUI

extension Color {
    /// The warm white of a projector lamp, Churn's accent everywhere.
    static let lamp = Color(red: 1, green: 0.878, blue: 0.761)
    static let ink = Color(red: 0.96, green: 0.937, blue: 0.914)
    static let soft = Color(red: 0.725, green: 0.686, blue: 0.651)
    static let panel = Color(red: 0.11, green: 0.098, blue: 0.09)
}

/// The picture on the wall during the first run. It sharpens with each answer,
/// and is perfectly sharp only once everything really works.
struct Projection: View {
    let lit: Bool
    let striking: Bool
    /// 0 is a glow of light, 1 is sharp.
    let focus: Double
    /// Dimmed and held still, for reading.
    var resting = false
    @State private var film = Film()
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.appearsActive) private var active

    var body: some View {
        let off = 1 - focus
        ZStack {
            Color.black
            Color.clear.overlay {
                picture
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(1 + 0.12 * off)
                    // Large first, small at the end: focus snaps in at the last turn.
                    .blur(radius: 26 * off * off, opaque: true)
            }
            .opacity(lit ? 1 : 0)
            .animation(.easeOut(duration: 0.8), value: focus)
            .overlay { Color.black.opacity(resting ? 0.55 : 0).animation(.easeInOut(duration: 1), value: resting) }
            .accessibilityElement()
            .accessibilityLabel("A towering city from the 1927 film Metropolis")
            if !still {
                Beam(open: striking ? 1 : 0)
                    .fill(LinearGradient(colors: [.lamp.opacity(0.85), .lamp.opacity(0.1), .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .opacity(lit ? 0 : striking ? 0.75 : 0)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                .opacity(lit ? 1 : 0)
            // Keeps the window's own buttons visible over a bright picture.
            LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.16))
                .opacity(lit ? 1 : 0)
        }
        .clipped()
        .task(id: !still && active && !resting) {
            // Runs only while someone is looking at it.
            if !still, active, !resting { await film.roll() }
        }
    }

    private var picture: Image {
        if let frame = film.frame, !still { Image(decorative: frame, scale: 1) } else { Image("city") }
    }
}

/// The moving picture, a frame at a time, so SwiftUI can blur it like any image.
@MainActor @Observable
final class Film {
    private(set) var frame: CGImage?
    @ObservationIgnored private var player: AVQueuePlayer?
    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private let context = CIContext(options: [.cacheIntermediates: false])

    /// Plays until the task is cancelled. Nothing without the clip.
    func roll() async {
        guard let clip = Bundle.main.url(forResource: "city", withExtension: "mp4", subdirectory: "Film") else { return }
        if player == nil {
            let player = AVQueuePlayer()
            player.isMuted = true
            // A picture, not something to keep the Mac awake for.
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: clip))
            self.player = player
        }
        player?.play()
        defer { player?.pause() }
        while !Task.isCancelled {
            show()
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func show() {
        guard let item = player?.currentItem else { return }
        let output: AVPlayerItemVideoOutput
        if let first = item.outputs.first as? AVPlayerItemVideoOutput { output = first } else {
            output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
        }
        let time = item.currentTime()
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        if let next = context.createCGImage(image, from: image.extent) { frame = next }
    }
}

/// Light opening out from the projector's lens on the left.
private struct Beam: Shape {
    var open: Double
    var animatableData: Double {
        get { open }
        set { open = newValue }
    }

    func path(in r: CGRect) -> Path {
        let near = r.height * (0.003 + 0.007 * open), far = r.height * (0.003 + 0.68 * open)
        return Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.midY - near))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY - far))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY + far))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY + near))
            p.closeSubpath()
        }
    }
}
