import DogearCore
import Testing

/// Automatic two-page spreads follow the screen shape, size class and iPhone Duo's fold rather
/// than Readium CSS's font-scaled width floor.
struct ReaderSpreadTests {
    private func spread(
        _ choice: PageSpreadChoice = .automatic,
        scrolls: Bool = false,
        width: Double,
        height: Double,
        isWide: Bool,
        fold: Fold? = nil
    ) -> Bool {
        ReaderSpread(
            choice: choice, scrolls: scrolls,
            width: width, height: height, isWide: isWide, fold: fold
        ).showsTwoPages
    }

    @Test func iPhoneDuoOpenLandscapeShowsTwoPagesWithOrWithoutFold() {
        let verticalFold = Fold(x: 465, y: 0, width: 21, height: 669, viewWidth: 951, viewHeight: 669, isBent: false)
        #expect(verticalFold?.direction == .upAndDown)

        #expect(spread(width: 951, height: 669, isWide: true, fold: verticalFold))
        #expect(spread(width: 951, height: 669, isWide: true, fold: nil))
        // After subtracting the vertical status bar and book chrome.
        #expect(spread(width: 846, height: 650, isWide: true, fold: verticalFold))
        #expect(spread(width: 846, height: 650, isWide: true, fold: nil))
        // A vertical fold keeps two pages even if the size class were reported as compact.
        #expect(spread(width: 846, height: 650, isWide: false, fold: verticalFold))
    }

    @Test func iPhoneDuoOpenPortraitShowsOnePage() {
        let horizontalFold = Fold(x: 0, y: 465, width: 669, height: 21, viewWidth: 669, viewHeight: 951, isBent: false)
        #expect(horizontalFold?.direction == .across)

        #expect(!spread(width: 669, height: 951, isWide: true, fold: horizontalFold))
    }

    @Test func iPhoneDuoFoldedOuterScreenShowsOnePage() {
        #expect(!spread(width: 466, height: 678, isWide: false))
        #expect(!spread(width: 678, height: 466, isWide: false))
    }

    @Test func standardIPhoneLandscapeShowsOnePage() {
        // Regular width on Pro Max, but shorter than the 480 pt floor.
        #expect(!spread(width: 810, height: 390, isWide: true))
    }

    @Test func iPadLandscapeShowsTwoPagesAndPortraitOrSplitShowsOne() {
        #expect(spread(width: 1133, height: 744, isWide: true))
        #expect(!spread(width: 820, height: 1180, isWide: true))
        #expect(!spread(width: 500, height: 768, isWide: false))
    }

    @Test func explicitChoicesAndScrollModeOverrideAutomatic() {
        #expect(!spread(.one, width: 1133, height: 744, isWide: true))
        #expect(spread(.two, width: 466, height: 678, isWide: false))
        #expect(!spread(.two, scrolls: true, width: 1133, height: 744, isWide: true))
        #expect(!spread(.automatic, scrolls: true, width: 1133, height: 744, isWide: true))
    }

    @Test func zeroInitialSizeShowsOnePageUnderAutomatic() {
        #expect(!spread(width: 0, height: 0, isWide: true))
        #expect(!spread(width: 0, height: 0, isWide: false))
    }
}
