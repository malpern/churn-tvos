import ChurnAPI
import Observation
import SwiftUI

/// A Mac window's place in the app: which sidebar section is showing, the
/// pages opened in each, and what Find is looking for. Each window has its
/// own, so two windows can be in different places.
@MainActor @Observable
final class MacNavigator {
    enum Section: String, Hashable, CaseIterable, Identifiable, Codable {
        case home, discover, find, movies, shows

        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .home: "Home"
            case .discover: "Discover"
            case .movies: "Movies"
            case .shows: "Shows"
            case .find: "Find Something New"
            }
        }

        var symbol: String {
            switch self {
            case .home: "house"
            case .discover: "sparkles"
            case .movies: "film"
            case .shows: "tv"
            case .find: "sparkle.magnifyingglass"
            }
        }

        /// ⌘1 to ⌘5, in the sidebar's order.
        var key: KeyEquivalent {
            KeyEquivalent(Character(String((Self.allCases.firstIndex(of: self) ?? 0) + 1)))
        }
    }

    /// The sidebar's selection. Optional because a List's selection is.
    var section: Section? = .home
    /// The pages opened in each section, so going back to one finds it as it was left.
    var paths: [Section: [Page]] = [:]
    /// What Find is looking for.
    var query = ""
    /// Counts asks to put the cursor in Find's field.
    private(set) var focusFind = 0

    var current: Section { section ?? .home }

    func path(for section: Section) -> Binding<[Page]> {
        Binding(get: { self.paths[section] ?? [] }, set: { self.paths[section] = $0 })
    }

    func show(_ section: Section) {
        self.section = section
        if section == .find { focusFind += 1 }
    }

    /// Opens a page, in the section showing if it has pages, else in Home.
    func open(_ item: ChurnAPI.LibraryItem) {
        let target = current
        section = target
        var path = paths[target] ?? []
        // Already showing it: stay, rather than open it twice.
        if path.last != .title(item) { path.append(.title(item)) }
        paths[target] = path
    }

    /// Goes where a link, Siri, Spotlight or Handoff asked.
    func go(_ destination: Destination) {
        switch destination {
        case let .page(item): open(item)
        case let .search(term):
            query = term
            show(.find)
        // On Its Way is a shelf at the top of Home.
        case .onItsWay:
            show(.home)
            popToTop()
        }
    }

    /// Back to the top of the section showing.
    func popToTop() { paths[current] = [] }
}

extension FocusedValues {
    /// The front window's navigator, for the menu bar's commands.
    @Entry var navigator: MacNavigator?
}
