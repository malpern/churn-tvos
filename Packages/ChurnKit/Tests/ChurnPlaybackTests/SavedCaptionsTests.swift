import ChurnPlayback
import Testing

/// Every combination of what was saved with a movie, the setting and the pick.
@Suite struct SavedCaptionsTests {
    typealias Saved = SavedCaptions<String>

    static let tracks = ["en", "es", "en-forced", "es-forced"]
    static let savedSets: [[String]] = (0..<16).map { bits in
        tracks.enumerated().filter { bits & (1 << $0.offset) != 0 }.map(\.element)
    }

    static func option(_ track: String) -> Saved.Option {
        .init(track, language: String(track.prefix(2)), title: nil, forced: track.hasSuffix("forced"))
    }

    static func movie(_ saved: [String], text: Bool, sound: String? = "en") -> Saved {
        Saved(saved: saved.map(option), textBeside: text, soundLanguage: sound)
    }

    private func selected(_ movie: Saved, on: Bool, language: String? = "en", picked: String? = nil) -> String? {
        movie.track(CaptionSettings(on: on, language: language), picked: picked, preferredLanguages: ["en"])
    }

    @Test(arguments: savedSets, [true, false])
    func holdsWhateverWasSavedAndPicked(_ saved: [String], text: Bool) {
        let movie = Self.movie(saved, text: text)
        let full = saved.filter { !$0.hasSuffix("forced") }
        let forced = saved.filter { $0.hasSuffix("forced") }
        #expect(movie.draws == (full.isEmpty && text))
        for picked in [nil] + Self.tracks.map(Optional.some) {
            for before in [true, false] {
                let after = movie.settings(after: picked.map(Self.option), from: CaptionSettings(on: before, language: "fr"))
                #expect(after.on == (picked.map { !$0.hasSuffix("forced") } ?? false), "a pick is on or off by itself")
                #expect(after.language == (picked.map(full.contains) == true ? picked : "fr"))

                let track = selected(movie, on: after.on, language: after.language, picked: picked)
                // Never one that would stop the movie.
                #expect(track.map(saved.contains) != false)
                // Captions when they're on, else the foreign lines, whenever there are any.
                let expected = after.on && !full.isEmpty ? full : after.on && text ? [] : forced
                #expect(track.map(expected.contains) ?? expected.isEmpty)
                if let picked, expected.contains(picked) { #expect(track == picked) }
                // Selecting it changes nothing more.
                #expect(selected(movie, on: after.on, language: after.language, picked: track) == track)
            }
        }
    }

    @Test func opensInTheWantedLanguage() {
        let movie = Self.movie(Self.tracks, text: true)
        #expect(selected(movie, on: true, language: "es") == "es")
        #expect(selected(movie, on: true, language: "fr") == "en")
    }

    @Test func theForeignLinesFollowTheSound() {
        let saved = ["es-forced", "en-forced"]
        #expect(selected(Self.movie(saved, text: true, sound: "eng"), on: false) == "en-forced")
        #expect(selected(Self.movie(saved, text: true, sound: "ja"), on: false) == "es-forced")
        #expect(selected(Self.movie(saved, text: true, sound: nil), on: false) == "es-forced")
    }
}
