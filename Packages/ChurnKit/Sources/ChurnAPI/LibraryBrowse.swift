import Foundation

/// Local to a library page. Filter the playable library only, never pending requests.
public struct LibraryBrowse: Equatable, Sendable {
    public enum Order: CaseIterable, Sendable { case title, recent, year, rating }
    public var order = Order.title
    public var genre: String?
    public var mine = false
    public var query = ""

    public init() {}

    /// A cached library may appear before the first sign-in finishes.
    public mutating func accountChanged(from previous: String?) {
        if previous != nil { self = LibraryBrowse() }
    }

    public static func genres(in items: [LibraryItem], including selection: String? = nil) -> [String] {
        var options = Set(items.flatMap { $0.genres ?? [] }).filter { !$0.isEmpty }
        // Keep the current selection visible even when a refresh removes its last title.
        if let selection { options.insert(selection) }
        return options.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public mutating func clearFilters() {
        query = ""
        genre = nil
        mine = false
    }

    public func results(in items: [LibraryItem], userID: String?) -> [LibraryItem] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = items.filter { item in
            (!mine || (userID != nil && item.addedBy?.id == userID))
                && (genre.map { item.genres?.contains($0) == true } ?? true)
                && (term.isEmpty || item.name.localizedStandardContains(term))
        }
        // The server supplies UTC timestamps. Parse once per matching title, outside sort.
        var dates: [String: Date] = [:]
        if order == .recent {
            for item in matches {
                guard let value = item.addedAt else { continue }
                dates[item.id] = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
                    ?? (try? Date.ISO8601FormatStyle().parse(value))
            }
        }
        return matches.sorted { a, b in
            switch order {
            case .recent where dates[a.id] != dates[b.id]:
                return (dates[a.id] ?? .distantPast) > (dates[b.id] ?? .distantPast)
            case .year where a.year != b.year:
                return (a.year ?? 0) > (b.year ?? 0)
            case .rating where a.rating != b.rating:
                return (a.rating ?? -1) > (b.rating ?? -1)
            default:
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }
}

extension ContinueWatchingItem {
    public var minutesLeft: Int? {
        guard upNext != true, positionTicks > 0, let runtimeTicks, runtimeTicks > positionTicks else { return nil }
        return max(1, Int(Ticks.seconds(runtimeTicks - positionTicks) / 60))
    }
}
