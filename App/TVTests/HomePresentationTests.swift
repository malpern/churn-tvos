import SwiftUI
import Testing
@testable import Churn

@MainActor
@Suite struct HomePresentationTests {
    @Test(arguments: ["The Muppet Christmas Carol", "The Muppet Christmas Carol · 1992"])
    func longTitlesWrapAtPosterWidth(_ title: String) throws {
        func height(_ view: some View) throws -> Int {
            let label = view.frame(width: CardSize.posterWidth)
                .environment(\.dynamicTypeSize, .large)
            return try #require(ImageRenderer(content: label).cgImage).height
        }

        let single = try height(Text("Dune").font(.caption))
        let wrapped = try height(Text(verbatim: title).font(.caption))
        let shortCard = try height(ShelfTitleLabel(title: "Dune"))
        let longCard = try height(ShelfTitleLabel(title: title))
        #expect(wrapped > single)
        #expect(longCard - shortCard >= wrapped - single - 1)
    }

    @Test func removingTheFocusedCardRevealsTheCurrentHero() throws {
        let original = try #require(URL(string: "https://example.invalid/old"))
        let movie = try #require(URL(string: "https://example.invalid/movie"))
        let next = try #require(URL(string: "https://example.invalid/new"))
        let focused = FocusedArt(hero: original, shelf: movie)
        #expect(focused.url == movie)
        #expect(focused.dimmed)
        #expect(FocusedArt(hero: next, shelf: movie).url == movie)

        let returned = FocusedArt(hero: next, shelf: nil)
        #expect(returned.url == next)
        #expect(!returned.dimmed)
        #expect(FocusedArt(hero: nil, shelf: nil).url == nil)
    }
}
