import ChurnAPI
import SwiftUI

// MARK: Topics

/// How a Learn subject looks: a symbol and two colours for its tile and banner.
/// The ids are Churn's own, so a tile opens the same subject page as the web.
struct Topic: Identifiable, Hashable {
    let id: String
    let label: String
    let symbol: String
    let colors: [Color]

    var subject: LearnSubject { LearnSubject(id: id, label: label) }

    /// Churn's subjects, in its order. Shown even before Churn lists them, so
    /// the page always has somewhere to start.
    static let all: [Topic] = [
        Topic(id: "science", label: String(localized: "Science"), symbol: "atom",
              colors: [Color(red: 0.05, green: 0.55, blue: 0.65), Color(red: 0.10, green: 0.20, blue: 0.55)]),
        Topic(id: "space", label: String(localized: "Space"), symbol: "moon.stars.fill",
              colors: [Color(red: 0.30, green: 0.18, blue: 0.62), Color(red: 0.05, green: 0.04, blue: 0.20)]),
        Topic(id: "nature", label: String(localized: "Nature & wildlife"), symbol: "leaf.fill",
              colors: [Color(red: 0.30, green: 0.62, blue: 0.25), Color(red: 0.05, green: 0.30, blue: 0.20)]),
        Topic(id: "history", label: String(localized: "History"), symbol: "building.columns.fill",
              colors: [Color(red: 0.75, green: 0.52, blue: 0.25), Color(red: 0.35, green: 0.18, blue: 0.08)]),
        Topic(id: "technology", label: String(localized: "Technology"), symbol: "cpu.fill",
              colors: [Color(red: 0.10, green: 0.70, blue: 0.90), Color(red: 0.08, green: 0.25, blue: 0.60)]),
        Topic(id: "design", label: String(localized: "Art & design"), symbol: "paintpalette.fill",
              colors: [Color(red: 0.95, green: 0.45, blue: 0.55), Color(red: 0.90, green: 0.55, blue: 0.15)]),
        Topic(id: "music", label: String(localized: "Music"), symbol: "music.note",
              colors: [Color(red: 0.65, green: 0.25, blue: 0.80), Color(red: 0.90, green: 0.30, blue: 0.50)]),
        Topic(id: "food", label: String(localized: "Food"), symbol: "fork.knife",
              colors: [Color(red: 0.98, green: 0.62, blue: 0.20), Color(red: 0.80, green: 0.20, blue: 0.15)]),
        Topic(id: "sport", label: String(localized: "Sport"), symbol: "figure.run",
              colors: [Color(red: 0.90, green: 0.25, blue: 0.20), Color(red: 0.55, green: 0.08, blue: 0.20)]),
        Topic(id: "society", label: String(localized: "Society & politics"), symbol: "person.3.fill",
              colors: [Color(red: 0.35, green: 0.45, blue: 0.70), Color(red: 0.15, green: 0.18, blue: 0.35)]),
        Topic(id: "money", label: String(localized: "Money & business"), symbol: "chart.line.uptrend.xyaxis",
              colors: [Color(red: 0.15, green: 0.65, blue: 0.50), Color(red: 0.05, green: 0.30, blue: 0.35)]),
        Topic(id: "health", label: String(localized: "Health & mind"), symbol: "brain.head.profile",
              colors: [Color(red: 0.35, green: 0.80, blue: 0.75), Color(red: 0.10, green: 0.40, blue: 0.55)]),
        Topic(id: "crime", label: String(localized: "Crime & justice"), symbol: "magnifyingglass",
              colors: [Color(red: 0.45, green: 0.12, blue: 0.15), Color(red: 0.10, green: 0.08, blue: 0.10)]),
        Topic(id: "travel", label: String(localized: "Places & cultures"), symbol: "globe.americas.fill",
              colors: [Color(red: 0.15, green: 0.55, blue: 0.85), Color(red: 0.10, green: 0.65, blue: 0.55)]),
    ]

    /// The look for a subject Churn lists, by id; one this app doesn't know
    /// yet still gets a tile.
    static func of(_ subject: LearnSubject) -> Topic {
        if let known = all.first(where: { $0.id == subject.id }) {
            return Topic(id: known.id, label: subject.label, symbol: known.symbol, colors: known.colors)
        }
        return Topic(id: subject.id, label: subject.label, symbol: "sparkles",
                     colors: [Color(red: 0.40, green: 0.40, blue: 0.50), Color(red: 0.15, green: 0.15, blue: 0.20)])
    }
}

/// A subject's tile: its colours, a large symbol, and its name. Lifts when focused.
struct TopicTile: View {
    let topic: Topic

    var body: some View {
        NavigationLink(value: Route.subject(topic.subject)) {
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: topic.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: topic.symbol)
                    .font(.system(size: 150, weight: .regular))
                    .foregroundStyle(.white.opacity(0.18))
                    .offset(x: 40, y: 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: topic.symbol).font(.system(size: 44, weight: .semibold))
                    Text(verbatim: topic.label).font(.system(size: 34, weight: .bold)).lineLimit(2)
                }
                .foregroundStyle(.white)
                .padding(28)
            }
            .frame(width: CardSize.topicWidth, height: CardSize.topicHeight)
            .clipped()
        }
        .buttonStyle(.card)
        .accessibilityLabel(Text(verbatim: topic.label))
    }
}

extension CardSize {
    static let topicWidth: CGFloat = 400
    static let topicHeight: CGFloat = 230
}

/// Discover's way into Learn: a wide card showing a few subjects' symbols.
struct LearnBanner: View {
    var body: some View {
        NavigationLink(value: Route.learn) {
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color(red: 0.10, green: 0.35, blue: 0.60), Color(red: 0.35, green: 0.15, blue: 0.55)],
                               startPoint: .leading, endPoint: .trailing)
                HStack(spacing: 56) {
                    ForEach(["atom", "moon.stars.fill", "leaf.fill", "building.columns.fill", "music.note"], id: \.self) {
                        Image(systemName: $0).font(.system(size: 72))
                    }
                }
                .foregroundStyle(.white.opacity(0.22))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityHidden(true)
                .padding(.trailing, 60)
                VStack(alignment: .leading, spacing: 8) {
                    Label("Learn something", systemImage: "graduationcap.fill")
                        .font(.system(size: 44, weight: .bold))
                    Text("Documentaries on science, space, history, music and more")
                        .font(.callout).foregroundStyle(.white.opacity(0.8))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 48)
            }
            .frame(width: 1700, height: 220)
        }
        .buttonStyle(.card)
    }
}

// MARK: Learn

/// Documentaries and docuseries: subjects to explore, then shelves picked for
/// this person's interests and for being good.
struct LearnView: View {
    @Environment(AppModel.self) private var model
    @State private var learn: LearnResponse?
    @State private var problem: String?

    /// Churn lists only subjects with something in them; until it answers, or
    /// without a TMDB key, every subject is offered.
    private var topics: [Topic] {
        guard let subjects = learn?.subjects, !subjects.isEmpty else { return Topic.all }
        return subjects.map(Topic.of)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 64) {
                header
                topicGrid
                if let problem { Text(problem).foregroundStyle(.secondary) }
                ForEach(learn?.rows ?? []) { row in
                    VStack(alignment: .leading, spacing: 8) {
                        if let subtitle = row.subtitle {
                            Text(verbatim: subtitle).font(.callout).foregroundStyle(.secondary)
                        }
                        TitleShelf(title: Text(verbatim: row.title), results: row.results)
                    }
                }
                if learn == nil && problem == nil { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(.bottom, 80)
        }
        .background(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.20, green: 0.30, blue: 0.55).opacity(0.45), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 700)
                .ignoresSafeArea()
        }
        .task { await load() }
        .watchesDownloads()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Learn something", systemImage: "graduationcap.fill")
                .font(.system(size: 64, weight: .bold))
            Text("Documentaries and docuseries worth an evening. Pick a subject to explore.")
                .font(.title3).foregroundStyle(.secondary)
            if let topics = learn?.interests?.topics, !topics.isEmpty {
                HStack(spacing: 12) {
                    Text("Your interests:").foregroundStyle(.secondary)
                    ForEach(topics.prefix(6), id: \.self) { topic in
                        Text(verbatim: topic)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                }
                .font(.callout)
            }
        }
        .padding(.top, 40)
    }

    private var topicGrid: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Explore a subject").font(.title3).fontWeight(.semibold)
            // Two rows that scroll together, so every subject is a move or two away.
            ScrollView(.horizontal) {
                LazyHGrid(rows: [GridItem(.fixed(CardSize.topicHeight), spacing: 40),
                                 GridItem(.fixed(CardSize.topicHeight))], spacing: 40) {
                    ForEach(topics) { TopicTile(topic: $0) }
                }
                .padding(.vertical, 20)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            let answer = try await client.learn()
            learn = answer
            problem = serviceNote(answer.state, detail: nil)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// One subject: a banner in its colours, then Churn's shelves for it.
struct LearnSubjectView: View {
    @Environment(AppModel.self) private var model
    let subject: LearnSubject
    @State private var answer: LearnSubjectResponse?
    @State private var problem: String?

    var body: some View {
        let topic = Topic.of(subject)
        ScrollView {
            VStack(alignment: .leading, spacing: 56) {
                banner(topic)
                if let problem { Text(problem).foregroundStyle(.secondary) }
                ForEach(answer?.rows ?? []) { row in
                    TitleShelf(title: Text(verbatim: row.title), results: row.results)
                }
                if answer == nil && problem == nil { ProgressView().frame(maxWidth: .infinity) }
                if let answer, answer.rows.isEmpty, answer.state == "ok" {
                    ContentUnavailableView("Nothing here yet", systemImage: topic.symbol,
                                           description: Text("Churn found no documentaries for this subject."))
                }
            }
            .padding(.bottom, 80)
        }
        .task { await load() }
        .watchesDownloads()
    }

    private func banner(_ topic: Topic) -> some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: topic.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: topic.symbol)
                .font(.system(size: 320))
                .foregroundStyle(.white.opacity(0.14))
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .padding(.trailing, 80)
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: topic.symbol).font(.system(size: 64, weight: .semibold)).accessibilityHidden(true)
                Text(verbatim: topic.label).font(.system(size: 72, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(56)
        }
        .frame(height: 420)
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .padding(.top, 40)
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            let answer = try await client.learnSubject(subject.id)
            self.answer = answer
            problem = serviceNote(answer.state, detail: nil)
        } catch {
            problem = error.localizedDescription
        }
    }
}
