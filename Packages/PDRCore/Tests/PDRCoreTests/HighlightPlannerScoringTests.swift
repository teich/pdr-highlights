import Foundation
import Testing
@testable import PDRCore

@Suite("Highlight Planner Scoring")
struct HighlightPlannerScoringTests {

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

        let scores = HighlightPlanner.computeScores(buckets: [calm, active], filterMode: .onlyBest)

        #expect(scores.count == 2)
        #expect(scores[1] > scores[0])
    }
}
