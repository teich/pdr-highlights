import Foundation
import Testing
@testable import PDRHighlights

@MainActor
@Suite("Full Export Overlay")
struct FullExportOverlayTests {
    @Test("Full export requests telemetry extraction needed for overlay rendering")
    func fullExportRequestsTelemetry() async throws {
        let telemetrySpy = TelemetryExtractorSpy()
        let exportSpy = ExportServiceSpy()
        let viewModel = AppViewModel(telemetryExtractor: telemetrySpy, exportService: exportSpy)

        let input = URL(fileURLWithPath: "/tmp/full-export-input.mp4")
        let output = URL(fileURLWithPath: "/tmp/full-export-output.mp4")

        await viewModel.runFullExports(inputs: [input], outputTarget: .singleFile(output))

        #expect(exportSpy.exportFullVideoWithOverlayCallCount == 1)
        #expect(telemetrySpy.extractCallCount == 1)
    }
}

private final class TelemetryExtractorSpy: @unchecked Sendable, TelemetryExtractionService {
    var extractCallCount = 0

    func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        extractCallCount += 1
        return TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: 1,
            highlightSegmentLines: [],
            highlightSegments: [],
            overlaySamplesByDecisecond: [
                0: OverlayTelemetrySample(speedMps: 0, throttle: 0, brake: 0, rpm: 0, gear: 0, latG: 0, lonG: 0, steeringDeg: 0)
            ]
        )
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
}

private final class ExportServiceSpy: @unchecked Sendable, ExportServicing {
    var exportFullVideoCallCount = 0
    var exportFullVideoWithOverlayCallCount = 0

    func exportFullVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        exportFullVideoCallCount += 1
        onProgress(1)
    }

    func exportFullVideoWithOverlay(
        inputURL: URL,
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        exportFullVideoWithOverlayCallCount += 1
        onProgress(1)
    }

    func exportHighlightsReel(
        inputs: [HighlightsReelInput],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        onProgress(1)
    }

    func buildOutputURL(
        for input: URL,
        mode: ProcessingMode,
        outputTarget: OutputTarget,
        isSingleInput: Bool,
        usedOutputPaths: inout Set<String>
    ) throws -> URL {
        switch outputTarget {
        case let .singleFile(url):
            return url
        case let .folder(folder):
            return folder.appendingPathComponent("out.mp4")
        }
    }

    func buildHighlightsReelOutputURL(from outputTarget: OutputTarget) throws -> URL {
        switch outputTarget {
        case let .singleFile(url):
            return url
        case let .folder(folder):
            return folder.appendingPathComponent("highlights.mp4")
        }
    }

    func defaultHighlightsReelOutputName(for inputs: [URL]) -> String {
        "highlights.reel.mp4"
    }
}
