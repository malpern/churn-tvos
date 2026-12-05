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

/// A title Churn could get. Pressing one that nobody has asked for offers
/// to request it, which adds it to Radarr or Sonarr in this person's name.
struct SearchResultCard: View {
    @Environment(AppModel.self) private var model
    let result: SearchResult
    @State private var confirming = false

    private var request: AppModel.TitleRequest? { model.requests[result.key] }

    private var status: LocalizedStringResource {
        switch request {
        case .sending: return "Requesting…"
        case .done: return "Requested"
        case .failed: return "Couldn't request. Press to try again."
        case nil: break
        }
        if result.available == true { return "Downloaded, on its way to the library" }
        if result.inLibrary == true { return "Requested" }
        return result.canRequest ? "Press to request" : "Not requested"
    }

    private var canAsk: Bool {
        guard result.canRequest else { return false }
        switch request {
        case nil, .failed: return true
        case .sending, .done: return false
        }
    }

    private var name: String {
        [result.title, result.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Button {
            if canAsk { confirming = true }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                Artwork(url: result.imageUrl.flatMap { model.client?.resolve($0) },
                        symbol: result.kind == .movie ? "film" : "tv",
                        width: CardSize.posterWidth, height: CardSize.posterHeight)
                Text(verbatim: name).font(.caption).lineLimit(1)
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(width: CardSize.posterWidth, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .confirmationDialog(Text("Request \(name)?"), isPresented: $confirming, titleVisibility: .visible) {
            Button("Request") { Task { await model.requestTitle(result) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(result.kind == .movie
                 ? "Churn adds the movie and starts looking for it. It appears in the library once it has downloaded."
                 : "Churn adds the show and starts looking for its episodes. They appear in the library as they download.")
        }
    }
}
