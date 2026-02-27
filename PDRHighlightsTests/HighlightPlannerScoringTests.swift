import Foundation
import Testing
@testable import PDRHighlights

@Suite("Highlight Planner Scoring")
struct HighlightPlannerScoringTests {
    private let service = BasicTelemetryExtractionService()

    @Test("computeScores gives higher score to an active high-dynamics bucket")
    func computeScoresRanksActiveBucketHigher() {
        var calm = FeatureBucket()
        calm.speedMaxMps = 5
        calm.throttleMax = 0.05
        calm.brakeMax = 0.0
        calm.rpmMax = 1200
        calm.latAbsMaxG = 0.02
        calm.lonAbsMaxG = 0.01

        var active = FeatureBucket()
        active.speedMaxMps = 20
        active.throttleMax = 1.0
        active.brakeMax = 0.02
        active.rpmMax = 5500
        active.latAbsMaxG = 0.85
        active.lonAbsMaxG = 0.30

        let scores = service.computeScores(buckets: [calm, active], filterMode: .onlyBest)

        #expect(scores.count == 2)
        #expect(scores[1] > scores[0])
    }

    @Test("renderHighlightSegmentPreview includes header and summary lines")
    func renderHighlightSegmentPreviewShape() {
        let segments = [
            HighlightSegment(
                startSecond: 10,
                endSecond: 14,
                durationSeconds: 5,
                totalScore: 8.0,
                averageScore: 1.6,
                peakScore: 2.1,
                latPeakG: 0.9,
                latAverageG: 0.5,
                latSustainSeconds: 3,
                isForced: false
            ),
        ]

        let lines = service.renderHighlightSegmentPreview(segments: segments)
        #expect(lines.count >= 3)
        #expect(lines[0] == "seg start end dur sum avg peak latpk latav latsus forced")
        #expect(lines[1].contains("no"))
        #expect(lines.last == "summary segments=1 total_duration=5s")
    }
}
