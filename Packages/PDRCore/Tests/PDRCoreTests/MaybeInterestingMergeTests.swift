import Foundation
import Testing
@testable import PDRCore

@Suite("MaybeInteresting Merge")
struct MaybeInterestingMergeTests {
    @Test("Exact key duplicates collapse to one segment and remain best tier")
    func exactKeyDuplicateIsDeduped() {
        let maybe = segments([(start: 10, end: 15, total: 1.0)])
        let best = segments([(start: 10, end: 15, total: 2.0)])

        let merged = HighlightPlanner.mergeMaybeInteresting(maybe: maybe, best: best)

        #expect(merged.count == 1)
        let segment = merged[0]
        #expect(segment.startSecond == 10)
        #expect(segment.endSecond == 15)
        #expect(segment.tier == .best)
    }

    @Test("Merged maybe-interesting segments should not overlap in exported timeline")
    func mergedSegmentsDoNotOverlap() {
        let maybe = segments([(start: 10, end: 20, total: 1.0)])
        let best = segments([(start: 12, end: 18, total: 2.0)])

        let merged = HighlightPlanner.mergeMaybeInteresting(maybe: maybe, best: best)

        #expect(hasNoOverlaps(merged))
        #expect(merged.map(\.tier) == [.best])
    }

    @Test("Non-overlapping maybe picks survive and are tagged maybeAdditional")
    func nonOverlappingMaybeSegmentsAreTagged() {
        let maybe = segments([(start: 1, end: 4, total: 1.0), (start: 30, end: 35, total: 1.0)])
        let best = segments([(start: 30, end: 35, total: 2.0)])

        let merged = HighlightPlanner.mergeMaybeInteresting(maybe: maybe, best: best)

        #expect(merged.map(\.startSecond) == [1, 30])
        #expect(merged.map(\.tier) == [.maybeAdditional, .best])
    }

    private func hasNoOverlaps(_ segments: [PlannedSegment]) -> Bool {
        guard segments.count > 1 else { return true }
        let sorted = segments.sorted {
            if $0.startSecond == $1.startSecond {
                return $0.endSecond < $1.endSecond
            }
            return $0.startSecond < $1.startSecond
        }

        for index in 1..<sorted.count {
            if sorted[index].startSecond <= sorted[index - 1].endSecond {
                return false
            }
        }
        return true
    }

    private func segments(_ specs: [(start: Int, end: Int, total: Double)]) -> [PlannedSegment] {
        specs.map { segment in
            PlannedSegment(
                startSecond: segment.start,
                endSecond: segment.end,
                durationSeconds: segment.end - segment.start + 1,
                totalScore: segment.total,
                averageScore: segment.total / Double(max(1, segment.end - segment.start + 1)),
                peakScore: segment.total
            )
        }
    }
}
