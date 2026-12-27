import ChurnAPI
import Foundation

enum BrowseSection: String, CaseIterable, Identifiable {
    case genres, bestPicture, cultClassics, series

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .genres: "Genres"
        case .bestPicture: "Best Picture Winners"
        case .cultClassics: "Cult Classics"
        case .series: "TV Series"
        }
    }

    var symbol: String {
        switch self {
        case .genres: "square.grid.2x2"
        case .bestPicture: "trophy.fill"
        case .cultClassics: "film.fill"
        case .series: "tv.fill"
        }
    }
}

extension BrowseSection {
    /// The subject whose picture stands for this.
    var subject: String? {
        switch self {
        case .genres: "science-fiction-films"
        case .bestPicture: "epic-films"
        case .cultClassics: "cult-films"
        case .series: nil
        }
    }
}

extension BrowseRoute {
    /// Subjects to go on to at the end of the page.
    var related: [String] {
        switch self {
        case .section(.genres): ["cult-films", "film-noir", "studio-ghibli", "new-hollywood"]
        case .section(.bestPicture), .bestPicturePeriod: ["epic-films", "biographical-films", "classical-hollywood", "courtroom-dramas"]
        case .section(.cultClassics): ["midnight-movies", "b-movies", "folk-horror", "black-comedy"]
        case .section(.series): ["heist-films", "plot-twists", "mockumentaries", "spy-films"]
        case .genre(let genre): BrowseGenre.subjects[genre.id] ?? ["cult-films", "film-noir", "road-movies", "new-hollywood"]
        }
    }
}

extension BrowseGenre {
    /// Radarr's genres and the subjects closest to them. The first has the genre's picture.
    static let subjects: [String: [String]] = [
        "action": ["action-films", "car-chases", "martial-arts-films", "heroic-bloodshed"],
        "adventure": ["adventure-films", "swashbucklers", "survival-films", "mountain-films"],
        "animation": ["animation", "pixar", "studio-ghibli", "stop-motion"],
        "comedy": ["comedies", "screwball-comedy", "black-comedy", "mockumentaries"],
        "crime": ["crime-films", "gangster-films", "heist-films", "film-noir"],
        "documentary": ["documentaries", "nature-documentaries", "cinema-verite", "concert-films"],
        "drama": ["drama-films", "coming-of-age-stories", "courtroom-dramas", "melodrama"],
        "family": ["hand-drawn-animation", "pixar", "aardman", "studio-ghibli"],
        "fantasy": ["fantasy-films", "gothic-films", "swashbucklers", "stop-motion"],
        "history": ["historical-dramas", "epic-films", "biographical-films", "sword-and-sandal"],
        "horror": ["horror-films", "folk-horror", "slasher-films", "universal-monsters"],
        "music": ["concert-films", "musicals", "dance-films", "film-scores"],
        "mystery": ["mystery-films", "film-noir", "plot-twists", "giallo"],
        "romance": ["romance-films", "romantic-comedies", "melodrama", "screwball-comedy"],
        "science fiction": ["science-fiction-films", "cyberpunk", "time-travel-in-films", "kaiju"],
        "thriller": ["thrillers", "psychological-thrillers", "spy-films", "plot-twists"],
        "war": ["war-films", "anti-war-films", "epic-films", "spy-films"],
        "western": ["westerns", "spaghetti-westerns", "revisionist-westerns", "road-movies"],
    ]
}

enum BrowseRoute: Hashable {
    case section(BrowseSection)
    case genre(BrowseGenre)
    case bestPicturePeriod(BestPicturePeriod)
}

struct BrowseGenre: Identifiable, Hashable {
    let id: String
    let name: String
    var results: [SearchResult]

    static func from(_ results: [SearchResult]) -> [Self] {
        var genres: [String: Self] = [:]
        var seen: [String: Set<String>] = [:]
        for result in results {
            for rawGenre in result.genres ?? [] {
                let name = rawGenre.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let id = name.lowercased()
                if seen[id, default: []].insert(result.id).inserted {
                    genres[id, default: Self(id: id, name: name, results: [])].results.append(result)
                }
            }
        }
        return genres.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct CuratedTitle: Hashable, Sendable {
    let name: String
    let year: Int

    init(_ name: String, _ year: Int) {
        self.name = name
        self.year = year
    }

    func match(_ results: [SearchResult], kind: SearchResult.Kind) -> SearchResult? {
        results.first {
            $0.kind == kind && $0.year == year &&
                $0.title.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }
}

struct CuratedShelf {
    let title: LocalizedStringResource
    let kind: SearchResult.Kind
    let picks: [CuratedTitle]
}

extension BrowseSection {
    var curatedShelves: [CuratedShelf] {
        switch self {
        case .genres:
            []
        case .bestPicture:
            [BestPicturePeriod.recent.shelf]
        case .cultClassics:
            [CuratedShelf(title: "Fantasy & Science Fiction", kind: .movie, picks: [
                .init("The Princess Bride", 1987), .init("Galaxy Quest", 1999),
                .init("The Iron Giant", 1999), .init("Donnie Darko", 2001),
            ]), CuratedShelf(title: "Offbeat Comedies", kind: .movie, picks: [
                .init("Clue", 1985), .init("The Big Lebowski", 1998),
                .init("Napoleon Dynamite", 2004), .init("Scott Pilgrim vs. the World", 2010),
            ])]
        case .series:
            // Shown one shelf at a time, so the first has the page's picture.
            [CuratedShelf(title: "Dramas", kind: .series, picks: [
                .init("Severance", 2022), .init("Breaking Bad", 2008), .init("Succession", 2018),
                .init("Slow Horses", 2022), .init("Mad Men", 2007), .init("The Wire", 2002),
            ]), CuratedShelf(title: "Comedies", kind: .series, picks: [
                .init("The Bear", 2022), .init("Parks and Recreation", 2009), .init("Fleabag", 2016),
                .init("Ted Lasso", 2020), .init("Arrested Development", 2003), .init("What We Do in the Shadows", 2019),
            ]), CuratedShelf(title: "Limited Series", kind: .series, picks: [
                .init("Chernobyl", 2019), .init("The Queen's Gambit", 2020), .init("Station Eleven", 2021),
                .init("Mare of Easttown", 2021), .init("Band of Brothers", 2001), .init("Watchmen", 2019),
            ]), CuratedShelf(title: "Fantasy & Science Fiction", kind: .series, picks: [
                .init("Stranger Things", 2016), .init("The Expanse", 2015), .init("Game of Thrones", 2011),
                .init("Black Mirror", 2011), .init("Firefly", 2002), .init("The Last of Us", 2023),
            ]), CuratedShelf(title: "Mysteries", kind: .series, picks: [
                .init("Twin Peaks", 1990), .init("Only Murders in the Building", 2021), .init("Sherlock", 2010),
                .init("Broadchurch", 2013), .init("Dark", 2017), .init("True Detective", 2014),
            ])]
        }
    }
}

/// Academy Best Picture winners in descending ceremony order.
/// https://awardsdatabase.oscars.org/
/// The years in each pick are Radarr release years, used to distinguish remakes.
/// Those years can differ from the Academy's eligibility years.
struct BestPicturePeriod: Identifiable, Hashable {
    let years: ClosedRange<Int>
    let picks: [CuratedTitle]

    var id: Int { years.lowerBound }
    var label: String { "\(years.lowerBound)–\(years.upperBound)" }
    var shelf: CuratedShelf {
        CuratedShelf(title: "\(label) Oscar Winners", kind: .movie, picks: picks)
    }

    static let recent = Self(years: 2020...2026, picks: [
        .init("One Battle After Another", 2025),
        .init("Anora", 2024),
        .init("Oppenheimer", 2023),
        .init("Everything Everywhere All at Once", 2022),
        .init("CODA", 2021),
        .init("Nomadland", 2021),
        .init("Parasite", 2019),
    ])

    static let earlier: [Self] = [
        Self(years: 2010...2019, picks: [
            .init("Green Book", 2018),
            .init("The Shape of Water", 2017),
            .init("Moonlight", 2016),
            .init("Spotlight", 2015),
            .init("Birdman or (The Unexpected Virtue of Ignorance)", 2014),
            .init("12 Years a Slave", 2013),
            .init("Argo", 2012),
            .init("The Artist", 2011),
            .init("The King's Speech", 2010),
            .init("The Hurt Locker", 2008),
        ]),
        Self(years: 2000...2009, picks: [
            .init("Slumdog Millionaire", 2008),
            .init("No Country for Old Men", 2007),
            .init("The Departed", 2006),
            .init("Crash", 2005),
            .init("Million Dollar Baby", 2004),
            .init("The Lord of the Rings: The Return of the King", 2003),
            .init("Chicago", 2002),
            .init("A Beautiful Mind", 2001),
            .init("Gladiator", 2000),
            .init("American Beauty", 1999),
        ]),
        Self(years: 1990...1999, picks: [
            .init("Shakespeare in Love", 1998),
            .init("Titanic", 1997),
            .init("The English Patient", 1996),
            .init("Braveheart", 1995),
            .init("Forrest Gump", 1994),
            .init("Schindler's List", 1993),
            .init("Unforgiven", 1992),
            .init("The Silence of the Lambs", 1991),
            .init("Dances with Wolves", 1990),
            .init("Driving Miss Daisy", 1989),
        ]),
        Self(years: 1980...1989, picks: [
            .init("Rain Man", 1988),
            .init("The Last Emperor", 1987),
            .init("Platoon", 1986),
            .init("Out of Africa", 1985),
            .init("Amadeus", 1984),
            .init("Terms of Endearment", 1983),
            .init("Gandhi", 1982),
            .init("Chariots of Fire", 1981),
            .init("Ordinary People", 1980),
            .init("Kramer vs. Kramer", 1979),
        ]),
        Self(years: 1978...1979, picks: [
            .init("The Deer Hunter", 1978),
            .init("Annie Hall", 1977),
        ]),
    ]
}

struct BrowseShelf: Identifiable {
    let title: LocalizedStringResource
    let results: [SearchResult]

    var id: String { title.key }
}

struct CuratedBrowse {
    let shelves: [BrowseShelf]
    let incomplete: Bool

    static func load(_ shelves: [CuratedShelf],
                     search: @escaping @Sendable (String) async throws -> SearchResponse) async throws -> Self {
        var loaded: [BrowseShelf] = []
        var incomplete = false
        for shelf in shelves {
            var matches: [SearchResult] = []
            let kind = shelf.kind
            let service = kind == .movie ? "radarr" : "sonarr"
            // Each lookup may query Sonarr and Radarr. Bound the requests and
            // restore editorial order when responses complete out of order.
            for start in stride(from: 0, to: shelf.picks.count, by: 3) {
                try Task.checkCancellation()
                let batch = shelf.picks[start..<min(start + 3, shelf.picks.count)]
                let (results, needsRetry) = await withTaskGroup(of: (Int, SearchResult?, Bool).self) { group in
                    for (index, pick) in batch.enumerated() {
                        group.addTask {
                            do {
                                let response = try await search(pick.name)
                                let match = pick.match(response.results, kind: kind)
                                let unavailable = response.services.contains { $0.id == service && $0.state == "unreachable" }
                                return (index, match, match == nil && unavailable)
                            } catch {
                                return (index, nil, true)
                            }
                        }
                    }
                    var ordered = Array<SearchResult?>(repeating: nil, count: batch.count)
                    var needsRetry = false
                    for await (index, result, failed) in group {
                        ordered[index] = result
                        needsRetry = needsRetry || failed
                    }
                    return (ordered.compactMap { $0 }, needsRetry)
                }
                matches += results
                incomplete = incomplete || needsRetry
            }
            if !matches.isEmpty { loaded.append(BrowseShelf(title: shelf.title, results: matches)) }
        }
        try Task.checkCancellation()
        return Self(shelves: loaded, incomplete: incomplete)
    }
}
