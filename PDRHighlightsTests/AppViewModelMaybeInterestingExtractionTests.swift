import Foundation
import Testing
@testable import PDRHighlights

@MainActor
@Suite("AppViewModel MaybeInteresting Extraction")
struct AppViewModelMaybeInterestingExtractionTests {
    @Test("MaybeInteresting preview path prefers paired extraction API")
    func maybeInterestingPreviewUsesPairExtractionMethod() async throws {
        let telemetry = PairExtractionTelemetryStub()
        let viewModel = AppViewModel(telemetryExtractor: telemetry)
        viewModel.selectedHighlightFilterMode = .maybeInteresting

        let inputURL = URL(fileURLWithPath: "/tmp/maybe-interesting.mp4")
        let stats = QuickTelemetryStats(
            maxSpeedMPH: 0,
            maxRPM: 0,
            maxCombinedG: 0,
            peakCombinedGSecond: nil,
            wotSeconds: 0,
            durationSeconds: 10,
            fileSizeBytes: 1
        )
        let item = DroppedFileItem(url: inputURL, quickScanStatus: .done(stats))
        viewModel.droppedFiles = [item]
        viewModel.selectedFilePathKeys = [item.pathKey]

        viewModel.requestHighlightPreview(for: item.pathKey)
        try? await Task.sleep(nanoseconds: 250_000_000)

        let counts = telemetry.snapshotCounts()
        #expect(counts.pair == 1)
        #expect(counts.single == 0)
        #expect(viewModel.highlightPreviewSegmentsByPath[item.pathKey] != nil)
    }
}

private final class PairExtractionTelemetryStub: @unchecked Sendable, TelemetryExtractionService {
    private let lock = NSLock()
    private var singleExtractCount = 0
    private var pairExtractCount = 0

    func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        lock.lock()
        singleExtractCount += 1
        lock.unlock()
        return session(inputURL: inputURL, segment: nil)
    }

    func quickScan(from inputURL: URL) async throws -> QuickTelemetryStats {
        QuickTelemetryStats(
            maxSpeedMPH: 0,
            maxRPM: 0,
            maxCombinedG: 0,
            peakCombinedGSecond: nil,
            wotSeconds: 0,
            durationSeconds: 0,
            fileSizeBytes: 1
        )
    }

    func extractMaybeAndBest(from inputURL: URL) async throws -> (maybe: TelemetrySession, best: TelemetrySession) {
        lock.lock()
        pairExtractCount += 1
        lock.unlock()

        let maybe = session(
            inputURL: inputURL,
            segment: PlannedSegment(
                startSecond: 5,
                endSecond: 8,
                durationSeconds: 4,
                totalScore: 1.0,
                averageScore: 0.25,
                peakScore: 0.5
            )
        )
        let best = session(
            inputURL: inputURL,
            segment: PlannedSegment(
                startSecond: 5,
                endSecond: 8,
                durationSeconds: 4,
                totalScore: 2.0,
                averageScore: 0.5,
                peakScore: 1.0
            )
        )
        return (maybe: maybe, best: best)
    }

    func snapshotCounts() -> (single: Int, pair: Int) {
        lock.lock()
        let counts = (single: singleExtractCount, pair: pairExtractCount)
        lock.unlock()
        return counts
    }

    private func session(inputURL: URL, segment: PlannedSegment?) -> TelemetrySession {
        TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: 1,
            highlightSegmentLines: [],
            highlightSegments: segment.map { [$0] } ?? [],
            overlaySamplesByDecisecond: [:]
        )
    }
}
