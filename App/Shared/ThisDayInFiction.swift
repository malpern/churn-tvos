import ChurnAPI
import SwiftUI

struct ThisDayInFictionPage: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var calendar: FictionCalendar?
    @State private var unreachable = false

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let active: Bool
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let calendar, let snapshot = calendar.snapshot {
                    if calendar.status == .stale || unreachable {
                        Label("Showing the last available date, \(dateLabel(snapshot.date))",
                              systemImage: "clock.arrow.circlepath")
                            .padding()
                    } else {
                        Text(dateLabel(snapshot.date))
                            .font(.headline)
                            .padding()
                    }
                    FictionEventShelf(events: snapshot.events)
                        .id(snapshot.fetchedAt)
                } else if calendar?.status == .pending && !unreachable {
                    ContentUnavailableView("Calendar Updating", systemImage: "calendar")
                } else if calendar == nil && !unreachable && model.client != nil {
                    ProgressView().padding()
                } else {
                    ContentUnavailableView("Calendar Unavailable", systemImage: "calendar")
                }
            }
        }
        .navigationTitle("Today in Fiction")
        .onChange(of: model.client) { _, _ in
            calendar = nil
            unreachable = false
        }
        .task(id: LoadKey(client: model.client, active: scenePhase == .active)) {
            guard let client = model.client, scenePhase == .active else { return }
            while !Task.isCancelled {
                do {
                    let updated = try await client.fictionCalendar()
                    guard !Task.isCancelled, model.client == client else { return }
                    calendar = updated
                    unreachable = false
                } catch {
                    guard !Task.isCancelled, model.client == client else { return }
                    unreachable = true
                }
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
            }
        }
        .watchesDownloads()
    }

    private func dateLabel(_ value: String) -> String {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return value }
        let date = Calendar(identifier: .gregorian).date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: 12
        ))
        return date?.formatted(.dateTime.month(.wide).day()) ?? value
    }
}

private struct FictionEventShelf: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    @Environment(\.discoverMetrics) private var metrics
    #endif

    let events: [FictionEvent]
    @State private var matches: [String: SearchResult] = [:]
    @State private var loaded = false
    @State private var lookupFailed = false
    @State private var retry = 0

    private struct LoadKey: Equatable {
        let client: ChurnClient?
        let retry: Int
    }

    var body: some View {
        let visible = events.compactMap { event -> SearchResult? in
            guard let match = matches[event.id], !model.hidden.contains(match.key) else { return nil }
            return match
        }
        let feature = DiscoveryFeature.select(from: visible, library: model.library, hidden: model.hidden)
        DiscoveryThemeHero(title: Text("Today in Fiction"), tone: .indigo, symbol: "calendar",
                           feature: feature, summary: "")
        VStack(alignment: .leading, spacing: 16) {
            if events.isEmpty {
                ContentUnavailableView("No Screen Titles for This Date", systemImage: "calendar",
                                       description: Text("Check back for the next calendar update."))
            } else {
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if lookupFailed {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Some titles couldn’t be loaded.").foregroundStyle(.secondary)
                        Button("Try Again") { retry += 1 }
                    }
                }
                ForEach(events) { event in
                    let result = matches[event.id]
                    let hidden = result.map { model.hidden.contains($0.key) } ?? false
                    if !hidden {
                        FictionEventCard(event: event, result: result, lookupComplete: loaded && !lookupFailed)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if !os(tvOS)
        .padding(.horizontal, metrics.margin)
        #endif
        .padding(.vertical)
        .task(id: LoadKey(client: model.client, retry: retry)) {
            matches = [:]
            loaded = false
            lookupFailed = false
            guard let client = model.client else {
                loaded = true
                lookupFailed = true
                return
            }
            var updated: [String: SearchResult] = [:]
            var failed = false
            // Keep catalogue calls bounded even if a date contains many events.
            for index in stride(from: 0, to: events.count, by: 3) {
                guard !Task.isCancelled else { return }
                let batch = events[index..<min(index + 3, events.count)]
                await withTaskGroup(of: (String, SearchResult?, Bool).self) { group in
                    for event in batch {
                        group.addTask {
                            do {
                                let response = try await client.search(event.title)
                                let match = event.match(in: response.results)
                                let service = event.kind == .movie ? "radarr" : "sonarr"
                                let unavailable = response.services.contains {
                                    $0.id == service && $0.state == "unreachable"
                                }
                                return (event.id, match, match == nil && unavailable)
                            } catch {
                                return (event.id, nil, true)
                            }
                        }
                    }
                    for await (id, match, unavailable) in group {
                        updated[id] = match
                        failed = failed || unavailable
                    }
                }
            }
            guard !Task.isCancelled, model.client == client else { return }
            matches = updated
            loaded = true
            lookupFailed = failed
        }
    }
}

/// Keep the calendar's context with the poster and the existing Churn actions.
private struct FictionEventCard: View {
    #if os(tvOS)
    @Environment(AppModel.self) private var model
    #else
    @Environment(PhoneModel.self) private var model
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize

    let event: FictionEvent
    let result: SearchResult?
    let lookupComplete: Bool

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 16) {
                poster
                FictionEventDetails(event: event, result: result, item: item, lookupComplete: lookupComplete)
            }
        } else {
            HStack(alignment: .top, spacing: 20) {
                poster
                FictionEventDetails(event: event, result: result, item: item, lookupComplete: lookupComplete)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var item: ChurnAPI.LibraryItem? {
        result.flatMap { model.library.item(for: $0) }
    }

    @ViewBuilder private var poster: some View {
        if let result {
            FictionTitleLink(result: result, item: item) { artwork }
                #if os(tvOS)
                .buttonStyle(.borderless)
                #else
                .buttonStyle(.plain)
                .pointerHover()
                #endif
                .accessibilityLabel(Text("View \(result.title)"))
        } else {
            artwork
        }
    }

    @ViewBuilder private var artwork: some View {
        let width = posterWidth
        let symbol = event.kind == .movie ? "film" : "tv"
        let url = posterURL
        #if os(tvOS)
        Artwork(url: url, symbol: symbol, width: width, height: width * 1.5)
            .clipShape(.rect(cornerRadius: 12))
        #else
        Poster(url: url, title: event.title, symbol: symbol)
            .frame(width: width)
        #endif
    }

    private var posterWidth: CGFloat {
        #if os(tvOS)
        220
        #elseif os(macOS)
        150
        #else
        110
        #endif
    }

    private var posterURL: URL? {
        let path = result?.imageUrl ?? event.posterUrl
        #if os(tvOS)
        if let item, let image = model.imageURL(item.id, width: 600) { return image }
        return path.flatMap { model.client?.resolve($0) }
        #else
        if let item, let image = model.image(item.id, width: 450) { return image }
        return model.image(path)
        #endif
    }
}

private struct FictionEventDetails: View {
    let event: FictionEvent
    let result: SearchResult?
    let item: ChurnAPI.LibraryItem?
    let lookupComplete: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: result?.title ?? event.title)
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            if let note = event.note {
                Text(verbatim: note).font(.subheadline).foregroundStyle(.secondary)
            }
            if let blurb = event.blurb {
                Text(verbatim: blurb).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if os(tvOS)
            Text("ThisDayInFiction.com").font(.caption).foregroundStyle(.secondary)
            #else
            Link("Read on ThisDayInFiction", destination: event.sourceURL).font(.caption)
            #endif
            if let result {
                FictionDownloadActions(result: result, item: item)
            } else if lookupComplete {
                Text("No matching title in Churn").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct FictionDownloadActions: View {
    let result: SearchResult
    let item: ChurnAPI.LibraryItem?

    var body: some View {
        if result.kind == .series {
            FictionTitleLink(result: result, item: item) {
                Label("Choose Episodes to Download", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
        } else {
            #if os(tvOS)
            GetMovieButton(result: result)
            #else
            GetMovieButton(result: result, showsDescription: false)
            #endif
            #if os(iOS)
            if let item {
                DownloadButton(itemId: item.id, seriesId: nil)
            }
            #endif
        }
    }
}

private struct FictionTitleLink<LinkLabel: View>: View {
    let result: SearchResult
    let item: ChurnAPI.LibraryItem?
    @ViewBuilder let label: () -> LinkLabel

    var body: some View {
        #if os(tvOS)
        if let item {
            NavigationLink(value: item, label: label)
        } else if result.kind == .series {
            NavigationLink(value: ShowRoute(result: result), label: label)
        } else {
            NavigationLink(value: Route.movie(result), label: label)
        }
        #else
        NavigationLink(value: destination, label: label)
        #endif
    }

    #if !os(tvOS)
    private var destination: Page {
        if let item { return .title(item) }
        if result.kind == .series { return .show(ShowRoute(result: result)) }
        return .movie(result)
    }
    #endif
}
