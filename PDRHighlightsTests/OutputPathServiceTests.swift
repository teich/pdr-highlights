import Foundation
import Testing
@testable import PDRHighlights

@Suite("OutputPathService")
struct OutputPathServiceTests {
    @Test("Uses preferred output name when available")
    func usesPreferredNameWhenAvailable() throws {
        let service = OutputPathService()
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let inputURL = tempDirectory.appendingPathComponent("session.mp4")
        var usedPaths: Set<String> = []

        let outputURL = service.uniqueOutputURL(
            for: inputURL,
            mode: .full,
            in: tempDirectory,
            usedOutputPaths: &usedPaths
        )

        #expect(outputURL.lastPathComponent == "session.full.overlay.mp4")
        #expect(usedPaths.contains(outputURL.standardizedFileURL.path))
    }

    @Test("Skips used and existing paths and finds the next unique suffix")
    func skipsUsedAndExistingPaths() throws {
        let service = OutputPathService()
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let inputURL = tempDirectory.appendingPathComponent("session.mp4")
        let preferred = tempDirectory.appendingPathComponent("session.full.overlay.mp4")
        let takenOnDisk = tempDirectory.appendingPathComponent("session.full.overlay-2.mp4")
        FileManager.default.createFile(atPath: takenOnDisk.path, contents: Data())

        var usedPaths: Set<String> = [preferred.standardizedFileURL.path]

        let outputURL = service.uniqueOutputURL(
            for: inputURL,
            mode: .full,
            in: tempDirectory,
            usedOutputPaths: &usedPaths
        )

        #expect(outputURL.lastPathComponent == "session.full.overlay-3.mp4")
        #expect(usedPaths.contains(outputURL.standardizedFileURL.path))
    }

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let path = base.appendingPathComponent("PDRHighlightsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
}
