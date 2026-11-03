import Foundation
import Testing
import PDRCore
@testable import PDRHighlights

@MainActor
@Suite("Timeline Hit Layout")
struct TimelineHitLayoutTests {
    @Test("Overlapping expanded hit regions are split between adjacent clips")
    func overlappingExpandedHitRegionsAreSplit() {
        let bars = [
            makeBar(startRatio: 0.40, widthRatio: 0.01),
            makeBar(startRatio: 0.45, widthRatio: 0.01),
        ]

        let layouts = TimelineBarLayoutCalculator.makeLayouts(
            for: bars,
            totalWidth: 100,
            minimumHitWidth: 18
        )

        #expect(layouts.count == 2)
        #expect(layouts[0].hitStart + layouts[0].hitWidth <= layouts[1].hitStart)

        let firstCenter = layouts[0].visualStart + (layouts[0].visualWidth / 2)
        let secondCenter = layouts[1].visualStart + (layouts[1].visualWidth / 2)
        let boundary = layouts[1].hitStart

        #expect(boundary > firstCenter)
        #expect(boundary < secondCenter)
        #expect(selectedIndex(at: firstCenter, layouts: layouts) == 0)
        #expect(selectedIndex(at: secondCenter, layouts: layouts) == 1)
    }

    @Test("Resolved hit regions are never overlapping for a dense run")
    func resolvedHitRegionsAreNeverOverlapping() {
        let bars = [
            makeBar(startRatio: 0.20, widthRatio: 0.005),
            makeBar(startRatio: 0.22, widthRatio: 0.005),
            makeBar(startRatio: 0.24, widthRatio: 0.005),
            makeBar(startRatio: 0.26, widthRatio: 0.005),
        ]

        let layouts = TimelineBarLayoutCalculator.makeLayouts(
            for: bars,
            totalWidth: 120,
            minimumHitWidth: 18
        )

        for index in 0..<(layouts.count - 1) {
            let currentEnd = layouts[index].hitStart + layouts[index].hitWidth
            let nextStart = layouts[index + 1].hitStart
            #expect(currentEnd <= nextStart)
        }
    }

    private func selectedIndex(at x: CGFloat, layouts: [TimelineBarLayout]) -> Int? {
        layouts.firstIndex { layout in
            let end = layout.hitStart + layout.hitWidth
            return x >= layout.hitStart && x < end
        }
    }

    private func makeBar(startRatio: CGFloat, widthRatio: CGFloat) -> TimelineBar {
        TimelineBar(
            segment: PlannedSegment(
                startSecond: 0,
                endSecond: 1,
                durationSeconds: 2,
                totalScore: 0,
                averageScore: 0,
                peakScore: 0
            ),
            startRatio: startRatio,
            widthRatio: widthRatio,
            tier: .best,
            isIncludedInExport: true
        )
    }
}
