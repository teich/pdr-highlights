import Foundation
import Testing
@testable import PDRHighlights

@MainActor
@Suite("MaybeInteresting Merge")
struct MaybeInterestingMergeTests {
    @Test("Exact key duplicates collapse to one segment and remain best tier")
    func exactKeyDuplicateIsDeduped() {
        let viewModel = AppViewModel()
        let maybe = session(
            inputName: "sample.mp4",
            segments: [(start: 10, end: 15, total: 1.0)]
        )
        let best = session(
            inputName: "sample.mp4",
            segments: [(start: 10, end: 15, total: 2.0)]
        )

        let merged = viewModel.mergeMaybeInterestingSession(maybeSession: maybe, bestSession: best)

        #expect(merged.session.highlightSegments.count == 1)
        let segment = merged.session.highlightSegments[0]
        #expect(segment.startSecond == 10)
        #expect(segment.endSecond == 15)
        #expect(merged.tierBySegmentKey[segment.key] == .best)
    }

    @Test("Merged maybe-interesting segments should not overlap in exported timeline")
    func mergedSegmentsDoNotOverlap() {
        let viewModel = AppViewModel()
        let maybe = session(
            inputName: "sample.mp4",
            segments: [
                (start: 10, end: 20, total: 1.0),
            ]
        )
        let best = session(
            inputName: "sample.mp4",
            segments: [
                (start: 12, end: 18, total: 2.0),
            ]
        )

        let merged = viewModel.mergeMaybeInterestingSession(maybeSession: maybe, bestSession: best)
        let mergedSegments = merged.session.highlightSegments

        #expect(hasNoOverlaps(mergedSegments))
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

    private func session(
        inputName: String,
        segments: [(start: Int, end: Int, total: Double)]
    ) -> TelemetrySession {
        let fileURL = URL(fileURLWithPath: "/tmp/\(inputName)")
        let planned = segments.map { segment in
            PlannedSegment(
                startSecond: segment.start,
                endSecond: segment.end,
                durationSeconds: segment.end - segment.start + 1,
                totalScore: segment.total,
                averageScore: segment.total / Double(max(1, segment.end - segment.start + 1)),
                peakScore: segment.total
            )
        }

        return TelemetrySession(
            inputURL: fileURL,
            fileSizeBytes: 123,
            highlightSegmentLines: [],
            highlightSegments: planned,
            overlaySamplesByDecisecond: [:]
        )
    }
}
