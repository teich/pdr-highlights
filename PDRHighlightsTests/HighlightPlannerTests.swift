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
