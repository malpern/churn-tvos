import ChurnAPI
import Testing

@Suite struct ScreenLayouts {
    @Test(arguments: [
        (width: 402.0, regular: false),  // a phone, upright
        (width: 874.0, regular: false),  // a phone on its side
        (width: 466.0, regular: false),  // iPhone Duo's outer screen
        (width: 560.0, regular: true),   // regular width, but a phone's worth of space
    ])
    func aPhonesWorthOfSpaceGetsThePhoneLayout(width: Double, regular: Bool) {
        let layout = ScreenLayout(width: width, regularWidth: regular)
        #expect(layout.size == .compact)
        #expect(!layout.titleInColumns)
        #expect(layout.readableWidth == nil)
        // The phone layout keeps the sizes the app had before.
        #expect(layout.margin == 20)
        #expect(layout.shelfPosterWidth == 116)
        #expect(layout.continueCardWidth == 260)
        #expect(layout.gridPosterWidth == 104...150)
        #expect(layout.episodeStillWidth == 140)
    }

    @Test(arguments: [669.0, 834.0, 951.0, 1024.0])
    func aWideRegularWindowGetsTheLargeLayout(width: Double) {
        let layout = ScreenLayout(width: width, regularWidth: true)
        #expect(layout.size == .large)
        #expect(layout.readableWidth != nil)
    }

    @Test func titlePagesGoIntoColumnsOnlyWithRoomForBoth() {
        // iPhone Duo's inner screen: upright, one column; on its side, two.
        #expect(!ScreenLayout(width: 669, regularWidth: true).titleInColumns)
        #expect(ScreenLayout(width: 951, regularWidth: true).titleInColumns)
        // A wide window that isn't regular width keeps the phone's page.
        #expect(!ScreenLayout(width: 951, regularWidth: false).titleInColumns)
    }

    @Test func theLargeLayoutDrawsBiggerThanThePhone() {
        let phone = ScreenLayout(width: 402, regularWidth: false)
        let large = ScreenLayout(width: 900, regularWidth: true)
        #expect(large.margin > phone.margin)
        #expect(large.shelfPosterWidth > phone.shelfPosterWidth)
        #expect(large.continueCardWidth > phone.continueCardWidth)
        #expect(large.gridPosterWidth.lowerBound > phone.gridPosterWidth.lowerBound)
        #expect(large.episodeStillWidth > phone.episodeStillWidth)
    }

    @Test func foldingAndUnfoldingSwitchesLayouts() {
        // The same window, before and after the screen changes size.
        #expect(ScreenLayout(width: 380, regularWidth: false).size == .compact)
        #expect(ScreenLayout(width: 900, regularWidth: true).size == .large)
        #expect(ScreenLayout(width: 380, regularWidth: false) == ScreenLayout(width: 380, regularWidth: false))
    }

    @Test(arguments: [820.0, 951.0, 1000.0, 1400.0])
    func theTitleColumnStaysReadable(width: Double) {
        let layout = ScreenLayout(width: width, regularWidth: true)
        #expect((320...460).contains(layout.titleColumnWidth))
        // Room is left for the seasons and episodes beside it.
        #expect(width - layout.titleColumnWidth - 3 * layout.margin >= 280)
    }

    @Test func aNegativeWidthIsTreatedAsNone() {
        let layout = ScreenLayout(width: -10, regularWidth: false)
        #expect(layout.width == 0)
        #expect(layout.size == .compact)
    }
}
