import ChurnAPI
import ChurnPlayback
import SwiftUI

/// The remote download queue and the downloads kept on this device.
enum DownloadSection: Hashable {
    case onItsWay, onDevice

    /// The section to show when someone opens the tab: the one they left,
    /// unless it has nothing to offer and the other does. Without a
    /// connection that means what's saved here.
    func opening(queueIsEmpty: Bool, deviceIsEmpty: Bool, reachable: Bool) -> DownloadSection {
        switch self {
        case .onItsWay: !deviceIsEmpty && (queueIsEmpty || !reachable) ? .onDevice : self
        case .onDevice: deviceIsEmpty && !queueIsEmpty ? .onItsWay : self
        }
    }
}

struct DownloadsView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var section: DownloadSection
    @Binding var path: [Page]
    let findSomething: () -> Void
    @State private var confirmingReset = false
    @State private var resetFailed = false
    @State private var editMode = EditMode.inactive

    /// Where Churn downloads nothing, only what's saved on this device.
    private var hasQueue: Bool { model.canDownload || !model.arrivals.items.isEmpty }
    private var showing: DownloadSection { hasQueue ? section : .onDevice }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch showing {
                case .onItsWay: OnItsWayView(findSomething: findSomething)
                case .onDevice:
                    if model.offline.shelf.unreadable {
                        ContentUnavailableView {
                            Label("Downloads unavailable", systemImage:"exclamationmark.triangle")
                        } description: {
                            if model.offline.shelf.damaged {
                                Text("The download list is damaged. Reset it to save videos again.")
                            } else {
                                Text("Churn couldn’t read your downloads. Unlock your device and reopen Churn.")
                            }
                        } actions: {
                            if model.offline.shelf.damaged {
                                Button("Reset Downloads",role:.destructive) { confirmingReset = true }
                            }
                        }
                        .alert("Reset Downloads?",isPresented:$confirmingReset) {
                            Button("Cancel",role:.cancel) {}
                            Button("Reset Downloads",role:.destructive) {
                                do { try model.offline.resetDamagedDownloads() }
                                catch { resetFailed = true }
                            }
                        } message: {
                            Text("This removes saved videos and captions from this device. Unsynced watch progress for those videos may be lost. Your shared library stays unchanged.")
                        }
                    } else { SavedDownloadsView() }
                }
            }
            .opensPages()
            .safeAreaInset(edge: .top, spacing: 0) {
                if hasQueue {
                    DownloadsSectionPicker(section: $section, menuStyle: typeSize.isAccessibilitySize)
                        .padding(.horizontal, layout.margin)
                        .padding(.vertical, 8)
                        .frame(maxWidth: layout.readableWidth ?? .infinity)
                        .frame(maxWidth: .infinity)
                        .background(Brand.page)
                }
            }
            .alert("Couldn’t reset downloads. Reopen Churn and try again.",isPresented:$resetFailed) {}
            .navigationTitle("Downloads")
            .toolbar {
                if showing == .onDevice && !model.offline.shelf.titles.isEmpty {
                    ToolbarItem(placement: .topBarLeading) { EditButton() }
                }
                ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
            }
            .environment(\.editMode, $editMode)
        }
        .onChange(of: section) { _, _ in editMode = .inactive }
    }
}

private struct DownloadsSectionPicker: View {
    @Binding var section: DownloadSection
    let menuStyle: Bool

    var body: some View {
        if menuStyle {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    private var picker: some View {
        Picker("Download Location", selection: $section) {
            Text("On Its Way").tag(DownloadSection.onItsWay)
            Text("On This \(ThisDevice.name)").tag(DownloadSection.onDevice)
        }
    }
}

/// What's saved on this device. Plays without a connection; swipe to delete.
private struct SavedDownloadsView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.screenLayout) private var layout

    private var offline: OfflineLibrary { model.offline }

    var body: some View {
        List { Group {
			if !model.episodeSaves.isEmpty {
				Section("Episodes") {
					ForEach(model.episodeSaves) { request in
						let key = "episode." + request.id.uuidString
						let issue = model.failedRequests[key] ?? request.itemID.flatMap { offline.problems[$0] }
						HStack {
							VStack(alignment: .leading) {
								Text(verbatim: "\(request.name) · S\(request.season) E\(request.number)")
								if let issue {
									Text(verbatim: issue).font(.caption).foregroundStyle(Brand.quiet)
								} else {
									let state: LocalizedStringKey = !model.downloadWiFi ? "Waiting for Wi-Fi" :
										request.itemID == nil ? "Waiting for Library" :
										model.startingEpisodes.contains(request.id) ? "Preparing" : "Queued"
									Text(state)
										.font(.caption).foregroundStyle(Brand.quiet)
								}
							}
							Spacer()
							if issue != nil {
								Button("Retry") {
									if let id=request.itemID {
										model.retryRequest(key,item:id)
										Task { await model.checkQueuedDownloads() }
									} else { Task { await model.retryEpisode(request) } }
								}
								.disabled(model.startingEpisodes.contains(request.id) || (request.itemID == nil && (!model.canDownload || model.requesting.contains([model.signOuts,request.show,request.season,request.number]))))
								.accessibilityLabel("Retry, \(request.name), season \(request.season), episode \(request.number)")
							}
							Button("Cancel iPhone Download", systemImage: "xmark.circle") {
								model.cancelSave(request.id)
							}
							.disabled(model.submitting.contains(request.id))
							.labelStyle(.iconOnly)
							.accessibilityLabel("Cancel iPhone Download, \(request.name), season \(request.season), episode \(request.number)")
						}
						.buttonStyle(.borderless)
					}
				}
			}
			if !model.movieInbox.isEmpty {
				Section("From Mac") {
					ForEach(Array(model.movieInbox.enumerated()), id: \.element.id) { index, request in
						let movie = model.movies.first { $0.id == request.itemId }
						let title = movie.map { item in item.name + (item.year.map { " (\($0))" } ?? "") }
						let label = title ?? String(localized: "Movie \(index + 1)")
						HStack {
							VStack(alignment: .leading) {
								Text(verbatim: label)
								if let issue = model.failedRequests[request.id] ?? offline.problems[request.itemId] {
									Text(verbatim: issue).foregroundStyle(Brand.quiet).font(.caption)
								} else {
									let state: LocalizedStringKey = movie == nil ? "Waiting for Library" : (model.downloadWiFi ? "Queued" : "Waiting for Wi-Fi")
									Text(state)
										.foregroundStyle(Brand.quiet).font(.caption)
								}
							}
							Spacer()
							if model.failedRequests[request.id] != nil || offline.problems[request.itemId] != nil {
								Button("Retry") {
									model.retryRequest(request.id, item: request.itemId)
									Task { await model.checkQueuedDownloads() }
								}
								.accessibilityLabel("Retry, \(label)")
							}
							Button("Cancel", systemImage: "xmark.circle") {
								Task { await model.dismissTransfer(request) }
							}
							.labelStyle(.iconOnly)
							.accessibilityLabel("Cancel, \(label)")
						}
						.buttonStyle(.borderless)
					}
				}
			}
            if !offline.shelf.movies.isEmpty {
                Section {
                    ForEach(offline.shelf.movies) { SavedRow(title: $0) }
                        .onDelete { remove(offline.shelf.movies, at: $0) }
                } header: {
                    ShelfTitle("Movies")
                }
            }
            ForEach(offline.shelf.shows, id: \.name) { show in
                Section {
                    ForEach(show.episodes) { SavedRow(title: $0) }
                        .onDelete { remove(show.episodes, at: $0) }
                } header: {
                    ShelfTitle(LocalizedStringKey(show.name))
                }
            }
            // One that failed before has its row above, which says so.
            let waiting = model.queuedEpisodes.filter { offline.title($0.id) == nil }
            if !waiting.isEmpty {
                Section {
                    ForEach(waiting) { QueuedRow(episode: $0) }
                } header: {
                    ShelfTitle("Queued")
                }
            }
            if offline.shelf.totalBytes > 0 {
                Section {} footer: {
                    Text("Using \(offline.shelf.totalBytes.formatted(.byteCount(style: .file))) on this \(ThisDevice.name).")
                        .frame(maxWidth: .infinity)
                }
            }
        }.listRowBackground(Color.clear) }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // On a large screen, rows as wide as you'd read, not the whole screen.
        .frame(maxWidth: layout.readableWidth ?? .infinity)
        .overlay {
			if offline.shelf.titles.isEmpty && model.movieInbox.isEmpty && model.episodeSaves.isEmpty && model.queuedEpisodes.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                       description: Text("Download movies and episodes to watch them without a connection."))
            }
        }
    }

    private func remove(_ titles: [OfflineTitle], at offsets: IndexSet) {
        let ids = offsets.map { titles[$0].id }
        Task { for id in ids { await model.removeDownload(id) } }
    }
}

/// An episode or a movie waiting its turn to be saved.
private struct QueuedRow: View {
    @Environment(PhoneModel.self) private var model
    let episode: QueuedEpisode

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: episode.number.map { "\($0). \(episode.title)" } ?? episode.title)
                    .font(.body.weight(.semibold)).lineLimit(2)
                if let show = episode.show {
                    Text(verbatim: [show, Format.episode(episode.season, episode.number)].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Brand.quiet)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Stop Download", systemImage: "xmark.circle") { model.unqueue([episode.id]) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Stop Download, \(episode.title)"))
        }
        .swipeActions(edge: .trailing) {
            RowAction(full: String(localized: "Stop Download"), short: String(localized: "Stop"), symbol: "stop.circle",
                      role: .destructive, swiped: true) { model.unqueue([episode.id]) }
        }
    }
}

/// A saved title: its picture, name, and how the download is going. Tapping a
/// ready one plays it; a failed one tries again.
struct SavedRow: View {
    @Environment(PhoneModel.self) private var model
    let title: OfflineTitle

    var body: some View {
        Button(action: act) {
            HStack(spacing: 14) {
                SavedArt(url: model.offline.artwork(title.id), symbol: title.isEpisode ? "tv" : "film")
                    .frame(width: title.isEpisode ? 112 : 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: heading).font(.body.weight(.semibold)).lineLimit(2)
                    detail.font(.footnote).foregroundStyle(Brand.quiet).lineLimit(2)
                    if case let .downloading(progress) = title.state {
                        ProgressView(value: progress).tint(Brand.accent)
                    }
                }
                Spacer(minLength: 0)
                if title.isReady {
                    PlaySymbol(itemId: title.id, color: Brand.quiet)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .leading) {
            if title.isReady { fromBeginning(swiped: true).tint(.blue) }
        }
        // With any swipe action of its own, a row loses the list's Delete.
        .swipeActions(edge: .trailing) { RemoveDownload(title: title, swiped: true) }
        .contextMenu {
            switch title.state {
            case .ready:
                Button("Play", systemImage: "play.fill", action: act)
                fromBeginning(swiped: false)
            case .failed:
                Button("Try Again", systemImage: "arrow.clockwise", action: act)
            case .downloading:
                EmptyView()
            }
            RemoveDownload(title: title, swiped: false)
        }
    }

    private func fromBeginning(swiped: Bool) -> some View {
        RowAction(full: String(localized: "Play from Beginning"), short: String(localized: "Start Over"),
                  symbol: "arrow.counterclockwise", swiped: swiped) {
            model.play(PlayRequest(itemId: title.id, title: title.name, startSeconds: 0))
        }
    }

    private var heading: String {
        guard title.isEpisode, let number = title.episodeNumber else { return title.name }
        return "\(number). \(title.name)"
    }

    private var detail: Text {
        switch title.state {
        case let .downloading(progress) where model.offline.isWaitingForWiFi(title):
            Text("Waiting for Wi-Fi · \(progress.formatted(.percent.precision(.fractionLength(0))))")
        case let .downloading(progress):
            Text("Downloading · \(progress.formatted(.percent.precision(.fractionLength(0))))")
        case .ready:
            Text(verbatim: [Format.episode(title.seasonNumber, title.episodeNumber),
                            title.bytes.map { $0.formatted(.byteCount(style: .file)) }]
                .compactMap { $0 }.joined(separator: " · "))
        case .failed where model.isQueued(title.id):
            Text("Queued")
        case let .failed(message):
            Text("Didn't download: \(message) Tap to try again.")
        }
    }

    private func act() {
        switch title.state {
        case .ready: model.play(PlayRequest(itemId: title.id, title: title.name))
        case .failed: model.download(title.id, seriesId: title.seriesId)
        case .downloading: break
        }
    }
}

/// Stops a download to this device, or removes a finished one.
struct RemoveDownload: View {
    @Environment(PhoneModel.self) private var model
    let title: OfflineTitle
    let swiped: Bool
    var role: ButtonRole? = .destructive

    var body: some View {
        let stops = if case .downloading = title.state { true } else { false }
        RowAction(full: stops ? String(localized: "Stop Download") : String(localized: "Remove Download"),
                  short: stops ? String(localized: "Stop") : String(localized: "Remove"),
                  symbol: stops ? "stop.circle" : "trash", role: role, swiped: swiped) {
            Task { await model.removeDownload(title.id) }
        }
    }
}

/// A saved picture from disk, so it shows with no connection.
struct SavedArt: View {
    let url: URL?
    let symbol: String

    var body: some View {
        Color.clear
            .aspectRatio(symbol == "tv" ? 16 / 9 : 2 / 3, contentMode: .fit)
            .overlay {
                if let url, let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: [Color(white: 0.2), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                        .overlay { Image(systemName: symbol).foregroundStyle(.tertiary) }
                }
            }
            .clipShape(.rect(cornerRadius: 6))
    }
}

/// Download, its progress, or Downloaded with a way to remove it: the same
/// control for a movie's page and each episode.
struct DownloadButton: View {
    @Environment(PhoneModel.self) private var model
    let itemId: String
    let seriesId: String?
    /// The round one under Play, or the small one on an episode row.
    var compact = false
    @State private var confirmingRemove = false

    private var queued: Bool { model.isQueued(itemId) }

    var body: some View {
        let title = model.offline.title(itemId)
        Button {
            switch title?.state {
            case nil where queued, .failed where queued: confirmingRemove = true
            case nil, .failed: model.download(itemId, seriesId: seriesId)
            case .downloading, .ready: confirmingRemove = true
            }
        } label: {
            if compact {
                icon(title).font(.title3).frame(width: 44, height: 44)
            } else {
                ActionLabel(label(title), highlighted: title?.isReady == true) { icon(title) }
            }
        }
        .sensoryFeedback(trigger: title?.state) { _, state in
            switch state {
            case .ready: .success
            case .failed: .error
            case nil, .downloading: nil
            }
        }
        .sensoryFeedback(.warning, trigger: confirmingRemove) { _, asking in asking }
        .modifier(DownloadButtonStyle(compact: compact))
        .disabled(model.client == nil && title == nil)
        .accessibilityLabel(label(title))
        .accessibilityHint(queued ? Text("Stops the download") : Text(verbatim: ""))
        .confirmationDialog(Text(confirmTitle(title)), isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button(title?.isReady == true ? "Remove Download" : "Stop Download", role: .destructive) {
                Task { await model.removeDownload(itemId) }
            }
        }
    }

    private func confirmTitle(_ title: OfflineTitle?) -> String {
        title?.isReady != true
            ? String(localized: "Stop downloading?")
            : String(localized: "Remove the download from this \(ThisDevice.name)?")
    }

    @ViewBuilder private func icon(_ title: OfflineTitle?) -> some View {
        switch title?.state {
        case nil where queued, .failed where queued:
            Image(systemName: "clock")
        case nil:
            Image(systemName: model.offline.problems[itemId] == nil ? "arrow.down.circle" : "exclamationmark.arrow.circlepath")
        case let .downloading(progress):
            ProgressView(value: max(progress, 0.02))
                .progressViewStyle(.circular)
                .frame(width: 22, height: 22)
        case .ready:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.accent)
        case .failed:
            Image(systemName: "exclamationmark.arrow.circlepath")
        }
    }

    private func label(_ title: OfflineTitle?) -> Text {
        switch title?.state {
        case nil where queued, .failed where queued: Text("Queued")
        case nil: model.offline.problems[itemId] == nil ? Text("Download") : Text("Try Downloading Again")
        case .downloading where title.map(model.offline.isWaitingForWiFi) == true: Text("Waiting for Wi-Fi")
        case let .downloading(progress): Text("Downloading \(progress.formatted(.percent.precision(.fractionLength(0))))")
        case .ready: Text("Downloaded")
        case .failed: Text("Try Downloading Again")
        }
    }
}

private struct DownloadButtonStyle: ViewModifier {
    let compact: Bool

    func body(content: Content) -> some View {
        if compact {
            content.buttonStyle(.plain).foregroundStyle(Brand.quiet)
        } else {
            content.buttonStyle(.plain)
        }
    }
}

/// Lists the specific local copies the viewer is authorizing Churn to remove.
struct DownloadStorageSheet: View {
    let prompt: OfflineStoragePrompt
    let makeRoom: () -> Void
    let dismiss: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: prompt.request.title)
                    if let available = prompt.availableBytes {
                        Text("About \(space(prompt.requiredBytes)) needed · \(space(available)) available for downloads")
                            .foregroundStyle(Brand.quiet)
                    } else {
                        Text("Churn couldn't check the available storage. Try the download again in a moment.")
                            .foregroundStyle(Brand.quiet)
                    }
                }
                if prompt.removals.isEmpty {
                    if prompt.availableBytes != nil {
                        Section {
                            Text("Free up space in Settings or remove other saved downloads, then try again.")
                        }
                    }
                } else {
                    Section("Oldest Downloads to Remove") {
                        ForEach(prompt.removals) { download in
                            LabeledContent {
                                Text(verbatim: space(download.bytes))
                            } label: {
                                Text(verbatim: download.name)
                            }
                        }
                    }
                    Section {
                        Button("Remove and Download", role: .destructive, action: makeRoom)
                    }
                }
            }
            .navigationTitle("Download Storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(prompt.removals.isEmpty ? "Close" : "Cancel", action: dismiss)
                }
            }
        }
    }

    private func space(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }
}
