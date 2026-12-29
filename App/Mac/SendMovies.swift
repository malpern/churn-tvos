import ChurnAPI
import SwiftUI

/// A local selection in one window. Only the chosen phone receives the IDs.
struct SendMovies: View {
    @Environment(MacNavigator.self) private var navigator
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var selected: Set<String>
    @State private var search = ""
    @State private var phones: [DownloadPhone]?
    @State private var destination = ""
    @State private var sending = false
    @State private var problem: String?

    static func initialPhone(_ phones: [DownloadPhone]) -> String {
        phones.count == 1 ? phones[0].id : ""
    }

    static func canSend(to destination: String, selected: Set<String>) -> Bool {
        !destination.isEmpty && (1...50).contains(selected.count)
    }

    private var movies: [ChurnAPI.LibraryItem] {
        model.movies.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download to iPhone").font(.title2.bold())
            if let phones {
                if phones.isEmpty {
                    if problem == nil {
                        Text("Open the latest Churn on your iPhone and sign in with this account, then try again.")
                    }
                    Button("Try Again") { Task { await load() } }
                } else {
                    Picker("iPhone", selection: $destination) {
                        if phones.count > 1 { Text("Choose an iPhone").tag("") }
                        ForEach(phones) { phone in
                            let duplicate = phones.filter { $0.name == phone.name }.count > 1
                            Text(verbatim: duplicate ? "\(phone.name) · \(phone.id.prefix(8))" : phone.name).tag(phone.id)
                        }
                    }
                    TextField("Find a movie", text: $search).textFieldStyle(.roundedBorder)
                    List(movies) { movie in
                        Toggle(isOn: Binding(get: { selected.contains(movie.id) }, set: { checked in
                            if checked { selected.insert(movie.id) } else { selected.remove(movie.id) }
                        })) {
                            Text(verbatim: movie.name)
                            if let year = movie.year { Text(verbatim: String(year)).foregroundStyle(.secondary) }
                        }
                        .disabled(selected.count >= 50 && !selected.contains(movie.id))
                    }
                    .listStyle(.bordered)
                    Text("Downloads start when Churn checks in on Wi-Fi. Open Churn on your iPhone to start sooner.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Looking for iPhones…")
            }
            if let problem { Text(verbatim: problem).foregroundStyle(.red) }
            HStack {
                if !selected.isEmpty { Text("\(selected.count) of 50 selected").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Queue Downloads") { Task { await send() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!Self.canSend(to: destination, selected: selected))
            }
        }
        .padding(22).frame(width: 460, height: phones?.isEmpty == false ? 510 : 230)
        .disabled(sending)
        .interactiveDismissDisabled(sending)
        .task { await load() }
        .onChange(of: model.phase) { if model.phase != .ready { dismiss() } }
    }

    private func load() async {
        guard let client = model.client else { return }
        problem = nil
        destination = ""
        phones = nil
        do {
            let found = try await client.downloadPhones()
            destination = Self.initialPhone(found)
            phones = found
        } catch {
            phones = []
            problem = String(localized: "Couldn’t reach iPhone downloads on this server.")
        }
    }

    private func send() async {
        guard !sending, Self.canSend(to: destination, selected: selected), let client = model.client, let phone = phones?.first(where: { $0.id == destination }) else { return }
        let ids = model.movies.map(\.id).filter(selected.contains)
        guard ids.count == selected.count else {
            selected = Set(ids)
            problem = String(localized: "The library changed. Check your selection and try again.")
            return
        }
        let session = model.signOuts
        sending = true
        defer { sending = false }
        do {
            try await client.queueMovies(ids, on: phone.id)
            guard session == model.signOuts else { return }
            let duplicate = phones?.filter { $0.name == phone.name }.count ?? 0
            let name = duplicate > 1 ? "\(phone.name) · \(phone.id.prefix(8))" : phone.name
            navigator.phoneConfirmation = .init(text: String(localized: "Queued for \(name)"))
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
