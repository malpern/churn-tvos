import ChurnAPI
import Foundation
import Observation

/// A search as it is typed: Churn's answer, and the films of the person it was for.
@MainActor @Observable
final class TitleSearch {
    /// Why some titles may be missing.
    private(set) var problem: String?
    private var response: SearchResponse?
    private var films: PersonResponse?
    @ObservationIgnored private var titles = LibraryTitles()

    /// Churn has answered this very search.
    func isAnswered(_ text: String) -> Bool { response?.query == text }

    /// What fits, from the library at once and from Churn when it has
    /// answered. An answer to an older search isn't shown against a newer one.
    func matches(_ text: String, in library: [LibraryItem], canDownload: Bool = true) -> SearchMatches {
        if titles.items != library { titles = LibraryTitles(library) }
        return SearchMatches(query: text, library: titles, response: isAnswered(text) ? response : nil,
                             canDownload: canDownload)
    }

    /// What the first person found was in, when the search was their name.
    func films(for matches: SearchMatches) -> PersonResponse? {
        guard matches.peopleFirst, films?.person.id == matches.people.first?.id else { return nil }
        return films
    }

    /// Asks Churn, after a pause in typing (or dictation).
    func search(_ text: String, client: ChurnClient?, pause: Duration = .milliseconds(350)) async {
        guard let client, !text.isEmpty else {
            response = nil
            films = nil
            problem = nil
            return
        }
        do {
            try await Task.sleep(for: pause)
            let answer = try await client.search(text)
            try Task.checkCancellation()
            response = answer
            let down = answer.services.filter { $0.state != "ok" }.map(\.id.localizedCapitalized)
            problem = down.isEmpty ? nil
                : String(localized: "\(down.formatted(.list(type: .and))) didn't answer, so some titles may be missing.")
            guard answer.peopleFirst == true, let person = answer.people?.first, films?.person.id != person.id else { return }
            // Without their films, the person is still there to open.
            let found = try? await client.person(person.id)
            if !Task.isCancelled { films = found }
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }
}
