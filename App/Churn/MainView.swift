import ChurnAPI
import SwiftUI

/// A tab bar across the top. Not the sidebar Apple's TV app uses: on tvOS 26
/// it holds the focus at launch and Resume can't get it (PLAN.md, Navigation).
/// Discover, Learn and Search come in later
/// phases (PLAN.md, section 8).
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Home", systemImage: "house", value: .home) { stack { HomeView() } }
            Tab("Movies", systemImage: "film", value: .movies) { stack { LibraryGrid(kind: .movie) } }
            Tab("Shows", systemImage: "tv", value: .shows) { stack { LibraryGrid(kind: .series) } }
            Tab(value: .search, role: .search) { stack { SearchView() } }
            Tab(value: AppTab.people) { PeopleView() } label: {
                Label {
                    if let name = model.watching?.name, !name.isEmpty { Text(verbatim: name) } else { Text("Who's watching") }
                } icon: {
                    Image(systemName: "person.crop.circle")
                }
            }
            Tab("Settings", systemImage: "gear", value: .settings) { stack { SettingsView() } }
        }
        .tabViewStyle(.tabBarOnly)
    }

    private func stack(@ViewBuilder _ content: () -> some View) -> some View {
        NavigationStack {
            content().navigationDestination(for: LibraryItem.self) { TitleView(item: $0) }
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Churn") {
                LabeledContent("Server", value: model.client?.baseURL.absoluteString ?? "–")
                LabeledContent("Watching as", value: model.watching?.name ?? "–")
            }
            Section {
                Button(role: .destructive) { model.signOut() } label: {
                    if let name = model.watching?.name, !name.isEmpty {
                        Text("Remove \(name) from this Apple TV")
                    } else {
                        Text("Unpair this Apple TV")
                    }
                }
            } footer: {
                Text("To revoke it for good, remove it under Paired devices in Churn on the web.")
            }
        }
        .navigationTitle("Settings")
    }
}

// MARK: Formatting

enum Format {
    /// 198.5 → "3:18", 4000 → "1:06:40", in the viewer's locale.
    static func clock(_ seconds: Double) -> String {
        let total = Duration.seconds(Int(seconds))
        return total.formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    /// 22 → "22 min", 106 → "1 hr, 46 min", in the viewer's locale.
    static func duration(minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    static func episode(_ season: Int?, _ episode: Int?) -> String? {
        guard let season, let episode else { return nil }
        return String(localized: "S\(season), E\(episode)", comment: "Season and episode number, e.g. S29, E4")
    }

    static func facts(year: Int?, runtimeMinutes: Int?, rating: String? = nil) -> String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let runtimeMinutes, runtimeMinutes > 0 { parts.append(duration(minutes: runtimeMinutes)) }
        if let rating { parts.append(rating) }
        return parts.joined(separator: " · ")
    }
}
