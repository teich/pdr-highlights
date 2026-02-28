import AVFoundation
import AppKit
import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class AppViewModel {
    private enum PreferencesKey {
        static let overlayTimeOffsetMilliseconds = "overlayTimeOffsetMilliseconds"
        static let overlayTimingDebugHUDEnabled = "overlayTimingDebugHUDEnabled"
    }

    private static let defaultReadyMessage = "Drop MP4 files to begin"

    var selectedMode: ProcessingMode = .highlights
    var selectedHighlightFilterMode: HighlightFilterMode = .onlyBest
    var droppedFiles: [DroppedFileItem] = []
    var isDropTargeted = false
    var isProcessing = false
    var progress: Double = 0
    var statusMessage = AppViewModel.defaultReadyMessage
    var activeFileName: String?
    var highlightSegmentLines: [String] = []
    var highlightSegmentPreviewText = ""
    var selectedFilePathKeys: Set<String> = []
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
    var completionSummary: ProcessingCompletionSummary?
    var isCompletionAlertPresented = false
    var rejectedFileSummaries: [String] = []
    var isRejectionAlertPresented = false
    private(set) var highlightPreviewSegmentsByPath: [String: [PlannedSegment]] = [:]
    private(set) var highlightTierByPath: [String: [PlannedSegmentKey: HighlightTier]] = [:]
    private(set) var excludedHighlightSegmentsByPath: [String: Set<PlannedSegmentKey>] = [:]
    private(set) var thumbnailByPath: [String: NSImage] = [:]

    @ObservationIgnored private let telemetryExtractor: TelemetryExtractionService
    @ObservationIgnored private let telemetrySessionProvider: any TelemetrySessionProviding
    @ObservationIgnored private let fileDiscoveryService = MP4DiscoveryService()
    @ObservationIgnored private let filePanelService: any FilePanelServicing
    @ObservationIgnored private let exportService: any ExportServicing
    @ObservationIgnored private let exportWorkflow: AppExportWorkflow
    @ObservationIgnored private let thumbnailService = ThumbnailService()
    @ObservationIgnored private let maxConcurrentQuickScans = 2
    @ObservationIgnored private let maxConcurrentHighlightPreviews = 1
    @ObservationIgnored private let betaExpirationStatus: BetaExpirationStatus
    @ObservationIgnored private var queues = WorkQueueState()
    @ObservationIgnored private var processingTask: Task<Void, Never>?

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
        telemetryExtractor: TelemetryExtractionService? = nil,
        exportService: (any ExportServicing)? = nil,
        filePanelService: (any FilePanelServicing)? = nil,
        betaExpirationStatus: BetaExpirationStatus = .unrestricted
    ) {
        let resolvedTelemetryExtractor = telemetryExtractor ?? BasicTelemetryExtractionService()
        let resolvedExportService = exportService ?? ExportService(outputPathService: OutputPathService())
        self.telemetryExtractor = resolvedTelemetryExtractor
        self.telemetrySessionProvider = TelemetrySessionProvider(telemetryExtractor: resolvedTelemetryExtractor)
        self.exportService = resolvedExportService
        self.exportWorkflow = AppExportWorkflow(
            telemetrySessionProvider: self.telemetrySessionProvider,
            exportService: resolvedExportService
        )
        self.filePanelService = filePanelService ?? FilePanelService()
        self.betaExpirationStatus = betaExpirationStatus
        self.overlayTimeOffsetMilliseconds = UserDefaults.standard.object(forKey: PreferencesKey.overlayTimeOffsetMilliseconds) as? Double ?? 650
        self.isOverlayTimingDebugHUDEnabled = UserDefaults.standard.object(forKey: PreferencesKey.overlayTimingDebugHUDEnabled) as? Bool ?? false
        if self.betaExpirationStatus.isExpired {
            self.statusMessage = self.betaExpirationMessage
        }
    }

    // MARK: - Computed Properties

    var selectedFileCount: Int {
        droppedFiles.reduce(into: 0) { count, file in
            if selectedFilePathKeys.contains(file.pathKey) {
                count += 1
            }
        }
    }

    var isBetaExpired: Bool {
        betaExpirationStatus.isExpired
    }

    var betaExpirationMessage: String {
        betaExpirationStatus.message ?? "This beta build has expired. Install a newer build."
    }

    var selectedInputURLs: [URL] {
        droppedFiles
            .filter { selectedFilePathKeys.contains($0.pathKey) && !$0.isFailed }
            .map(\.url)
    }

    var processedFiles: [DroppedFileItem] {
        droppedFiles.filter {
            if case .done = $0.quickScanStatus { return true }
            return false
        }
    }

    var processingFiles: [DroppedFileItem] {
        droppedFiles.filter {
            if case .scanning = $0.quickScanStatus { return true }
            return false
        }
    }

    var pendingFiles: [DroppedFileItem] {
        droppedFiles.filter {
            if case .pending = $0.quickScanStatus { return true }
            return false
        }
    }

    var goButtonTitle: String {
        isProcessing ? "Exporting\u{2026}" : "Export"
    }

    var planOutputSummary: String {
        guard selectedFileCount > 0 else { return "Select clips to continue" }
        switch selectedMode {
        case .highlights:
            return "1 combined highlights reel"
        case .full:
            return "\(selectedFileCount) full overlay file(s)"
        }
    }

    var planSelectionSummary: String {
        "\(selectedFileCount) of \(droppedFiles.count) file(s)"
    }

    var planDurationSummary: String {
        guard selectedFileCount > 0 else { return "\u{2014}" }
        let knownDurations = selectedQuickStats.compactMap(\.durationSeconds)
        guard !knownDurations.isEmpty else { return "Calculating\u{2026}" }

        let totalSeconds = knownDurations.reduce(0, +)
        let formatted = Self.durationFormatter.string(from: totalSeconds) ?? "\(Int(totalSeconds))s"
        let pendingCount = selectedFileCount - knownDurations.count
        if pendingCount > 0 {
            return "\(formatted) (\(pendingCount) pending)"
        }
        return formatted
    }

    var planSizeSummary: String {
        guard selectedFileCount > 0 else { return "\u{2014}" }
        guard !selectedQuickStats.isEmpty else { return "Calculating\u{2026}" }

        let totalBytes = selectedQuickStats.reduce(into: UInt64(0)) { sum, stats in
            sum += stats.fileSizeBytes
        }
        let formatted = Self.byteCountFormatter.string(fromByteCount: Int64(min(totalBytes, UInt64(Int64.max))))
        let pendingCount = selectedFileCount - selectedQuickStats.count
        if pendingCount > 0 {
            return "\(formatted) + \(pendingCount) pending"
        }
        return formatted
    }

    var planWOTSummary: String {
        guard selectedFileCount > 0 else { return "\u{2014}" }
        guard !selectedQuickStats.isEmpty else { return "Calculating\u{2026}" }

        let totalWOT = selectedQuickStats.reduce(0.0) { $0 + $1.wotSeconds }
        let pendingCount = selectedFileCount - selectedQuickStats.count
        let base = String(format: "%.1f s", totalWOT)
        if pendingCount > 0 {
            return "\(base) + pending"
        }
        return base
    }

    var planPeakSpeedSummary: String {
        guard selectedFileCount > 0 else { return "\u{2014}" }
        guard let maxSpeed = selectedQuickStats.map(\.maxSpeedMPH).max() else { return "Calculating\u{2026}" }

        let pendingCount = selectedFileCount - selectedQuickStats.count
        let base = String(format: "%.0f mph", maxSpeed)
        if pendingCount > 0 {
            return "\(base) + pending"
        }
        return base
    }

    private var selectedQuickStats: [QuickTelemetryStats] {
        droppedFiles
            .filter { selectedFilePathKeys.contains($0.pathKey) && !$0.isFailed }
            .compactMap(\.quickStats)
    }

    // MARK: - Public Actions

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

        if collected.isEmpty {
            statusMessage = "No MP4 files found in drop"
            return
        }

        let currentByPath = Dictionary(uniqueKeysWithValues: droppedFiles.map { ($0.pathKey, $0) })
        let deduped = fileDiscoveryService.dedupeByPath(collected)
        var newlyAddedPaths: [String] = []
        var merged = currentByPath

        for url in deduped {
            let key = url.standardizedFileURL.path
            guard merged[key] == nil else { continue }
            merged[key] = DroppedFileItem(url: url)
            newlyAddedPaths.append(key)
        }

        withAnimation(.spring()) {
            droppedFiles = merged.values.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
        }
        if selectedFilePathKeys.isEmpty {
            selectedFilePathKeys = Set(droppedFiles.map(\.pathKey))
        } else {
            selectedFilePathKeys.formUnion(newlyAddedPaths)
        }
        enqueueQuickScans(for: newlyAddedPaths)
        updateReadyStatus()
    }

    func setSelectedFilePathKeys(_ keys: Set<String>) {
        selectedFilePathKeys = keys
        updateReadyStatus()
    }

    func toggleSelectedFilePathKey(_ pathKey: String) {
        if let file = droppedFiles.first(where: { $0.pathKey == pathKey }), file.isFailed {
            return
        }
        if selectedFilePathKeys.contains(pathKey) {
            selectedFilePathKeys.remove(pathKey)
        } else {
            selectedFilePathKeys.insert(pathKey)
        }
        updateReadyStatus()
    }

    func dismissCompletionAlert() {
        isCompletionAlertPresented = false
        completionSummary = nil
    }

    func dismissRejectionAlert() {
        isRejectionAlertPresented = false
        rejectedFileSummaries = []
    }

    func requestHighlightPreview(for pathKey: String) {
        guard highlightPreviewSegmentsByPath[pathKey] == nil else { return }
        enqueueHighlightPreview(for: pathKey)
    }

    func invalidateHighlightPreviewCache() {
        queues.highlightPreviewGeneration += 1
        for task in queues.highlightPreviewTasksByPath.values {
            task.cancel()
        }
        queues.pendingHighlightPreviewPaths.removeAll()
        queues.activeHighlightPreviews = 0
        queues.highlightPreviewTasksByPath.removeAll()
        HighlightPreviewCacheStore.clearHighlightsOnly(
            previewSegmentsByPath: &highlightPreviewSegmentsByPath,
            tierByPath: &highlightTierByPath,
            excludedByPath: &excludedHighlightSegmentsByPath
        )
    }

    func isHighlightSegmentIncluded(pathKey: String, segment: PlannedSegment) -> Bool {
        HighlightPreviewCacheStore.isSegmentIncluded(
            pathKey: pathKey,
            segmentKey: segment.key,
            excludedByPath: excludedHighlightSegmentsByPath
        )
    }

    func highlightTier(pathKey: String, segment: PlannedSegment) -> HighlightTier {
        HighlightPreviewCacheStore.highlightTier(
            pathKey: pathKey,
            segmentKey: segment.key,
            tierByPath: highlightTierByPath
        )
    }

    func toggleHighlightSegmentIncluded(pathKey: String, segment: PlannedSegment) {
        HighlightPreviewCacheStore.toggleSegmentIncluded(
            pathKey: pathKey,
            segmentKey: segment.key,
            excludedByPath: &excludedHighlightSegmentsByPath
        )
    }

    func requestThumbnail(for pathKey: String, preferredSecond: Double?) {
        guard thumbnailByPath[pathKey] == nil else { return }
        guard queues.thumbnailTasksByPath[pathKey] == nil else { return }
        guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { return }
        guard case .done = file.quickScanStatus else { return }

        let fallbackSecond = file.quickStats?.durationSeconds.map { max(0, $0 * 0.25) } ?? 0
        let second = max(0, preferredSecond ?? fallbackSecond)
        let url = file.url

        let thumbnailService = self.thumbnailService
        let task = Task.detached(priority: .utility) {
            let imageData = await thumbnailService.renderThumbnailData(for: url, preferredSecond: second)
            await MainActor.run {
                self.queues.thumbnailTasksByPath[pathKey] = nil
                guard let imageData, let image = NSImage(data: imageData) else { return }
                self.thumbnailByPath[pathKey] = image
            }
        }
        queues.thumbnailTasksByPath[pathKey] = task
    }

    func revealInFinder(urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func revealInputFile(pathKey: String) {
        guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { return }
        revealInFinder(urls: [file.url])
    }

    func chooseAndAddFiles() {
        guard !enforceBetaExpirationIfNeeded() else { return }
        guard let urls = filePanelService.chooseFilesToAdd() else { return }
        addDroppedURLs(urls)
    }

    func selectAll() {
        setSelectedFilePathKeys(Set(droppedFiles.filter { !$0.isFailed }.map(\.pathKey)))
    }

    func deselectAll() {
        setSelectedFilePathKeys([])
    }

    func removeSelectedFiles() {
        guard !isProcessing else { return }
        let keys = Array(selectedFilePathKeys)
        for key in keys {
            cancelWork(for: key)
        }
        withAnimation(.spring()) {
            droppedFiles.removeAll { keys.contains($0.pathKey) }
            selectedFilePathKeys.subtract(keys)
        }
        updateReadyStatus()
    }

    func removeFile(pathKey: String) {
        guard !isProcessing else { return }
        cancelWork(for: pathKey)
        withAnimation(.spring()) {
            droppedFiles.removeAll { $0.pathKey == pathKey }
            selectedFilePathKeys.remove(pathKey)
        }
        updateReadyStatus()
    }

    func reanalyzeFile(pathKey: String) {
        guard !enforceBetaExpirationIfNeeded() else { return }
        guard !isProcessing else { return }
        guard let index = droppedFiles.firstIndex(where: { $0.pathKey == pathKey }) else { return }

        cancelWork(for: pathKey)
        droppedFiles[index].quickScanStatus = .pending
        enqueueQuickScans(for: [pathKey])
        updateReadyStatus()
    }

    func clearFiles() {
        guard !isProcessing else { return }
        queues.cancelAll()
        withAnimation(.spring()) {
            droppedFiles.removeAll()
            selectedFilePathKeys.removeAll()
            HighlightPreviewCacheStore.clearAll(
                previewSegmentsByPath: &highlightPreviewSegmentsByPath,
                tierByPath: &highlightTierByPath,
                excludedByPath: &excludedHighlightSegmentsByPath,
                thumbnailByPath: &thumbnailByPath
            )
        }
        progress = 0
        activeFileName = nil
        highlightSegmentLines = []
        highlightSegmentPreviewText = ""
        completionSummary = nil
        isCompletionAlertPresented = false
        rejectedFileSummaries = []
        isRejectionAlertPresented = false
        if !enforceBetaExpirationIfNeeded() {
            statusMessage = Self.defaultReadyMessage
        }
    }

    func process() {
        guard !enforceBetaExpirationIfNeeded() else { return }
        guard !isProcessing else { return }
        completionSummary = nil
        isCompletionAlertPresented = false
        let selected = selectedInputURLs
        guard !selected.isEmpty else {
            statusMessage = "Select at least one MP4 file first"
            return
        }

        guard let outputTarget = filePanelService.chooseOutputTarget(
            for: selected,
            mode: selectedMode,
            defaultHighlightsReelOutputName: exportService.defaultHighlightsReelOutputName(for: selected)
        ) else {
            statusMessage = "Export canceled"
            return
        }

        processingTask = Task { [weak self] in
            guard let self else { return }
            await self.runProcessing(for: selected, mode: selectedMode, outputTarget: outputTarget)
            self.processingTask = nil
        }
    }

    func cancelProcessing() {
        guard isProcessing else { return }
        statusMessage = "Canceling export…"
        processingTask?.cancel()
    }

    // MARK: - Queue Management

    private func enqueueQuickScans(for pathKeys: [String]) {
        for key in pathKeys where !queues.pendingQuickScanPaths.contains(key) && queues.quickScanTasksByPath[key] == nil {
            queues.pendingQuickScanPaths.append(key)
        }
        launchQueuedQuickScansIfPossible()
    }

    private func launchQueuedQuickScansIfPossible() {
        while queues.activeQuickScans < maxConcurrentQuickScans, !queues.pendingQuickScanPaths.isEmpty {
            let key = queues.pendingQuickScanPaths.removeFirst()
            guard let file = droppedFiles.first(where: { $0.pathKey == key }) else { continue }
            guard queues.quickScanTasksByPath[key] == nil else { continue }
            setQuickScanStatus(for: key, status: .scanning)
            queues.activeQuickScans += 1

            let extractor = telemetryExtractor
            let task = Task.detached(priority: .background) { [url = file.url] in
                do {
                    let stats = try await extractor.quickScan(from: url)
                    await MainActor.run {
                        self.handleQuickScanFinished(for: key, result: .success(stats))
                    }
                } catch {
                    await MainActor.run {
                        self.handleQuickScanFinished(for: key, result: .failure(error))
                    }
                }
            }
            queues.quickScanTasksByPath[key] = task
        }
    }

    private func handleQuickScanFinished(for pathKey: String, result: Result<QuickTelemetryStats, Error>) {
        queues.quickScanTasksByPath[pathKey] = nil
        queues.activeQuickScans = max(0, queues.activeQuickScans - 1)
        switch result {
        case let .success(stats):
            setQuickScanStatus(for: pathKey, status: .done(stats))
            requestThumbnail(for: pathKey, preferredSecond: stats.peakCombinedGSecond)
            enqueueHighlightPreview(for: pathKey)
        case let .failure(error):
            setQuickScanStatus(for: pathKey, status: .failed(error.localizedDescription))
            selectedFilePathKeys.remove(pathKey)
            if let file = droppedFiles.first(where: { $0.pathKey == pathKey }) {
                rejectedFileSummaries.append("\(file.fileName): \(file.failureReasonUserFacing)")
            }
        }
        updateReadyStatus()
        launchQueuedQuickScansIfPossible()

        if queues.activeQuickScans == 0 && queues.pendingQuickScanPaths.isEmpty && !rejectedFileSummaries.isEmpty {
            isRejectionAlertPresented = true
        }
    }

    private func setQuickScanStatus(for pathKey: String, status: QuickScanStatus) {
        guard let index = droppedFiles.firstIndex(where: { $0.pathKey == pathKey }) else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            droppedFiles[index].quickScanStatus = status
        }
    }

    private func enqueueHighlightPreview(for pathKey: String) {
        guard highlightPreviewSegmentsByPath[pathKey] == nil else { return }
        guard queues.highlightPreviewTasksByPath[pathKey] == nil else { return }
        guard !queues.pendingHighlightPreviewPaths.contains(pathKey) else { return }
        guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { return }
        guard case .done = file.quickScanStatus else { return }

        queues.pendingHighlightPreviewPaths.append(pathKey)
        launchQueuedHighlightPreviewsIfPossible()
    }

    private func launchQueuedHighlightPreviewsIfPossible() {
        while queues.activeHighlightPreviews < maxConcurrentHighlightPreviews, !queues.pendingHighlightPreviewPaths.isEmpty {
            let pathKey = queues.pendingHighlightPreviewPaths.removeFirst()
            guard highlightPreviewSegmentsByPath[pathKey] == nil else { continue }
            guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { continue }
            guard case .done = file.quickScanStatus else { continue }

            queues.activeHighlightPreviews += 1
            let selectedFilter = selectedHighlightFilterMode
            let generation = queues.highlightPreviewGeneration
            let task = Task { [url = file.url, generation] in
                defer { self.handleHighlightPreviewFinished(for: pathKey) }
                do {
                    let preview = try await self.telemetrySessionProvider.extractTelemetryForFilterWithTiering(
                        from: url,
                        filterMode: selectedFilter
                    )
                    guard !Task.isCancelled else { return }
                    guard generation == self.queues.highlightPreviewGeneration else { return }
                    guard self.droppedFiles.contains(where: { $0.pathKey == pathKey }) else { return }
                    self.highlightPreviewSegmentsByPath[pathKey] = preview.session.highlightSegments
                    self.highlightTierByPath[pathKey] = preview.tierBySegmentKey
                    self.pruneExcludedHighlights(for: pathKey, segments: preview.session.highlightSegments)
                } catch {
                    return
                }
            }
            queues.highlightPreviewTasksByPath[pathKey] = task
        }
    }

    private func handleHighlightPreviewFinished(for pathKey: String) {
        queues.highlightPreviewTasksByPath[pathKey] = nil
        queues.activeHighlightPreviews = max(0, queues.activeHighlightPreviews - 1)
        launchQueuedHighlightPreviewsIfPossible()
    }

    private func cancelWork(for pathKey: String) {
        if let task = queues.quickScanTasksByPath[pathKey] {
            task.cancel()
            queues.quickScanTasksByPath[pathKey] = nil
            queues.activeQuickScans = max(0, queues.activeQuickScans - 1)
        }
        if let task = queues.highlightPreviewTasksByPath[pathKey] {
            task.cancel()
            queues.highlightPreviewTasksByPath[pathKey] = nil
            queues.activeHighlightPreviews = max(0, queues.activeHighlightPreviews - 1)
        }
        if let task = queues.thumbnailTasksByPath[pathKey] {
            task.cancel()
            queues.thumbnailTasksByPath[pathKey] = nil
        }

        queues.pendingQuickScanPaths.removeAll { $0 == pathKey }
        queues.pendingHighlightPreviewPaths.removeAll { $0 == pathKey }
        HighlightPreviewCacheStore.removePath(
            pathKey,
            previewSegmentsByPath: &highlightPreviewSegmentsByPath,
            tierByPath: &highlightTierByPath,
            excludedByPath: &excludedHighlightSegmentsByPath,
            thumbnailByPath: &thumbnailByPath
        )

        launchQueuedQuickScansIfPossible()
        launchQueuedHighlightPreviewsIfPossible()
    }

    private func updateReadyStatus() {
        guard !enforceBetaExpirationIfNeeded() else { return }
        let totalCount = droppedFiles.count
        let scannedCount = droppedFiles.reduce(into: 0) { count, file in
            if case .done = file.quickScanStatus { count += 1 }
            else if case .failed = file.quickScanStatus { count += 1 }
        }
        let pendingCount = droppedFiles.reduce(into: 0) { count, file in
            if case .pending = file.quickScanStatus { count += 1 }
            else if case .scanning = file.quickScanStatus { count += 1 }
        }

        if totalCount == 0 {
            statusMessage = Self.defaultReadyMessage
            return
        }

        selectedFilePathKeys = selectedFilePathKeys.intersection(Set(droppedFiles.map(\.pathKey)))
        let validPathKeys = Set(droppedFiles.map(\.pathKey))
        for (pathKey, task) in queues.highlightPreviewTasksByPath where !validPathKeys.contains(pathKey) {
            task.cancel()
        }
        for (pathKey, task) in queues.thumbnailTasksByPath where !validPathKeys.contains(pathKey) {
            task.cancel()
        }
        HighlightPreviewCacheStore.retainOnly(
            validPathKeys: validPathKeys,
            previewSegmentsByPath: &highlightPreviewSegmentsByPath,
            tierByPath: &highlightTierByPath,
            excludedByPath: &excludedHighlightSegmentsByPath,
            thumbnailByPath: &thumbnailByPath
        )
        queues.highlightPreviewTasksByPath = queues.highlightPreviewTasksByPath.filter { validPathKeys.contains($0.key) }
        queues.pendingHighlightPreviewPaths = queues.pendingHighlightPreviewPaths.filter { validPathKeys.contains($0) }
        queues.thumbnailTasksByPath = queues.thumbnailTasksByPath.filter { validPathKeys.contains($0.key) }
        let selectedCount = selectedFileCount

        if pendingCount > 0 {
            statusMessage = "\(totalCount) file(s), \(selectedCount) selected \u{2022} scanned \(scannedCount)/\(totalCount)"
        } else {
            statusMessage = "\(totalCount) file(s), \(selectedCount) selected \u{2022} scanned \(scannedCount)/\(totalCount) \u{2022} ready"
        }
    }

    // MARK: - Export Orchestration

    private func runProcessing(for inputs: [URL], mode: ProcessingMode, outputTarget: OutputTarget) async {
        isProcessing = true
        progress = 0
        activeFileName = nil
        highlightSegmentLines = []
        highlightSegmentPreviewText = ""

        defer {
            isProcessing = false
            activeFileName = nil
        }

        switch mode {
        case .full:
            await runFullExports(inputs: inputs, outputTarget: outputTarget)
        case .highlights:
            await runHighlightsReelExport(inputs: inputs, outputTarget: outputTarget)
        }
    }

    func runFullExports(inputs: [URL], outputTarget: OutputTarget) async {
        guard !enforceBetaExpirationIfNeeded() else { return }
        let result = await exportWorkflow.runFullExports(
            inputs: inputs,
            outputTarget: outputTarget,
            overlayTimeOffsetMilliseconds: overlayTimeOffsetMilliseconds,
            hooks: makeExportWorkflowHooks()
        )
        applyExportWorkflowResult(result)
    }

    private func runHighlightsReelExport(inputs: [URL], outputTarget: OutputTarget) async {
        guard !enforceBetaExpirationIfNeeded() else { return }
        let result = await exportWorkflow.runHighlightsReelExport(
            inputs: inputs,
            outputTarget: outputTarget,
            selectedHighlightFilterMode: selectedHighlightFilterMode,
            overlayTimeOffsetMilliseconds: overlayTimeOffsetMilliseconds,
            isOverlayTimingDebugHUDEnabled: isOverlayTimingDebugHUDEnabled,
            includedSegments: { input, segments in
                self.includedSegments(for: input, from: segments)
            },
            hooks: makeExportWorkflowHooks()
        )
        applyExportWorkflowResult(result)
    }

    func mergeMaybeInterestingSession(
        maybeSession: TelemetrySession,
        bestSession: TelemetrySession
    ) -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier]) {
        telemetrySessionProvider.mergeMaybeInterestingSession(
            maybeSession: maybeSession,
            bestSession: bestSession
        )
    }

    private func makeExportWorkflowHooks() -> ExportWorkflowHooks {
        ExportWorkflowHooks(
            setStatusMessage: { message in
                self.statusMessage = message
            },
            setProgress: { progress in
                self.progress = progress
            },
            setActiveFileName: { fileName in
                self.activeFileName = fileName
            },
            setHighlightPreview: { lines, text in
                self.highlightSegmentLines = lines
                self.highlightSegmentPreviewText = text
            }
        )
    }

    private func applyExportWorkflowResult(_ result: ExportWorkflowResult) {
        statusMessage = result.statusMessage
        if let progress = result.progress {
            self.progress = progress
        }
        if let completion = result.completion {
            presentCompletion(
                title: completion.title,
                message: completion.message,
                outputURLs: completion.outputURLs
            )
        }
    }

    private func presentCompletion(title: String, message: String, outputURLs: [URL]) {
        completionSummary = ProcessingCompletionSummary(title: title, message: message, outputURLs: outputURLs)
        isCompletionAlertPresented = true
    }

    private func includedSegments(for input: URL, from segments: [PlannedSegment]) -> [PlannedSegment] {
        HighlightPreviewCacheStore.includedSegments(
            pathKey: input.standardizedFileURL.path,
            from: segments,
            excludedByPath: excludedHighlightSegmentsByPath
        )
    }

    private func pruneExcludedHighlights(for pathKey: String, segments: [PlannedSegment]) {
        HighlightPreviewCacheStore.pruneExcludedHighlights(
            for: pathKey,
            segments: segments,
            excludedByPath: &excludedHighlightSegmentsByPath
        )
    }

    @discardableResult
    private func enforceBetaExpirationIfNeeded() -> Bool {
        guard isBetaExpired else { return false }
        statusMessage = betaExpirationMessage
        return true
    }

    private struct WorkQueueState {
        var activeQuickScans = 0
        var activeHighlightPreviews = 0
        var pendingQuickScanPaths: [String] = []
        var pendingHighlightPreviewPaths: [String] = []
        var quickScanTasksByPath: [String: Task<Void, Never>] = [:]
        var highlightPreviewTasksByPath: [String: Task<Void, Never>] = [:]
        var highlightPreviewGeneration = 0
        var thumbnailTasksByPath: [String: Task<Void, Never>] = [:]

        mutating func cancelAll() {
            for task in quickScanTasksByPath.values {
                task.cancel()
            }
            for task in highlightPreviewTasksByPath.values {
                task.cancel()
            }
            for task in thumbnailTasksByPath.values {
                task.cancel()
            }

            activeQuickScans = 0
            activeHighlightPreviews = 0
            pendingQuickScanPaths.removeAll()
            pendingHighlightPreviewPaths.removeAll()
            quickScanTasksByPath.removeAll()
            highlightPreviewTasksByPath.removeAll()
            thumbnailTasksByPath.removeAll()
        }
    }
}
