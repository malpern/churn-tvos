import ChurnAPI
import SwiftUI

/// Watching first, as on the TV: what's in progress, then the library in
/// shelves. Progress is Churn's, so it's the same here and on the TV.
struct HomeView: View {
    @Environment(PhoneModel.self) private var model
    /// The pages opened from Home, so a link or Siri can open one.
    @Binding var path: [Page]
    let showDownloads: () -> Void

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if !model.continueWatching.isEmpty {
                        Shelf("Continue Watching") {
                            ForEach(model.continueWatching) { ContinueCard(item: $0) }
                        }
                    }
                    if let saved = model.watchLater.titles, !saved.isEmpty {
                        Shelf("Watch Later") { ForEach(saved) { SavedCard(title: $0) } }
                    }
                    if !model.movies.isEmpty {
                        Shelf("Movies", library: .movies, count: model.movies.count) {
                            ForEach(model.movies) { ShelfPoster(item: $0) }
                        }
                    }
                    if !model.shows.isEmpty {
                        Shelf("Shows", library: .shows, count: model.shows.count) {
                            ForEach(model.shows) { ShelfPoster(item: $0) }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .overlay {
                if !model.reachable && model.library.isEmpty {
                    ContentUnavailableView {
                        Label("Can't Reach Churn", systemImage: "wifi.slash")
                    } description: {
                        Text("Your downloads play without a connection.")
                    } actions: {
                        Button("Go to Downloads", action: showDownloads)
                            .buttonStyle(.glassProminent)
                            .tint(Brand.accent)
                            .foregroundStyle(Brand.onAccent)
                    }
                } else if model.library.isEmpty && model.continueWatching.isEmpty {
                    ContentUnavailableView("Nothing to Watch Yet", systemImage: "play.rectangle",
                                           description: Text("Movies and shows in Churn's library appear here."))
                }
            }
            .refreshesWhenPulled { await model.refresh() }
            .navigationTitle("Home")
            .opensPages()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
            }
        }
        .screenLayout()
    }
}

/// A titled row that scrolls sideways, edge to edge.
struct Shelf<Content: View>: View {
    @Environment(\.screenLayout) private var layout
    let title: LocalizedStringKey
    let library: LibraryView.Kind?
    let count: Int
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, library: LibraryView.Kind? = nil, count: Int = 0,
         @ViewBuilder content: () -> Content) {
        self.library = library
        self.count = count
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let library {
                    NavigationLink(value: Page.library(library)) {
                        HStack(spacing: 8) {
                            Text(title).font(.title3.bold())
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                            Text(count.formatted()).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(Text(title))
                    .accessibilityValue(count == 1 ? Text("1 title") : Text("\(count) titles"))
                    .accessibilityHint("See All")
                } else {
                    ShelfTitle(title)
                }
            }
            .padding(.horizontal, layout.margin)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) { content }
                    .scrollTargetLayout()
                    .padding(.horizontal, layout.margin)
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
        }
    }
}

/// Something in progress or up next: its picture, how far along, and a tap plays it.
struct ContinueCard: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let item: ContinueWatchingItem

    var body: some View {
        Button {
            model.play(PlayRequest(itemId: item.id, title: item.episodeTitle ?? item.title))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Still(url: model.image(item.imageUrl) ?? model.image(item.id, item.wideImageKind, width: 640),
                      symbol: item.kind == .movie ? "film" : "tv")
                    .frame(width: layout.continueCardWidth)
                    .overlay(alignment: .bottom) {
                        if item.positionTicks > 0, item.upNext != true {
                            ProgressView(value: min(item.playedPercentage, 100), total: 100)
                                .accessibilityHidden(item.timeLeft != nil)
                                .tint(.white)
                                .padding(10)
                        }
                    }
                    .overlay(alignment: .center) {
                        Image(systemName: "play.fill")
                            .font(.title3)
                            .padding(14)
                            .glassEffect(.regular, in: .circle)
                    }
                Text(verbatim: item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(verbatim: item.resumeDetail)
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: layout.continueCardWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: item.spokenResumeTitle))
        .accessibilityValue(item.spokenResumeProgress)
        .accessibilityHint(Text(item.positionTicks > 0 ? "Resumes playing" : "Plays"))
        // Touch and hold: start over, or save it for later, without opening the page.
        .contextMenu {
            let title = item.episodeTitle ?? item.title
            Button {
                model.play(PlayRequest(itemId: item.id, title: title))
            } label: {
                item.positionTicks > 0
                    ? Label("Resume", systemImage: "play.fill")
                    : Label("Play", systemImage: "play.fill")
            }
            if item.positionTicks > 0 {
                Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                    model.play(PlayRequest(itemId: item.id, title: title, startSeconds: 0))
                }
            }
            if model.offline.title(item.id) == nil, model.client != nil {
                Button("Download to \(ThisDevice.name)", systemImage: "arrow.down.circle") {
                    model.download(item.id, seriesId: item.seriesId)
                }
            }
        }
    }
}

/// A 16:9 picture, with a quiet placeholder.
struct Still: View {
    let url: URL?
    var symbol = "tv"
    var ratio: Double = 16 / 9

    var body: some View {
        Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [Color(white: 0.2), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                            .overlay { Image(systemName: symbol).font(.title).foregroundStyle(.tertiary) }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 10))
    }
}

/// Keep one captioned layout across Watch Later even as titles arrive.
struct SavedCard: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let title: SearchResult

    var body: some View {
        let item = model.library.item(for: title)
        let name = item?.name ?? title.title
        let url = item.flatMap { model.image($0.id, width: 360) } ?? model.image(title.imageUrl)
        NavigationLink(value: StoryTitleRow.page(for: title, in: model.library)) {
            VStack(alignment: .leading, spacing: 6) {
                Poster(url: url, title: name, symbol: title.kind == .movie ? "film" : "tv")
                    .overlay {
                        if item == nil { PosterBadge(status: model.status(of: title)) }
                    }
                Text(verbatim: name).font(.footnote).lineLimit(1)
            }
            .frame(width: layout.shelfPosterWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .contextMenu {
            if let item { LibraryMenuItems(item: item) }
            else { DiscoveryMenu(result: title) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A poster in a shelf, opening its title page.
struct ShelfPoster: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    let item: ChurnAPI.LibraryItem

    var body: some View {
        NavigationLink(value: Page.title(item)) {
            ShelfArtwork(item: item, url: model.image(item.id, width: 360))
                .frame(width: layout.isLarge ? layout.shelfPosterWidth : min(146, max(120, layout.width * 0.34)))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(verbatim: item.name))
        .libraryContextMenu(item)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: item.year.map(String.init) ?? ""))
    }
}
