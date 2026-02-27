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
    @ObservationIgnored private let fileDiscoveryService = MP4DiscoveryService()
    @ObservationIgnored private let exportService: any ExportServicing
    @ObservationIgnored private let thumbnailService = ThumbnailService()
    @ObservationIgnored private let maxConcurrentQuickScans = 2
    @ObservationIgnored private let maxConcurrentHighlightPreviews = 1
    @ObservationIgnored private let betaExpirationStatus: BetaExpirationStatus
    @ObservationIgnored private var activeQuickScans = 0
    @ObservationIgnored private var activeHighlightPreviews = 0
    @ObservationIgnored private var pendingQuickScanPaths: [String] = []
    @ObservationIgnored private var pendingHighlightPreviewPaths: [String] = []
    @ObservationIgnored private var quickScanTasksByPath: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var highlightPreviewTasksByPath: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var highlightPreviewGeneration = 0
    @ObservationIgnored private var thumbnailTasksByPath: [String: Task<Void, Never>] = [:]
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
        betaExpirationStatus: BetaExpirationStatus = .unrestricted
    ) {
        self.telemetryExtractor = telemetryExtractor ?? BasicTelemetryExtractionService()
        self.exportService = exportService ?? ExportService(outputPathService: OutputPathService())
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
        highlightPreviewGeneration += 1
        for task in highlightPreviewTasksByPath.values {
            task.cancel()
        }
        pendingHighlightPreviewPaths.removeAll()
        activeHighlightPreviews = 0
        highlightPreviewTasksByPath.removeAll()
        highlightPreviewSegmentsByPath.removeAll()
        highlightTierByPath.removeAll()
        excludedHighlightSegmentsByPath.removeAll()
    }

    func isHighlightSegmentIncluded(pathKey: String, segment: PlannedSegment) -> Bool {
        !excludedHighlightSegmentsByPath[pathKey, default: []].contains(segment.key)
    }

    func highlightTier(pathKey: String, segment: PlannedSegment) -> HighlightTier {
        highlightTierByPath[pathKey]?[segment.key] ?? .best
    }

    func toggleHighlightSegmentIncluded(pathKey: String, segment: PlannedSegment) {
        let key = segment.key
        var excluded = excludedHighlightSegmentsByPath[pathKey, default: []]
        if excluded.contains(key) {
            excluded.remove(key)
        } else {
            excluded.insert(key)
        }
        excludedHighlightSegmentsByPath[pathKey] = excluded
    }

    func requestThumbnail(for pathKey: String, preferredSecond: Double?) {
        guard thumbnailByPath[pathKey] == nil else { return }
        guard thumbnailTasksByPath[pathKey] == nil else { return }
        guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { return }
        guard case .done = file.quickScanStatus else { return }

        let fallbackSecond = file.quickStats?.durationSeconds.map { max(0, $0 * 0.25) } ?? 0
        let second = max(0, preferredSecond ?? fallbackSecond)
        let url = file.url

        let thumbnailService = self.thumbnailService
        let task = Task.detached(priority: .utility) {
            let imageData = await thumbnailService.renderThumbnailData(for: url, preferredSecond: second)
            await MainActor.run {
                self.thumbnailTasksByPath[pathKey] = nil
                guard let imageData, let image = NSImage(data: imageData) else { return }
                self.thumbnailByPath[pathKey] = image
            }
        }
        thumbnailTasksByPath[pathKey] = task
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
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.allowedContentTypes = [.mpeg4Movie]
        guard panel.runModal() == .OK else { return }
        addDroppedURLs(panel.urls)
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
        for task in quickScanTasksByPath.values { task.cancel() }
        for task in highlightPreviewTasksByPath.values { task.cancel() }
        for task in thumbnailTasksByPath.values { task.cancel() }
        quickScanTasksByPath.removeAll()
        highlightPreviewTasksByPath.removeAll()
        thumbnailTasksByPath.removeAll()
        pendingQuickScanPaths.removeAll()
        pendingHighlightPreviewPaths.removeAll()
        activeQuickScans = 0
        activeHighlightPreviews = 0
        withAnimation(.spring()) {
            droppedFiles.removeAll()
            selectedFilePathKeys.removeAll()
            highlightPreviewSegmentsByPath.removeAll()
            highlightTierByPath.removeAll()
            excludedHighlightSegmentsByPath.removeAll()
            thumbnailByPath.removeAll()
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

        guard let outputTarget = chooseOutputTarget(for: selected, mode: selectedMode) else {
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
        for key in pathKeys where !pendingQuickScanPaths.contains(key) && quickScanTasksByPath[key] == nil {
            pendingQuickScanPaths.append(key)
        }
        launchQueuedQuickScansIfPossible()
    }

    private func launchQueuedQuickScansIfPossible() {
        while activeQuickScans < maxConcurrentQuickScans, !pendingQuickScanPaths.isEmpty {
            let key = pendingQuickScanPaths.removeFirst()
            guard let file = droppedFiles.first(where: { $0.pathKey == key }) else { continue }
            guard quickScanTasksByPath[key] == nil else { continue }
            setQuickScanStatus(for: key, status: .scanning)
            activeQuickScans += 1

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
            quickScanTasksByPath[key] = task
        }
    }

    private func handleQuickScanFinished(for pathKey: String, result: Result<QuickTelemetryStats, Error>) {
        quickScanTasksByPath[pathKey] = nil
        activeQuickScans = max(0, activeQuickScans - 1)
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

        if activeQuickScans == 0 && pendingQuickScanPaths.isEmpty && !rejectedFileSummaries.isEmpty {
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
        guard highlightPreviewTasksByPath[pathKey] == nil else { return }
        guard !pendingHighlightPreviewPaths.contains(pathKey) else { return }
        guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { return }
        guard case .done = file.quickScanStatus else { return }

        pendingHighlightPreviewPaths.append(pathKey)
        launchQueuedHighlightPreviewsIfPossible()
    }

    private func launchQueuedHighlightPreviewsIfPossible() {
        while activeHighlightPreviews < maxConcurrentHighlightPreviews, !pendingHighlightPreviewPaths.isEmpty {
            let pathKey = pendingHighlightPreviewPaths.removeFirst()
            guard highlightPreviewSegmentsByPath[pathKey] == nil else { continue }
            guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { continue }
            guard case .done = file.quickScanStatus else { continue }

            activeHighlightPreviews += 1
            let selectedFilter = selectedHighlightFilterMode
            let generation = highlightPreviewGeneration
            let task = Task { [url = file.url, generation] in
                defer { self.handleHighlightPreviewFinished(for: pathKey) }
                do {
                    let preview = try await self.extractTelemetryForFilterWithTieringOffMain(
                        from: url,
                        filterMode: selectedFilter
                    )
                    guard !Task.isCancelled else { return }
                    guard generation == self.highlightPreviewGeneration else { return }
                    guard self.droppedFiles.contains(where: { $0.pathKey == pathKey }) else { return }
                    self.highlightPreviewSegmentsByPath[pathKey] = preview.session.highlightSegments
                    self.highlightTierByPath[pathKey] = preview.tierBySegmentKey
                    self.pruneExcludedHighlights(for: pathKey, segments: preview.session.highlightSegments)
                } catch {
                    return
                }
            }
            highlightPreviewTasksByPath[pathKey] = task
        }
    }

    private func handleHighlightPreviewFinished(for pathKey: String) {
        highlightPreviewTasksByPath[pathKey] = nil
        activeHighlightPreviews = max(0, activeHighlightPreviews - 1)
        launchQueuedHighlightPreviewsIfPossible()
    }

    private func cancelWork(for pathKey: String) {
        if let task = quickScanTasksByPath[pathKey] {
            task.cancel()
            quickScanTasksByPath[pathKey] = nil
            activeQuickScans = max(0, activeQuickScans - 1)
        }
        if let task = highlightPreviewTasksByPath[pathKey] {
            task.cancel()
            highlightPreviewTasksByPath[pathKey] = nil
            activeHighlightPreviews = max(0, activeHighlightPreviews - 1)
        }
        if let task = thumbnailTasksByPath[pathKey] {
            task.cancel()
            thumbnailTasksByPath[pathKey] = nil
        }

        pendingQuickScanPaths.removeAll { $0 == pathKey }
        pendingHighlightPreviewPaths.removeAll { $0 == pathKey }
        highlightPreviewSegmentsByPath[pathKey] = nil
        highlightTierByPath[pathKey] = nil
        excludedHighlightSegmentsByPath[pathKey] = nil
        thumbnailByPath[pathKey] = nil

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
        for (pathKey, task) in highlightPreviewTasksByPath where !validPathKeys.contains(pathKey) {
            task.cancel()
        }
        for (pathKey, task) in thumbnailTasksByPath where !validPathKeys.contains(pathKey) {
            task.cancel()
        }
        highlightPreviewSegmentsByPath = highlightPreviewSegmentsByPath.filter { validPathKeys.contains($0.key) }
        highlightTierByPath = highlightTierByPath.filter { validPathKeys.contains($0.key) }
        excludedHighlightSegmentsByPath = excludedHighlightSegmentsByPath.filter { validPathKeys.contains($0.key) }
        highlightPreviewTasksByPath = highlightPreviewTasksByPath.filter { validPathKeys.contains($0.key) }
        pendingHighlightPreviewPaths = pendingHighlightPreviewPaths.filter { validPathKeys.contains($0) }
        thumbnailByPath = thumbnailByPath.filter { validPathKeys.contains($0.key) }
        thumbnailTasksByPath = thumbnailTasksByPath.filter { validPathKeys.contains($0.key) }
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
        let total = Double(inputs.count)
        var successCount = 0
        var failureCount = 0
        var exportedURLs: [URL] = []
        var usedOutputPaths: Set<String> = []
        var didCancel = false

        for (index, input) in inputs.enumerated() {
            if Task.isCancelled {
                didCancel = true
                break
            }
            let sequence = index + 1
            activeFileName = input.lastPathComponent
            statusMessage = "Processing \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
            let fileBase = Double(index) / total
            let fileWeight = 1.0 / total

            do {
                try Task.checkCancellation()
                let outputURL = try exportService.buildOutputURL(
                    for: input,
                    mode: .full,
                    outputTarget: outputTarget,
                    isSingleInput: inputs.count == 1,
                    usedOutputPaths: &usedOutputPaths
                )
                let telemetry = try await extractTelemetryOffMain(from: input, filterMode: .onlyBest)
                let overlayOptions = HighlightsOverlayOptions(
                    timeOffsetSeconds: overlayTimeOffsetMilliseconds / 1000.0,
                    debugHUDEnabled: false
                )
                try await exportService.exportFullVideoWithOverlay(
                    inputURL: input,
                    overlaySamplesByDecisecond: telemetry.overlaySamplesByDecisecond,
                    overlayOptions: overlayOptions,
                    outputURL: outputURL,
                    onProgress: { [weak self] pct in
                        self?.updateExportProgress(
                            fileProgress: pct,
                            inputName: input.lastPathComponent,
                            sequence: sequence,
                            totalInputs: inputs.count,
                            base: fileBase,
                            weight: fileWeight
                        )
                    }
                )
                try Task.checkCancellation()
                exportedURLs.append(outputURL)
                successCount += 1
                progress = Double(sequence) / total
                statusMessage = "Exported: \(outputURL.lastPathComponent)"
            } catch is CancellationError {
                didCancel = true
                break
            } catch {
                failureCount += 1
                progress = Double(sequence) / total
                statusMessage = "Skipped \(input.lastPathComponent): \(error.localizedDescription)"
            }
        }

        if didCancel || Task.isCancelled {
            if successCount > 0 {
                statusMessage = "Export canceled after \(successCount) file(s)"
                presentCompletion(
                    title: "Export Canceled",
                    message: "Canceled after exporting \(successCount) file(s).",
                    outputURLs: exportedURLs
                )
            } else {
                statusMessage = "Export canceled"
            }
            return
        }

        progress = 1
        if failureCount == 0 {
            statusMessage = "Done: \(successCount) full file(s) exported"
        } else {
            statusMessage = "Done: \(successCount) exported, \(failureCount) failed"
        }

        if successCount > 0 {
            presentCompletion(
                title: "Export Complete",
                message: failureCount == 0
                    ? "Exported \(successCount) full video file(s)."
                    : "Exported \(successCount) file(s). \(failureCount) file(s) failed.",
                outputURLs: exportedURLs
            )
        }
    }

    private func runHighlightsReelExport(inputs: [URL], outputTarget: OutputTarget) async {
        guard !enforceBetaExpirationIfNeeded() else { return }
        do {
            try Task.checkCancellation()
            let outputURL = try exportService.buildHighlightsReelOutputURL(from: outputTarget)
            var reelInputs: [HighlightsReelInput] = []
            var previewLines: [String] = []
            let overlayOptions = HighlightsOverlayOptions(
                timeOffsetSeconds: overlayTimeOffsetMilliseconds / 1000.0,
                debugHUDEnabled: isOverlayTimingDebugHUDEnabled
            )

            for (index, input) in inputs.enumerated() {
                try Task.checkCancellation()
                let sequence = index + 1
                activeFileName = input.lastPathComponent
                statusMessage = "Analyzing \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
                let scanProgress = Double(index) / Double(max(1, inputs.count))
                progress = 0.05 + (scanProgress * 0.35)

                do {
                    let preview = try await extractTelemetryForFilterWithTieringOffMain(
                        from: input,
                        filterMode: selectedHighlightFilterMode
                    )
                    let session = preview.session
                    let includedSegments = includedSegments(for: input, from: session.highlightSegments)
                    if !includedSegments.isEmpty {
                        reelInputs.append(
                            HighlightsReelInput(
                                inputURL: input,
                                highlightSegments: includedSegments,
                                overlaySamplesByDecisecond: session.overlaySamplesByDecisecond
                            )
                        )
                        previewLines.append("[\(input.lastPathComponent)]")
                        previewLines.append("Included \(includedSegments.count) of \(session.highlightSegments.count) highlight(s)")
                        previewLines.append(contentsOf: renderPreviewLines(for: includedSegments))
                        previewLines.append("")
                    }
                } catch {
                    previewLines.append("[\(input.lastPathComponent)] Skipped: \(error.localizedDescription)")
                    previewLines.append("")
                }

                let completedProgress = Double(sequence) / Double(max(1, inputs.count))
                progress = 0.05 + (completedProgress * 0.35)
                try Task.checkCancellation()
                await Task.yield()
            }

            activeFileName = nil
            let previewText = previewLines.joined(separator: "\n")
            progress = 0.45

            try Task.checkCancellation()
            guard !reelInputs.isEmpty else {
                throw ExportError.noHighlightsSelected
            }

            highlightSegmentLines = previewLines
            highlightSegmentPreviewText = previewText
            try await exportService.exportHighlightsReel(
                inputs: reelInputs,
                overlayOptions: overlayOptions,
                outputURL: outputURL,
                onProgress: { [weak self] pct in
                    let bounded = min(1, max(0, pct))
                    self?.progress = 0.45 + (bounded * 0.55)
                    self?.statusMessage = String(format: "Building highlights reel %.0f%%", bounded * 100)
                }
            )

            try Task.checkCancellation()
            progress = 1
            statusMessage = "Done: \(outputURL.lastPathComponent)"
            presentCompletion(
                title: "Highlights Reel Ready",
                message: "Created one highlights reel from \(inputs.count) selected file(s).",
                outputURLs: [outputURL]
            )
        } catch is CancellationError {
            statusMessage = "Highlights reel export canceled"
        } catch {
            progress = 1
            statusMessage = "Highlights reel failed: \(error.localizedDescription)"
        }
    }

    private func extractTelemetryOffMain(
        from input: URL,
        filterMode: HighlightFilterMode
    ) async throws -> TelemetrySession {
        let extractor = telemetryExtractor
        let extractionTask = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try await extractor.extract(from: input, filterMode: filterMode)
        }
        return try await withTaskCancellationHandler {
            try await extractionTask.value
        } onCancel: {
            extractionTask.cancel()
        }
    }

    private func extractMaybeAndBestOffMain(
        from input: URL
    ) async throws -> (maybe: TelemetrySession, best: TelemetrySession) {
        let extractor = telemetryExtractor
        let extractionTask = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try await extractor.extractMaybeAndBest(from: input)
        }
        return try await withTaskCancellationHandler {
            try await extractionTask.value
        } onCancel: {
            extractionTask.cancel()
        }
    }

    private func extractTelemetryForFilterWithTieringOffMain(
        from input: URL,
        filterMode: HighlightFilterMode
    ) async throws -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier]) {
        switch filterMode {
        case .onlyBest:
            let session = try await extractTelemetryOffMain(from: input, filterMode: .onlyBest)
            let tiers = Dictionary(uniqueKeysWithValues: session.highlightSegments.map { ($0.key, HighlightTier.best) })
            return (session: session, tierBySegmentKey: tiers)
        case .maybeInteresting:
            let pair = try await extractMaybeAndBestOffMain(from: input)
            let maybeSession = pair.maybe
            let bestSession = pair.best
            return mergeMaybeInterestingSession(maybeSession: maybeSession, bestSession: bestSession)
        }
    }

    func mergeMaybeInterestingSession(
        maybeSession: TelemetrySession,
        bestSession: TelemetrySession
    ) -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier]) {
        var mergedByKey: [PlannedSegmentKey: PlannedSegment] = [:]
        for segment in maybeSession.highlightSegments {
            mergedByKey[segment.key] = segment
        }
        for segment in bestSession.highlightSegments {
            mergedByKey[segment.key] = segment
        }

        let bestKeys = Set(bestSession.highlightSegments.map(\.key))
        let sortedSegments = mergedByKey.values.sorted {
            if $0.startSecond == $1.startSecond {
                return $0.endSecond < $1.endSecond
            }
            return $0.startSecond < $1.startSecond
        }
        let mergedSegments = makeNonOverlappingSegments(from: sortedSegments, bestKeys: bestKeys)

        let tiers = Dictionary(uniqueKeysWithValues: mergedSegments.map { segment in
            (segment.key, bestKeys.contains(segment.key) ? HighlightTier.best : HighlightTier.maybeAdditional)
        })

        let mergedSession = TelemetrySession(
            inputURL: maybeSession.inputURL,
            fileSizeBytes: maybeSession.fileSizeBytes,
            highlightSegmentLines: renderPreviewLines(for: mergedSegments),
            highlightSegments: mergedSegments,
            overlaySamplesByDecisecond: maybeSession.overlaySamplesByDecisecond
        )
        return (session: mergedSession, tierBySegmentKey: tiers)
    }

    private func makeNonOverlappingSegments(
        from sortedSegments: [PlannedSegment],
        bestKeys: Set<PlannedSegmentKey>
    ) -> [PlannedSegment] {
        var selected: [PlannedSegment] = []

        for segment in sortedSegments {
            guard let last = selected.last else {
                selected.append(segment)
                continue
            }

            if segment.startSecond <= last.endSecond {
                if isSegment(segment, preferredOver: last, bestKeys: bestKeys) {
                    selected[selected.count - 1] = segment
                }
            } else {
                selected.append(segment)
            }
        }

        return selected
    }

    private func isSegment(
        _ candidate: PlannedSegment,
        preferredOver existing: PlannedSegment,
        bestKeys: Set<PlannedSegmentKey>
    ) -> Bool {
        let candidateIsBest = bestKeys.contains(candidate.key)
        let existingIsBest = bestKeys.contains(existing.key)
        if candidateIsBest != existingIsBest {
            return candidateIsBest && !existingIsBest
        }

        if candidate.totalScore != existing.totalScore {
            return candidate.totalScore > existing.totalScore
        }

        if candidate.durationSeconds != existing.durationSeconds {
            return candidate.durationSeconds > existing.durationSeconds
        }

        if candidate.peakScore != existing.peakScore {
            return candidate.peakScore > existing.peakScore
        }

        if candidate.startSecond != existing.startSecond {
            return candidate.startSecond < existing.startSecond
        }

        return candidate.endSecond < existing.endSecond
    }

    private func updateExportProgress(
        fileProgress: Double,
        inputName: String,
        sequence: Int,
        totalInputs: Int,
        base: Double,
        weight: Double
    ) {
        let bounded = min(1, max(0, fileProgress))
        progress = base + (bounded * weight)
        statusMessage = String(
            format: "Exporting %@ (%d/%d) %.0f%%",
            inputName,
            sequence,
            totalInputs,
            bounded * 100
        )
    }

    private func presentCompletion(title: String, message: String, outputURLs: [URL]) {
        completionSummary = ProcessingCompletionSummary(title: title, message: message, outputURLs: outputURLs)
        isCompletionAlertPresented = true
    }

    private func includedSegments(for input: URL, from segments: [PlannedSegment]) -> [PlannedSegment] {
        let pathKey = input.standardizedFileURL.path
        let excluded = excludedHighlightSegmentsByPath[pathKey, default: []]
        guard !excluded.isEmpty else { return segments }
        return segments.filter { !excluded.contains($0.key) }
    }

    private func renderPreviewLines(for segments: [PlannedSegment]) -> [String] {
        if segments.isEmpty {
            return ["No highlight segments selected from current score threshold"]
        }
        var lines: [String] = []
        for (index, segment) in segments.enumerated() {
            lines.append(
                String(
                    format: "#%02d start=%4ds end=%4ds duration=%3ds total=%7.3f avg=%6.3f peak=%6.3f",
                    index + 1,
                    segment.startSecond,
                    segment.endSecond,
                    segment.durationSeconds,
                    segment.totalScore,
                    segment.averageScore,
                    segment.peakScore
                )
            )
        }
        let totalDuration = segments.reduce(0) { $0 + $1.durationSeconds }
        lines.append("summary segments=\(segments.count) total_duration=\(totalDuration)s")
        return lines
    }

    private func pruneExcludedHighlights(for pathKey: String, segments: [PlannedSegment]) {
        let validKeys = Set(segments.map(\.key))
        guard !validKeys.isEmpty else {
            excludedHighlightSegmentsByPath[pathKey] = nil
            return
        }

        let filtered = excludedHighlightSegmentsByPath[pathKey, default: []]
            .intersection(validKeys)
        excludedHighlightSegmentsByPath[pathKey] = filtered.isEmpty ? nil : filtered
    }

    private func chooseOutputTarget(for inputs: [URL], mode: ProcessingMode) -> OutputTarget? {
        if mode == .highlights {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = exportService.defaultHighlightsReelOutputName(for: inputs)
            panel.title = "Save Highlights Reel"
            panel.message = "Choose where to save the combined highlights reel"
            return panel.runModal() == .OK ? panel.url.map(OutputTarget.singleFile) : nil
        }

        if inputs.count == 1 {
            let input = inputs[0]
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = mode.defaultOutputName(for: input)
            panel.title = "Save Output"
            panel.message = "Choose where to save the exported video"
            return panel.runModal() == .OK ? panel.url.map(OutputTarget.singleFile) : nil
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Output Folder"
        panel.message = "One output file will be written per input file"

        guard panel.runModal() == .OK, let folderURL = panel.urls.first else {
            return nil
        }
        return .folder(folderURL)
    }

    @discardableResult
    private func enforceBetaExpirationIfNeeded() -> Bool {
        guard isBetaExpired else { return false }
        statusMessage = betaExpirationMessage
        return true
    }
}
