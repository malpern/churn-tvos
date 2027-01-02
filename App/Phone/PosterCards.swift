import ChurnAPI
import SwiftUI

// Cards in the style of the TV app: the poster carries the state (a bar
// while downloading, a spinner while busy, a tick when it's here), with the
// title and one quiet line beneath. No list chrome.

/// A poster from Churn, or a quiet placeholder while it loads or if there's none.
struct Poster: View {
    let url: URL?
    let title: String
    var symbol = "film"
    var namesPlaceholder = false

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            }
            .artworkShape()
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.22), Color(white: 0.13)], startPoint: .top, endPoint: .bottom)
            if namesPlaceholder {
                Text(verbatim: title).font(.headline).foregroundStyle(.white)
                    .multilineTextAlignment(.center).padding(8)
            } else {
                Image(systemName: symbol).font(.title).foregroundStyle(.tertiary)
            }
        }
    }
}

/// Over a poster: how far a title has got.
struct PosterBadge: View {
    let status: Arrival.Status?
    var inLibrary = false

    var body: some View {
        ZStack {
            switch status {
            case let .downloading(progress, _)?:
                VStack {
                    Spacer()
                    ProgressView(value: progress)
                        .tint(Brand.accent)
                        .padding(8)
                        .background(.black.opacity(0.45), in: .rect(cornerRadius: 6))
                        .padding(6)
                }
            case .fetching?, .importing?, .starting?:
                ProgressView()
                    .padding(10)
                    .background(.ultraThinMaterial, in: .circle)
            case .attention?, .noCopy?, .cinemaOnly?, .failed?:
                corner("exclamationmark.circle.fill", .orange)
            case .ready?:
                corner("checkmark.circle.fill", .green)
            default:
                if inLibrary { corner("checkmark.circle.fill", .green) }
            }
        }
        .animation(.smooth, value: status)
    }

    private func corner(_ symbol: String, _ color: Color) -> some View {
        VStack {
            HStack {
                Spacer()
                Image(systemName: symbol)
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, color)
                    .shadow(radius: 3)
                    .padding(6)
            }
            Spacer()
        }
    }
}

extension Arrival.Status {
    /// One line under a poster.
    var text: Text {
        switch self {
        case .fetching(.requesting): Text("Requesting…")
        case .fetching(.finding): Text("Finding a copy…")
        case .fetching(.starting): Text("Starting…")
        case let .downloading(progress, secondsLeft):
            // The bar on the poster shows how far along it is; the line says
            // how long is left, which fits under a phone-sized poster.
            if let secondsLeft, secondsLeft > 0 {
                Text(Self.left(secondsLeft))
            } else {
                Text("\(progress.formatted(.percent.precision(.fractionLength(0))))")
            }
        case .waiting: Text("Waiting")
        case .importing: Text("Adding to library…")
        case .attention: Text("Needs attention")
        case .starting: Text("Starting")
        case .notStarted: Text("Not downloading")
        case .requested: Text("Choose seasons")
        case .noCopy: Text("No copy found")
        case .cinemaOnly: Text("Cinema copy only")
        case .failed: Text("Didn't work")
        case .ready: Text("Ready to watch")
        }
    }

    /// "12 min left", "1 hr, 5 min left".
    static func left(_ seconds: Int) -> String {
        let shown = seconds < 60 ? Duration.seconds(60) : Duration.seconds(seconds)
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 3600 ? [.hours, .minutes] : [.minutes]
        let amount = shown.formatted(.units(allowed: units, width: .abbreviated))
        return String(localized: "\(amount) left", comment: "Time left in a download, e.g. 12 min left")
    }

    var tint: AnyShapeStyle {
        switch self {
        case .ready: AnyShapeStyle(.green)
        case .attention, .noCopy, .cinemaOnly, .failed: AnyShapeStyle(.orange)
        default: AnyShapeStyle(Brand.quiet)
        }
    }
}

/// Poster, title, and a line beneath.
struct PosterCard<Line: View>: View {
    let url: URL?
    let title: String
    let symbol: String
    let status: Arrival.Status?
    var inLibrary = false
    @ViewBuilder let line: Line

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Poster(url: url, title: title, symbol: symbol)
                .overlay { PosterBadge(status: status, inLibrary: inLibrary) }
            Text(verbatim: title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Brand.text)
                #if os(iOS)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                #else
                .lineLimit(1)
                #endif
            line
                .font(.caption)
                .lineLimit(1)
        }
        .contentShape(.rect)
    }
}

/// A title from search or Discover. Tap it to open its page; downloading
/// happens there.
struct ResultCard: View {
    @Environment(PhoneModel.self) private var model
    let result: SearchResult
    /// The film this person loved that led to it.
    var because: String?

    var body: some View {
        if result.kind == .series, model.library.item(for: result) == nil {
            // A show opens its page, where seasons and episodes are got.
            NavigationLink(value: Page.show(ShowRoute(result: result))) {
                PosterCard(url: model.image(result.imageUrl), title: result.title, symbol: "tv",
                           status: model.status(of: result), inLibrary: false) {
                    Label("View Seasons", systemImage: "rectangle.stack").foregroundStyle(Brand.accent)
                }
            }
            .buttonStyle(.plain)
            .pointerHover()
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Opens the show to choose seasons or episodes"))
        } else {
            movieCard
        }
    }

    /// A movie opens its page (the library's, once it's here), where it can
    /// be downloaded.
    private var movieCard: some View {
        let status = model.status(of: result)
        let item = model.library.item(for: result)
        return NavigationLink(value: item.map(Page.title) ?? Page.movie(result)) {
            PosterCard(url: model.image(result.imageUrl), title: result.title,
                       symbol: result.kind == .movie ? "film" : "tv",
                       status: status, inLibrary: item != nil) {
                if let status {
                    status.text.foregroundStyle(status.tint)
                } else if item != nil {
                    Text("In your library").foregroundStyle(Brand.quiet)
                } else if let because {
                    BecauseYouLoved(title: because).foregroundStyle(Brand.quiet).lineLimit(2)
                } else {
                    Text(result.year.map(String.init) ?? "").foregroundStyle(Brand.quiet)
                }
            }
        }
        .buttonStyle(.plain)
        .pointerHover()
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Opens its page"))
    }
}

/// A shelf title, as in the TV app.
struct ShelfTitle: View {
    let title: LocalizedStringKey
    /// Nothing on the shelf can be played now.
    let dimmed: Bool
    init(_ title: LocalizedStringKey, dimmed: Bool = false) {
        self.title = title
        self.dimmed = dimmed
    }

    var body: some View {
        Text(title)
            .heading(.shelf, in: dimmed ? Brand.quiet : Brand.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Long-press (or right-click) a library title: play it, start it over, or
/// save it to this iPhone, without opening its page.
struct LibraryContextMenu: ViewModifier {
    @Environment(PhoneModel.self) private var model
    let item: ChurnAPI.LibraryItem

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .showsFindingOut(item.type == .movie ? item.id : model.resumeItem(forSeries: item.id)?.id)
            #endif
            .contextMenu { LibraryMenuItems(item: item) }
    }
}

/// The items of a library title's context menu, for a menu with more in it.
struct LibraryMenuItems: View {
    @Environment(PhoneModel.self) private var model
    let item: ChurnAPI.LibraryItem

    var body: some View {
        Group {
            if item.type == .movie {
                let resume = model.resumeItem(for: item.id)
                Button {
                    model.play(PlayRequest(itemId: item.id, title: item.name, startSeconds: resume == nil ? 0 : nil,
                                           bringsBack: true))
                } label: {
                    resume == nil
                        ? Label("Play", systemImage: "play.fill")
                        : Label("Resume", systemImage: "play.fill")
                }
                if resume != nil {
                    Button("Play from Beginning", systemImage: "arrow.counterclockwise") {
                        model.play(PlayRequest(itemId: item.id, title: item.name, startSeconds: 0))
                    }
                }
                #if os(iOS)
                if model.offline.title(item.id) == nil, model.client != nil {
                    Button("Download to \(ThisDevice.name)", systemImage: "arrow.down.circle") {
                        model.download(item.id, seriesId: nil)
                    }
                }
                #endif
            } else if let next = model.resumeItem(forSeries: item.id) {
                let which = Format.episode(next.seasonNumber, next.episodeNumber) ?? String(localized: "Next Episode")
                Button {
                    model.play(PlayRequest(itemId: next.id, title: next.episodeTitle ?? item.name))
                } label: {
                    Label(next.upNext == true || next.positionTicks == 0
                          ? String(localized: "Play \(which)") : String(localized: "Resume \(which)"),
                          systemImage: "play.fill")
                }
            }
            WatchLaterMenuItem(title: SearchResult(item))
        }
    }
}

extension View {
    func libraryContextMenu(_ item: ChurnAPI.LibraryItem) -> some View {
        modifier(LibraryContextMenu(item: item))
    }
}

/// What a title on its way offers when pressed and held (right-clicked on a
/// Mac): the library's menu once it's here, or another try if it failed.
struct ArrivalMenu: View {
    @Environment(PhoneModel.self) private var model
    let arrival: Arrival
    /// Asks what to do about one that didn't work.
    let ask: () -> Void
    /// Asks before stopping its download.
    let stop: () -> Void

    var body: some View {
        if let item = model.library.item(for: arrival) {
            LibraryMenuItems(item: item)
        } else if model.status(of: arrival).canRetry {
            if model.status(of: arrival) == .cinemaOnly {
                Button("Choose What to Do", systemImage: "questionmark.circle", action: ask)
            } else {
                Button("Try Again", systemImage: "arrow.clockwise") { Task { await model.get(arrival.result) } }
            }
        } else if model.canStop(arrival) {
            Button("Stop Download", systemImage: "xmark.circle", role: .destructive, action: stop)
        }
    }
}

extension View {
    /// The questions about a movie on its way: what to do about one that
    /// didn't work, and whether to stop its download.
    func arrivalQuestions(_ arrival: Arrival, asking: Binding<Bool>, stopping: Binding<Bool>) -> some View {
        modifier(ArrivalQuestions(arrival: arrival, asking: asking, stopping: stopping))
    }
}

private struct ArrivalQuestions: ViewModifier {
    @Environment(PhoneModel.self) private var model
    let arrival: Arrival
    @Binding var asking: Bool
    @Binding var stopping: Bool
    /// Why stopping it didn't work.
    @State private var problem: String?

    func body(content: Content) -> some View {
        let status = model.status(of: arrival)
        content
            .confirmationDialog(Text(verbatim: arrival.title), isPresented: $asking, titleVisibility: .visible) {
                if status == .cinemaOnly {
                    Button("Download Anyway") { Task { await model.get(arrival.result, cinema: true) } }
                    Button("Look Again") { Task { await model.get(arrival.result, again: true) } }
                } else {
                    Button("Try Again") { Task { await model.get(arrival.result) } }
                }
            } message: {
                switch status {
                case .cinemaOnly: CinemaOnlyText()
                case let .noCopy(detail?): Text(verbatim: detail)
                case let .failed(message): Text(verbatim: message)
                default: EmptyView()
                }
            }
            // Apart from the other question: one view shows only one of these.
            .background {
                Color.clear
                    .confirmationDialog(Text("Stop downloading \(arrival.title)?"), isPresented: $stopping, titleVisibility: .visible) {
                        Button("Stop Download", role: .destructive) { Task { problem = await model.stop(arrival) } }
                    } message: {
                        Text("It stops for everyone in your household.")
                    }
            }
            .alert("The Download Wasn't Stopped", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            } message: {
                if let problem { Text(verbatim: problem) }
            }
    }
}

/// Why a movie wasn't downloaded when all there is was filmed in a cinema.
struct CinemaOnlyText: View {
    var body: some View {
        Text("The only copy so far was filmed in a cinema, so the picture and sound will be poor. A better one may come later.")
    }
}

/// Home keeps the art unobstructed. Pointer users can reveal the caption
/// without changing the height of the shelf. The grid always names the film.
struct ShelfArtwork: View {
    let item: ChurnAPI.LibraryItem
    let url: URL?
    @State private var hovering = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Poster(url: url, title: item.name, namesPlaceholder: true)
            .overlay(alignment: .bottom) {
                if hovering || typeSize.isAccessibilitySize {
                    Text(verbatim: item.name).font(.headline).foregroundStyle(.white)
                        .lineLimit(3).minimumScaleFactor(0.8)
                        .padding(8).frame(maxWidth: .infinity)
                        .background(.black.opacity(0.8))
                }
            }
            // The poster draws its own outline; this only rounds the name's corners.
            .clipShape(.rect(cornerRadius: Brand.artworkCorner))
            .onHover { hovering = $0 }
            .accessibilityLabel(Text(verbatim: item.name))
    }
}
