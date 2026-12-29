import ChurnAPI
import SwiftUI

/// Settings on iPhone and iPad, from the account menu: the account and Churn,
/// playback, notifications, and for admins the household's extras.
/// The same choices as the Mac's Settings window and the TV's Settings tab.
struct PhoneSettings: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var captions = CaptionsChoice.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Churn") {
                        Text(verbatim: model.churnName ?? String(localized: "Not signed in"))
                    }
                    LabeledContent("Signed in as") {
                        Text(verbatim: model.user?.name ?? "—")
                    }
                    Button("Sign Out", role: .destructive) {
                        dismiss()
                        model.signOut()
                    }
                    .disabled(model.phase != .ready)
                } header: {
                    Text("Account")
                } footer: {
                    Text("This device has its own sign-in. Remove it from Churn's list of paired devices to sign it out from anywhere.")
                }

                Section {
                    Toggle("Captions", isOn: captions.binding)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("In your preferred language when there's a choice. Changing captions while something plays changes them for what plays next too.")
                }

                if model.canDownload, let client = model.client {
                    DownloadQualitySection(client: client)
                }
                Section {
                    if let code = model.downloadPhoneCode {
                        LabeledContent("Download from Mac", value: "iPhone · \(code)")
                    }
                    Toggle("Download over Cellular", isOn: Binding(
                        get: { model.offline.allowsCellular },
                        set: { allowed in Task { await model.offline.allowCellular(allowed, client: model.client) } }
                    ))
                } header: {
                    Text("Downloads")
                } footer: {
                    if model.downloadPhoneCode != nil {
                        Text("On your Mac, right-click a movie and choose Download to iPhone. Movies sent from Mac always wait for Wi-Fi.")
                    }
                    Text("An hour of video is about 2.3 GB. When this is off, downloads you start wait for Wi-Fi, and don't use a personal hotspot.")
                }

                Section {
                    Button("Notification Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Churn tells you when something you got is ready to watch, and asks before a new device signs in.")
                }

                if model.user?.isAdmin == true { ExtrasSection() }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
