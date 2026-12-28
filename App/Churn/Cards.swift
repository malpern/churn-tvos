import ChurnAPI
import SwiftUI

/// Poster sizes on Apple's grid: six across, 260 pt wide with 40 pt gaps.
enum CardSize {
    static let posterWidth: CGFloat = 260
    static let posterHeight: CGFloat = 390
    static let stillWidth: CGFloat = 400
    static let stillHeight: CGFloat = 225
}

/// Let long titles wrap within the card without compressing the status below.
struct ShelfTitleLabel: View {
    let title: String

    var body: some View {
        Text(verbatim: title)
            .font(.caption)
            .lineLimit(3)
            .minimumScaleFactor(0.85)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Leave room for the focused poster to grow below its frame.
            .padding(.top, 12)
    }
}

/// A poster that opens the title page.
struct PosterCard: View {
    @Environment(AppModel.self) private var model
    let item: LibraryItem
    var artOnly = false

    var body: some View {
        NavigationLink(value: item) {
            PosterLabel(item: item, artOnly: artOnly, imageURL: model.imageURL(item.id, width: 520))
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(verbatim: item.name))
        .focusedValue(\.shelfBackdrop, model.imageURL(item.id, .backdrop, width: 1920))
        .contextMenu { WatchLaterMenuItem(title: SearchResult(item)) }
        .accessibilityAction(named: Text("Play"), play)
        // Play/Pause on the remote plays it without opening its page: a movie
        // from where it was left, a show from the episode in progress or up next.
        .onPlayPauseCommand(perform: play)
    }

    private struct PosterLabel: View {
        @Environment(\.isFocused) private var isFocused
        let item: LibraryItem
        let artOnly: Bool
        let imageURL: URL?

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Artwork(url: imageURL, symbol: item.type == .movie ? "film" : "tv",
                        width: CardSize.posterWidth, height: CardSize.posterHeight, fallback: artOnly ? item.name : nil)
                    .modifier(PosterArtworkStyle(isFocused: isFocused))
                let caption = artOnly ? [item.name, item.year.map(String.init)].compactMap { $0 }.joined(separator: " · ") : item.name
                ShelfTitleLabel(title: caption)
                    .frame(width: CardSize.posterWidth, alignment: .leading)
                    .opacity(!artOnly || isFocused ? 1 : 0)
            }
        }
    }

    private func play() {
        switch item.type {
        case .movie:
            model.play(PlayRequest(itemId: item.id, title: item.name))
        case .series:
            if let episode = model.resumeItem(forSeries: item.id) {
                model.play(PlayRequest(itemId: episode.id, title: episode.episodeTitle ?? episode.title))
            }
        }
    }
}

/// Use the same rounded edge for the artwork and its high-contrast focus outline.
struct PosterArtworkStyle: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        let edge = RoundedRectangle(cornerRadius: 12)
        content.clipShape(edge)
            .overlay {
                edge.strokeBorder(.black, lineWidth: 10)
                    .overlay {
                        edge.inset(by: 2).strokeBorder(.white, lineWidth: 5)
                    }
                    .opacity(isFocused ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

/// A 16:9 still with a progress bar; plays straight away.
struct ContinueCard: View {
    @Environment(AppModel.self) private var model
    let item: ContinueWatchingItem

    private func play() { model.play(PlayRequest(itemId: item.id, title: item.episodeTitle ?? item.title)) }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 12) {
                Artwork(url: item.imageUrl.flatMap { model.client?.resolve($0) } ?? model.imageURL(item.id, item.wideImageKind, width: 800), symbol: "play.rectangle",
                        width: CardSize.stillWidth, height: CardSize.stillHeight)
                    .overlay(alignment: .bottom) {
                        if item.playedPercentage > 0 {
                            ProgressView(value: min(item.playedPercentage, 100), total: 100)
                                .padding(16)
                                .accessibilityHidden(true)
                        }
                    }
                ShelfTitleLabel(title: item.title)
                if !item.resumeDetail.isEmpty {
                    Text(verbatim: item.resumeDetail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: CardSize.stillWidth, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .focusedValue(\.shelfBackdrop, model.imageURL(item.seriesId ?? item.id, .backdrop, width: 1920))
        .onPlayPauseCommand(perform: play)
        .accessibilityLabel(Text(verbatim: [item.title, Format.spokenEpisode(item.seasonNumber, item.episodeNumber), item.episodeTitle]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(item.upNext == true || item.playedPercentage <= 0
            ? Text("Up next") : Text(verbatim: item.timeLeft ?? Format.watched(percent: item.playedPercentage)))
    }
}

/// Remote artwork with a quiet placeholder while it loads or when there is none.
struct Artwork: View {
    let url: URL?
    var symbol = "photo"
    let width: CGFloat
    let height: CGFloat
    var fallback: String?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                ArtworkImage(image: image, width: width, height: height)
            } else {
                Group {
                    if let fallback {
                        Text(verbatim: fallback).font(.caption).multilineTextAlignment(.center).padding()
                    } else {
                        Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                    }
                }
                    .frame(width: width, height: height)
                    .background(.quaternary, in: .rect(cornerRadius: 12))
            }
        }
        .frame(width: width, height: height)
        // Every card names its title in text; the picture adds nothing spoken.
        .accessibilityHidden(true)
    }
}

/// Crop the artwork inside its frame. The borderless button owns the focus
/// effect and can still lift the entire card.
struct ArtworkImage: View {
    let image: Image
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        image.resizable().scaledToFill()
            .frame(width: width, height: height)
            .clipped()
    }
}

/// The grid behind Movies and Shows.
struct LibraryGrid: View {
    @Environment(AppModel.self) private var model
    let kind: LibraryItem.Kind

    @State private var browse = LibraryBrowse()
    @FocusState private var filtersFocused: Bool
    private var title: LocalizedStringResource { kind == .movie ? "Movies" : "Shows" }
    private var items: [LibraryItem] { kind == .movie ? model.movies : model.shows }

    private let columns = Array(repeating: GridItem(.fixed(CardSize.posterWidth), spacing: 40), count: 6)

    var body: some View {
        ScrollView {
            if items.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "film.stack",
                                       description: Text("Titles appear once Churn has them in Jellyfin."))
            } else {
                let shown = browse.results(in: items, userID: model.user?.id)
                LibraryControls(browse: $browse, items: items, userID: model.user?.id, count: shown.count)
                    .focused($filtersFocused)
                    .padding(.bottom, 36)
                if shown.isEmpty { NoLibraryMatches(browse: $browse) }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 60) {
                    ForEach(shown) { item in
                        PosterCard(item: item)
                            .onMoveCommand { direction in
                                // A short first row has no poster directly below the filter.
                                // Continue right from its last poster to reach the controls.
                                if direction == .right, shown.count < columns.count, item.id == shown.last?.id {
                                    filtersFocused = true
                                }
                            }
                    }
                }
                .focusSection()
            }
        }
        .navigationTitle(Text(title))
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
