import Foundation
import PDRCore
import Testing
@testable import PDRHighlights

@MainActor
@Suite("AppViewModel")
struct AppViewModelTests {
    private let urlA = URL(fileURLWithPath: "/tmp/a.mp4")
    private let urlB = URL(fileURLWithPath: "/tmp/b.mp4")

    @Test("Dropped files are analyzed once and included by default")
    func droppedFilesAreAnalyzed() async {
        let analyzer = StubAnalyzer()
        let viewModel = AppViewModel(analyzer: analyzer)

        viewModel.addDroppedURLs([urlB, urlA, urlA])
        await waitUntil { viewModel.readyFiles.count == 2 }

        #expect(viewModel.files.map(\.fileName) == ["a.mp4", "b.mp4"])
        #expect(viewModel.includedFileCount == 2)
        #expect(await analyzer.callCount == 2)
        #expect(viewModel.statusMessage.hasSuffix("ready"))
    }

    @Test("Changing the highlight filter does not re-analyze")
    func filterChangeReusesAnalysis() async {
        let analyzer = StubAnalyzer()
        let viewModel = AppViewModel(analyzer: analyzer)
        viewModel.addDroppedURLs([urlA])
        await waitUntil { viewModel.readyFiles.count == 1 }

        viewModel.highlightFilterMode = .maybeInteresting
        viewModel.highlightFilterMode = .onlyBest

        #expect(await analyzer.callCount == 1)
    }

    // Regression: a cancelled analysis that finished late used to overwrite the newer run's result.
    @Test("A superseded analysis never overwrites the re-analysis result")
    func staleAnalysisIsIgnored() async {
        let analyzer = StubAnalyzer(steps: [
            .succeed(delay: .milliseconds(300), maxSpeedMPH: 1),
            .succeed(maxSpeedMPH: 2),
        ])
        let viewModel = AppViewModel(analyzer: analyzer)
        viewModel.addDroppedURLs([urlA])
        await waitUntil { viewModel.analyzingFiles.count == 1 }

        viewModel.reanalyze(ids: [FileItem.id(for: urlA)])
        await waitUntil { viewModel.readyFiles.count == 1 }
        try? await Task.sleep(for: .milliseconds(400))

        #expect(viewModel.files.first?.analysis?.stats.maxSpeedMPH == 2)
    }

    @Test("Removing a file mid-analysis does not bring it back")
    func removedFileStaysRemoved() async {
        let analyzer = StubAnalyzer(steps: [.succeed(delay: .milliseconds(200))])
        let viewModel = AppViewModel(analyzer: analyzer)
        viewModel.addDroppedURLs([urlA])
        await waitUntil { viewModel.analyzingFiles.count == 1 }

        viewModel.removeFiles(ids: [FileItem.id(for: urlA)])
        try? await Task.sleep(for: .milliseconds(300))

        #expect(viewModel.files.isEmpty)
    }

    @Test("Failed analysis excludes the file and reports it once all scans finish")
    func failedAnalysisIsExcludedAndReported() async {
        let analyzer = StubAnalyzer(steps: [.fail(.telemetryMissing("no adrv")), .succeed()])
        let viewModel = AppViewModel(analyzer: analyzer)

        viewModel.addDroppedURLs([urlA, urlB])
        await waitUntil { viewModel.isRejectionAlertPresented }

        #expect(viewModel.failedFiles.map(\.fileName) == ["a.mp4"])
        #expect(viewModel.includedFiles.map(\.fileName) == ["b.mp4"])
        #expect(viewModel.rejectedFileSummaries == ["a.mp4: No PDR Data"])

        viewModel.dismissRejectionAlert()
        #expect(viewModel.rejectedFileSummaries.isEmpty)
        #expect(!viewModel.isRejectionAlertPresented)
    }

    @Test("Include-all and row toggles skip failed files")
    func includeAllSkipsFailedFiles() async {
        let analyzer = StubAnalyzer(steps: [.fail(.invalidMP4("bad")), .succeed()])
        let viewModel = AppViewModel(analyzer: analyzer)
        viewModel.addDroppedURLs([urlA, urlB])
        await waitUntil { viewModel.failedFiles.count == 1 && viewModel.readyFiles.count == 1 }

        viewModel.excludeAll()
        #expect(viewModel.includedFileCount == 0)

        viewModel.includeAll()
        #expect(viewModel.includedFiles.map(\.fileName) == ["b.mp4"])

        viewModel.toggleIncluded(FileItem.id(for: urlA))
        #expect(viewModel.includedFiles.map(\.fileName) == ["b.mp4"])
    }

    // Regression: ⌘⌫ used to remove every file ticked for export instead of the highlighted rows.
    @Test("Remove Selected removes only the highlighted sidebar rows")
    func removeSelectedUsesSidebarSelection() async {
        let viewModel = AppViewModel(analyzer: StubAnalyzer())
        viewModel.addDroppedURLs([urlA, urlB])
        #expect(viewModel.includedFileCount == 2)

        viewModel.sidebarSelection = [FileItem.id(for: urlB)]
        viewModel.removeSidebarSelection()

        #expect(viewModel.files.map(\.fileName) == ["a.mp4"])
        #expect(viewModel.sidebarSelection == [FileItem.id(for: urlA)])
    }

    @Test("Excluded highlight segments are left out of the reel")
    func excludedSegmentsAreLeftOutOfReel() async {
        let exporter = StubExporter()
        let viewModel = AppViewModel(analyzer: StubAnalyzer(), exportService: exporter)
        viewModel.addDroppedURLs([urlA])
        await waitUntil { viewModel.readyFiles.count == 1 }
        let segment = viewModel.files[0].highlights(for: .onlyBest)[0]

        viewModel.toggleSegmentIncluded(segment, in: FileItem.id(for: urlA))
        await viewModel.runExport(inputs: [urlA], mode: .highlights, outputFolder: FileManager.default.temporaryDirectory)

        #expect(await exporter.reelExportCount == 0)
        #expect(viewModel.statusMessage == "Highlights reel failed: No highlight segments were selected")
    }

    @Test("Export asks for a folder only when something is included, and a canceled dialog says so")
    func exportFolderDialogFlow() async {
        let exporter = StubExporter()
        let viewModel = AppViewModel(analyzer: StubAnalyzer(), exportService: exporter)

        viewModel.process()
        #expect(!viewModel.isExportFolderDialogPresented)
        #expect(viewModel.statusMessage == "Select at least one MP4 file first")

        viewModel.addDroppedURLs([urlA])
        viewModel.process()
        #expect(viewModel.isExportFolderDialogPresented)

        viewModel.handleExportFolderDialogResult(.failure(CocoaError(.userCancelled)))
        #expect(viewModel.statusMessage == "Export canceled")
        #expect(await exporter.reelExportCount == 0)
    }

    @Test("Choosing an export folder runs the export there")
    func exportFolderDialogRunsExport() async throws {
        let exporter = StubExporter()
        let viewModel = AppViewModel(analyzer: StubAnalyzer(), exportService: exporter)
        let folder = try TestFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        viewModel.addDroppedURLs([urlA])
        await waitUntil { viewModel.readyFiles.count == 1 }

        viewModel.handleExportFolderDialogResult(.success(folder))
        await waitUntil { viewModel.completionSummary != nil }

        #expect(viewModel.completionSummary?.outputURLs == [folder.appendingPathComponent("a.highlights.mp4")])
    }

    @Test("Add Files dialog results are added to the list")
    func addFilesDialogAddsFiles() async {
        let viewModel = AppViewModel(analyzer: StubAnalyzer())

        viewModel.chooseAndAddFiles()
        #expect(viewModel.isAddFilesDialogPresented)
        viewModel.handleAddFilesDialogResult(.success([urlA, urlB]))

        #expect(viewModel.files.map(\.fileName) == ["a.mp4", "b.mp4"])
    }

    @Test("Full export through the view model sets final status and completion")
    func fullExportThroughViewModel() async throws {
        let exporter = StubExporter(progressBurst: 50)
        let viewModel = AppViewModel(analyzer: StubAnalyzer(), exportService: exporter)
        let folder = try TestFixtures.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        await viewModel.runExport(inputs: [urlA], mode: .full, outputFolder: folder)

        #expect(viewModel.statusMessage == "Done: 1 full file(s) exported")
        #expect(viewModel.progress == 1)
        #expect(viewModel.completionSummary?.title == "Export Complete")
        #expect(!viewModel.isProcessing)
    }
}

@MainActor
@Suite("Primary File Resolution")
struct PrimaryFileResolutionTests {
    private let first = FileItem(url: URL(fileURLWithPath: "/tmp/first.mp4"), isIncluded: false)
    private let second = FileItem(url: URL(fileURLWithPath: "/tmp/second.mp4"))

    @Test("Falls back to the first included file when the sidebar selection is stale")
    func fallsBackWhenSelectionIsStale() {
        let file = resolvePrimaryFile(files: [first, second], sidebarSelection: ["/tmp/missing.mp4"])
        #expect(file?.id == second.id)
    }

    @Test("Uses list order when several rows are highlighted")
    func usesListOrderForMultipleSelection() {
        let file = resolvePrimaryFile(files: [first, second], sidebarSelection: [second.id, first.id])
        #expect(file?.id == first.id)
    }
}

@MainActor
@Suite("File Item")
struct FileItemTests {
    @Test("Failed items surface the typed error's user-facing reason")
    func failedItemReason() {
        let item = FileItem(url: URL(fileURLWithPath: "/tmp/lap.mp4"), status: .failed(.telemetryMissing("no adrv")))
        #expect(item.isFailed)
        #expect(item.failureReason == "No PDR Data")
        #expect(item.statsSummary == "No PDR Data")
    }

    @Test("Included highlights drop excluded segment keys")
    func includedHighlightsDropExcluded() {
        var item = FileItem(url: URL(fileURLWithPath: "/tmp/lap.mp4"))
        let keep = TestFixtures.segment(1, 3)
        let drop = TestFixtures.segment(5, 8)
        item.excludedSegmentKeys = [drop.key]
        #expect(item.includedHighlights(from: [keep, drop]) == [keep])
    }
}
