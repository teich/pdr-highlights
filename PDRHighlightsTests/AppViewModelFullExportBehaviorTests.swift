import Foundation
import Testing
@testable import PDRHighlights

@MainActor
@Suite("AppViewModel Full Export Behavior")
struct AppViewModelFullExportBehaviorTests {
    @Test("Full export continues after per-file failure and reports totals")
    func fullExportReportsMixedSuccessAndFailure() async throws {
        let telemetry = FullExportTelemetryExtractorStub()
        let export = FullExportServiceStub(outcomes: [.success, .failure(MockExportError.failed)])
        let viewModel = AppViewModel(telemetryExtractor: telemetry, exportService: export)

        let outputFolder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: outputFolder) }

        await viewModel.runFullExports(
            inputs: [
                URL(fileURLWithPath: "/tmp/input-a.mp4"),
                URL(fileURLWithPath: "/tmp/input-b.mp4"),
            ],
            outputTarget: .folder(outputFolder)
        )

        #expect(export.exportFullVideoWithOverlayCallCount == 2)
        #expect(telemetry.extractCallCount == 2)
        #expect(viewModel.statusMessage == "Done: 1 exported, 1 failed")
        #expect(viewModel.progress == 1)
        #expect(viewModel.completionSummary?.title == "Export Complete")
    }

    @Test("Full export cancellation after partial success reports canceled summary")
    func fullExportCancellationAfterSuccess() async throws {
        let telemetry = FullExportTelemetryExtractorStub()
        let export = FullExportServiceStub(outcomes: [.success, .cancellation])
        let viewModel = AppViewModel(telemetryExtractor: telemetry, exportService: export)

        let outputFolder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: outputFolder) }

        await viewModel.runFullExports(
            inputs: [
                URL(fileURLWithPath: "/tmp/input-a.mp4"),
                URL(fileURLWithPath: "/tmp/input-b.mp4"),
            ],
            outputTarget: .folder(outputFolder)
        )

        #expect(export.exportFullVideoWithOverlayCallCount == 2)
        #expect(viewModel.statusMessage == "Export canceled after 1 file(s)")
        #expect(viewModel.completionSummary?.title == "Export Canceled")
    }

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let path = base.appendingPathComponent("PDRHighlightsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
}

private enum MockExportError: Error {
    case failed
}

private final class FullExportTelemetryExtractorStub: @unchecked Sendable, TelemetryExtractionService {
    var extractCallCount = 0

    func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        extractCallCount += 1
        return TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: 1,
            highlightSegmentLines: [],
            highlightSegments: [],
            overlaySamplesByDecisecond: [
                0: OverlayTelemetrySample(speedMps: 0, throttle: 0, brake: 0, rpm: 0, gear: 0, latG: 0, lonG: 0, steeringDeg: 0),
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

private final class FullExportServiceStub: @unchecked Sendable, ExportServicing {
    enum Outcome {
        case success
        case failure(Error)
        case cancellation
    }

    private let outcomes: [Outcome]
    private var nextOutcomeIndex = 0

    var exportFullVideoWithOverlayCallCount = 0

    init(outcomes: [Outcome]) {
        self.outcomes = outcomes
    }

    func exportFullVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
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
        onProgress(0.5)

        let outcome = nextOutcomeIndex < outcomes.count ? outcomes[nextOutcomeIndex] : .success
        nextOutcomeIndex += 1
        switch outcome {
        case .success:
            onProgress(1)
        case let .failure(error):
            throw error
        case .cancellation:
            throw CancellationError()
        }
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
            let output = folder.appendingPathComponent(input.deletingPathExtension().lastPathComponent + ".out.mp4")
            usedOutputPaths.insert(output.standardizedFileURL.path)
            return output
        }
    }

    func buildHighlightsReelOutputURL(from outputTarget: OutputTarget) throws -> URL {
        switch outputTarget {
        case let .singleFile(url):
            return url
        case let .folder(folder):
            return folder.appendingPathComponent("reel.mp4")
        }
    }

    func defaultHighlightsReelOutputName(for inputs: [URL]) -> String {
        "highlights.reel.mp4"
    }
}
