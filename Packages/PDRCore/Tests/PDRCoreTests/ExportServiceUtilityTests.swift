import Foundation
import Testing
@testable import PDRCore

@Suite("Export Service Utilities")
struct ExportServiceUtilityTests {
    @Test("Highlights reel naming never reuses an existing file")
    func highlightsReelURLSkipsExistingFile() throws {
        let service = OutputPathService()
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = URL(fileURLWithPath: "/tmp/lap.mp4")
        let existing = folder.appendingPathComponent("lap.highlights.mp4")
        FileManager.default.createFile(atPath: existing.path, contents: Data([1, 2, 3]))

        let url = service.uniqueHighlightsReelURL(for: [input], in: folder)

        #expect(url.lastPathComponent == "lap.highlights-2.mp4")
        #expect(try Data(contentsOf: existing) == Data([1, 2, 3]))
    }

    @Test("finalizeExportedFile replaces existing destination and removes temp file")
    func finalizeExportedFileReplacesExistingDestination() throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let output = folder.appendingPathComponent("output.mp4")
        let temp = folder.appendingPathComponent("output.tmp.mp4")
        FileManager.default.createFile(atPath: output.path, contents: Data([1, 1, 1]))
        FileManager.default.createFile(atPath: temp.path, contents: Data([2, 2, 2]))

        try ExportService().finalizeExportedFile(tempURL: temp, finalURL: output)

        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        let data = try Data(contentsOf: output)
        #expect(data == Data([2, 2, 2]))
    }

    @Test("finalizeExportedFile moves temp file when destination does not exist")
    func finalizeExportedFileMovesWhenDestinationMissing() throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let output = folder.appendingPathComponent("output.mp4")
        let temp = folder.appendingPathComponent("output.tmp.mp4")
        FileManager.default.createFile(atPath: temp.path, contents: Data([9, 9, 9]))

        try ExportService().finalizeExportedFile(tempURL: temp, finalURL: output)

        #expect(FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        let data = try Data(contentsOf: output)
        #expect(data == Data([9, 9, 9]))
    }

    @Test("default highlights reel name uses single-input stem")
    func defaultHighlightsNameSingleInput() {
        let service = OutputPathService()
        let name = service.highlightsReelOutputName(for: [URL(fileURLWithPath: "/tmp/lap.mp4")])
        #expect(name == "lap.highlights.mp4")
    }

    @Test("default highlights reel name uses generic value for multiple inputs")
    func defaultHighlightsNameMultipleInputs() {
        let service = OutputPathService()
        let name = service.highlightsReelOutputName(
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
