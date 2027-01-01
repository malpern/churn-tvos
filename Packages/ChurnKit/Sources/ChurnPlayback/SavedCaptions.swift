/// Which track a movie saved as a stream selects, and what a pick in the
/// player's own menu means.
///
/// Such a movie lists every track the stream had, but only some, usually none,
/// have their text saved. Selecting another stops the movie when there's no
/// connection, so `track` never answers with one.
public struct SavedCaptions<Track: Equatable> {
    public struct Option {
        let track: Track
        let language: String?
        let title: String?
        /// Only the foreign lines, for a viewer with captions off.
        let forced: Bool

        public init(_ track: Track, language: String?, title: String?, forced: Bool) {
            self.track = track
            self.language = language
            self.title = title
            self.forced = forced
        }
    }

    private let full: [Option]
    private let forced: [Option]
    private let textBeside: Bool
    private let soundLanguage: String?

    /// - Parameters:
    ///   - saved: the tracks whose text was saved inside the movie.
    ///   - textBeside: whether captions were saved beside it, to draw.
    public init(saved: [Option], textBeside: Bool, soundLanguage: String?) {
        full = saved.filter { !$0.forced }
        forced = saved.filter(\.forced)
        self.textBeside = textBeside
        self.soundLanguage = soundLanguage
    }

    /// Whether captions are drawn when they're on, for want of a track.
    public var draws: Bool { full.isEmpty && textBeside }

    /// The track to select. The one selected now, perhaps by the viewer, stays
    /// if it fits: saved, and in the language that would be chosen.
    public func track(_ settings: CaptionSettings, selected: Track?, preferredLanguages: [String]) -> Track? {
        if settings.on, !full.isEmpty {
            let best = CaptionPick.best(full, wanted: settings.language, preferredLanguages: preferredLanguages,
                                        language: \.language, title: \.title)
            let now = full.first { $0.track == selected }
            return now.map { code($0) == nil || code($0) == best.flatMap(code) } == true ? selected : best?.track
        }
        if settings.on, draws { return nil }
        if let now = forced.first(where: { $0.track == selected }) { return now.track }
        let sound = soundLanguage.flatMap(CaptionPick.code)
        return (forced.first { sound != nil && code($0) == sound } ?? forced.first)?.track
    }

    private func code(_ option: Option) -> String? { option.language.flatMap(CaptionPick.code) }

    /// What a pick means: captions on for a full track, off for Off or for a
    /// track of only the foreign lines. While captions are drawn the menu says
    /// Off already, so Off there is no pick, and nothing is announced. The language is kept when the picked
    /// one wasn't saved, as another shows in its place.
    public func settings(after picked: Option?, from current: CaptionSettings) -> CaptionSettings {
        var next = current
        next.on = picked.map { !$0.forced } ?? false
        if next.on, let picked, let language = picked.language, full.contains(where: { $0.track == picked.track }) {
            next.language = language
        }
        return next
    }
}
