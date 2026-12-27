import SwiftUI

/// What is on the screen until a trailer plays: the title's own picture, quiet
/// behind its name. The first time, Churn has to get the trailer, which takes
/// several seconds. It goes when the trailer moves, so there is no black gap.
struct TrailerWait: View {
    let session: TrailerSession
    /// For a player whose own Close comes with controls that have nothing to do yet.
    var close: (() -> Void)?
    @State private var isLong = false

    #if os(tvOS)
    private static let foot: CGFloat = 100
    #else
    private static let foot: CGFloat = 36
    #endif

    var body: some View {
        ZStack {
            if !session.isMoving {
                waiting
                    .overlay(alignment: .topLeading) { closeButton }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.35), value: session.isMoving)
        .allowsHitTesting(close != nil && !session.isMoving)
        .task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.3)) { isLong = true } }
        }
    }

    @ViewBuilder private var closeButton: some View {
        #if os(iOS)
        if let close {
            Button("Close", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.top, 8)
        }
        #endif
    }

    private var waiting: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            Color.clear.overlay {
                AsyncImage(url: session.art, transaction: Transaction(animation: .easeOut(duration: 0.3))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
            .clipped()
            .opacity(0.55)
            .ignoresSafeArea()
            // The words sit low, off the faces, on a darker foot.
            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 20) {
                Text(verbatim: session.title.title)
                    .font(.title.weight(.semibold))
                    .multilineTextAlignment(.center)
                ProgressView()
                    #if !os(macOS) // where a tint hides it
                    .tint(.white)
                    #endif
                    .accessibilityLabel(Text("Getting the trailer"))
                // Its place is kept, so nothing moves when it appears.
                Text("The first time takes a few seconds.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .opacity(isLong ? 1 : 0)
                    .accessibilityHidden(!isLong)
            }
            .padding(.horizontal, 40)
            .padding(.bottom, Self.foot)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }
}
