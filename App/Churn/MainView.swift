import ChurnAPI
import SwiftUI

/// A tab bar across the top. Not the sidebar Apple's TV app uses: on tvOS 26
/// it holds the focus at launch and Resume can't get it (PLAN.md, Navigation).
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Home", systemImage: "house", value: .home) { stack(path: $model.homePath) { HomeView() } }
            Tab("Movies", systemImage: "film", value: .movies) { stack { LibraryGrid(kind: .movie) } }
            Tab("Shows", systemImage: "tv", value: .shows) { stack { LibraryGrid(kind: .series) } }
            Tab("Discover", systemImage: "sparkles", value: .discover) { stack { DiscoverView() } }
            Tab(value: .search, role: .search) { stack { SearchView() } }
            Tab(value: AppTab.people) { PeopleView() } label: {
                Label {
                    if let name = model.watching?.name, !name.isEmpty { Text(verbatim: name) } else { Text("Who's watching") }
                } icon: {
                    Image(systemName: "person.crop.circle")
                }
            }
            // An icon, like Search, so seven tabs fit across the screen.
            Tab(value: AppTab.settings) { stack { SettingsView() } } label: {
                Image(systemName: "gear").accessibilityLabel(Text("Settings"))
            }
        }
        .tabViewStyle(.tabBarOnly)
    }

    /// A tab's pages. Home's are in the model, so a Top Shelf link can open one.
    @ViewBuilder
    private func stack(path: Binding<NavigationPath>? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        if let path {
            NavigationStack(path: path) { pages(content()) }
        } else {
            NavigationStack { pages(content()) }
        }
    }

    private func pages(_ root: some View) -> some View {
        root
            .navigationDestination(for: LibraryItem.self) { TitleView(item: $0) }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .person(let id, let name): PersonView(id: id, name: name)
                case .learn: LearnView()
                case .subject(let subject): LearnSubjectView(subject: subject)
                }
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

    /// What VoiceOver says for `episode`: "Season 29, Episode 4", not "S twenty-nine, E four".
    static func spokenEpisode(_ season: Int?, _ episode: Int?) -> String? {
        guard let season, let episode else { return nil }
        return String(localized: "Season \(season), Episode \(episode)", comment: "Spoken season and episode number")
    }

    /// What VoiceOver says for a progress bar.
    static func watched(percent: Double) -> String {
        String(localized: "\(Int(min(max(percent, 0), 100).rounded())) percent watched")
    }

    static func facts(year: Int?, runtimeMinutes: Int?, rating: String? = nil) -> String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let runtimeMinutes, runtimeMinutes > 0 { parts.append(duration(minutes: runtimeMinutes)) }
        if let rating { parts.append(rating) }
        return parts.joined(separator: " · ")
    }
}
