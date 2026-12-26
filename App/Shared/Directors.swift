import ChurnAPI
import SwiftUI

// Directors worth knowing, each a face that opens a short read: how to spot
// one of their films, where to start, and who shaped them. The stories are
// Churn's, so a new one needs no new version of the app.

#if os(tvOS)
private typealias DirectorsModel = AppModel
private typealias DirectorsRoute = Route
#else
private typealias DirectorsModel = PhoneModel
private typealias DirectorsRoute = Page
#endif

/// Discover's row of faces. Nothing with a Churn that has none.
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
                    // Not lazy: a lazy row is as tall as its first name, and cuts longer ones.
                    HStack(alignment: .top, spacing: Self.spacing) {
                        ForEach(directors) { DirectorCard(director: $0, size: size) }
                        #if os(tvOS)
                        // A heading can't take focus, so the way to the page ends the row.
                        seeAll
                        #endif
                    }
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
        NavigationLink(value: DirectorsRoute.directors) {
            VStack(spacing: 10) {
                Image(systemName: "chevron.forward").font(.title2)
                    .frame(width: size, height: size)
                    .background(.quaternary, in: .circle)
                    .modifier(FaceFocus())
                Text("See All").font(.caption)
            }
            .frame(width: size + 40)
        }
        .buttonStyle(FaceButtonStyle())
        .accessibilityLabel("See All Directors")
    }

    private var margin: CGFloat { 0 }
    private var size: CGFloat { 180 }
    private static let spacing: CGFloat = 40
    #else
    private var margin: CGFloat { metrics.margin }
    private var size: CGFloat { metrics.personSize }
    private static let spacing: CGFloat = 12
    #endif
}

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
                    LazyVGrid(columns: columns, spacing: Self.spacing) {
                        ForEach(directors) { DirectorCard(director: $0, size: size, showsLine: true) }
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

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: size + Self.columnGap), spacing: Self.columnGap, alignment: .top)]
    }

    #if os(tvOS)
    private var size: CGFloat { 220 }
    private static let columnGap: CGFloat = 60
    private static let spacing: CGFloat = 50
    #else
    private var size: CGFloat { metrics.personSize * 1.4 }
    private static let columnGap: CGFloat = 16
    private static let spacing: CGFloat = 26
    #endif
}

private struct DirectorCard: View {
    @Environment(DirectorsModel.self) private var model
    let director: StorySummary
    let size: CGFloat
    var showsLine = false

    var body: some View {
        NavigationLink(value: DirectorsRoute.story(director)) {
            VStack(spacing: Self.gap) {
                portrait
                Text(verbatim: director.title).font(nameFont).lineLimit(2)
                if showsLine, let line = director.subtitle {
                    Text(verbatim: line).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.center)
            .frame(width: showsLine ? nil : size + Self.overhang)
            .frame(maxWidth: showsLine ? .infinity : nil)
            #if !os(tvOS)
            .contentShape(.rect)
            #endif
        }
        #if os(tvOS)
        .buttonStyle(FaceButtonStyle())
        #else
        .buttonStyle(.plain)
        .pointerHover()
        #endif
        .accessibilityElement(children: .combine)
    }

    private var portrait: some View {
        AsyncImage(url: director.imageUrl.flatMap { model.client?.resolve($0) }) { phase in
            if let image = phase.image {
                // Portraits are tall, with the face in the upper half.
                image.resizable().scaledToFill()
                    .frame(width: size, height: size, alignment: .top)
                    .offset(y: -size * 0.1)
            } else {
                Text(verbatim: String(director.title.prefix(1))).font(.system(size: size * 0.4, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        #if os(tvOS)
        .modifier(FaceFocus())
        #endif
        .accessibilityHidden(true)
    }

    #if os(tvOS)
    private var nameFont: Font { .caption }
    private static let gap: CGFloat = 10
    private static let overhang: CGFloat = 40
    #else
    private var nameFont: Font { showsLine ? .headline : .footnote.weight(.semibold) }
    private static let gap: CGFloat = 6
    private static let overhang: CGFloat = 24
    #endif
}

#if os(tvOS)
/// The system's styles lift a poster, but show nothing on a round face, so
/// this rings and lifts the one in focus.
private struct FaceFocus: ViewModifier {
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay { Circle().strokeBorder(.white, lineWidth: 6).opacity(focused ? 1 : 0) }
            .scaleEffect(focused && !reduceMotion ? 1.1 : 1)
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 18, y: 10)
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: focused)
    }
}

private struct FaceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}
#endif
