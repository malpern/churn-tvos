import ChurnAPI
import SwiftUI

// The phone layout, or the large one for the inner screen of iPhone Duo
// (ChurnKit's ScreenLayout). Read from the window's size and size class, and
// read again whenever they change, so folding or unfolding redraws the app in
// place: the same views and the same state, at new sizes.

extension EnvironmentValues {
    @Entry var screenLayout = ScreenLayout(width: 402, regularWidth: false)
}

extension View {
    /// Works out the layout for this view's width and hands it to everything inside.
    func screenLayout() -> some View { modifier(ScreenLayoutReader()) }
}

private struct ScreenLayoutReader: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var width = 402.0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            .environment(\.screenLayout, ScreenLayout(width: width, regularWidth: sizeClass == .regular))
    }
}

/// Posters in a grid: three across on a phone, more on a large screen.
extension ScreenLayout {
    var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: gridPosterWidth.lowerBound, maximum: gridPosterWidth.upperBound),
                  spacing: gridSpacing.across, alignment: .top)]
    }
}
