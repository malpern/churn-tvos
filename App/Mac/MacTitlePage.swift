import ChurnAPI
import SwiftUI

/// A movie or show: its picture, facts and overview, Play or Resume, and a
/// show's seasons and episodes.
struct MacTitlePage: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let item: ChurnAPI.LibraryItem
    /// In a window of its own, which has no "Open in New Window".
    var inOwnWindow = false
    /// A show's seasons and episodes, and getting the ones not here yet.
    @State private var getting: ShowGetting?
    @State private var extraAudio = ExtraAudio()
    @State private var trailer: Trailer?
    private var detail: ShowDetail? { getting?.detail }
    private var problem: String? { getting?.problem }
    /// The window's content area, which sizes the picture across the top.
    @State private var viewport = CGSize(width: 1000, height: 700)

    private var symbol: String { item.type == .movie ? "film" : "tv" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if problem != nil || detail != nil {
                    VStack(alignment: .leading, spacing: 18) {
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                        }
                        if detail != nil { episodes }
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 24)
                }
                // Cast and crew, then for a movie its series and "More like this".
                TitleExtras(item: item)
                    .padding(.vertical, 24)
            }
        }
        .ignoresSafeArea(edges: .top)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
        .navigationTitle(item.name)
        .toolbar {
            if !inOwnWindow {
                ToolbarItem {
                    Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                        openWindow(id: "title", value: item.id)
                    }
                }
            }
        }
        // Handoff: open the same page on the iPhone or iPad.
        .userActivity(ChurnActivity.titleType) { activity in
            guard let handoff = model.activity(forTitle: item.id) else { return }
            activity.title = item.name
            activity.addUserInfoEntries(from: handoff.userInfo)
            activity.webpageURL = model.client?.baseURL
            activity.isEligibleForHandoff = true
        }
        .task(id: item.id) { await load() }
        .findsExtraAudio(for: item, client: model.client, into: $extraAudio)
        .findsTrailer(of: TrailerOf(item), client: model.client, revision: model.extras.revision, into: $trailer)
    }

    /// The picture's height: as tall as its shape at this width, but no taller
    /// than the window (a movie's page is just this), or most of it for a show,
    /// whose episodes start below.
    static func heroHeight(viewport: CGSize, series: Bool) -> CGFloat {
        let natural = viewport.width * 9 / 16
        let room = viewport.height * (series ? 0.72 : 1)
        // Tall enough for the buttons on several lines, as in a narrow window.
        return max(480, min(natural, room))
    }

    /// The picture across the top, the poster, facts and overview over its foot.
    private var header: some View {
        Color.clear
            .frame(height: Self.heroHeight(viewport: viewport, series: item.type == .series))
            // Pinned to the top: a picture taller than the space loses its
            // foot, under the shade and text, not people's heads.
            .overlay(alignment: .top) {
                AsyncImage(url: model.image(item.id, .backdrop, width: ChurnClient.largestImageWidth)) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [Color(white: 0.2), Color(white: 0.1)], startPoint: .top, endPoint: .bottom)
                    }
                }
            }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                       .init(color: .black.opacity(0.92), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            // Darker on the left, where the text is.
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0),
                                       .init(color: .clear, location: 0.6)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 26) {
                    Poster(url: model.image(item.id, width: 500), title: item.name, symbol: symbol)
                        .frame(width: 190)
                        .shadow(radius: 14)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: item.name).font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        let facts = Format.facts(year: item.year,
                                                 runtimeMinutes: item.type == .movie ? item.runtimeMinutes : nil,
                                                 rating: item.officialRating)
                        if !facts.isEmpty { Text(verbatim: facts).foregroundStyle(.secondary) }
                        FictionContext()
                        if let overview = item.overview {
                            Text(verbatim: overview)
                                .font(.title3)
                                .foregroundStyle(.primary.opacity(0.9))
                                // Room for the buttons on more lines in a narrow window.
                                .lineLimit(viewport.width < 700 ? 4 : 6)
                                .frame(maxWidth: 640, alignment: .leading)
                                .help(overview)
                        }
                        playButtons
                        // Beside the thumbs, or under them in a narrow window.
                        WrappingRow(spacing: 10) {
                            RatingThumbs(item: item)
                            Group {
                                TrailerButton(trailer: trailer, title: TrailerOf(item), art: model.image(item.id, .backdrop, width: 1920),
                                              client: model.client)
                                if let choice {
                                    ExtraAudioButton(audio: extraAudio) { track in
                                        var request = choice.request
                                        request.audio = track.index
                                        model.play(request)
                                    }
                                }
                                WatchLaterButton(title: SearchResult(item))
                            }
                            .buttonStyle(.glass)
                            .tint(nil)
                            .controlSize(.extraLarge)
                            .fixedSize()
                            .frame(height: 44) // The thumbs' height.
                        }
                    }
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 40)
            }
            .accessibilityElement(children: .contain)
    }

    // MARK: Play

    private struct Choice {
        let request: PlayRequest
        let label: String
    }

    /// What Play does: resume, the show's next episode, or the start.
    private var choice: Choice? {
        if item.type == .movie {
            if let resume = model.resumeItem(for: item.id) {
                return Choice(request: PlayRequest(itemId: item.id, title: item.name),
                              label: String(localized: "Resume from \(Format.clock(Ticks.seconds(resume.positionTicks)))"))
            }
            return Choice(request: PlayRequest(itemId: item.id, title: item.name, startSeconds: 0),
                          label: String(localized: "Play"))
        }
        if let resume = model.resumeItem(forSeries: item.id) {
            let which = Format.episode(resume.seasonNumber, resume.episodeNumber) ?? String(localized: "Next Episode")
            let starting = resume.upNext == true || resume.positionTicks == 0
            return Choice(request: PlayRequest(itemId: resume.id, title: resume.episodeTitle ?? item.name),
                          label: starting ? String(localized: "Play \(which)") : String(localized: "Resume \(which)"))
        }
        guard let first = detail?.episodes.first(where: { $0.playable && $0.seasonNumber > 0 }),
              let id = first.jellyfinId else { return nil }
        return Choice(request: PlayRequest(itemId: id, title: first.title, startSeconds: 0),
                      label: String(localized: "Play \(Format.episode(first.seasonNumber, first.episodeNumber) ?? "")"))
    }

    /// With words where they fit. In a narrow window only Play keeps its own;
    /// the others are their pictures, whose names show under the pointer.
    private var playButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                playButton
                otherPlayButtons
            }
            .fixedSize()
            WrappingRow(spacing: 10) {
                playButton
                otherPlayButtons.labelStyle(.iconOnly)
            }
        }
        .padding(.top, 4)
    }

    @ViewBuilder private var playButton: some View {
        if let choice {
            Button {
                model.play(choice.request)
            } label: {
                Label { Text(verbatim: choice.label) } icon: { Image(systemName: "play.fill") }
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.glassProminent)
            .tint(Brand.peach)
            .foregroundStyle(.black)
            .controlSize(.extraLarge)
            // Return plays, as Space does in the player.
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var otherPlayButtons: some View {
        if item.type == .movie, model.resumeItem(for: item.id) != nil {
            Button("Start Over", systemImage: "arrow.counterclockwise") {
                model.play(PlayRequest(itemId: item.id, title: item.name, startSeconds: 0))
            }
            .help("Start Over")
            .buttonStyle(.glass)
            .tint(nil)
            .controlSize(.extraLarge)
        }
        if let choice {
            // SharePlay: in a FaceTime call, the group watches it
            // together; otherwise the system offers to start a call.
            Button("Watch Together", systemImage: "shareplay") {
                Task { await SharePlay.shared.start(choice.request) }
            }
            .help("Watch Together")
            .buttonStyle(.glass)
            .tint(nil)
            .controlSize(.extraLarge)
        }
        CaptionsToggle()
    }

    // MARK: Seasons and episodes

    @ViewBuilder private var episodes: some View {
        if let getting {
            MacShowEpisodes(getting: getting, preferredSeason: model.resumeItem(forSeries: item.id)?.seasonNumber)
                .id(item.id)
        }
    }

    private func load() async {
        guard item.type == .series else { return }
        if getting?.source != .jellyfin(item.id) {
            getting = model.showGetting(.jellyfin(item.id))
        }
        await getting?.load()
    }
}

/// Captions on or off for what plays next.
private struct CaptionsToggle: View {
    @State private var choice = CaptionsChoice.shared

    var body: some View {
        Toggle(isOn: choice.binding) {
            Label("Captions", systemImage: choice.on ? "captions.bubble.fill" : "captions.bubble")
        }
        .toggleStyle(.button)
        .buttonStyle(.glass)
        // Peach only while on.
        .tint(choice.on ? Brand.accent : nil)
        .controlSize(.extraLarge)
        .help(choice.on ? "Captions are on for what plays next" : "Captions are off for what plays next")
    }
}

/// A title in a window of its own.
struct MacTitleWindow: View {
    @Environment(PhoneModel.self) private var model
    let itemId: String?

    var body: some View {
        NavigationStack {
            if let item = model.library.first(where: { $0.id == itemId }) {
                MacTitlePage(item: item, inOwnWindow: true)
                    .opensPages()
            } else if model.phase != .ready {
                ProgressView()
            } else {
                ContentUnavailableView("Not in the Library", systemImage: "film",
                                       description: Text("This title isn't in Churn's library any more."))
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .playsRequests()
    }
}

/// A row that goes on to the next line when it runs out of width. The views
/// stay the same ones, so nothing they show is lost when a window is resized.
struct WrappingRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(in: bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .unspecified)
        }
    }

    private func frames(in width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        Self.frames(of: subviews.map { $0.sizeThatFits(.unspecified) }, in: width, spacing: spacing)
    }

    static func frames(of sizes: [CGSize], in width: CGFloat, spacing: CGFloat) -> [CGRect] {
        var (x, y, tallest): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        return sizes.map { size in
            if x > 0, x + size.width > width + 0.5 { (x, y, tallest) = (0, y + tallest + spacing, 0) }
            defer { x += size.width + spacing; tallest = max(tallest, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
