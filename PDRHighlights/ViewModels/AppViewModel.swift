import AppKit
import Foundation
import Observation
import PDRCore
import SwiftUI

@Observable
@MainActor
final class AppViewModel {
    private enum PreferencesKey {
        static let overlayTimeOffsetMilliseconds = "overlayTimeOffsetMilliseconds"
        static let overlayTimingDebugHUDEnabled = "overlayTimingDebugHUDEnabled"
    }

    private static let defaultReadyMessage = "Drop MP4 files to begin"
    private static let maxConcurrentAnalyses = 2

    var files: [FileItem] = []
    /// Rows highlighted in the sidebar list. Distinct from `FileItem.isIncluded` (the export checkboxes).
    var sidebarSelection: Set<FileItem.ID> = []
    var selectedMode: ProcessingMode = .highlights
    var highlightFilterMode: HighlightFilterMode = .onlyBest
    var isDropTargeted = false
    private(set) var isProcessing = false
    private(set) var progress: Double = 0
    private(set) var statusMessage = AppViewModel.defaultReadyMessage
    private(set) var activeFileName: String?
    private(set) var completionSummary: ProcessingCompletionSummary?
    var isCompletionAlertPresented = false
    private(set) var rejectedFileSummaries: [String] = []
    var isRejectionAlertPresented = false
    /// Drive the SwiftUI file dialogs (`.fileImporter`) attached in the views.
    var isAddFilesDialogPresented = false
    var isExportFolderDialogPresented = false
    var overlayTimeOffsetMilliseconds: Double = 650 {
        didSet {
            UserDefaults.standard.set(overlayTimeOffsetMilliseconds, forKey: PreferencesKey.overlayTimeOffsetMilliseconds)
        }
    }
    var isOverlayTimingDebugHUDEnabled = false {
        didSet {
            UserDefaults.standard.set(isOverlayTimingDebugHUDEnabled, forKey: PreferencesKey.overlayTimingDebugHUDEnabled)
        }
    }

    @ObservationIgnored private let analyzer: any TelemetryAnalyzing
    @ObservationIgnored private let analysisLimiter = ConcurrencyLimiter(limit: AppViewModel.maxConcurrentAnalyses)
    @ObservationIgnored private let exportWorkflow: ExportWorkflow
    @ObservationIgnored private let fileDiscoveryService = MP4DiscoveryService()
    @ObservationIgnored private let thumbnailService = ThumbnailService()
    @ObservationIgnored private let betaExpirationStatus: BetaExpirationStatus
    /// The token identifies the current analysis run so a superseded run can never write its result.
    @ObservationIgnored private var analysisTasks: [FileItem.ID: (token: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var thumbnailTasks: [FileItem.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var processingTask: Task<Void, Never>?
    /// URLs from the file dialog are security-scoped; keep access open while their files are in the list.
    @ObservationIgnored private var securityScopedURLs: [URL] = []

    @ObservationIgnored private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()
    @ObservationIgnored private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter
    }()

    init(
        analyzer: any TelemetryAnalyzing = TelemetryAnalyzer(),
        exportService: any ExportServicing = ExportService(),
        betaExpirationStatus: BetaExpirationStatus = .unrestricted
    ) {
        self.analyzer = analyzer
        self.exportWorkflow = ExportWorkflow(exporter: exportService)
        self.betaExpirationStatus = betaExpirationStatus
        self.overlayTimeOffsetMilliseconds = UserDefaults.standard.object(forKey: PreferencesKey.overlayTimeOffsetMilliseconds) as? Double ?? 650
        self.isOverlayTimingDebugHUDEnabled = UserDefaults.standard.object(forKey: PreferencesKey.overlayTimingDebugHUDEnabled) as? Bool ?? false
        if betaExpirationStatus.isExpired {
            self.statusMessage = betaExpirationMessage
        }
    }

    // MARK: - Derived State

    var isBetaExpired: Bool {
        betaExpirationStatus.isExpired
    }

    var betaExpirationMessage: String {
        betaExpirationStatus.message ?? "This beta build has expired. Install a newer build."
    }

    var includableFiles: [FileItem] {
        files.filter { !$0.isFailed }
    }

    var includedFiles: [FileItem] {
        files.filter { $0.isIncluded && !$0.isFailed }
    }

    var includedFileCount: Int {
        includedFiles.count
    }

    var readyFiles: [FileItem] {
        files.filter { $0.analysis != nil }
    }

    var analyzingFiles: [FileItem] {
        files.filter {
            if case .analyzing = $0.status { return true }
            return false
        }
    }

    var queuedFiles: [FileItem] {
        files.filter {
            if case .queued = $0.status { return true }
            return false
        }
    }

    var failedFiles: [FileItem] {
        files.filter(\.isFailed)
    }

    /// The file shown in the detail pane: the first highlighted sidebar row, else the first included file.
    var primaryFile: FileItem? {
        resolvePrimaryFile(files: files, sidebarSelection: sidebarSelection)
    }

    var exportButtonTitle: String {
        isProcessing ? "Exporting\u{2026}" : "Export"
    }

    var planOutputSummary: String {
        let count = includedFileCount
        guard count > 0 else { return "Select clips to continue" }
        switch selectedMode {
        case .highlights:
            return "1 combined highlights reel"
        case .full:
            return "\(count) full overlay file(s)"
        }
    }

    var planSelectionSummary: String {
        "\(includedFileCount) of \(files.count) file(s)"
    }

    var planDurationSummary: String {
        summarize { analyses in
            let total = analyses.compactMap(\.durationSeconds).reduce(0, +)
            return Self.durationFormatter.string(from: total) ?? "\(Int(total))s"
        }
    }

    var planSizeSummary: String {
        summarize { analyses in
            let total = analyses.reduce(into: UInt64(0)) { $0 += $1.fileSizeBytes }
            return Self.byteCountFormatter.string(fromByteCount: Int64(min(total, UInt64(Int64.max))))
        }
    }

    var planWOTSummary: String {
        summarize { analyses in
            String(format: "%.1f s", analyses.reduce(0.0) { $0 + $1.stats.wotSeconds })
        }
    }

    var planPeakSpeedSummary: String {
        summarize { analyses in
            String(format: "%.0f mph", analyses.map(\.stats.maxSpeedMPH).max() ?? 0)
        }
    }

    private func summarize(_ format: ([FileAnalysis]) -> String) -> String {
        let included = includedFiles
        guard !included.isEmpty else { return "\u{2014}" }
        let analyses = included.compactMap(\.analysis)
        guard !analyses.isEmpty else { return "Calculating\u{2026}" }
        let pendingCount = included.count - analyses.count
        let base = format(analyses)
        return pendingCount > 0 ? "\(base) (\(pendingCount) pending)" : base
    }

    // MARK: - Adding and Removing Files

    func addDroppedURLs(_ urls: [URL]) {
        guard !enforceBetaExpirationIfNeeded() else { return }
        var collected: [URL] = []
        for url in urls {
            if url.hasDirectoryPath {
                collected.append(contentsOf: fileDiscoveryService.discoverMP4Files(in: url))
            } else if url.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame {
                collected.append(url)
            }
        }

        guard !collected.isEmpty else {
            statusMessage = "No MP4 files found in drop"
            return
        }

        let existingIDs = Set(files.map(\.id))
        let newItems = fileDiscoveryService.dedupeByPath(collected)
            .map { FileItem(url: $0) }
            .filter { !existingIDs.contains($0.id) }

        withAnimation(.spring()) {
            files = (files + newItems).sorted { $0.fileName < $1.fileName }
        }
        if sidebarSelection.isEmpty, let first = files.first {
            sidebarSelection = [first.id]
        }
        for item in newItems {
            startAnalysis(for: item.id)
        }
        updateReadyStatus()
    }

    func chooseAndAddFiles() {
        guard !enforceBetaExpirationIfNeeded() else { return }
        isAddFilesDialogPresented = true
    }

    func handleAddFilesDialogResult(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, !urls.isEmpty else { return }
        for url in urls where url.startAccessingSecurityScopedResource() {
            securityScopedURLs.append(url)
        }
        addDroppedURLs(urls)
    }

    /// Removes the rows highlighted in the sidebar (not the export checkboxes).
    func removeSidebarSelection() {
        removeFiles(ids: sidebarSelection)
    }

    func removeFiles(ids: Set<FileItem.ID>) {
        guard !isProcessing, !ids.isEmpty else { return }
        for id in ids {
            cancelWork(for: id)
        }
        withAnimation(.spring()) {
            files.removeAll { ids.contains($0.id) }
        }
        sidebarSelection.subtract(ids)
        if sidebarSelection.isEmpty, let first = files.first {
            sidebarSelection = [first.id]
        }
        updateReadyStatus()
    }

    func clearFiles() {
        guard !isProcessing else { return }
        for id in files.map(\.id) {
            cancelWork(for: id)
        }
        withAnimation(.spring()) {
            files.removeAll()
        }
        sidebarSelection = []
        for url in securityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        securityScopedURLs = []
        progress = 0
        activeFileName = nil
        completionSummary = nil
        isCompletionAlertPresented = false
        rejectedFileSummaries = []
        isRejectionAlertPresented = false
        if !enforceBetaExpirationIfNeeded() {
            statusMessage = Self.defaultReadyMessage
        }
    }

    func reanalyze(ids: Set<FileItem.ID>) {
        guard !enforceBetaExpirationIfNeeded(), !isProcessing else { return }
        for id in ids {
            cancelWork(for: id)
            guard let index = index(of: id) else { continue }
            files[index].thumbnail = nil
            startAnalysis(for: id)
        }
        updateReadyStatus()
    }

    func revealInFinder(urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - Export Inclusion

    func setIncluded(_ isIncluded: Bool, for id: FileItem.ID) {
        guard let index = index(of: id), !files[index].isFailed else { return }
        files[index].isIncluded = isIncluded
        updateReadyStatus()
    }

    func toggleIncluded(_ id: FileItem.ID) {
        guard let file = files.first(where: { $0.id == id }) else { return }
        setIncluded(!file.isIncluded, for: id)
    }

    func includeAll() {
        for index in files.indices where !files[index].isFailed {
            files[index].isIncluded = true
        }
        updateReadyStatus()
    }

    func excludeAll() {
        for index in files.indices {
            files[index].isIncluded = false
        }
        updateReadyStatus()
    }

    func isSegmentIncluded(_ segment: PlannedSegment, in id: FileItem.ID) -> Bool {
        guard let file = files.first(where: { $0.id == id }) else { return false }
        return !file.excludedSegmentKeys.contains(segment.key)
    }

    func toggleSegmentIncluded(_ segment: PlannedSegment, in id: FileItem.ID) {
        guard let index = index(of: id) else { return }
        if files[index].excludedSegmentKeys.contains(segment.key) {
            files[index].excludedSegmentKeys.remove(segment.key)
        } else {
            files[index].excludedSegmentKeys.insert(segment.key)
        }
    }

    // MARK: - Alerts

    func dismissCompletionAlert() {
        isCompletionAlertPresented = false
        completionSummary = nil
    }

    func dismissRejectionAlert() {
        isRejectionAlertPresented = false
        rejectedFileSummaries = []
    }

    // MARK: - Analysis

    private func startAnalysis(for id: FileItem.ID) {
        guard let index = index(of: id) else { return }
        files[index].status = .queued
        let url = files[index].url
        let token = UUID()
        let analyzer = self.analyzer
        let limiter = self.analysisLimiter

        let task = Task {
            let result: Result<FileAnalysis, Error>
            do {
                result = .success(try await limiter.run {
                    await self.markAnalyzing(id: id, token: token)
                    return try await analyzer.analyze(url)
                })
            } catch {
                result = .failure(error)
            }
            self.finishAnalysis(id: id, token: token, result: result)
        }
        analysisTasks[id] = (token, task)
    }

    private func markAnalyzing(id: FileItem.ID, token: UUID) {
        guard analysisTasks[id]?.token == token, let index = index(of: id) else { return }
        files[index].status = .analyzing
    }

    private func finishAnalysis(id: FileItem.ID, token: UUID, result: Result<FileAnalysis, Error>) {
        guard analysisTasks[id]?.token == token else { return }
        analysisTasks[id] = nil
        guard let index = index(of: id) else { return }

        switch result {
        case let .success(analysis):
            withAnimation(.easeInOut(duration: 0.3)) {
                files[index].status = .ready(analysis)
            }
            requestThumbnail(for: id, at: analysis.stats.peakCombinedGSecond ?? (analysis.durationSeconds ?? 0) * 0.25)
        case let .failure(error):
            if error is CancellationError { return }
            let analysisError = error as? TelemetryAnalysisError ?? .decodeFailed(error.localizedDescription)
            withAnimation(.easeInOut(duration: 0.3)) {
                files[index].status = .failed(analysisError)
                files[index].isIncluded = false
            }
            rejectedFileSummaries.append("\(files[index].fileName): \(analysisError.userFacingReason)")
        }

        if analysisTasks.isEmpty, !rejectedFileSummaries.isEmpty {
            isRejectionAlertPresented = true
        }
        updateReadyStatus()
    }

    /// The analysis for an input, waiting for an in-flight run or analyzing on demand.
    private func analysis(for url: URL) async throws -> FileAnalysis {
        let id = FileItem.id(for: url)
        if let inFlight = analysisTasks[id]?.task {
            await inFlight.value
        }
        if let file = files.first(where: { $0.id == id }) {
            if let analysis = file.analysis { return analysis }
            if case let .failed(error) = file.status { throw error }
        }
        return try await analyzer.analyze(url)
    }

    private func requestThumbnail(for id: FileItem.ID, at second: Double) {
        guard let file = files.first(where: { $0.id == id }), file.thumbnail == nil, thumbnailTasks[id] == nil else { return }
        let url = file.url
        let thumbnailService = self.thumbnailService
        thumbnailTasks[id] = Task {
            let data = await thumbnailService.renderThumbnailData(for: url, preferredSecond: second)
            self.thumbnailTasks[id] = nil
            guard !Task.isCancelled, let data, let image = NSImage(data: data), let index = self.index(of: id) else { return }
            self.files[index].thumbnail = image
        }
    }

    private func cancelWork(for id: FileItem.ID) {
        analysisTasks.removeValue(forKey: id)?.task.cancel()
        thumbnailTasks.removeValue(forKey: id)?.cancel()
    }

    // MARK: - Export

    /// Starts an export by asking for the destination folder; the dialog result continues in `startExport(to:)`.
    func process() {
        guard !enforceBetaExpirationIfNeeded(), !isProcessing else { return }
        guard !includedFiles.isEmpty else {
            statusMessage = "Select at least one MP4 file first"
            return
        }
        isExportFolderDialogPresented = true
    }

    func handleExportFolderDialogResult(_ result: Result<URL, Error>) {
        guard case let .success(folderURL) = result else {
            statusMessage = "Export canceled"
            return
        }
        startExport(to: folderURL)
    }

    private func startExport(to folderURL: URL) {
        guard !enforceBetaExpirationIfNeeded(), !isProcessing else { return }
        completionSummary = nil
        isCompletionAlertPresented = false
        let inputs = includedFiles.map(\.url)
        guard !inputs.isEmpty else { return }

        let mode = selectedMode
        processingTask = Task {
            let didAccess = folderURL.startAccessingSecurityScopedResource()
            defer {
                if didAccess { folderURL.stopAccessingSecurityScopedResource() }
            }
            await self.runExport(inputs: inputs, mode: mode, outputFolder: folderURL)
            self.processingTask = nil
        }
    }

    func cancelProcessing() {
        guard isProcessing else { return }
        statusMessage = "Canceling export\u{2026}"
        processingTask?.cancel()
    }

    func runExport(inputs: [URL], mode: ProcessingMode, outputFolder: URL) async {
        guard !enforceBetaExpirationIfNeeded() else { return }
        isProcessing = true
        progress = 0
        activeFileName = nil
        defer {
            isProcessing = false
            activeFileName = nil
        }

        let onUpdate: @MainActor (ExportWorkflow.Update) -> Void = { [weak self] update in
            self?.apply(update)
        }
        let result: ExportWorkflow.Result
        switch mode {
        case .full:
            result = await exportWorkflow.runFullExports(
                inputs: inputs,
                outputFolder: outputFolder,
                overlayOptions: HighlightsOverlayOptions(
                    timeOffsetSeconds: overlayTimeOffsetMilliseconds / 1000.0,
                    debugHUDEnabled: false
                ),
                analysis: { try await self.analysis(for: $0) },
                onUpdate: onUpdate
            )
        case .highlights:
            result = await exportWorkflow.runHighlightsReelExport(
                inputs: inputs,
                outputFolder: outputFolder,
                filterMode: highlightFilterMode,
                overlayOptions: HighlightsOverlayOptions(
                    timeOffsetSeconds: overlayTimeOffsetMilliseconds / 1000.0,
                    debugHUDEnabled: isOverlayTimingDebugHUDEnabled
                ),
                analysis: { try await self.analysis(for: $0) },
                includedSegments: { url, segments in
                    self.files.first(where: { $0.id == FileItem.id(for: url) })?.includedHighlights(from: segments) ?? segments
                },
                onUpdate: onUpdate
            )
        }

        statusMessage = result.statusMessage
        if let finalProgress = result.progress {
            progress = finalProgress
        }
        if let completion = result.completion {
            completionSummary = completion
            isCompletionAlertPresented = true
        }
    }

    private func apply(_ update: ExportWorkflow.Update) {
        switch update {
        case let .status(message):
            statusMessage = message
        case let .progress(value):
            progress = value
        case let .activeFile(name):
            activeFileName = name
        }
    }

    // MARK: - Helpers

    private func index(of id: FileItem.ID) -> Int? {
        files.firstIndex { $0.id == id }
    }

    private func updateReadyStatus() {
        guard !isProcessing, !enforceBetaExpirationIfNeeded() else { return }
        guard !files.isEmpty else {
            statusMessage = Self.defaultReadyMessage
            return
        }
        let scannedCount = files.filter { !$0.isPending }.count
        let base = "\(files.count) file(s), \(includedFileCount) selected \u{2022} scanned \(scannedCount)/\(files.count)"
        statusMessage = scannedCount == files.count ? "\(base) \u{2022} ready" : base
    }

    @discardableResult
    private func enforceBetaExpirationIfNeeded() -> Bool {
        guard isBetaExpired else { return false }
        statusMessage = betaExpirationMessage
        return true
    }
}

/// The first highlighted sidebar row in list order, else the first included file.
func resolvePrimaryFile(files: [FileItem], sidebarSelection: Set<FileItem.ID>) -> FileItem? {
    files.first { sidebarSelection.contains($0.id) } ?? files.first { $0.isIncluded }
}
