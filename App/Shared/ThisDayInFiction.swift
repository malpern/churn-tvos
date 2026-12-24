import ChurnAPI
import SwiftUI

private extension FictionEvent {
    // Verified Churn catalogue mapping for the prototype TV episode.
    // The date page's 2010 label is the episode year, not the series year.
    private var isGalentinesDay: Bool { id == "13c96734-c6bd-4131-bd35-662cdc2f3bb7" }

    var note: String? {
        switch id {
        case "13c96734-c6bd-4131-bd35-662cdc2f3bb7": "Galentine’s Day · Season 2, Episode 16"
        case "e60a1781-8985-49de-b2a1-79d74d29ec46": "Marty arrives in 2015."
        case "61c3294b-8e5e-4fa0-b948-a65bcd07e648": "A Christmas Eve party at Nakatomi Plaza."
        default: nil
        }
    }

    func match(in results: [SearchResult]) -> SearchResult? {
        let matches = results.filter { result in
            guard result.kind == kind else { return false }
            if isGalentinesDay { return result.tvdbId == 84912 }
            guard let sourceYear, result.year == sourceYear else { return false }
            return result.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        return matches.count == 1 ? matches.first : nil
    }
}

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
                    if calendar.status == .stale {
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
                } else if unreachable || calendar?.status == .disabled {
                    ContentUnavailableView("Calendar Unavailable", systemImage: "calendar")
                } else if calendar?.status == .pending {
                    ContentUnavailableView("Calendar Updating", systemImage: "calendar")
                } else {
                    ProgressView().padding()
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
        .task(id: model.client) {
            matches = [:]
            loaded = false
            guard let client = model.client else {
                loaded = true
                return
            }
            var updated: [String: SearchResult] = [:]
            for event in events {
                guard !Task.isCancelled else { return }
                if let response = try? await client.search(event.title) {
                    updated[event.id] = event.match(in: response.results)
                }
            }
            guard !Task.isCancelled, model.client == client else { return }
            matches = updated
            loaded = true
        }
    }
}
