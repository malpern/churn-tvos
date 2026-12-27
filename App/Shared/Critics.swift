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

extension TitleNotes.State {
    /// Why Claude wrote nothing, whatever it was asked for.
    var problem: Text? {
        switch self {
        case .limit: Text("This month's spending limit for Claude is used up.")
        case .refused: Text("Claude no longer accepts Churn's key. An admin can fix it in Settings.")
        case .unavailable: Text("Claude couldn't write this just now. Try again in a while.")
        default: nil
        }
    }
}

/// The introduction to the movie on the page: written only when someone asks,
/// and shown piece by piece while it is.
@MainActor @Observable
final class TitleNotesRequest {
    private(set) var notes: TitleNotes?
    private var movie: Int?
    /// Whether it was written while this page was open, when its pieces fade in.
    private(set) var watched = false
    private var asked = false
    private let pause: @Sendable () async throws -> Void

    init(pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) {
        self.pause = pause
    }

    /// Nothing to show unless an administrator switched Claude on.
    var isOffered: Bool { notes.map { $0.state != .off } ?? false }
    var writing: Bool { asked || notes?.state == .writing }
    /// Changes as each piece arrives.
    var pieces: Int {
        guard let notes else { return 0 }
        return (notes.why == nil ? 0 : 1) + notes.notice.count + notes.cameFrom.count + notes.ledTo.count
    }
    /// Whether pressing the heading would do something.
    var canAsk: Bool { !writing && notes?.why == nil && notes?.state != .unsourced }

    var problem: Text? {
        notes?.state == .unsourced ? Text("Too little has been written about this film to introduce it.") : notes?.state.problem
    }

    /// Follows the notes until they are finished, for as long as the page is open.
    func follow(tmdbId: Int, client: ChurnClient) async {
        if movie != tmdbId {
            notes = nil
            watched = false
            asked = false
        }
        movie = tmdbId
        await keepUp(tmdbId, client, first: try? await client.titleNotes(tmdbId: tmdbId))
    }

    func ask(tmdbId: Int, client: ChurnClient) async {
        guard movie == tmdbId, canAsk else { return }
        asked = true
        watched = true
        let started = (try? await client.askForTitleNotes(tmdbId: tmdbId)) ?? TitleNotes(state: .unavailable)
        guard movie == tmdbId else { return }
        asked = false
        await keepUp(tmdbId, client, first: started)
    }

    private func keepUp(_ tmdbId: Int, _ client: ChurnClient, first: TitleNotes?) async {
        var next = first
        var missed = 0
        while !Task.isCancelled, movie == tmdbId {
            if let next {
                if !asked { notes = next }
                guard next.state == .writing else { return }
                watched = true
                missed = 0
            } else {
                missed += 1
                // The server goes on writing; only this page has lost touch.
                guard notes?.state == .writing else { return }
                if missed > 5 { return notes = TitleNotes(state: .unavailable) }
            }
            do { try await pause() } catch { return }
            next = try? await client.titleNotes(tmdbId: tmdbId)
        }
    }
}
