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

    @Test("buildHighlightsReelOutputURL removes existing file before export")
    func buildHighlightsReelOutputURLRemovesExistingFile() throws {
        let service = ExportService(outputPathService: OutputPathService())
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let output = folder.appendingPathComponent("reel.mp4")
        FileManager.default.createFile(atPath: output.path, contents: Data([1, 2, 3]))
        #expect(FileManager.default.fileExists(atPath: output.path))

        _ = try service.buildHighlightsReelOutputURL(from: .singleFile(output))
        #expect(!FileManager.default.fileExists(atPath: output.path))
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

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let path = base.appendingPathComponent("PDRHighlightsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
}
