import ChurnAPI
import SwiftUI

/// What critics thought, on a title's page: their score and a shelf of short
/// quotations. A TV can't open a web page, so a review opens on the phone.
struct CriticsShelf: View {
    @Environment(AppModel.self) private var model
    let kind: SearchResult.Kind
    let tmdbId: Int
    @State private var request = RatingsRequest()
    @State private var reading: TitleRatings.Review?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let ratings = request.ratings, !ratings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 16) {
                        Text("Critics").accessibilityAddTraits(.isHeader)
                        if let critics = ratings.critics { ScoreMark(critics, by: .critics, size: 38) }
                    }
                    .font(.title3).fontWeight(.semibold)
                    if let audience = ratings.audience, ratings.split != nil || ratings.critics == nil {
                        HStack(spacing: 14) {
                            ScoreMark(audience, by: .audience, size: 28)
                            ratings.split?.text
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if !ratings.reviews.isEmpty {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 40) {
                            ForEach(ratings.reviews) { review in
                                Button { reading = review } label: { card(review) }.buttonStyle(.card)
                            }
                        }
                    }
                    .scrollClipDisabled()
                }
                credit(ratings)
            }
        }
        .focusSection()
        .sheet(item: $reading) { ReviewSheet(review: $0) }
        .task(id: "\(kind) \(tmdbId)") {
            if let client = model.client { await request.load(kind, tmdbId: tmdbId, client: client) }
        }
    }

    private func card(_ review: TitleRatings.Review) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: "“\(review.text)”").font(.callout).lineLimit(5)
            Spacer(minLength: 0)
            Text(verbatim: review.byline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .multilineTextAlignment(.leading)
        .padding(28)
        .frame(width: 560, height: 290, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private func credit(_ ratings: TitleRatings) -> some View {
        let names = (ratings.rottenTomatoesUrl == nil ? [] : ["Rotten Tomatoes"]) + ratings.sources.map(\.name)
        return Group {
            if !names.isEmpty {
                Text("From \(names.formatted(.list(type: .and)))").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// One quotation, and a code that opens the whole review on a phone.
private struct ReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let review: TitleRatings.Review

    var body: some View {
        HStack(spacing: 80) {
            VStack(alignment: .leading, spacing: 28) {
                Text(verbatim: "“\(review.text)”").font(.title3)
                Text(verbatim: review.byline).foregroundStyle(.secondary)
                if review.link != nil {
                    Text("Scan the code to read the review on your phone.").font(.callout).foregroundStyle(.secondary)
                }
                Button("Done") { dismiss() }
            }
            .frame(maxWidth: 800, alignment: .leading)
            if let link = review.link, let code = QRCode.image(for: link.absoluteString) {
                Image(uiImage: code).interpolation(.none).resizable()
                    .frame(width: 320, height: 320)
                    .padding(20)
                    .background(.white, in: .rect(cornerRadius: 20))
                    .accessibilityLabel(Text("QR code that opens the review"))
            }
        }
        .padding(60)
    }
}

/// What to watch after this movie, and why. Claude is asked only when someone
/// asks. Nothing at all until an admin switches it on.
struct FilmIdeasShelf: View {
    @Environment(AppModel.self) private var model
    let tmdbId: Int
    @State private var request = FilmIdeasRequest()
    @FocusState private var focused: FilmIdeas.Idea.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if request.isOffered, let ideas = request.answer?.ideas {
                if ideas.isEmpty {
                    Text("Where to Go Next").font(.title3).fontWeight(.semibold)
                    Button {
                        Task {
                            guard let client = model.client else { return }
                            await request.ask(tmdbId: tmdbId, client: client)
                            // The button is gone; without this, focus jumps to the top of the page.
                            await Task.yield()
                            focused = request.answer?.ideas.first?.id
                        }
                    } label: {
                        if request.asking { Text("Thinking…") } else { Label("Ask Claude", systemImage: "sparkles") }
                    }
                    if request.asking {
                        Text("This can take half a minute.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        (request.problem ?? Text("Films connected to this one, and how")).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Shelf("Where to Go Next") {
                        ForEach(ideas) { idea in
                            VStack(alignment: .leading, spacing: 14) {
                                TitleCard(result: idea.result).focused($focused, equals: idea.id)
                                Text(verbatim: idea.reason).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(width: CardSize.posterWidth, alignment: .leading)
                        }
                    }
                    Text("Suggested by Claude, which can be wrong").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .focusSection()
        .task(id: tmdbId) {
            if let client = model.client { await request.load(tmdbId: tmdbId, client: client) }
        }
    }
}

/// The introduction to a movie: why watch it, what to notice, and what it came
/// from and led to. One button until someone presses it; written once for the
/// household. Nothing at all until an admin switches Claude on.
struct TitleNotesSection: View {
    @Environment(AppModel.self) private var model
    let tmdbId: Int
    @State private var request = TitleNotesRequest()
    @State private var asking: Task<Void, Never>?
    @FocusState private var reading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if request.isOffered, let notes = request.notes {
                if request.canAsk {
                    Button("About This Film") {
                        guard let client = model.client else { return }
                        asking = Task { await request.ask(tmdbId: tmdbId, client: client) }
                        // The button is gone; without this, focus jumps to the top of the page.
                        Task {
                            await Task.yield()
                            reading = true
                        }
                    }
                    (request.problem ?? Text("Why watch it, and what to notice")).font(.caption).foregroundStyle(.secondary)
                } else {
                    text(notes)
                    if !notes.cameFrom.isEmpty { films(Text("Came From"), notes.cameFrom).transition(.opacity) }
                    if !notes.ledTo.isEmpty { films(Text("Led To"), notes.ledTo).transition(.opacity) }
                }
            }
        }
        .focusSection()
        // Fades in only while someone watches it being written.
        .animation(request.watched ? .easeOut(duration: 0.5) : nil, value: request.pieces)
        .task(id: tmdbId) {
            if let client = model.client { await request.follow(tmdbId: tmdbId, client: client) }
        }
        .onDisappear { asking?.cancel() }
    }

    /// Takes focus as one piece, so the remote can bring it into view to read.
    private func text(_ notes: TitleNotes) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("About This Film").font(.title3).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            if let why = notes.why {
                Text(verbatim: why).font(.body).frame(maxWidth: 1200, alignment: .leading).transition(.opacity)
            }
            if !notes.notice.isEmpty {
                HStack(alignment: .top, spacing: 56) {
                    ForEach(notes.notice) { note in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: note.heading).font(.callout).fontWeight(.semibold)
                            Text(verbatim: note.text).font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 480, alignment: .leading)
                        .transition(.opacity)
                    }
                }
            }
            if request.writing {
                HStack(spacing: 16) {
                    ProgressView()
                    if notes.why == nil { Text("Reading about it…") } else { Text("Writing…") }
                }
                .font(.caption).foregroundStyle(.secondary)
            } else if let problem = request.problem {
                problem.font(.callout).foregroundStyle(.secondary)
            } else if let source = notes.source {
                Text("Written by Claude from \(source.name). It can be wrong.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(28)
        // Room for all of it from the start: the page scrolls only when focus
        // moves, so text growing past the bottom of the screen would stay there.
        .frame(maxWidth: .infinity, minHeight: request.watched ? 640 : nil, alignment: .topLeading)
        .background(.quaternary.opacity(reading ? 1 : 0), in: .rect(cornerRadius: 24))
        // Lines up with the other headings when it isn't lit.
        .padding(.horizontal, -28)
        .focusable()
        .focused($reading)
        .focusEffectDisabled()
        .accessibilityElement(children: .combine)
    }

    private func films(_ title: Text, _ ideas: [FilmIdeas.Idea]) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            title.font(.callout).fontWeight(.semibold).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 40) {
                ForEach(ideas) { idea in
                    Group {
                        if let item = model.library.item(for: idea.result) {
                            NavigationLink(value: item) { card(idea) }
                        } else {
                            NavigationLink(value: Route.movie(idea.result)) { card(idea) }
                        }
                    }
                    .buttonStyle(.card)
                }
            }
        }
        .focusSection()
    }

    private func card(_ idea: FilmIdeas.Idea) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: [idea.result.title, idea.result.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                .font(.callout).fontWeight(.semibold).lineLimit(1)
            Text(verbatim: idea.reason).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading)
        .padding(28)
        .frame(width: 540, height: 230, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}
