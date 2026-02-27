import Foundation
import Testing
@testable import PDRHighlights

@Suite("MP4DiscoveryService")
struct MP4DiscoveryServiceTests {
    @Test("Discovers MP4 files recursively and skips hidden files")
    func discoversMP4RecursivelySkippingHidden() throws {
        let service = MP4DiscoveryService()
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let visibleRoot = tempDirectory.appendingPathComponent("visible.MP4")
        let nestedDirectory = tempDirectory.appendingPathComponent("nested", isDirectory: true)
        let nestedVisible = nestedDirectory.appendingPathComponent("clip.mp4")
        let hiddenDirectory = tempDirectory.appendingPathComponent(".hidden", isDirectory: true)
        let hiddenNested = hiddenDirectory.appendingPathComponent("secret.mp4")
        let hiddenRoot = tempDirectory.appendingPathComponent(".hidden.mp4")

        try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hiddenDirectory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: visibleRoot.path, contents: Data())
        FileManager.default.createFile(atPath: nestedVisible.path, contents: Data())
        FileManager.default.createFile(atPath: hiddenNested.path, contents: Data())
        FileManager.default.createFile(atPath: hiddenRoot.path, contents: Data())
        FileManager.default.createFile(atPath: tempDirectory.appendingPathComponent("readme.txt").path, contents: Data())

        let discovered = service.discoverMP4Files(in: tempDirectory)
        let discoveredPaths = Set(discovered.map { $0.standardizedFileURL.path })

        #expect(discoveredPaths.contains(visibleRoot.standardizedFileURL.path))
        #expect(discoveredPaths.contains(nestedVisible.standardizedFileURL.path))
        #expect(!discoveredPaths.contains(hiddenNested.standardizedFileURL.path))
        #expect(!discoveredPaths.contains(hiddenRoot.standardizedFileURL.path))
    }

    @Test("Dedupes by standardized path and preserves first occurrence order")
    func dedupesByStandardizedPathPreservingOrder() throws {
        let service = MP4DiscoveryService()
        let tempDirectory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let first = tempDirectory.appendingPathComponent("lap.mp4")
        let duplicate = tempDirectory.appendingPathComponent("./lap.mp4")
        let second = tempDirectory.appendingPathComponent("other.mp4")

        let deduped = service.dedupeByPath([first, duplicate, second, first])

        #expect(deduped.count == 2)
        #expect(deduped[0].standardizedFileURL.path == first.standardizedFileURL.path)
        #expect(deduped[1].standardizedFileURL.path == second.standardizedFileURL.path)
    }

    private func makeTempDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
        let path = base.appendingPathComponent("PDRHighlightsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
}
