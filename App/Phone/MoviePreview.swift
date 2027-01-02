import ChurnAPI
import SwiftUI

/// A movie the household doesn't have yet, before anything downloads: its
/// poster with Download under it, its story, then its series and more like it.
struct MoviePreviewPage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    let result: SearchResult
    @State private var similar: [SearchResult] = []
    @State private var trailer: Trailer?
    @State private var collection: CollectionResponse.Collection?

    private var wide: Bool {
        #if os(iOS)
        sizeClass == .regular
        #else
        true
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.spacing) {
                header.padding(.horizontal, metrics.margin)
                if let tmdbId = result.tmdbId { CriticsRow(kind: .movie, tmdbId: tmdbId) }
                if let tmdbId = result.tmdbId { TitleNotesRow(tmdbId: tmdbId) }
                if let tmdbId = result.tmdbId { MovieGuides(tmdbId: tmdbId) }
                if let collection {
                    TitleRow(title: Text(verbatim: collection.name), results: collection.results)
                }
                TitleRow("More Like This", results: similar)
                if let tmdbId = result.tmdbId { FilmIdeasRow(tmdbId: tmdbId) }
            }
            .padding(.vertical, 16)
        }
        .navigationTitle(Text(verbatim: result.title))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .findsTrailer(of: TrailerOf(result), client: model.client, revision: model.extras.revision, into: $trailer)
        .task(id: result.key) {
            guard let tmdbId = result.tmdbId, let client = model.client else { return }
            async let s = client.similar(tmdbId: tmdbId)
            async let c = client.collection(tmdbId: tmdbId)
            similar = ((try? await s)?.results ?? []).filter { $0.key != result.key }
            collection = (try? await c)?.collection
        }
        .watchesDownloads()
    }

    @ViewBuilder private var header: some View {
        if wide {
            HStack(alignment: .top, spacing: 24) {
                posterAndAction.frame(width: 220)
                facts
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                posterAndAction.frame(width: 200).frame(maxWidth: .infinity)
                facts
            }
        }
    }

    /// The poster, with Download right under it.
    private var posterAndAction: some View {
        VStack(spacing: 12) {
            Poster(url: model.image(result.imageUrl), title: result.title, symbol: "film")
                .clipShape(.rect(cornerRadius: 12))
            GetMovieButton(result: result)
            TrailerButton(trailer: trailer, title: TrailerOf(result), art: model.image(result.imageUrl),
                          client: model.client) { model.stopPlaying() }
                .buttonStyle(.glass)
                .tint(.primary)
            WatchLaterButton(title: result, named: true)
                .buttonStyle(.glass)
                .tint(.primary)
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: result.title).heading(.page)
                .accessibilityAddTraits(.isHeader)
            if let year = result.year {
                Text(verbatim: String(year)).font(.subheadline).foregroundStyle(Brand.quiet)
            }
            FictionContext()
            if let overview = result.overview, !overview.isEmpty {
                Text(verbatim: overview).font(.callout).foregroundStyle(Brand.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 560, alignment: .leading)
    }
}

/// The page's own action: Download, how far a download has got, or the
/// library's page once it's here.
struct GetMovieButton: View {
    @Environment(PhoneModel.self) private var model
    let result: SearchResult
    var showsDescription = true
    @State private var asking = false
    @State private var stopping = false

    var body: some View {
        // What is on its way here, or was started elsewhere.
        let arrival = model.arrivals[result.key] ?? Arrival(result, at: .now)
        action(arrival).arrivalQuestions(arrival, asking: $asking, stopping: $stopping)
    }

    @ViewBuilder private func action(_ arrival: Arrival) -> some View {
        let status = model.status(of: result)
        if let item = model.library.item(for: result) {
            NavigationLink(value: Page.title(item)) {
                Label("Open in Your Library", systemImage: "play.fill")
                    .foregroundStyle(Brand.onAccent)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Brand.accent)
        } else if let status, !status.canRetry {
            VStack(spacing: 12) {
                status.text.font(.callout).foregroundStyle(status.tint)
                    .multilineTextAlignment(.center)
                if model.canStop(arrival) {
                    Button("Stop Download", systemImage: "xmark.circle") { stopping = true }
                        .buttonStyle(.glass)
                        .tint(.primary)
                }
            }
        } else if status == .cinemaOnly, model.canGet(result) {
            VStack(spacing: 12) {
                CinemaOnlyText()
                    .font(.footnote).foregroundStyle(Brand.quiet)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button { Task { await model.get(result, again: true) } } label: {
                    Label("Look Again", systemImage: "arrow.clockwise")
                        .foregroundStyle(Brand.onAccent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
                Button("Download Anyway") { Task { await model.get(result, cinema: true) } }
                    .buttonStyle(.glass)
                    .tint(.primary)
            }
        } else if model.canGet(result) {
            Button {
                Task { await model.get(result) }
            } label: {
                Label(status == nil ? "Download" : "Try Again", systemImage: "arrow.down.circle.fill")
                    .foregroundStyle(Brand.onAccent)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Brand.accent)
            .downloadOptions { await model.get(result, quality: $0) }
            if showsDescription {
                Text("Churn downloads this movie to your library.")
                    .font(.footnote).foregroundStyle(Brand.quiet)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if result.inLibrary == true {
            Text("Requested").font(.callout).foregroundStyle(Brand.quiet)
        }
    }
}
