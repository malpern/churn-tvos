import ChurnAPI
import SwiftUI

/// What critics thought, on a title's page: their score and a shelf of short
/// quotations. A TV can't open a web page, so a review opens on the phone.
struct CriticsShelf: View {
    @Environment(AppModel.self) private var model
    let kind: SearchResult.Kind
    let tmdbId: Int
    @State private var ratings: TitleRatings?
    @State private var reading: TitleRatings.Review?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let ratings, !ratings.isEmpty {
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
        .task(id: tmdbId) {
            guard let client = model.client else { return }
            let found = try? await client.ratings(kind, tmdbId: tmdbId)
            if !Task.isCancelled { ratings = found }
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
