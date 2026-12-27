import AVFoundation
import ChurnAPI
import ChurnPlayback
import SwiftUI

// Films with more to hear than their own sound: people talking about them on an
// extra audio track, and extra tracks nobody named.

/// What a film's page offers to hear instead of its own sound.
struct ExtraAudio: Equatable {
    var commentary: [CommentaryTrack] = []
    /// Tracks the file doesn't name. One may be a commentary.
    var unnamed: [CommentaryTrack] = []
    var isEmpty: Bool { commentary.isEmpty && unnamed.isEmpty }
}

/// One button for what else a film has to hear: "Commentary" when it has one,
/// otherwise "Other Audio". Nothing at all for a film with only its own sound.
///
/// A single commentary plays at once. Everything else is a menu, even one
/// unnamed track, which says what little is known of it before it plays.
///
/// It lasts for this viewing only. The player's own audio menu switches
/// between it and the film's sound at any moment.
struct ExtraAudioButton: View {
    let audio: ExtraAudio
    let play: (CommentaryTrack) -> Void

    var body: some View {
        if let only = audio.commentary.first, audio.commentary.count == 1, audio.unnamed.isEmpty {
            Button { play(only) } label: { label }
                .accessibilityHint(Text("Plays with \(only.name)"))
        } else if !audio.isEmpty {
            Menu {
                choices(audio.commentary)
                if !audio.unnamed.isEmpty {
                    Section("Tracks without a name") { choices(audio.unnamed) }
                }
            } label: {
                label
            }
            // On Apple TV a menu's button doesn't take its label's words.
            .accessibilityLabel(audio.commentary.isEmpty ? Text("Other Audio") : Text("Commentary"))
        }
    }

    private func choices(_ tracks: [CommentaryTrack]) -> some View {
        ForEach(tracks) { track in
            Button { play(track) } label: { Text(verbatim: track.name) }
        }
    }

    @ViewBuilder private var label: some View {
        if audio.commentary.isEmpty {
            Label("Other Audio", systemImage: "waveform")
        } else {
            Label("Commentary", systemImage: "person.wave.2")
        }
    }
}

extension View {
    /// Asks Churn what else a film has to hear. It appears with a short fade,
    /// below or after what was there, so nothing moves under a finger.
    func findsExtraAudio(for item: ChurnAPI.LibraryItem, client: ChurnClient?,
                         into audio: Binding<ExtraAudio>) -> some View {
        task(id: item.id) {
            audio.wrappedValue = ExtraAudio()
            guard item.type == .movie, let client else { return }
            // Out of reach, or an older Churn: the page just doesn't mention it.
            guard let movie = try? await client.movie(jellyfinId: item.id) else { return }
            let found = ExtraAudio(commentary: movie.commentary ?? [], unnamed: movie.unnamedAudio ?? [])
            guard !Task.isCancelled, !found.isEmpty else { return }
            withAnimation(.easeOut(duration: 0.2)) { audio.wrappedValue = found }
        }
    }
}

/// A title as Churn streams it, set to play a chosen audio track.
struct ChurnStream {
    let item: PlaybackItem
    let asset: AVURLAsset
    private var chosen: (group: AVMediaSelectionGroup, option: AVMediaSelectionOption)?

    /// A file played as it is has every track in it, so the player switches
    /// there and can switch back. Anything else holds only one, so Churn is
    /// asked for a stream with the chosen one.
    @MainActor
    static func open(_ itemId: String, quality: PlaybackQuality = .max, audio: Int? = nil,
                     client: ChurnClient) async throws -> ChurnStream {
        let stream = try ChurnStream(try await client.playback(itemId: itemId, quality: quality), client: client)
        guard let audio else { return stream }
        if stream.item.playbackMethod == .direct, let chosen = await stream.option(for: audio) {
            var stream = stream
            stream.chosen = chosen
            return stream
        }
        return try ChurnStream(try await client.playback(itemId: itemId, quality: quality, audio: audio), client: client)
    }

    init(_ item: PlaybackItem, client: ChurnClient) throws {
        guard let url = client.resolve(item.streamUrl) else { throw ChurnError.invalidAddress }
        let cookies = HTTPCookieStorage.shared.cookies(for: client.baseURL) ?? []
        self.item = item
        asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
    }

    @MainActor
    func playerItem() -> AVPlayerItem {
        let playerItem = AVPlayerItem(asset: asset)
        if let chosen { playerItem.select(chosen.option, in: chosen.group) }
        return playerItem
    }

    /// The player lists a file's tracks in the file's order, as Churn does.
    /// If they don't agree on how many there are, there's no telling which is which.
    @MainActor
    private func option(for audio: Int) async -> (group: AVMediaSelectionGroup, option: AVMediaSelectionOption)? {
        guard let tracks = item.audioTracks, let position = tracks.firstIndex(where: { $0.index == audio }),
              let group = try? await asset.loadMediaSelectionGroup(for: .audible),
              group.options.count == tracks.count else { return nil }
        return (group, group.options[position])
    }
}
