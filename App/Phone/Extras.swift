import ChurnAPI
import SwiftUI

// The optional accounts Churn can use, for its admins on iPhone, iPad and Mac.
// Churn keeps the keys; this device only hands one over.

/// The household's extras, as Churn last described them.
@MainActor @Observable
final class Extras {
    private(set) var connections: [ServiceConnection] = []
    /// Counts changes, so pages showing what an extra adds look again.
    private(set) var revision = 0

    /// Quietly nothing when Churn is older, or this person isn't an admin.
    func load(_ client: ChurnClient?) async {
        guard let client, let found = try? await client.connections(), !Task.isCancelled else { return }
        connections = found
    }

    func change(_ work: () async throws -> [ServiceConnection]) async throws {
        connections = try await work()
        revision += 1
    }

    func clear() {
        connections = []
        revision += 1
    }

    subscript(id: String) -> ServiceConnection? { connections.first { $0.id == id } }

    /// The one extra a title page may mention, the most useful first.
    func suggestion(for kind: SearchResult.Kind) -> ServiceConnection? {
        let offers = kind == .movie ? ["mdblist", "claude"] : ["mdblist"]
        return offers.lazy.compactMap { self[$0] }.first { $0.suggest }
    }
}

/// One quiet line at the end of a title's page, for admins: an extra that
/// would add something here. Gone for good once dismissed.
struct ExtraHint: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let kind: SearchResult.Kind
    @State private var opened: ServiceConnection?

    var body: some View {
        VStack(alignment: .leading) {
            if let extra = model.extras.suggestion(for: kind) {
                HStack(spacing: 4) {
                    Button { opened = extra } label: {
                        (extra.id == "claude" ? Text("Add recommendations") : Text("Add ratings and reviews"))
                            .padding(.vertical, 10)
                            .contentShape(.rect)
                    }
                    Button {
                        Task { try? await model.extras.change { try await client().stopSuggesting(extra.id) } }
                    } label: {
                        Image(systemName: "xmark").font(.caption2.bold())
                            .frame(width: 40, height: 40)
                            .contentShape(.rect)
                            .accessibilityLabel(Text("Don't suggest this again"))
                    }
                }
                .buttonStyle(.plain)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, metrics.margin)
            }
        }
        .task {
            if model.user?.isAdmin == true, model.extras.connections.isEmpty { await model.extras.load(model.client) }
        }
        .sheet(item: $opened) { ExtraSheet(id: $0.id) }
    }

    private func client() throws -> ChurnClient {
        guard let client = model.client else { throw CancellationError() }
        return client
    }
}

/// Settings' list of extras: what each adds, and whether it's on.
struct ExtrasSection: View {
    @Environment(PhoneModel.self) private var model
    @State private var opened: ServiceConnection?

    var body: some View {
        Section {
            ForEach(model.extras.connections) { extra in
                #if os(macOS)
                LabeledContent {
                    HStack(spacing: 12) {
                        state(extra)
                        Button("Edit…") { opened = extra }
                            .accessibilityLabel(Text("Edit \(extra.adds)"))
                    }
                } label: { Text(verbatim: extra.adds) }
                #else
                NavigationLink { ExtraPage(id: extra.id) } label: {
                    LabeledContent { state(extra) } label: { Text(verbatim: extra.adds) }
                }
                #endif
            }
            if model.extras.connections.isEmpty, let base = model.client?.baseURL, let web = WebSettings.url(for: base) {
                Link("Open Churn Settings", destination: web)
            }
        } header: {
            Text("Extras")
        } footer: {
            Text("For everyone at home. Churn works without them.").foregroundStyle(.secondary)
        }
        .task { await model.extras.load(model.client) }
        .sheet(item: $opened) { ExtraSheet(id: $0.id) }
    }

    private func state(_ extra: ServiceConnection) -> Text {
        if extra.state == .refused { return Text("Needs Attention").foregroundStyle(.red) }
        return extra.isOn ? Text("On") : Text("Off")
    }
}

/// An extra's page by itself, from a title page or the Mac's Settings.
private struct ExtraSheet: View {
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        NavigationStack {
            ExtraPage(id: id)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 440, height: 380)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}

/// One extra, and the one thing to do there: connect it, or change it.
struct ExtraPage: View {
    @Environment(PhoneModel.self) private var model
    let id: String
    @State private var key = ""
    @State private var pastesKey = false
    @State private var code: ConnectionCode?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Form {
            if let extra = model.extras[id] {
                Section {
                    Text(verbatim: extra.detail)
                    if extra.state == .refused {
                        Text("\(extra.name) stopped accepting the key. Add a new one.").foregroundStyle(.red)
                    }
                }
                if extra.isSwitch { onOff(extra) } else if extra.state != .connected { connect(extra) }
                if let ai = extra.ai, extra.state == .connected { options(ai) }
                if extra.state != .off, !extra.isSwitch, !extra.methods.contains("web") {
                    Section {
                        Button("Disconnect", role: .destructive) {
                            act { try await $0.disconnect(id) }
                        }
                        .disabled(busy)
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            if let problem { Text(verbatim: problem).foregroundStyle(.red) }
                            if extra.state == .connected { note(extra) }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: model.extras[id]?.adds ?? ""))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: code?.id) { await followCode() }
    }

    @ViewBuilder private func connect(_ extra: ServiceConnection) -> some View {
        Section {
            if extra.takesCode, !pastesKey {
                if let code {
                    LabeledContent("Your Code") {
                        Text(verbatim: code.code).font(.title3.monospaced().bold()).textSelection(.enabled)
                    }
                    Link(destination: code.url) { Label("Approve on \(extra.name)", systemImage: "arrow.up.forward.square") }
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for you to approve it…").foregroundStyle(.secondary)
                    }
                } else {
                    Button("Sign In with \(extra.name)") { startCode() }.disabled(busy)
                    Button("Paste a Key Instead") { pastesKey = true }
                }
            } else if extra.takesKey {
                SecureField(text: $key, prompt: Text("Paste your key")) { Text("\(extra.name) Key") }
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit { save() }
                if let link = extra.keyUrl.flatMap(URL.init(string:)) {
                    Link(destination: link) { Label("Get a Key from \(extra.name)", systemImage: "arrow.up.forward.square") }
                }
                Button(busy ? "Checking…" : "Connect") { save() }
                    .disabled(busy || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else if let web = model.client.flatMap({ WebSettings.url(for: $0.baseURL) }) {
                Link(destination: web) { Label("Set Up in Churn on the Web", systemImage: "arrow.up.forward.square") }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if let problem, extra.state == .off { Text(verbatim: problem).foregroundStyle(.red) }
                note(extra)
            }
        }
    }

    private func onOff(_ extra: ServiceConnection) -> some View {
        Section {
            Toggle(isOn: Binding(get: { extra.isOn }, set: { on in
                act { on ? try await $0.turnOn(id) : try await $0.disconnect(id) }
            })) { Text(verbatim: extra.adds) }
                .disabled(busy)
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if let problem { Text(verbatim: problem).foregroundStyle(.red) }
                note(extra)
            }
        }
    }

    private func options(_ ai: ServiceConnection.AI) -> some View {
        Section {
            Toggle("Use Claude", isOn: Binding(get: { ai.enabled }, set: { on in
                act { try await $0.setAI(enabled: on, monthlyLimitCents: ai.monthlyLimitCents) }
            }))
            if ai.enabled {
                Picker("Monthly Spending Limit", selection: Binding(get: { ai.monthlyLimitCents }, set: { cents in
                    act { try await $0.setAI(enabled: true, monthlyLimitCents: cents) }
                })) {
                    ForEach(Self.limits(including: ai.monthlyLimitCents), id: \.self) { cents in
                        Text(verbatim: Self.dollars(Double(cents))).tag(cents)
                    }
                }
            }
        } footer: {
            if ai.enabled {
                Text("\(Self.dollars(ai.spentCents)) used this month.").foregroundStyle(.secondary)
            }
        }
        .disabled(busy)
    }

    private func note(_ extra: ServiceConnection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: extra.note)
            if extra.id == "tmdb" {
                // TMDB's terms ask for these words.
                Text(verbatim: "This product uses the TMDB API but is not endorsed or certified by TMDB.")
            }
        }
        .foregroundStyle(.secondary)
    }

    static func limits(including current: Int) -> [Int] { Set([200, 500, 1000, 2000, 5000, current]).sorted() }

    static func dollars(_ cents: Double) -> String {
        let whole = cents.truncatingRemainder(dividingBy: 100) == 0
        return (cents / 100).formatted(.currency(code: "USD").precision(.fractionLength(whole ? 0 : 2)))
    }

    // MARK: Doing it

    private func save() {
        let pasted = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty else { return }
        act {
            let list = try await $0.connect(id, apiKey: pasted)
            key = ""
            return list
        }
    }

    private func act(_ work: @escaping (ChurnClient) async throws -> [ServiceConnection]) {
        guard let client = model.client, !busy else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do { try await model.extras.change { try await work(client) } } catch { problem = error.localizedDescription }
        }
    }

    private func startCode() {
        guard let client = model.client, !busy else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do { code = try await client.startConnectionCode(id) } catch { problem = error.localizedDescription }
        }
    }

    /// Asks Churn whether the code was approved, while this page is open.
    private func followCode() async {
        guard let code, let client = model.client else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let state = try? await client.connectionCodeState(id, code: code.id) else { continue }
            switch state {
            case .waiting: continue
            case .connected: try? await model.extras.change { try await client.connections() }
            case .denied: problem = String(localized: "The sign-in was declined.")
            case .expired: problem = String(localized: "That code ran out. Get a new one.")
            }
            self.code = nil
            return
        }
    }
}
