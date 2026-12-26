import ChurnAPI
import Foundation
import Testing
@testable import ChurnPlayback

/// When Churn asks what someone thought of what they watched.
@Suite struct RatingQuestionTests {
    private func item(_ more: String, minutes: Double = 100) throws -> PlaybackItem {
        try JSONDecoder().decode(PlaybackItem.self, from: Data("""
        {"id": "x", "name": "X", "streamUrl": "/s", "playbackMethod": "direct", "quality": "max", "subtitles": [],
         "runtimeTicks": \(Ticks.ticks(minutes * 60)), \(more)}
        """.utf8))
    }

    private func next(season: Int) -> String {
        #""nextEpisode": {"id": "n", "name": "N", "seasonNumber": \#(season), "episodeNumber": 1}"#
    }

    @Test func aMovieMostlyWatchedIsAskedAboutAndOneStoppedEarlyIsNot() throws {
        let movie = try item(#""type": "Movie""#)
        #expect(RatingQuestion.after(movie, position: 60 * 60) == nil)
        #expect(RatingQuestion.after(movie, position: 89 * 60) == nil)
        #expect(RatingQuestion.after(movie, position: 90 * 60) == .movie("x"))
        #expect(RatingQuestion.after(movie, position: 100 * 60) == .movie("x"))
    }

    @Test func stoppingAsTheCreditsStartCountsUnlessTheyAreMarkedTooEarly() throws {
        let long = try item(#""type": "Movie", "segments": {"outro": {"startSec": 5000, "endSec": 6000}}"#)
        #expect(RatingQuestion.after(long, position: 4999) == nil)
        #expect(RatingQuestion.after(long, position: 5000) == .movie("x"))
        let wrong = try item(#""type": "Movie", "segments": {"outro": {"startSec": 600, "endSec": 900}}"#)
        #expect(RatingQuestion.after(wrong, position: 1200) == nil)
    }

    @Test func aShowIsAskedAboutOnlyWhenASeasonIsFinished() throws {
        let show = #""type": "Episode", "seriesId": "s", "seasonNumber": 1"#
        #expect(RatingQuestion.after(try item("\(show), \(next(season: 1))"), position: 6000) == nil)
        #expect(RatingQuestion.after(try item("\(show), \(next(season: 2))"), position: 6000) == .show("s"))
        #expect(RatingQuestion.after(try item(show), position: 6000) == .show("s"))
        #expect(RatingQuestion.after(try item(show), position: 600) == nil)
        // The newest episode of a season that is still airing.
        #expect(RatingQuestion.after(try item("\(show), \"seasonContinues\": true"), position: 6000) == nil)
        #expect(RatingQuestion.after(try item(#""type": "Episode", "seriesId": "s", "seasonNumber": 0"#), position: 6000) == nil)
        // An older Churn doesn't say which show it is.
        #expect(RatingQuestion.after(try item(#""type": "Episode", "seasonNumber": 1"#), position: 6000) == nil)
    }

    @Test func aSavedMovieIsAskedAboutButNeverASavedEpisode() throws {
        let movie = OfflineTitle(item: try item(#""type": "Movie""#), seriesId: nil, addedAt: .now)
        #expect(RatingQuestion.after(movie, position: 6000) == .movie("x"))
        let episode = OfflineTitle(item: try item(#""type": "Episode", "seasonNumber": 1"#), seriesId: "s", addedAt: .now)
        #expect(RatingQuestion.after(episode, position: 6000) == nil)
    }

    @Test func nothingWithoutALength() throws {
        #expect(RatingQuestion.after(try item(#""type": "Movie""#, minutes: 0), position: 6000) == nil)
    }
}
