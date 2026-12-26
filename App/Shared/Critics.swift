import ChurnAPI
import SwiftUI

// Words and pictures for ratings and suggestions, the same in every app.

/// Rotten Tomatoes' picture and the score beside it.
struct ScoreMark: View {
    enum By { case critics, audience }
    let score: TitleRatings.Score
    let by: By
    @ScaledMetric private var size: CGFloat

    init(_ score: TitleRatings.Score, by: By, size: CGFloat = 20) {
        self.score = score
        self.by = by
        _size = ScaledMetric(wrappedValue: size)
    }

    private var picture: String {
        switch by {
        case .critics: score.fresh ? "fresh" : "rotten"
        case .audience: score.fresh ? "popcorn" : "spilled"
        }
    }

    var body: some View {
        HStack(spacing: size * 0.3) {
            Image(picture).resizable().scaledToFit().frame(width: size, height: size)
            Text(verbatim: "\(score.score)%").monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(by == .critics ? Text("\(score.score) percent of critics liked it")
                            : Text("\(score.score) percent of viewers liked it"))
    }
}

extension TitleRatings.Split {
    var text: Text {
        switch self {
        case .audience: Text("Audiences liked it more than critics")
        case .critics: Text("Critics liked it more than audiences")
        }
    }
}

/// What critics thought of the title on the page, and never of the one before it.
@MainActor @Observable
final class RatingsRequest {
    private(set) var ratings: TitleRatings?
    private var title: String?

    func load(_ kind: SearchResult.Kind, tmdbId: Int, client: ChurnClient) async {
        let wanted = "\(kind.rawValue) \(tmdbId)"
        if title != wanted { ratings = nil }
        title = wanted
        let found = try? await client.ratings(kind, tmdbId: tmdbId)
        if !Task.isCancelled, title == wanted { ratings = found }
    }
}

/// Claude's suggestions for one movie: asked for only when someone asks.
@MainActor @Observable
final class FilmIdeasRequest {
    private(set) var answer: FilmIdeas?
    private var movie: Int?
    private var asked: Int?
    var asking: Bool { asked != nil && asked == movie }

    /// Nothing to show unless an administrator switched Claude on.
    var isOffered: Bool { answer.map { $0.state != .off } ?? false }

    var problem: Text? {
        switch answer?.state {
        case .limit: Text("This month's spending limit for Claude is used up.")
        case .refused: Text("Claude no longer accepts Churn's key. An admin can fix it in Settings.")
        case .unavailable: Text("Claude couldn't answer just now. Try again in a while.")
        default: nil
        }
    }

    func load(tmdbId: Int, client: ChurnClient) async {
        show(tmdbId)
        let found = try? await client.filmIdeas(tmdbId: tmdbId)
        guard !Task.isCancelled, movie == tmdbId, !asking else { return }
        answer = found
    }

    func ask(tmdbId: Int, client: ChurnClient) async {
        show(tmdbId)
        guard !asking else { return }
        asked = tmdbId
        defer { if asked == tmdbId { asked = nil } }
        let found = (try? await client.askForFilmIdeas(tmdbId: tmdbId)) ?? FilmIdeas(state: .unavailable)
        // Someone may have gone on to another movie; the server keeps this answer for next time.
        if movie == tmdbId { answer = found }
    }

    private func show(_ tmdbId: Int) {
        if movie != tmdbId { answer = nil }
        movie = tmdbId
    }
}
