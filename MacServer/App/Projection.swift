import SwiftUI

extension Color {
    /// The warm white of a projector lamp, Churn's accent everywhere.
    static let lamp = Color(red: 1, green: 0.878, blue: 0.761)
    static let ink = Color(red: 0.96, green: 0.937, blue: 0.914)
    static let soft = Color(red: 0.725, green: 0.686, blue: 0.651)
    static let panel = Color(red: 0.11, green: 0.098, blue: 0.09)
}

/// The picture on the wall. Its sharpness is the setup's real progress.
struct Projection: View {
    let lit: Bool
    let striking: Bool
    /// 0 is a glow of colour, 1 is sharp.
    let focus: Double
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            Color.black
            Image("city")
                .resizable()
                .scaledToFill()
                // Large first, small at the end: focus snaps in at the last turn.
                .blur(radius: 34 * pow(1 - focus, 1.3), opaque: true)
                .opacity(lit ? 1 : 0)
                .animation(.linear(duration: 0.8), value: focus)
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
