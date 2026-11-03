import Foundation
import PDRCore
@testable import PDRHighlights

enum TestFixtures {
    static func segment(_ start: Int, _ end: Int, tier: HighlightTier = .best) -> PlannedSegment {
        PlannedSegment(
            startSecond: start,
            endSecond: end,
            durationSeconds: end - start + 1,
            totalScore: 1,
            averageScore: 1,
            peakScore: 1,
            tier: tier
        )
    }

    static func analysis(
        for url: URL,
        best: [PlannedSegment] = [segment(1, 3)],
        maybe: [PlannedSegment]? = nil,
        maxSpeedMPH: Double = 100
    ) -> FileAnalysis {
        FileAnalysis(
            url: url,
            fileSizeBytes: 1_000,
            durationSeconds: 60,
            stats: TelemetryStats(
                maxSpeedMPH: maxSpeedMPH,
                maxRPM: 7_000,
                maxCombinedG: 1.2,
                peakCombinedGSecond: 3,
                wotSeconds: 1
            ),
            overlaySamplesByDecisecond: [0: OverlayTelemetrySample(
                speedMps: 10, throttle: 1, brake: 0, rpm: 5_000, gear: 3, latG: 0.5, lonG: 0.1, steeringDeg: 0
            )],
            bestSegments: best,
            maybeInterestingSegments: maybe ?? best
        )
    }

    static func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDRHighlightsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Scripted analyzer. Each call pops the next step (or reuses the last one); steps can delay and
/// deliberately ignore cancellation to simulate work that finishes after `cancel()`.
actor StubAnalyzer: TelemetryAnalyzing {
    enum Step {
        case succeed(delay: Duration = .zero, maxSpeedMPH: Double = 100)
        case fail(TelemetryAnalysisError)
    }

    private var steps: [Step]
    private(set) var callCount = 0

    init(steps: [Step] = [.succeed()]) {
        self.steps = steps
    }

    func analyze(_ inputURL: URL) async throws -> FileAnalysis {
        callCount += 1
        let step = steps.count > 1 ? steps.removeFirst() : steps[0]
        switch step {
        case let .succeed(delay, maxSpeedMPH):
            if delay > .zero {
                // Intentionally non-cooperative: ignore cancellation.
                try? await Task.sleep(for: delay)
            }
            return TestFixtures.analysis(for: inputURL, maxSpeedMPH: maxSpeedMPH)
        case let .fail(error):
            throw error
        }
    }
}

/// Records export calls; outcomes are consumed in order (the last one repeats).
actor StubExporter: ExportServicing {
    enum Outcome {
        case success
        case failure
        case cancellation
    }

    struct StubError: LocalizedError {
        var errorDescription: String? { "stub failure" }
    }

    private var outcomes: [Outcome]
    private let progressBurst: Int
    private(set) var fullExportCount = 0
    private(set) var reelExportCount = 0
    private(set) var lastOverlaySamples: [Int: OverlayTelemetrySample]?
    private(set) var lastReelInputs: [HighlightsReelInput] = []

    init(outcomes: [Outcome] = [.success], progressBurst: Int = 1) {
        self.outcomes = outcomes
        self.progressBurst = progressBurst
    }

    func exportFullVideoWithOverlay(
        inputURL: URL,
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        fullExportCount += 1
        lastOverlaySamples = overlaySamplesByDecisecond
        try await perform(onProgress: onProgress)
    }

    func exportHighlightsReel(
        inputs: [HighlightsReelInput],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        reelExportCount += 1
        lastReelInputs = inputs
        try await perform(onProgress: onProgress)
    }

    private func perform(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let outcome = outcomes.count > 1 ? outcomes.removeFirst() : outcomes[0]
        // Report from a background thread, like the real exporter does.
        let burst = progressBurst
        await Task.detached {
            for step in 1...burst {
                onProgress(Double(step) / Double(burst))
            }
        }.value
        switch outcome {
        case .success:
            return
        case .failure:
            throw StubError()
        case .cancellation:
            throw CancellationError()
        }
    }
}

@MainActor
func waitUntil(timeout: Duration = .seconds(2), _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(10))
    }
}
