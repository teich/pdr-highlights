import Foundation
import Testing
@testable import PDRHighlights

@MainActor
@Suite("Telemetry Session Provider Cache")
struct TelemetrySessionProviderCacheTests {
    @Test("OnlyBest extraction is reused across repeated requests")
    func onlyBestExtractionReusesCachedSession() async throws {
        let extractor = TelemetrySessionProviderCacheTelemetryStub()
        let provider = TelemetrySessionProvider(telemetryExtractor: extractor)
        let input = URL(fileURLWithPath: "/tmp/cache-only-best.mp4")

        _ = try await provider.extractTelemetryForFilterWithTiering(from: input, filterMode: .onlyBest)
        _ = try await provider.extractTelemetry(from: input, filterMode: .onlyBest)

        let counts = await extractor.snapshotCounts()
        #expect(counts.single == 1)
        #expect(counts.pair == 0)
    }

    @Test("MaybeInteresting paired extraction is reused and also seeds OnlyBest cache")
    func maybeInterestingExtractionSeedsBestCache() async throws {
        let extractor = TelemetrySessionProviderCacheTelemetryStub()
        let provider = TelemetrySessionProvider(telemetryExtractor: extractor)
        let input = URL(fileURLWithPath: "/tmp/cache-maybe-interesting.mp4")

        let first = try await provider.extractTelemetryForFilterWithTiering(from: input, filterMode: .maybeInteresting)
        let second = try await provider.extractTelemetryForFilterWithTiering(from: input, filterMode: .maybeInteresting)
        _ = try await provider.extractTelemetry(from: input, filterMode: .onlyBest)

        let counts = await extractor.snapshotCounts()
        #expect(first.session.highlightSegments.count == 2)
        #expect(second.session.highlightSegments.count == 2)
        #expect(counts.pair == 1)
        #expect(counts.single == 0)
    }
}

private final class TelemetrySessionProviderCacheTelemetryStub: @unchecked Sendable, TelemetryExtractionService {
    private let counts = CounterState()

    func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        await counts.recordSingleExtraction()
        return session(inputURL: inputURL, segments: [bestSegment(score: 2.0)])
    }

    func extractMaybeAndBest(from inputURL: URL) async throws -> (maybe: TelemetrySession, best: TelemetrySession) {
        await counts.recordPairExtraction()

        let maybeSession = session(
            inputURL: inputURL,
            segments: [maybeSegment(score: 1.0)]
        )
        let bestSession = session(
            inputURL: inputURL,
            segments: [bestSegment(score: 2.0)]
        )
        return (maybe: maybeSession, best: bestSession)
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

    func snapshotCounts() async -> (single: Int, pair: Int) {
        await counts.snapshot()
    }

    private func session(inputURL: URL, segments: [PlannedSegment]) -> TelemetrySession {
        TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: 1,
            highlightSegmentLines: [],
            highlightSegments: segments,
            overlaySamplesByDecisecond: [
                0: OverlayTelemetrySample(
                    speedMps: 0,
                    throttle: 0,
                    brake: 0,
                    rpm: 0,
                    gear: 0,
                    latG: 0,
                    lonG: 0,
                    steeringDeg: 0
                )
            ]
        )
    }

    private func maybeSegment(score: Double) -> PlannedSegment {
        PlannedSegment(
            startSecond: 1,
            endSecond: 2,
            durationSeconds: 2,
            totalScore: score,
            averageScore: score / 2,
            peakScore: score
        )
    }

    private func bestSegment(score: Double) -> PlannedSegment {
        PlannedSegment(
            startSecond: 4,
            endSecond: 6,
            durationSeconds: 3,
            totalScore: score,
            averageScore: score / 3,
            peakScore: score
        )
    }
}

private actor CounterState {
    private var singleExtractCount = 0
    private var pairExtractCount = 0

    func recordSingleExtraction() {
        singleExtractCount += 1
    }

    func recordPairExtraction() {
        pairExtractCount += 1
    }

    func snapshot() -> (single: Int, pair: Int) {
        (singleExtractCount, pairExtractCount)
    }
}
