import Foundation
import Testing
@testable import PDRHighlights

@Suite("HighlightPlanner")
struct HighlightPlannerTests {
    @Test("Builds contiguous buckets for missing seconds")
    func buildsContiguousBuckets() {
        let service = BasicTelemetryExtractionService()

        var first = FeatureBucket()
        first.throttleMax = 0.45
        var third = FeatureBucket()
        third.brakeMax = 0.72

        let buckets = service.buildContiguousBuckets(buckets: [1: first, 3: third])

        #expect(buckets.map(\.second) == [1, 2, 3])
        #expect(buckets[0].bucket.throttleMax == 0.45)
        #expect(buckets[1].bucket.sampleCount == 0)
        #expect(buckets[2].bucket.brakeMax == 0.72)
    }

    @Test("Computes moving average and clamps percentiles")
    func movingAverageAndPercentile() {
        let service = BasicTelemetryExtractionService()

        let moving = service.movingAverage(values: [1, 2, 3, 4], window: 3)
        #expect(moving.count == 4)
        #expect(abs(moving[0] - 1.0) < 0.0001)
        #expect(abs(moving[1] - 1.5) < 0.0001)
        #expect(abs(moving[2] - 2.0) < 0.0001)
        #expect(abs(moving[3] - 3.0) < 0.0001)

        let values = [10.0, 20.0, 30.0, 40.0]
        #expect(service.percentile(values, quantile: -2) == 10.0)
        #expect(service.percentile(values, quantile: 2) == 40.0)
        #expect(service.percentile(values, quantile: 0.5) == 20.0)
    }

    @Test("Forced WOT runs can produce a selected segment even when scores are low")
    func forcedRunsCanCreateSegments() throws {
        let service = BasicTelemetryExtractionService()

        let buckets: [TimestampedFeatureBucket] = (0..<10).map { second in
            var bucket = FeatureBucket()
            bucket.speedMaxMps = Double(second)
            if (3...4).contains(second) {
                bucket.throttleMax = 1.0
                bucket.brakeMax = 0.0
            }
            return TimestampedFeatureBucket(second: second, bucket: bucket)
        }
        let scores = Array(repeating: 0.0, count: buckets.count)

        let segments = service.selectHighlightSegments(
            buckets: buckets,
            scores: scores,
            filterMode: .onlyBest
        )

        let segment = try #require(segments.first)
        #expect(segments.count == 1)
        #expect(segment.isForced)
        #expect(segment.startSecond == 1)
        #expect(segment.endSecond == 6)
        #expect(segment.durationSeconds == 6)
    }
}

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
