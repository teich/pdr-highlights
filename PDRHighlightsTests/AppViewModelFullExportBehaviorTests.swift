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

    @Test("Full export cancellation before first success reports canceled without completion")
    func fullExportCancellationBeforeAnySuccess() async throws {
        let telemetry = FullExportTelemetryExtractorStub()
        let export = FullExportServiceStub(outcomes: [.cancellation, .success])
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

        #expect(export.exportFullVideoWithOverlayCallCount == 1)
        #expect(telemetry.extractCallCount == 1)
        #expect(viewModel.statusMessage == "Export canceled")
        #expect(viewModel.completionSummary == nil)
    }

    @Test("Highlights reel cancellation returns canceled result")
    func highlightsReelCancellationReturnsCanceledResult() async throws {
        let workflow = AppExportWorkflow(
            telemetrySessionProvider: WorkflowTelemetryProviderStub(),
            exportService: HighlightsReelCancelExportServiceStub()
        )
        let hookState = WorkflowHookState()
        let hooks = ExportWorkflowHooks(
            setStatusMessage: { hookState.statusMessage = $0 },
            setProgress: { hookState.progress = $0 },
            setActiveFileName: { hookState.activeFileName = $0 },
            setHighlightPreview: { lines, text in
                hookState.previewLines = lines
                hookState.previewText = text
            }
        )

        let outputFolder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: outputFolder) }

        let result = await workflow.runHighlightsReelExport(
            inputs: [URL(fileURLWithPath: "/tmp/input-a.mp4")],
            outputTarget: .folder(outputFolder),
            selectedHighlightFilterMode: .onlyBest,
            overlayTimeOffsetMilliseconds: 650,
            isOverlayTimingDebugHUDEnabled: false,
            includedSegments: { _, segments in segments },
            hooks: hooks
        )

        #expect(result.statusMessage == "Highlights reel export canceled")
        #expect(result.completion == nil)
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

private final class WorkflowTelemetryProviderStub: @unchecked Sendable, TelemetrySessionProviding {
    func extractTelemetry(from input: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        session(for: input)
    }

    func extractTelemetryForFilterWithTiering(
        from input: URL,
        filterMode: HighlightFilterMode
    ) async throws -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier]) {
        let session = session(for: input)
        let tiers = Dictionary(uniqueKeysWithValues: session.highlightSegments.map { ($0.key, HighlightTier.best) })
        return (session: session, tierBySegmentKey: tiers)
    }

    func mergeMaybeInterestingSession(
        maybeSession: TelemetrySession,
        bestSession: TelemetrySession
    ) -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier]) {
        let tiers = Dictionary(uniqueKeysWithValues: bestSession.highlightSegments.map { ($0.key, HighlightTier.best) })
        return (session: bestSession, tierBySegmentKey: tiers)
    }

    func renderPreviewLines(for segments: [PlannedSegment]) -> [String] {
        ["segments=\(segments.count)"]
    }

    private func session(for input: URL) -> TelemetrySession {
        let segment = PlannedSegment(
            startSecond: 1,
            endSecond: 2,
            durationSeconds: 2,
            totalScore: 1,
            averageScore: 0.5,
            peakScore: 1
        )
        return TelemetrySession(
            inputURL: input,
            fileSizeBytes: 1,
            highlightSegmentLines: [],
            highlightSegments: [segment],
            overlaySamplesByDecisecond: [:]
        )
    }
}

private final class HighlightsReelCancelExportServiceStub: @unchecked Sendable, ExportServicing {
    func exportFullVideo(inputURL: URL, outputURL: URL, onProgress: @escaping (Double) -> Void) async throws {
        onProgress(1)
    }

    func exportFullVideoWithOverlay(
        inputURL: URL,
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        onProgress(1)
    }

    func exportHighlightsReel(
        inputs: [HighlightsReelInput],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        onProgress(0.5)
        throw CancellationError()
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

@MainActor
private final class WorkflowHookState {
    var statusMessage = ""
    var progress: Double = 0
    var activeFileName: String?
    var previewLines: [String] = []
    var previewText = ""
}
