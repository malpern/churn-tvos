import ChurnServerKit
import SwiftUI

/// The answer to "Who is it for?".
struct Whose: Equatable {
    enum Choice: Hashable { case unsaid, me, person(FrontDoor.Person), someoneNew }
    /// Never "Me" by itself: a child's phone let in as whoever runs Churn
    /// could let others in.
    var choice = Choice.unsaid
    var name = ""

    var isNew: Bool { choice == .someoneNew }

    /// Nil until it's said, and until a new person has a name.
    var owner: FrontDoor.Owner? {
        switch choice {
        case .unsaid: return nil
        case .me: return .me
        case .person(let person): return .person(person)
        case .someoneNew:
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : .someoneNew(name)
        }
    }
}

/// Me, someone who's here already, or someone new, who only needs a name.
struct WhosePicker: View {
    let title: String
    let people: [FrontDoor.Person]
    let allowsMe: Bool
    @Binding var whose: Whose
    @FocusState private var naming: Bool

    /// Whoever has the name being typed.
    private var known: FrontDoor.Person? {
        let name = whose.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return people.first { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }
    }

    var body: some View {
        VStack(spacing: 10) {
            if allowsMe || !people.isEmpty {
                Picker(title, selection: $whose.choice) {
                    if whose.choice == .unsaid { Text("Choose…").tag(Whose.Choice.unsaid) }
                    if allowsMe { Text("Me").tag(Whose.Choice.me) }
                    ForEach(people) { Text(verbatim: $0.name).tag(Whose.Choice.person($0)) }
                    Divider()
                    Text("Someone New").tag(Whose.Choice.someoneNew)
                }
                .pickerStyle(.menu)
            }
            if whose.isNew {
                TextField("Their name", text: $whose.name, prompt: Text("Their name"))
                    .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large).autocorrectionDisabled()
                    .focused($naming)
                if let known {
                    Text("\(known.name) is already here. This will be another of their devices.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: whose.isNew) { _, new in naming = new }
    }
}

/// File ▸ Invite Someone: a name, then a link to send them. It opens Churn on
/// their phone already signed in as them.
struct InviteView: View {
    @Environment(Cinema.self) private var cinema
    @Environment(\.dismissWindow) private var dismiss
    /// Nil until Churn has said, and for good if it's too old to.
    @State private var people: [FrontDoor.Person]?
    @State private var asked = false
    @State private var whose = Whose(choice: .someoneNew)
    @State private var making = false
    @State private var failed = false

    var body: some View {
        VStack(spacing: 18) {
            if let invite = cinema.door.invite, let link = cinema.inviteLink { ready(invite, link) } else { ask }
        }
        .padding(28).frame(width: 380)
        .foregroundStyle(Color.ink)
        .animation(.smooth(duration: 0.3), value: cinema.door.invite)
        .task {
            cinema.door.forgetInvite()
            await load()
        }
    }

    private func load() async {
        people = await cinema.door.people()
        asked = true
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var ask: some View {
        if asked, people == nil {
            heading("Churn can’t do that just now", "It didn’t say who’s at home. Try again in a minute, or choose Churn ▸ Check for Updates.")
            HStack {
                Button("Cancel") { dismiss(id: "invite") }.buttonStyle(LampButton(quiet: true)).keyboardShortcut(.cancelAction)
                Button("Try Again") { Task { await load() } }.buttonStyle(LampButton()).keyboardShortcut(.defaultAction)
            }
        } else { form }
    }

    @ViewBuilder private var form: some View {
        heading("Invite Someone", "They get their own suggestions and their own place in what they watch. There’s no password to think of.")
        WhosePicker(title: "Who is it for?", people: people ?? [], allowsMe: false, whose: $whose)
        if failed {
            Text(whose.isNew ? "That didn’t work. Try another name." : "That didn’t work. Try again.")
                .font(.callout).foregroundStyle(.orange)
        }
        HStack {
            Button("Cancel") { dismiss(id: "invite") }.buttonStyle(LampButton(quiet: true)).keyboardShortcut(.cancelAction)
            Button("Make a Link") { make() }.buttonStyle(LampButton()).keyboardShortcut(.defaultAction)
                .disabled(whose.owner == nil || making || people == nil)
        }
    }

    private func make() {
        guard let owner = whose.owner else { return }
        (making, failed) = (true, false)
        Task {
            failed = await !cinema.door.makeInvite(for: owner)
            // The link has this Mac's name in it, so others have to be able to find it.
            if !failed { cinema.announce() }
            making = false
        }
    }

    @ViewBuilder private func ready(_ invite: FrontDoor.Invite, _ link: URL) -> some View {
        let name = invite.person.name
        if let device = invite.usedBy {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
                .accessibilityHidden(true)
            heading("\(name) is in", "On \(device.replacing("Churn on ", with: "")).")
        } else if invite.isOver {
            heading("That link no longer works", "It ran out, or a newer one took its place. Make another for \(name).")
        } else {
            heading("A link for \(name)", "It works once, in the next three days, on an iPhone or iPad that’s on your Wi-Fi at home.")
            ShareLink(item: link, subject: Text("Churn"),
                      message: Text("Here’s Churn, for our films at home. Open this on your iPhone or iPad while you’re on the Wi-Fi at home.")) {
                Label("Send to \(name)…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(LampButton(large: true))
            Text("Only send it to \(name). Whoever opens it first is signed in as them.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button("Invite Another") {
                whose = Whose(choice: .someoneNew)
                cinema.door.forgetInvite()
                Task { await load() }
            }
            .buttonStyle(LampButton(quiet: true))
            Button("Done") { dismiss(id: "invite") }.buttonStyle(LampButton(quiet: true)).keyboardShortcut(.cancelAction)
        }
    }
}
