import ChurnAPI
import SwiftUI

extension ContinueWatchingItem {
    var timeLeft: String? {
        minutesLeft.map { String(localized: "\(Format.duration(minutes: $0)) left") }
    }

    var spokenResumeTitle: String {
        [title, Format.spokenEpisode(seasonNumber, episodeNumber), episodeTitle]
            .compactMap { $0 }.joined(separator: ", ")
    }

    var spokenResumeProgress: Text {
        if upNext == true || positionTicks <= 0 { return Text("Up next") }
        return Text(verbatim: timeLeft ?? Format.watched(percent: playedPercentage))
    }

    var resumeDetail: String {
        let number = Format.episode(seasonNumber, episodeNumber)
        let parts = timeLeft.map { [number ?? episodeTitle, $0] } ?? [number, episodeTitle]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

/// Local search is deliberately separate from the app-wide search for new titles.
struct LibraryControls: View {
    @Binding var browse: LibraryBrowse
    let items: [ChurnAPI.LibraryItem]
    let userID: String?
    let count: Int
    #if os(tvOS)
    @State private var editing = false
    #endif

    private var filtered: Bool { browse.genre != nil || browse.mine || !browse.query.isEmpty }

    var body: some View {
        #if os(iOS)
        ViewThatFits(in: .horizontal) {
            HStack { controls(stacked: false) }
            VStack(alignment: .leading) { controls(stacked: true) }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        #else
        HStack { controls(stacked: false) }
        #endif
    }

    @ViewBuilder private func controls(stacked: Bool) -> some View {
        Text(count == 1 ? "1 title" : "\(count) titles").foregroundStyle(Brand.quiet)
        if !stacked { Spacer() }
        #if os(tvOS)
        Button("Search & Filter", systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "magnifyingglass") {
            editing = true
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                Form {
                    TextField("Search Library", text: $browse.query)
                    options
                    Button("Done") { editing = false }
                }
                .navigationTitle("Search & Filter")
            }
        }
        #else
        #if os(macOS)
        TextField("Search Library", text: $browse.query)
            .textFieldStyle(.roundedBorder).frame(maxWidth: 220)
        #endif
        Menu {
            options
        } label: {
            Label("Sort & Filter", systemImage: filtered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .fixedSize(horizontal: !stacked, vertical: true)
        #endif
    }

    @ViewBuilder private var options: some View {
        Picker("Sort By", selection: $browse.order) {
            Text("Title").tag(LibraryBrowse.Order.title)
            Text("Recently Added").tag(LibraryBrowse.Order.recent)
            Text("Year").tag(LibraryBrowse.Order.year)
            Text("Rating").tag(LibraryBrowse.Order.rating)
        }
        .pickerStyle(.menu)
        let genres = LibraryBrowse.genres(in: items, including: browse.genre)
        if !genres.isEmpty {
            Picker("Genre", selection: $browse.genre) {
                Text("All Genres").tag(String?.none)
                ForEach(genres, id: \.self) { genre in Text(verbatim: genre).tag(Optional(genre)) }
            }
            .pickerStyle(.menu)
        }
        if userID != nil {
            Toggle("Added by Me", isOn: $browse.mine)
        }
        if browse != LibraryBrowse() {
            Button("Reset") { browse = LibraryBrowse() }
        }
    }
}

struct NoLibraryMatches: View {
    @Binding var browse: LibraryBrowse
    var body: some View {
        ContentUnavailableView {
            Label("No Matching Titles", systemImage: "magnifyingglass")
        } actions: {
            Button("Clear Filters") { browse.clearFilters() }
        }
    }
}
