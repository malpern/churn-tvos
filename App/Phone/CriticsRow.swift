import ChurnAPI
import SwiftUI

// What critics thought, and where to go next, on a title's page. The same
// on iPhone, iPad and Mac.

/// "Critics" with their score, and a shelf of short quotations that each open
/// the review. The audience's score joins only when it says something different.
struct CriticsRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let kind: SearchResult.Kind
    let tmdbId: Int
    @State private var request = RatingsRequest()
    @State private var showingAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let ratings = request.ratings, !ratings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    heading(ratings)
                    if let split = ratings.split, let audience = ratings.audience {
                        HStack(spacing: 8) {
                            ScoreMark(audience, by: .audience, size: 16)
                            split.text
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, metrics.margin)
                if !ratings.reviews.isEmpty { shelf(ratings.reviews) }
            }
        }
        .sheet(isPresented: $showingAll) {
            if let ratings = request.ratings { RatingsSheet(ratings: ratings) }
        }
        .task(id: "\(kind) \(tmdbId) \(model.extras.revision)") {
            if let client = model.client { await request.load(kind, tmdbId: tmdbId, client: client) }
        }
    }

    @ViewBuilder private func heading(_ ratings: TitleRatings) -> some View {
        if ratings.hasScores {
            Button { showingAll = true } label: {
                HStack(spacing: 8) {
                    Text("Critics")
                    if let critics = ratings.critics { ScoreMark(critics, by: .critics) }
                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .font(.title3.bold())
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits([.isHeader, .isButton])
            .accessibilityHint(Text("Shows every score"))
        } else {
            Text("Critics").font(.title3.bold()).accessibilityAddTraits(.isHeader)
        }
    }

    private func shelf(_ reviews: [TitleRatings.Review]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(reviews) { review in
                    ReviewLink(review: review) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: "“\(review.text)”").font(.callout).lineLimit(5)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            Text(verbatim: review.byline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .padding(14)
                        .frame(width: 270, alignment: .leading)
                        .frame(maxHeight: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
                        .contentShape(.rect(cornerRadius: 14))
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .scrollTargetLayout()
            .padding(.horizontal, metrics.margin)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
    }
}

/// Opens the whole review, on the site it was written for.
private struct ReviewLink<Label: View>: View {
    let review: TitleRatings.Review
    @ViewBuilder let label: Label

    var body: some View {
        if let link = review.link {
            Link(destination: link) { label }
                .buttonStyle(.plain)
                .pointerHover()
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text("Opens the review"))
        } else {
            label.accessibilityElement(children: .combine)
        }
    }
}

/// Every score, what each one means, and all the quotations.
private struct RatingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let ratings: TitleRatings

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let critics = ratings.critics {
                        row(Text("Critics"), critics.count.map { Text("^[\($0) review](inflect: true)") }) { ScoreMark(critics, by: .critics) }
                    }
                    if let audience = ratings.audience {
                        row(Text("Audience"), audience.count.map { Text("^[\($0) rating](inflect: true)") }) { ScoreMark(audience, by: .audience) }
                    }
                    if let metacritic = ratings.metacritic {
                        row(Text(verbatim: "Metacritic"), Text("The average score critics gave, out of 100")) {
                            Text(verbatim: String(metacritic)).monospacedDigit()
                        }
                    }
                } footer: {
                    if ratings.critics != nil || ratings.audience != nil {
                        Text("The percentages are how many liked it. A tomato or a full tub of popcorn means at least 60%.")
                    }
                }
                if !ratings.reviews.isEmpty {
                    Section("Reviews") {
                        ForEach(ratings.reviews) { review in
                            ReviewLink(review: review) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(verbatim: "“\(review.text)”").foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                    Text(verbatim: review.byline).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                            }
                        }
                    }
                }
                Section("Sources") {
                    if let page = ratings.rottenTomatoes { Link(destination: page) { Text(verbatim: "Rotten Tomatoes") } }
                    ForEach(ratings.sources, id: \.self) { source in
                        if let link = source.link { Link(destination: link) { Text(verbatim: source.name) } }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Critics and Audiences")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 520)
        #endif
    }

    private func row(_ name: Text, _ detail: Text?, @ViewBuilder score: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                name
                if let detail { detail.font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            score().font(.headline)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What to watch after this movie, and why. Claude is asked only when someone
/// asks, and the answer is kept. Nothing at all until an admin switches it on.
struct FilmIdeasRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let tmdbId: Int
    @State private var request = FilmIdeasRequest()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if request.isOffered, let ideas = request.answer?.ideas {
                ShelfRow(title: Text("Where to Go Next"),
                         subtitle: ideas.isEmpty ? String(localized: "Films connected to this one, and how")
                            : String(localized: "Suggested by Claude, which can be wrong")) {
                    ForEach(ideas) { idea in
                        VStack(alignment: .leading, spacing: 6) {
                            DiscoverCard(result: idea.result)
                            Text(verbatim: idea.reason).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(width: metrics.cardWidth)
                    }
                }
                if ideas.isEmpty { ask.padding(.horizontal, metrics.margin) }
            }
        }
        .task(id: "\(tmdbId) \(model.extras.revision)") {
            if let client = model.client { await request.load(tmdbId: tmdbId, client: client) }
        }
    }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { if let client = model.client { await request.ask(tmdbId: tmdbId, client: client) } }
            } label: {
                if request.asking {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…") }
                } else {
                    Label("Ask Claude", systemImage: "sparkles")
                }
            }
            .buttonStyle(.bordered)
            .disabled(request.asking)
            if request.asking {
                Text("This can take half a minute.").font(.footnote).foregroundStyle(.secondary)
            } else if let problem = request.problem {
                problem.font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// The introduction to a movie: why watch it, what to notice, and what it came
/// from and led to. One quiet line until someone presses it; written once for
/// the household. Nothing at all until an admin switches Claude on.
struct TitleNotesRow: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    let tmdbId: Int
    @State private var request = TitleNotesRequest()
    @State private var asking: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if request.isOffered, let notes = request.notes {
                heading
                if let why = notes.why {
                    Text(verbatim: why).font(.body).transition(.opacity)
                }
                if !notes.notice.isEmpty { noticing(notes.notice).transition(.opacity) }
                if !notes.cameFrom.isEmpty { films(Text("Came From"), notes.cameFrom).transition(.opacity) }
                if !notes.ledTo.isEmpty { films(Text("Led To"), notes.ledTo).transition(.opacity) }
                if request.writing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        if notes.why == nil { Text("Reading about it…") } else { Text("Writing…") }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                } else if let source = notes.source {
                    credit(source)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 640, alignment: .leading)
        // Fades in only while someone watches it being written.
        .animation(request.watched ? .easeOut(duration: 0.5) : nil, value: request.pieces)
        .padding(.horizontal, metrics.margin)
        .task(id: "\(tmdbId) \(model.extras.revision)") {
            if let client = model.client { await request.follow(tmdbId: tmdbId, client: client) }
        }
        .onDisappear { asking?.cancel() }
    }

    @ViewBuilder private var heading: some View {
        if request.canAsk {
            Button {
                guard let client = model.client else { return }
                asking = Task { await request.ask(tmdbId: tmdbId, client: client) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("About This Film").font(.title3.bold())
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    (request.problem ?? Text("Why watch it, and what to notice")).font(.callout).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits([.isHeader, .isButton])
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("About This Film").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                if let problem = request.problem { problem.font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private func noticing(_ notes: [TitleNotes.Note]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            part(Text("What to Notice"))
            ForEach(notes) { note in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: note.heading).font(.callout.weight(.semibold))
                    Text(verbatim: note.text).font(.callout).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
    }

    private func films(_ title: Text, _ ideas: [FilmIdeas.Idea]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            part(title)
            ForEach(ideas) { idea in
                NavigationLink(value: model.library.item(for: idea.result).map(Page.title) ?? Page.movie(idea.result)) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: idea.result.title).font(.callout.weight(.semibold))
                                if let year = idea.result.year {
                                    Text(verbatim: String(year)).font(.callout).foregroundStyle(.secondary)
                                }
                            }
                            Text(verbatim: idea.reason).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .multilineTextAlignment(.leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func part(_ title: Text) -> some View {
        title.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func credit(_ source: TitleRatings.Source) -> some View {
        let text = Text("Written by Claude from \(source.name). It can be wrong.")
        Group {
            if let link = source.link {
                Link(destination: link) { text.underline() }.buttonStyle(.plain)
            } else {
                text
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}
