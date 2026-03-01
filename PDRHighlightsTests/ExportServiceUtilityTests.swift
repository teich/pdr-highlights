import Foundation
import Testing
@testable import PDRHighlights

@Suite("Export Service Utilities")
struct ExportServiceUtilityTests {
    @Test("buildOutputURL records explicit single-file paths for multi-input exports")
    func buildOutputURLRecordsSingleFilePathForBatch() throws {
        let service = ExportService(outputPathService: OutputPathService())
        let input = URL(fileURLWithPath: "/tmp/clip.mp4")
        let output = URL(fileURLWithPath: "/tmp/out.mp4")
        var used: Set<String> = []

        let built = try service.buildOutputURL(
            for: input,
            mode: .full,
            outputTarget: .singleFile(output),
            isSingleInput: false,
            usedOutputPaths: &used
        )

        #expect(built == output)
        #expect(used.contains(output.standardizedFileURL.path))
    }

    @Test("buildOutputURL in folder mode delegates to unique output naming")
    func buildOutputURLUsesUniqueFolderName() throws {
        let service = ExportService(outputPathService: OutputPathService())
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let input = folder.appendingPathComponent("session.mp4")
        let existing = folder.appendingPathComponent("session.full.overlay.mp4")
        FileManager.default.createFile(atPath: existing.path, contents: Data())

        var used: Set<String> = []
        let built = try service.buildOutputURL(
            for: input,
            mode: .full,
            outputTarget: .folder(folder),
            isSingleInput: false,
            usedOutputPaths: &used
        )

        #expect(built.lastPathComponent == "session.full.overlay-2.mp4")
        #expect(used.contains(built.standardizedFileURL.path))
    }

    @Test("buildHighlightsReelOutputURL rejects folder targets")
    func buildHighlightsReelOutputURLRejectsFolderTarget() {
        let service = ExportService(outputPathService: OutputPathService())
        let folder = URL(fileURLWithPath: "/tmp")

        do {
            _ = try service.buildHighlightsReelOutputURL(from: .folder(folder))
            Issue.record("Expected unsupported output type error")
        } catch let error as ExportError {
            guard case .unsupportedOutputType = error else {
                Issue.record("Expected .unsupportedOutputType, got \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("buildHighlightsReelOutputURL preserves existing file until export succeeds")
    func buildHighlightsReelOutputURLPreservesExistingFile() throws {
        let service = ExportService(outputPathService: OutputPathService())
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let output = folder.appendingPathComponent("reel.mp4")
        let existingData = Data([1, 2, 3])
        FileManager.default.createFile(atPath: output.path, contents: existingData)
        #expect(FileManager.default.fileExists(atPath: output.path))

        _ = try service.buildHighlightsReelOutputURL(from: .singleFile(output))
        #expect(FileManager.default.fileExists(atPath: output.path))
        let currentData = try Data(contentsOf: output)
        #expect(currentData == existingData)
    }

    @Test("finalizeExportedFile replaces existing destination and removes temp file")
    func finalizeExportedFileReplacesExistingDestination() throws {
        let service = ExportService(outputPathService: OutputPathService())
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let output = folder.appendingPathComponent("output.mp4")
        let temp = folder.appendingPathComponent("output.tmp.mp4")
        FileManager.default.createFile(atPath: output.path, contents: Data([1, 1, 1]))
        FileManager.default.createFile(atPath: temp.path, contents: Data([2, 2, 2]))

        try service.finalizeExportedFile(tempURL: temp, finalURL: output)

        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        let data = try Data(contentsOf: output)
        #expect(data == Data([2, 2, 2]))
    }

    @Test("finalizeExportedFile moves temp file when destination does not exist")
    func finalizeExportedFileMovesWhenDestinationMissing() throws {
        let service = ExportService(outputPathService: OutputPathService())
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let output = folder.appendingPathComponent("output.mp4")
        let temp = folder.appendingPathComponent("output.tmp.mp4")
        FileManager.default.createFile(atPath: temp.path, contents: Data([9, 9, 9]))

        try service.finalizeExportedFile(tempURL: temp, finalURL: output)

        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        let data = try Data(contentsOf: output)
        #expect(data == Data([9, 9, 9]))
    }

    @Test("default highlights reel name uses single-input stem")
    func defaultHighlightsNameSingleInput() {
        let service = ExportService(outputPathService: OutputPathService())
        let name = service.defaultHighlightsReelOutputName(for: [URL(fileURLWithPath: "/tmp/lap.mp4")])
        #expect(name == "lap.highlights.mp4")
    }

    @Test("default highlights reel name uses generic value for multiple inputs")
    func defaultHighlightsNameMultipleInputs() {
        let service = ExportService(outputPathService: OutputPathService())
        let name = service.defaultHighlightsReelOutputName(
            for: [
                URL(fileURLWithPath: "/tmp/lap1.mp4"),
                URL(fileURLWithPath: "/tmp/lap2.mp4"),
            ]
        )
        #expect(name == "highlights.reel.mp4")
    }

    @Test("render in-flight limit never exceeds worker count")
    func renderInFlightLimitCapsAtWorkerCount() {
        let limit = ExportService.renderInFlightLimit(workerCount: 8, queueDepth: 16)
        #expect(limit == 8)
    }

    @Test("render in-flight limit respects queue depth cap")
    func renderInFlightLimitRespectsQueueDepth() {
        let limit = ExportService.renderInFlightLimit(workerCount: 8, queueDepth: 3)
        #expect(limit == 3)
    }

    @Test("render in-flight limit normalizes invalid values")
    func renderInFlightLimitNormalizesInvalidValues() {
        let limit = ExportService.renderInFlightLimit(workerCount: 0, queueDepth: 0)
        #expect(limit == 1)
    }

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let path = base.appendingPathComponent("PDRHighlightsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
}
