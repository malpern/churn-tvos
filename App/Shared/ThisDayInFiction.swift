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
        DiscoveryThemeHero(title: Text("Today in Fiction"), tone: .indigo, symbol: "calendar", feature: feature,
                           summary: events.first { event in
                               guard let feature else { return false }
                               return matches[event.id]?.id == feature.result.id
                           }?.note)
        VStack(alignment: .leading, spacing: 16) {
            if events.isEmpty {
                ContentUnavailableView("No Screen Titles for This Date", systemImage: "calendar",
                                       description: Text("Check back for the next calendar update."))
            } else {
                if !visible.isEmpty {
                    var seen = Set<String>()
                    BrowsePosterGrid(results: visible.filter { seen.insert($0.id).inserted })
                } else if !loaded {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if lookupFailed {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Some titles couldn’t be loaded.").foregroundStyle(.secondary)
                        Button("Try Again") { retry += 1 }
                    }
                }
                ForEach(events) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(event.title).font(.headline)
                        if let note = event.note { Text(note).foregroundStyle(.secondary) }
                        #if !os(tvOS)
                        Link("Source · ThisDayInFiction", destination: event.sourceURL)
                            .font(.caption)
                        #endif
                    }
                }
                #if os(tvOS)
                Text("Calendar by ThisDayInFiction.com").foregroundStyle(.secondary)
                #endif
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
