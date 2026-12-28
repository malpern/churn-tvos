import ChurnAPI
import SwiftUI

/// Churn ▸ Settings (⌘,): the account and Churn, playback, and for admins the household's extras.
struct MacSettings: View {
    @Environment(PhoneModel.self) private var model
    /// The page last open, as Settings windows remember.
    @AppStorage("settingsTab") private var tab = "account"

    var body: some View {
        TabView(selection: $tab) {
            Tab("Account", systemImage: "person.crop.circle", value: "account") { AccountSettings() }
            Tab("Playback", systemImage: "play.rectangle", value: "playback") { PlaybackSettings() }
            #if SHARES_FILMS
            Tab("Sharing", systemImage: "tv.badge.wifi", value: "sharing") { SharingSettings() }
            #endif
            if model.user?.isAdmin == true {
                Tab("Extras", systemImage: "puzzlepiece.extension", value: "extras") { Form { ExtrasSection() }.formStyle(.grouped) }
            }
        }
        .frame(width: 460)
        .scenePadding()
    }
}

private struct AccountSettings: View {
    @Environment(PhoneModel.self) private var model
    @AppStorage(MenuBarOnItsWay.key) private var showInMenuBar = true

    var body: some View {
        Form {
            Section {
                LabeledContent("Churn") {
                    Text(verbatim: model.churnName ?? String(localized: "Not signed in"))
                }
                LabeledContent("Signed in as") {
                    Text(verbatim: model.user?.name ?? "—")
                }
                LabeledContent("") {
                    Button("Sign Out") { model.signOut() }
                        .disabled(model.phase != .ready)
                }
            } footer: {
                Text("This Mac has its own sign-in. Remove it from Churn's list of paired devices to sign it out from anywhere.")
                    .foregroundStyle(.secondary)
            }
            if model.canDownload, let client = model.client {
                DownloadQualitySection(client: client)
            }
            if model.canDownload {
                Section {
                    Toggle("Show On Its Way in the menu bar", isOn: $showInMenuBar)
                } footer: {
                    Text("While something is on its way. Churn tells you when it's ready to watch.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct PlaybackSettings: View {
    @State private var captions = CaptionsChoice.shared

    var body: some View {
        Form {
            Toggle("Captions", isOn: captions.binding)
            Text("In your preferred language when there's a choice. The player's subtitle menu changes it for what plays next too.")
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

/// On Its Way in the menu bar: what's coming, how far along, and a way in.
struct MenuBarOnItsWay: View {
    /// Not the first version's "showOnItsWayInMenuBar": macOS turned that off
    /// for everyone, whenever nothing was on its way.
    static let key = "onItsWayInMenuBar"
    @Environment(PhoneModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On Its Way").font(.headline)
            ForEach(model.arrivals.items.filter { $0.readyAt == nil }.prefix(6)) { arrival in
                let status = model.status(of: arrival)
                HStack(spacing: 10) {
                    Poster(url: model.image(arrival.imageUrl), title: arrival.title,
                           symbol: arrival.kind == .movie ? "film" : "tv")
                        .frame(width: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: arrival.title).lineLimit(1)
                        if case let .downloading(progress, _) = status {
                            ProgressView(value: progress).controlSize(.small)
                        }
                        status.text.font(.caption).foregroundStyle(status.tint)
                    }
                }
            }
            Divider()
            Button("Open Churn") {
                // The main window if one is open, rather than another.
                if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
                    window.makeKeyAndOrderFront(nil)
                } else {
                    openWindow(id: "main")
                }
                NSApp.activate()
                model.showOnItsWay()
            }
            .buttonStyle(.link)
        }
        .padding(14)
        .frame(width: 300)
    }
}
