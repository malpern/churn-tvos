import ChurnAPI
import SwiftUI

/// Search: titles in the library first, which play, then titles Churn could get.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var response: SearchResponse?
    @State private var problem: String?

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: SearchMatches {
        // Churn's answer for an older query isn't shown against a newer one.
        let results = response?.query == trimmed ? response?.results ?? [] : []
        return SearchMatches(query: trimmed, library: model.library, results: results)
    }

    var body: some View {
        let matches = matches
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                if !matches.inLibrary.isEmpty {
                    Shelf("In your library") { ForEach(matches.inLibrary) { PosterCard(item: $0) } }
                }
                if !matches.elsewhere.isEmpty {
                    Shelf("Not in your library") { ForEach(matches.elsewhere) { SearchResultCard(result: $0) } }
                }
                if let problem {
                    Text(problem).foregroundStyle(.secondary)
                }
                if trimmed.count >= 2, matches.inLibrary.isEmpty, matches.elsewhere.isEmpty,
                   response?.query == trimmed {
                    ContentUnavailableView.search(text: trimmed)
                }
            }
        }
        .searchable(text: $query, prompt: Text("Movies and shows"))
        .searchSuggestions {
            ForEach(matches.inLibrary.prefix(5)) { item in
                Text(verbatim: item.name).searchCompletion(item.name)
            }
        }
        .task(id: trimmed) { await search(trimmed) }
    }

    private func search(_ text: String) async {
        guard let client = model.client, text.count >= 2 else {
            response = nil
            problem = nil
            return
        }
        // Wait for a pause in typing (or dictation) before asking Churn.
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        do {
            let answer = try await client.search(text)
            guard !Task.isCancelled else { return }
            response = answer
            let down = answer.services.filter { $0.state != "ok" }.map(\.id.localizedCapitalized)
            problem = down.isEmpty ? nil
                : String(localized: "\(down.formatted(.list(type: .and))) didn't answer, so some titles may be missing.")
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription
        }
    }
}

/// A title Churn could get. Requesting it comes with Discover (PLAN.md, phase 3).
struct SearchResultCard: View {
    @Environment(AppModel.self) private var model
    let result: SearchResult

    private var status: LocalizedStringResource {
        if result.available == true { return "Downloaded, on its way to the library" }
        if result.inLibrary == true { return "Requested" }
        return "Not requested"
    }

    var body: some View {
        Button {} label: {
            VStack(alignment: .leading, spacing: 12) {
                Artwork(url: result.imageUrl.flatMap { model.client?.resolve($0) },
                        symbol: result.kind == .movie ? "film" : "tv",
                        width: CardSize.posterWidth, height: CardSize.posterHeight)
                Text(verbatim: [result.title, result.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).lineLimit(1)
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: CardSize.posterWidth, alignment: .leading)
        }
        .buttonStyle(.borderless)
    }
}
