#if os(iOS)
import SwiftUI
import ChurnAPI
import Testing
import UIKit
@testable import Churn

@MainActor
@Suite struct LookTests {
    /// Without the font in the app, every heading would quietly be in the system's.
    @Test func theHeadingFontIsInTheApp() {
        #expect(UIFont(name: Heading.face, size: 20)?.fontName == Heading.face)
    }

    @Test(arguments: [Heading.page, .banner, .part, .shelf])
    func headingsGrowWithTheTextSize(heading: Heading) throws {
        func height(_ size: DynamicTypeSize) throws -> CGFloat {
            let text = Text(verbatim: "Movies").heading(heading).environment(\.dynamicTypeSize, size)
            return try #require(ImageRenderer(content: text).uiImage).size.height
        }
        #expect(try height(.accessibility3) > height(.large) * 1.2)
    }

    /// The colors are for dark only, and sheets and bars draw the system's own
    /// background, so the whole app has to stay dark on a phone set to light.
    @Test func theAppIsAlwaysDark() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "UIUserInterfaceStyle") as? String == "Dark")
    }

    /// WCAG AAA (7:1), for the second line of things too.
    @Test func textIsEasyToReadOnThePage() {
        #expect(contrast(Brand.text, Brand.page) >= 7)
        #expect(contrast(Brand.quiet, Brand.page) >= 7)
    }

    /// "Trailer" and "Commentary" once broke mid-word at large text sizes.
    @Test(arguments: [(DynamicTypeSize.large, false), (.xLarge, false), (.xxLarge, true), (.accessibility3, true)])
    func buttonsStackWhenTheirWordsCannotShareARow(size: DynamicTypeSize, stacks: Bool) throws {
        var told: Bool?
        let row = ActionRow { stacked -> AnyView in
            told = stacked
            return AnyView(ForEach(0..<3) { _ in Color.red.frame(width: 40, height: 40) })
        }
        let height = try #require(ImageRenderer(content: row
            .environment(\.screenLayout, ScreenLayout(width: 402, regularWidth: false))
            .environment(\.dynamicTypeSize, size)).uiImage).size.height
        #expect(told == stacks)
        #expect(height == (stacks ? 140 : 40))
    }

    /// On an iPad the row sits in a narrow column, so it gives way sooner.
    @Test func buttonsStackSoonerBesideSomethingElse() throws {
        let row = ActionRow { _ in ForEach(0..<3) { _ in Color.red.frame(width: 40, height: 40) } }
            .environment(\.screenLayout, ScreenLayout(width: 820, regularWidth: true))
            .environment(\.dynamicTypeSize, .xLarge)
        #expect(try #require(ImageRenderer(content: row).uiImage).size.height == 140)
    }

    private func contrast(_ one: Color, _ other: Color) -> Double {
        func luminance(_ color: Color) -> Double {
            let c = color.resolve(in: EnvironmentValues())
            return 0.2126 * Double(c.linearRed) + 0.7152 * Double(c.linearGreen) + 0.0722 * Double(c.linearBlue)
        }
        let pair = [luminance(one), luminance(other)].sorted()
        return (pair[1] + 0.05) / (pair[0] + 0.05)
    }
}
#endif
