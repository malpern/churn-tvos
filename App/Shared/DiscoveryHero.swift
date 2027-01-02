import ChurnAPI
import SwiftUI

/// Select from the page's own results, in shelf order within each artwork tier.
struct DiscoveryFeature {
    let result: SearchResult
    let libraryItem: ChurnAPI.LibraryItem?

    static func select(from results: [SearchResult], library: [ChurnAPI.LibraryItem],
                       hidden: Set<String>) -> Self? {
        var first: Self?
        var withPoster: Self?
        for result in results where !hidden.contains(result.key) {
            let feature = Self(result: result, libraryItem: library.item(for: result))
            if feature.libraryItem != nil || feature.curatedBackdrop != nil { return feature }
            if first == nil { first = feature }
            if withPoster == nil, result.imageUrl != nil { withPoster = feature }
        }
        return withPoster ?? first
    }

    /// Real artwork for one or more likely features in each curated collection.
    /// Churn's existing artwork proxy handles these CDN URLs the same as posters.
    private static let movieBackdrops: [Int: String] = [
        1_054_867: "hiazLNa1UXuX35OTnMQRKOx3eTk.jpg", // One Battle After Another
        872_585: "neeNHeXjMF5fXoCJRsOmkNGC7q.jpg", // Oppenheimer
        490_132: "5En0fmDagt3Pk8d7P3uTwfeQceg.jpg", // Green Book
        122: "ctiw6FZK4N36LmkjSklWEbuvlq9.jpg", // The Return of the King
        597: "sCzcYW9h55WcesOqA12cgEr9Exw.jpg", // Titanic
        380: "b3tos7Tsd6lsTe52Nn4TMrEQg65.jpg", // Rain Man
        703: "8n9dYsTbXTykzm2Nuy7R2ftapXQ.jpg", // Annie Hall
        2_493: "onACwa3TjpeaY7EVHSZZbeNkd2q.jpg", // The Princess Bride
        926: "yzQ0mkz1OUJKtUK1NWp53jiGcaJ.jpg", // Galaxy Quest
        329_865: "8MUZz7oPXQftFTslZpRP3CVMOoq.jpg", // Arrival
        693_134: "24Ov8wnusgnzXwjV1eDm0Lzo5da.jpg", // Dune: Part Two
        346_648: "iJgNOTSBNrC90U2xyYq9ln0b35o.jpg", // Paddington 2
    ]
    private static let seriesBackdrops: [Int: String] = [
        371_980: "61bdee7c62d99.jpg", // Severance
        372_264: "63896cb293707.jpg", // Slow Horses
    ]

    private var curatedBackdrop: String? {
        switch result.kind {
        case .movie:
            result.tmdbId.flatMap { Self.movieBackdrops[$0] }.map { "https://image.tmdb.org/t/p/w1280/\($0)" }
        case .series:
            result.tvdbId.flatMap { id in
                Self.seriesBackdrops[id].map { "https://artworks.thetvdb.com/banners/v4/series/\(id)/backgrounds/\($0)" }
            }
        }
    }

    func artwork(using client: ChurnClient?, libraryBackdrop: URL?) -> [URL] {
        guard let client else { return [] }
        let poster = result.imageUrl.flatMap { client.resolve($0) }
        #if DEBUG
        if client.baseURL == Demo.baseURL {
            // The offline UI tests turn demo artwork off entirely.
            guard let poster else { return [] }
            let demoBackdrop = DemoTitle.named(result.title).flatMap { URL(string: $0.backdrop) }
            return [libraryBackdrop, demoBackdrop, poster].compactMap { $0 }
        }
        #endif
        let service = result.kind == .movie ? "radarr" : "sonarr"
        let promotedBackdrop = curatedBackdrop.flatMap {
            client.resolve("/api/search/images/\(service)", adding: [URLQueryItem(name: "url", value: $0)])
        }
        return [libraryBackdrop, promotedBackdrop, poster].compactMap { $0 }
    }
}

struct DiscoveryThemeHero: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    #endif
    #if os(iOS)
    @Environment(\.screenLayout) private var layout
    #endif

    let title: Text
    let tone: Color
    let symbol: String
    let feature: DiscoveryFeature?
    var summary: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let feature {
                DiscoveryHeroDetails(feature: feature, summary: summary)
            } else {
                title.heading(.page, in: .white)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .padding(insets)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
        .background {
            DiscoveryHeroArtwork(urls: artwork, tone: tone, symbol: symbol)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var artwork: [URL] {
        guard let feature else { return [] }
        let backdrop = feature.libraryItem.flatMap { item in
            #if os(tvOS)
            model.imageURL(item.id, .backdrop, width: 1920)
            #else
            model.image(item.id, .backdrop, width: ChurnClient.largestImageWidth)
            #endif
        }
        return feature.artwork(using: model.client, libraryBackdrop: backdrop)
    }

    private var height: CGFloat {
        #if os(tvOS)
        490
        #elseif os(macOS)
        350
        #else
        layout.isLarge ? 380 : 300
        #endif
    }

    private var insets: CGFloat {
        #if os(tvOS)
        48
        #elseif os(macOS)
        30
        #else
        layout.margin
        #endif
    }
}

private struct DiscoveryHeroDetails: View {
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 36.0
    let feature: DiscoveryFeature
    let summary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: feature.result.title)
                #if os(tvOS)
                .font(.system(size: 60, weight: .bold))
                #elseif os(iOS)
                .heading(.page, in: .white)
                #else
                .font(.system(size: titleSize, weight: .bold))
                #endif
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let year = feature.result.year {
                Text(verbatim: String(year)).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.92))
            }
            if let overview = summary ?? feature.result.overview, !overview.isEmpty {
                Text(verbatim: overview)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
            }
            DiscoveryHeroLink(feature: feature)
                .padding(.top, 4)
        }
        .frame(maxWidth: 660, alignment: .leading)
    }
}

private struct DiscoveryHeroLink: View {
    let feature: DiscoveryFeature

    var body: some View {
        Group {
            #if os(tvOS)
            if let item = feature.libraryItem {
                NavigationLink(value: item) { label }
            } else if feature.result.kind == .series {
                NavigationLink(value: ShowRoute(result: feature.result)) { label }
            } else {
                NavigationLink(value: Route.movie(feature.result)) { label }
            }
            #else
            NavigationLink(value: destination) { label }
            #endif
        }
        .buttonStyle(.borderedProminent)
        .tint(.white)
        .foregroundStyle(.black)
        .accessibilityLabel(Text("View \(feature.result.title)"))
        .accessibilityIdentifier("discovery-feature")
    }

    private var label: some View {
        Text("View Details")
    }

    #if !os(tvOS)
    private var destination: Page {
        if let item = feature.libraryItem { return .title(item) }
        if feature.result.kind == .series { return .show(ShowRoute(result: feature.result)) }
        return .movie(feature.result)
    }
    #endif
}

private struct DiscoveryHeroArtwork: View {
    let urls: [URL]
    let tone: Color
    let symbol: String
    @State private var failed: Set<URL> = []

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: [tone.opacity(0.8), Color(white: 0.07)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
                Image(systemName: symbol)
                    .font(.system(size: min(geometry.size.height * 0.58, 220), weight: .semibold))
                    .foregroundStyle(.white.opacity(0.12))
                    .padding(25)

                if let url = urls.first(where: { !failed.contains($0) }) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                        case .failure:
                            Color.clear.task(id: url) { failed.insert(url) }
                        default:
                            Color.clear
                        }
                    }
                    .id(url)
                }

                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.32), location: 0.36),
                    .init(color: .black.opacity(0.89), location: 1),
                ], startPoint: .top, endPoint: .bottom)

                LinearGradient(colors: [.black.opacity(0.58), .black.opacity(0.14), .clear],
                               startPoint: .leading, endPoint: .trailing)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onChange(of: urls) { _, urls in failed.formIntersection(urls) }
    }
}
