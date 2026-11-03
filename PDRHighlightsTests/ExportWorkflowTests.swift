import Foundation
import PDRCore
import Testing
@testable import PDRHighlights

@MainActor
@Suite("Export Workflow")
struct ExportWorkflowTests {
    private let options = HighlightsOverlayOptions(timeOffsetSeconds: 0.65, debugHUDEnabled: false)
    private let inputs = [URL(fileURLWithPath: "/tmp/input-a.mp4"), URL(fileURLWithPath: "/tmp/input-b.mp4")]

    @Test("Full export continues after a per-file failure and reports totals")
    func fullExportReportsMixedSuccessAndFailure() async throws {
        let exporter = StubExporter(outcomes: [.success, .failure])
        let folder = try TestFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let result = await ExportWorkflow(exporter: exporter).runFullExports(
            inputs: inputs,
            outputTarget: .folder(folder),
            overlayOptions: options,
            analysis: { TestFixtures.analysis(for: $0) },
            onUpdate: { _ in }
        )

        #expect(await exporter.fullExportCount == 2)
        #expect(result.statusMessage == "Done: 1 exported, 1 failed")
        #expect(result.progress == 1)
        #expect(result.completion?.title == "Export Complete")
    }

    @Test("Full export passes the analyzed overlay samples to the exporter")
    func fullExportUsesAnalysisOverlaySamples() async throws {
        let exporter = StubExporter()
        let folder = try TestFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let expected = TestFixtures.analysis(for: inputs[0]).overlaySamplesByDecisecond

        _ = await ExportWorkflow(exporter: exporter).runFullExports(
            inputs: [inputs[0]],
            outputTarget: .folder(folder),
            overlayOptions: options,
            analysis: { TestFixtures.analysis(for: $0) },
            onUpdate: { _ in }
        )

        #expect(await exporter.lastOverlaySamples == expected)
    }

    @Test("Full export cancellation after partial success reports a canceled summary")
    func fullExportCancellationAfterSuccess() async throws {
        let exporter = StubExporter(outcomes: [.success, .cancellation])
        let folder = try TestFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let result = await ExportWorkflow(exporter: exporter).runFullExports(
            inputs: inputs,
            outputTarget: .folder(folder),
            overlayOptions: options,
            analysis: { TestFixtures.analysis(for: $0) },
            onUpdate: { _ in }
        )

        #expect(result.statusMessage == "Export canceled after 1 file(s)")
        #expect(result.completion?.title == "Export Canceled")
    }

    @Test("Full export cancellation before any success reports canceled without completion")
    func fullExportCancellationBeforeAnySuccess() async throws {
        let exporter = StubExporter(outcomes: [.cancellation, .success])
        let folder = try TestFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let result = await ExportWorkflow(exporter: exporter).runFullExports(
            inputs: inputs,
            outputTarget: .folder(folder),
            overlayOptions: options,
            analysis: { TestFixtures.analysis(for: $0) },
            onUpdate: { _ in }
        )

        #expect(await exporter.fullExportCount == 1)
        #expect(result.statusMessage == "Export canceled")
        #expect(result.completion == nil)
    }

    @Test("Highlights reel skips excluded segments and files that fail analysis")
    func highlightsReelUsesIncludedSegments() async throws {
        let exporter = StubExporter()
        let keep = TestFixtures.segment(1, 3)
        let drop = TestFixtures.segment(10, 12)

        let result = await ExportWorkflow(exporter: exporter).runHighlightsReelExport(
            inputs: inputs,
            outputTarget: .singleFile(URL(fileURLWithPath: "/tmp/reel.mp4")),
            filterMode: .onlyBest,
            overlayOptions: options,
            analysis: { url in
                guard url == inputs[0] else { throw TelemetryAnalysisError.telemetryMissing("none") }
                return TestFixtures.analysis(for: url, best: [keep, drop])
            },
            includedSegments: { _, segments in segments.filter { $0.key != drop.key } },
            onUpdate: { _ in }
        )

        let reelInputs = await exporter.lastReelInputs
        #expect(result.completion?.title == "Highlights Reel Ready")
        #expect(reelInputs.map(\.inputURL) == [inputs[0]])
        #expect(reelInputs.first?.highlightSegments == [keep])
    }

    @Test("Highlights reel cancellation returns a canceled result")
    func highlightsReelCancellation() async throws {
        let exporter = StubExporter(outcomes: [.cancellation])

        let result = await ExportWorkflow(exporter: exporter).runHighlightsReelExport(
            inputs: [inputs[0]],
            outputTarget: .singleFile(URL(fileURLWithPath: "/tmp/reel.mp4")),
            filterMode: .onlyBest,
            overlayOptions: options,
            analysis: { TestFixtures.analysis(for: $0) },
            includedSegments: { _, segments in segments },
            onUpdate: { _ in }
        )

        #expect(result.statusMessage == "Highlights reel export canceled")
        #expect(result.completion == nil)
    }

    // Regression: progress callbacks used to spawn unordered tasks, so a late "Exporting … 100%"
    // could overwrite the final "Done" status after the export returned.
    @Test("No progress update is delivered after the workflow returns")
    func progressIsDrainedBeforeReturn() async throws {
        let exporter = StubExporter(progressBurst: 500)
        var updates: [ExportWorkflow.Update] = []

        _ = await ExportWorkflow(exporter: exporter).runHighlightsReelExport(
            inputs: [inputs[0]],
            outputTarget: .singleFile(URL(fileURLWithPath: "/tmp/reel.mp4")),
            filterMode: .onlyBest,
            overlayOptions: options,
            analysis: { TestFixtures.analysis(for: $0) },
            includedSegments: { _, segments in segments },
            onUpdate: { updates.append($0) }
        )
        let countAtReturn = updates.count
        try await Task.sleep(for: .milliseconds(100))

        #expect(updates.count == countAtReturn)
        #expect(updates.last == .status("Exporting highlights reel 100%"))
    }
}
