import ChurnAPI
import SwiftUI

// Directors worth knowing, each shown by three films people know better than
// the name, and opening a short read: how to spot one of their films, where to
// start, and who shaped them. The stories are
// Churn's, so a new one needs no new version of the app.

#if os(tvOS)
private typealias DirectorsModel = AppModel
private typealias DirectorsRoute = Route
#else
private typealias DirectorsModel = PhoneModel
private typealias DirectorsRoute = Page
#endif

/// Discover's row of directors. Nothing with a Churn that has none.
struct DirectorsShelf: View {
    @Environment(DirectorsModel.self) private var model
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    #endif
    @State private var directors: [StorySummary] = []

    var body: some View {
        // A VStack, not a Group: an empty Group's task would never run.
        VStack(alignment: .leading, spacing: 10) {
            if !directors.isEmpty {
                header
                ScrollView(.horizontal) {
                    // Not lazy, so every card can be as tall as the tallest.
                    HStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(directors) { DirectorCard(director: $0).frame(width: Self.cardWidth) }
                        #if os(tvOS)
                        // A heading can't take focus, so the way to the page ends the row.
                        seeAll.frame(width: 340)
                        #endif
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, margin)
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                #if os(tvOS)
                .scrollClipDisabled()
                .focusSection()
                #endif
            }
        }
        .task(id: model.client) {
            guard let client = model.client else { directors = []; return }
            let found = (try? await client.directors()) ?? []
            guard !Task.isCancelled, model.client == client else { return }
            directors = found
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Directors").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            #if !os(tvOS)
            Spacer()
            NavigationLink(value: DirectorsRoute.directors) { Text("See All").font(.subheadline) }
                .buttonStyle(.borderless)
                .accessibilityLabel("See All Directors")
            #endif
        }
        .padding(.horizontal, margin)
    }

    #if os(tvOS)
    private var seeAll: some View {
        NavigationLink(value: DirectorsRoute.directors) { SeeAllCard() }
            .buttonStyle(.card)
            .accessibilityLabel("See All Directors")
    }

    private var margin: CGFloat { 0 }
    private static let cardWidth: CGFloat = 480
    private static let spacing: CGFloat = 40
    #else
    private var margin: CGFloat { metrics.margin }
    private static let cardWidth: CGFloat = 250
    private static let spacing: CGFloat = 14
    #endif
}

#if os(tvOS)
/// Ends a row of cards, as tall as they are.
struct SeeAllCard: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "chevron.forward").font(.title2)
            Text("See All").font(.headline)
        }
        .frame(maxWidth: .infinity, minHeight: 170, maxHeight: .infinity)
        .background(.primary.opacity(0.08))
    }
}
#endif

/// Every director, with a line on each.
struct DirectorsPage: View {
    @Environment(DirectorsModel.self) private var model
    #if !os(tvOS)
    @Environment(\.discoverMetrics) private var metrics
    #endif
    @State private var directors: [StorySummary]?
    @State private var failed = false
    @State private var attempt = 0

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let attempt: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.spacing) {
                #if os(tvOS)
                Text("Directors").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                #endif
                if let directors {
                    LazyVGrid(columns: Self.columns, spacing: Self.gap) {
                        ForEach(directors) { DirectorCard(director: $0, showsLine: true) }
                    }
                } else if failed {
                    ContentUnavailableView {
                        Label("Couldn’t Load the Directors", systemImage: "movieclapper")
                    } actions: {
                        Button("Try Again") { attempt += 1 }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 80)
                }
            }
            #if !os(tvOS)
            .padding(.horizontal, metrics.margin)
            #endif
            .padding(.vertical, 20)
        }
        #if !os(tvOS)
        .navigationTitle("Directors")
        #endif
        .task(id: LoadKey(client: model.client, attempt: attempt)) {
            guard let client = model.client else { return }
            failed = false
            do {
                let found = try await client.directors()
                guard !Task.isCancelled, model.client == client else { return }
                directors = found
            } catch {
                guard !Task.isCancelled, model.client == client else { return }
                failed = directors == nil
            }
        }
    }

    #if os(tvOS)
    private static let columns = [GridItem(.adaptive(minimum: 480), spacing: gap, alignment: .top)]
    private static let gap: CGFloat = 40
    private static let spacing: CGFloat = 50
    #else
    private static let columns = [GridItem(.adaptive(minimum: 260), spacing: gap, alignment: .top)]
    private static let gap: CGFloat = 14
    private static let spacing: CGFloat = 26
    #endif
}

private struct DirectorCard: View {
    @Environment(DirectorsModel.self) private var model
    let director: StorySummary
    var showsLine = false

    var body: some View {
        NavigationLink(value: DirectorsRoute.story(director)) { card }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(.plain)
            .pointerHover()
            #endif
    }

    private var films: [StorySummary.Film] { director.films ?? [] }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            pictures
            VStack(alignment: .leading, spacing: 4) {
                if films.isEmpty {
                    Text(verbatim: director.title).font(.headline)
                } else {
                    Text(verbatim: films.map(\.title).formatted(.list(type: .and, width: .narrow)))
                        .font(Self.filmsFont).lineLimit(3)
                    Text(verbatim: director.title).font(Self.nameFont).foregroundStyle(.secondary)
                }
                if showsLine, let line = director.subtitle {
                    Text(verbatim: line).font(.caption).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Self.padding)
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .background(.primary.opacity(0.08))
        .clipShape(.rect(cornerRadius: 14))
        .contentShape(.rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    /// Three posters side by side, or the portrait an older server has.
    private var pictures: some View {
        Color.clear
            .aspectRatio(2, contentMode: .fit)
            .overlay(alignment: .top) {
                HStack(spacing: 2) {
                    if films.isEmpty { picture(director.imageUrl) }
                    ForEach(films.indices, id: \.self) { picture(films[$0].imageUrl) }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }

    private func picture(_ path: String?) -> some View {
        Color.clear.overlay(alignment: .top) {
            AsyncImage(url: path.flatMap { model.client?.resolve($0) }) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay { Image(systemName: "film").foregroundStyle(.tertiary) }
                }
            }
        }
        .clipped()
    }

    #if os(tvOS)
    private static let filmsFont = Font.callout.weight(.semibold)
    private static let nameFont = Font.caption
    private static let padding: CGFloat = 20
    #else
    private static let filmsFont = Font.subheadline.weight(.semibold)
    private static let nameFont = Font.subheadline
    private static let padding: CGFloat = 14
    #endif
}
