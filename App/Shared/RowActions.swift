import SwiftUI

extension View {
    /// Lets the rows inside swipe open, outside a `List` too. Before iOS 27 and
    /// macOS 27 only a list's rows can; there each row's menu has the same actions.
    @ViewBuilder func swipeableRows() -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27, macOS 27, *) { swipeActionsContainer() } else { self }
        #else
        self
        #endif
    }
}

/// A row's action, with a short name under a swipe, where there's room for
/// little more than a word, and the full one in a menu and for VoiceOver.
struct RowAction: View {
    let full: String
    let short: String
    let symbol: String
    var role: ButtonRole?
    let swiped: Bool
    let act: () -> Void

    var body: some View {
        Button(swiped ? short : full, systemImage: symbol, role: role, action: act)
            .accessibilityLabel(Text(verbatim: full))
    }
}

/// How something the person asked for turned out, to feel as well as see.
/// Counted, so the same outcome twice in a row is felt twice.
struct Outcome: Equatable {
    let succeeded: Bool
    let count: Int
}
