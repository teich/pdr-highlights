import Foundation
import Testing
@testable import PDRHighlights

@MainActor
@Suite("AppViewModel Highlight Preview Cancellation")
struct AppViewModelHighlightPreviewCancellationTests {
    @Test("Invalidating highlight preview cache prevents stale task writes")
    func invalidatePreviewCacheBlocksStaleWrites() async throws {
        let telemetry = NonCooperativePreviewTelemetryStub()
        let viewModel = AppViewModel(telemetryExtractor: telemetry)

        let url = URL(fileURLWithPath: "/tmp/stale-preview.mp4")
        let stats = QuickTelemetryStats(
            maxSpeedMPH: 0,
            maxRPM: 0,
            maxCombinedG: 0,
            peakCombinedGSecond: nil,
            wotSeconds: 0,
            durationSeconds: 5,
            fileSizeBytes: 1
        )
        let item = DroppedFileItem(url: url, quickScanStatus: .done(stats))
        viewModel.droppedFiles = [item]
        viewModel.selectedFilePathKeys = [item.pathKey]

        viewModel.requestHighlightPreview(for: item.pathKey)
        viewModel.invalidateHighlightPreviewCache()

        try? await Task.sleep(nanoseconds: 250_000_000)

        #expect(viewModel.highlightPreviewSegmentsByPath[item.pathKey] == nil)
        #expect(viewModel.highlightTierByPath[item.pathKey] == nil)
        #expect(viewModel.excludedHighlightSegmentsByPath[item.pathKey] == nil)
    }
}

private final class NonCooperativePreviewTelemetryStub: @unchecked Sendable, TelemetryExtractionService {
    func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        // Intentionally ignore cancellation to simulate work that may finish after cancel().
        try? await Task.sleep(nanoseconds: 100_000_000)

        let segment = PlannedSegment(
            startSecond: 1,
            endSecond: 3,
            durationSeconds: 3,
            totalScore: 1.0,
            averageScore: 0.33,
            peakScore: 0.5
        )

        return TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: 1,
            highlightSegmentLines: [],
            highlightSegments: [segment],
            overlaySamplesByDecisecond: [:]
        )
    }

    func quickScan(from inputURL: URL) async throws -> QuickTelemetryStats {
        QuickTelemetryStats(
            maxSpeedMPH: 0,
            maxRPM: 0,
            maxCombinedG: 0,
            peakCombinedGSecond: nil,
            wotSeconds: 0,
            durationSeconds: 1,
            fileSizeBytes: 1
        )
    }
}
