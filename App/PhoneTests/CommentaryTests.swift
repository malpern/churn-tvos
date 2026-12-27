import AVFoundation
import ChurnAPI
import Foundation
import Testing
@testable import Churn

/// A film with two commentaries, as Churn's media worker leaves it.
@MainActor
@Suite struct CommentaryTests {
    private final class Marker {}

    private func client(_ churn: StubChurn, method: String = "direct", tracks: Int = 3) throws -> ChurnClient {
        let file = try #require(Bundle(for: Marker.self).url(forResource: "CommentaryMovie", withExtension: "mp4"))
        var item = try #require(Fixture.playback()["item"] as? [String: Any])
        item["streamUrl"] = file.absoluteString
        item["playbackMethod"] = method
        item["audioTracks"] = (1...tracks).map { ["index": $0, "label": "Track", "default": $0 == 1] as [String: Any] }
        churn.answer("GET playback/items/j1", ["state": "ok", "item": item])
        return ChurnClient(baseURL: StubChurn.baseURL, transport: churn)
    }

    private func heard(_ item: AVPlayerItem) async throws -> String? {
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        return item.currentMediaSelection.selectedMediaOption(in: group)?.displayName
    }

    @Test func theChosenCommentaryIsHeardAndTheFilmsOwnSoundOtherwise() async throws {
        let churn = StubChurn()
        let client = try client(churn)
        for (audio, name) in [(2, "Commentary 1"), (3, "Commentary 2")] {
            let stream = try await ChurnStream.open("j1", audio: audio, client: client)
            #expect(try await heard(stream.playerItem())?.contains(name) == true)
        }
        // Asked for once each: switching happens in the player.
        #expect(churn.requests.count == 2)
        let plain = try await ChurnStream.open("j1", client: client)
        #expect(try await heard(plain.playerItem())?.contains("Commentary") == false)
    }

    @Test func aStreamWithOneTrackIsAskedForWithTheCommentary() async throws {
        let converted = StubChurn()
        _ = try await ChurnStream.open("j1", audio: 2, client: client(converted, method: "hls"))
        #expect(converted.queries.map { $0.contains("audio=2") } == [false, true])
        // The player and Churn count differently, so guessing could play the wrong one.
        let unsure = StubChurn()
        _ = try await ChurnStream.open("j1", audio: 2, client: client(unsure, tracks: 4))
        #expect(unsure.queries.map { $0.contains("audio=2") } == [false, true])
    }

    @Test func aFilmsCommentariesAreReadAndOlderChurnHasNone() throws {
        let movie: [String: Any] = ["title": "Film", "source": "jellyfin"]
        let listed: MovieDetail = try decode(["movie": movie, "commentary": [["index": 2, "name": "Commentary 1"]]])
        #expect(listed.commentary?.map(\.name) == ["Commentary 1"])
        #expect(listed.unnamedAudio == nil)
        let unnamed: MovieDetail = try decode(["movie": movie, "unnamedAudio": [["index": 2, "name": "Track 2: English, stereo"]]])
        #expect(unnamed.unnamedAudio?.map(\.index) == [2])
        let older: MovieDetail = try decode(["movie": movie])
        #expect(older.commentary == nil)
    }
}
