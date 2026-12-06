import SwiftUI

// The picture behind a page that follows focus, as on Apple's TV app: move
// to a card and, after a moment, its backdrop fades in behind everything.

/// Which backdrop the page shows, and whether focus has left the top of the page.
@MainActor @Observable
final class FocusedArt {
    private(set) var url: URL?
    /// Focus is down in the rows, where the picture sits behind cards and text.
    private(set) var dimmed = false

    func show(_ url: URL?, dimmed: Bool) {
        if let url { self.url = url }
        self.dimmed = dimmed
    }
}

extension View {
    /// When this is focused, the page's backdrop becomes `url`. Not for a view
    /// that already has a `.focused` binding: call `FocusedArt.show` from that.
    /// - Parameter dimmed: dim the picture, as for cards in rows; not for the
    ///   hero at the top, which sits on the picture by design.
    func showsArtWhenFocused(_ url: URL?, dimmed: Bool = true) -> some View {
        modifier(ArtOnFocus(url: url, dimmed: dimmed))
    }
}

private struct ArtOnFocus: ViewModifier {
    @Environment(FocusedArt.self) private var art: FocusedArt?
    let url: URL?
    let dimmed: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: focused) { _, focused in
                if focused { art?.show(url, dimmed: dimmed) }
            }
    }
}

/// The full-screen picture behind the page. It keeps the old picture until
/// the new one has loaded, then crossfades, so moving fast never flashes black.
struct PageBackdrop: View {
    let art: FocusedArt
    @State private var shown: (url: URL, image: Image)?

    var body: some View {
        ZStack {
            Color.black
            if let shown {
                shown.image.resizable().aspectRatio(contentMode: .fill)
                    .id(shown.url)
                    .transition(.opacity)
            }
            // White text sits on the left and the rows lower down: darken
            // from the left and towards the bottom.
            LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.4), .clear],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
            Color.black.opacity(art.dimmed ? 0.45 : 0)
        }
        .animation(.easeInOut(duration: 0.6), value: art.dimmed)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: art.url) {
            guard let url = art.url, url != shown?.url else { return }
            // Wait for focus to settle, so sweeping along a row doesn't load every card's picture.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled,
                  let (data, _) = try? await ImageCache.session.data(from: url),
                  let image = UIImage(data: data), !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { shown = (url, Image(uiImage: image)) }
        }
    }
}
