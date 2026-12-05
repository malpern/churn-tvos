import ChurnAPI
import SwiftUI

/// A tab bar across the top. Not the sidebar Apple's TV app uses: on tvOS 26
/// it holds the focus at launch and Resume can't get it (PLAN.md, Navigation).
/// Discover, Learn and Search come in later
/// phases (PLAN.md, section 8).
struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        TabView {
            Tab("Home", systemImage: "house") { stack { HomeView() } }
            Tab("Movies", systemImage: "film") { stack { LibraryGrid(title: "Movies", items: model.movies) } }
            Tab("Shows", systemImage: "tv") { stack { LibraryGrid(title: "Shows", items: model.shows) } }
            Tab("Settings", systemImage: "gear") { stack { SettingsView() } }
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
                LabeledContent("Signed in as", value: model.user?.name ?? "–")
            }
            Section {
                Button("Unpair this Apple TV", role: .destructive) { model.signOut() }
            } footer: {
                Text("To revoke it for good, remove it under Paired devices in Churn on the web.")
            }
        }
        .navigationTitle("Settings")
    }
}

// MARK: Formatting

enum Format {
    /// 198.5 → "3:18", 4000 → "1:06:40".
    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func episode(_ season: Int?, _ episode: Int?) -> String? {
        guard let season, let episode else { return nil }
        return "S\(season), E\(episode)"
    }

    static func facts(year: Int?, runtimeMinutes: Int?, rating: String? = nil) -> String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let runtimeMinutes, runtimeMinutes > 0 {
            parts.append(runtimeMinutes >= 60 ? "\(runtimeMinutes / 60) hr \(runtimeMinutes % 60) min" : "\(runtimeMinutes) min")
        }
        if let rating { parts.append(rating) }
        return parts.joined(separator: " · ")
    }
}
