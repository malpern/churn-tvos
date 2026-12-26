import AVFoundation
import ChurnAPI
import ChurnPlayback
import SwiftUI

// Films with people talking about them on an extra audio track.

/// Says a film has a commentary, and plays it: at once when there is one, or
/// from a menu of their names. Nothing at all for a film without.
///
/// It lasts for this viewing only. The player's own audio menu switches
/// between it and the film's sound at any moment.
struct CommentaryButton: View {
    let tracks: [CommentaryTrack]
    let play: (CommentaryTrack) -> Void

    var body: some View {
        if tracks.count > 1 {
            Menu {
                ForEach(tracks) { track in
                    Button { play(track) } label: { Text(verbatim: track.name) }
                }
            } label: {
                label
            }
            // On Apple TV a menu's button doesn't take its label's words.
            .accessibilityLabel(Text("Commentary"))
        } else if let only = tracks.first {
            Button { play(only) } label: { label }
                .accessibilityHint(Text("Plays with \(only.name)"))
        }
    }

    private var label: some View { Label("Commentary", systemImage: "person.wave.2") }
}

extension View {
    /// Asks Churn which commentaries a film has. It appears with a short fade,
    /// below or after what was there, so nothing moves under a finger.
    func findsCommentary(for item: ChurnAPI.LibraryItem, client: ChurnClient?,
                         into tracks: Binding<[CommentaryTrack]>) -> some View {
        task(id: item.id) {
            tracks.wrappedValue = []
            guard item.type == .movie, let client else { return }
            // Out of reach, or an older Churn: the page just doesn't mention it.
            let found = (try? await client.movie(jellyfinId: item.id))?.commentary ?? []
            guard !Task.isCancelled, !found.isEmpty else { return }
            withAnimation(.easeOut(duration: 0.2)) { tracks.wrappedValue = found }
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
