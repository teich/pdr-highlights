import AVFoundation
import Combine
import Foundation
import AppKit
import CoreImage

@MainActor
final class AppViewModel: ObservableObject {
    @Published var selectedMode: ProcessingMode = .highlights
    @Published var selectedHighlightFilterMode: HighlightFilterMode = .onlyBest
    @Published var droppedFiles: [DroppedFileItem] = []
    @Published var isDropTargeted = false
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var statusMessage = "Drop MP4 files to begin"
    @Published var activeFileName: String?
    @Published var highlightSegmentLines: [String] = []
    @Published var highlightSegmentPreviewText = ""
    @Published var selectedFilePathKeys: Set<String> = []
    @Published var completionSummary: ProcessingCompletionSummary?
    @Published var isCompletionAlertPresented = false
    @Published private(set) var highlightPreviewSegmentsByPath: [String: [PlannedSegment]] = [:]
    @Published private(set) var thumbnailByPath: [String: NSImage] = [:]

    private let telemetryExtractor: TelemetryExtractionService = BasicTelemetryExtractionService()
    private let maxConcurrentQuickScans = 2
    private let maxConcurrentHighlightPreviews = 1
    private var activeQuickScans = 0
    private var activeHighlightPreviews = 0
    private var pendingQuickScanPaths: [String] = []
    private var pendingHighlightPreviewPaths: [String] = []
    private var quickScanTasksByPath: [String: Task<Void, Never>] = [:]
    private var highlightPreviewTasksByPath: [String: Task<Void, Never>] = [:]
    private var thumbnailTasksByPath: [String: Task<Void, Never>] = [:]
    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()
    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter
    }()

    var selectedFileCount: Int {
        droppedFiles.reduce(into: 0) { count, file in
            if selectedFilePathKeys.contains(file.pathKey) {
                count += 1
            }
        }
    }

    var selectedInputURLs: [URL] {
        droppedFiles
            .filter { selectedFilePathKeys.contains($0.pathKey) }
            .map(\.url)
    }

    var processedFiles: [DroppedFileItem] {
        droppedFiles.filter {
            if case .done = $0.quickScanStatus {
                return true
            }
            if case .failed = $0.quickScanStatus {
                return true
            }
            return false
        }
    }

    var processingFiles: [DroppedFileItem] {
        droppedFiles.filter {
            if case .scanning = $0.quickScanStatus {
                return true
            }
            return false
        }
    }

    var pendingFiles: [DroppedFileItem] {
        droppedFiles.filter {
            if case .pending = $0.quickScanStatus {
                return true
            }
            return false
        }
    }

    var goButtonTitle: String {
        isProcessing ? "Exporting…" : "Export"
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
        guard selectedFileCount > 0 else { return "—" }
        let knownDurations = selectedQuickStats.compactMap(\.durationSeconds)
        guard !knownDurations.isEmpty else { return "Calculating…" }

        let totalSeconds = knownDurations.reduce(0, +)
        let formatted = Self.durationFormatter.string(from: totalSeconds) ?? "\(Int(totalSeconds))s"
        let pendingCount = selectedFileCount - knownDurations.count
        if pendingCount > 0 {
            return "\(formatted) (\(pendingCount) pending)"
        }
        return formatted
    }

    var planSizeSummary: String {
        guard selectedFileCount > 0 else { return "—" }
        guard !selectedQuickStats.isEmpty else { return "Calculating…" }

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
        guard selectedFileCount > 0 else { return "—" }
        guard !selectedQuickStats.isEmpty else { return "Calculating…" }

        let totalWOT = selectedQuickStats.reduce(0.0) { $0 + $1.wotSeconds }
        let pendingCount = selectedFileCount - selectedQuickStats.count
        let base = String(format: "%.1f s", totalWOT)
        if pendingCount > 0 {
            return "\(base) + pending"
        }
        return base
    }

    var planPeakSpeedSummary: String {
        guard selectedFileCount > 0 else { return "—" }
        guard let maxSpeed = selectedQuickStats.map(\.maxSpeedMPH).max() else { return "Calculating…" }

        let pendingCount = selectedFileCount - selectedQuickStats.count
        let base = String(format: "%.0f mph", maxSpeed)
        if pendingCount > 0 {
            return "\(base) + pending"
        }
        return base
    }

    private var selectedQuickStats: [QuickTelemetryStats] {
        droppedFiles
            .filter { selectedFilePathKeys.contains($0.pathKey) }
            .compactMap(\.quickStats)
    }

    func addDroppedURLs(_ urls: [URL]) {
        var collected: [URL] = []

        for url in urls {
            if url.hasDirectoryPath {
                collected.append(contentsOf: discoverMP4Files(in: url))
            } else if url.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame {
                collected.append(url)
            }
        }

        if collected.isEmpty {
            statusMessage = "No MP4 files found in drop"
            return
        }

        let currentByPath = Dictionary(uniqueKeysWithValues: droppedFiles.map { ($0.pathKey, $0) })
        let deduped = dedupeByPath(collected)
        var newlyAddedPaths: [String] = []
        var merged = currentByPath

        for url in deduped {
            let key = url.standardizedFileURL.path
            guard merged[key] == nil else { continue }
            merged[key] = DroppedFileItem(url: url)
            newlyAddedPaths.append(key)
        }

        droppedFiles = merged.values.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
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

    func requestHighlightPreview(for pathKey: String) {
        guard highlightPreviewSegmentsByPath[pathKey] == nil else { return }
        enqueueHighlightPreview(for: pathKey)
    }

    func invalidateHighlightPreviewCache() {
        for task in highlightPreviewTasksByPath.values {
            task.cancel()
        }
        pendingHighlightPreviewPaths.removeAll()
        activeHighlightPreviews = 0
        highlightPreviewTasksByPath.removeAll()
        highlightPreviewSegmentsByPath.removeAll()
    }

    func requestThumbnail(for pathKey: String, preferredSecond: Double?) {
        guard thumbnailByPath[pathKey] == nil else { return }
        guard thumbnailTasksByPath[pathKey] == nil else { return }
        guard let file = droppedFiles.first(where: { $0.pathKey == pathKey }) else { return }
        guard case .done = file.quickScanStatus else { return }

        let fallbackSecond = file.quickStats?.durationSeconds.map { max(0, $0 * 0.25) } ?? 0
        let second = max(0, preferredSecond ?? fallbackSecond)
        let url = file.url

        let task = Task.detached(priority: .utility) {
            let imageData = Self.renderThumbnailData(for: url, preferredSecond: second)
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

    func removeFile(pathKey: String) {
        guard !isProcessing else { return }
        cancelWork(for: pathKey)
        droppedFiles.removeAll { $0.pathKey == pathKey }
        selectedFilePathKeys.remove(pathKey)
        updateReadyStatus()
    }

    func reanalyzeFile(pathKey: String) {
        guard !isProcessing else { return }
        guard let index = droppedFiles.firstIndex(where: { $0.pathKey == pathKey }) else { return }

        cancelWork(for: pathKey)
        droppedFiles[index].quickScanStatus = .pending
        enqueueQuickScans(for: [pathKey])
        updateReadyStatus()
    }

    func clearFiles() {
        guard !isProcessing else { return }
        for task in quickScanTasksByPath.values {
            task.cancel()
        }
        for task in highlightPreviewTasksByPath.values {
            task.cancel()
        }
        for task in thumbnailTasksByPath.values {
            task.cancel()
        }
        quickScanTasksByPath.removeAll()
        highlightPreviewTasksByPath.removeAll()
        thumbnailTasksByPath.removeAll()
        pendingQuickScanPaths.removeAll()
        pendingHighlightPreviewPaths.removeAll()
        activeQuickScans = 0
        activeHighlightPreviews = 0
        droppedFiles.removeAll()
        selectedFilePathKeys.removeAll()
        highlightPreviewSegmentsByPath.removeAll()
        thumbnailByPath.removeAll()
        progress = 0
        activeFileName = nil
        highlightSegmentLines = []
        highlightSegmentPreviewText = ""
        completionSummary = nil
        isCompletionAlertPresented = false
        statusMessage = "Drop MP4 files to begin"
    }

    func process() {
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

        Task {
            await runProcessing(for: selected, mode: selectedMode, outputTarget: outputTarget)
        }
    }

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
        }
        updateReadyStatus()
        launchQueuedQuickScansIfPossible()
    }

    private func setQuickScanStatus(for pathKey: String, status: QuickScanStatus) {
        guard let index = droppedFiles.firstIndex(where: { $0.pathKey == pathKey }) else { return }
        droppedFiles[index].quickScanStatus = status
    }

    private func updateReadyStatus() {
        let totalCount = droppedFiles.count
        let scannedCount = droppedFiles.reduce(into: 0) { count, file in
            if case .done = file.quickScanStatus {
                count += 1
            } else if case .failed = file.quickScanStatus {
                count += 1
            }
        }
        let pendingCount = droppedFiles.reduce(into: 0) { count, file in
            if case .pending = file.quickScanStatus {
                count += 1
            } else if case .scanning = file.quickScanStatus {
                count += 1
            }
        }

        if totalCount == 0 {
            statusMessage = "Drop MP4 files to begin"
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
        highlightPreviewTasksByPath = highlightPreviewTasksByPath.filter { validPathKeys.contains($0.key) }
        pendingHighlightPreviewPaths = pendingHighlightPreviewPaths.filter { validPathKeys.contains($0) }
        thumbnailByPath = thumbnailByPath.filter { validPathKeys.contains($0.key) }
        thumbnailTasksByPath = thumbnailTasksByPath.filter { validPathKeys.contains($0.key) }
        let selectedCount = selectedFileCount

        if pendingCount > 0 {
            statusMessage = "\(totalCount) file(s), \(selectedCount) selected • scanned \(scannedCount)/\(totalCount)"
        } else {
            statusMessage = "\(totalCount) file(s), \(selectedCount) selected • scanned \(scannedCount)/\(totalCount) • ready"
        }
    }

    private func runProcessing(for inputs: [URL], mode: ProcessingMode, outputTarget: OutputTarget) async {
        isProcessing = true
        progress = 0
        activeFileName = nil
        highlightSegmentLines = []
        highlightSegmentPreviewText = ""

        defer {
            isProcessing = false
        }

        switch mode {
        case .full:
            await runFullExports(inputs: inputs, outputTarget: outputTarget)
        case .highlights:
            await runHighlightsReelExport(inputs: inputs, outputTarget: outputTarget)
        }
    }

    private func runFullExports(inputs: [URL], outputTarget: OutputTarget) async {
        let total = Double(inputs.count)
        var successCount = 0
        var failureCount = 0
        var exportedURLs: [URL] = []

        for (index, input) in inputs.enumerated() {
            let sequence = index + 1
            activeFileName = input.lastPathComponent
            statusMessage = "Processing \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
            let fileBase = Double(index) / total
            let fileWeight = 1.0 / total

            do {
                let outputURL = try buildOutputURL(for: input, mode: .full, outputTarget: outputTarget, isSingleInput: inputs.count == 1)
                try await exportFullVideo(
                    inputURL: input,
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
                exportedURLs.append(outputURL)
                successCount += 1
                progress = Double(sequence) / total
                statusMessage = "Exported: \(outputURL.lastPathComponent)"
            } catch {
                failureCount += 1
                progress = Double(sequence) / total
                statusMessage = "Skipped \(input.lastPathComponent): \(error.localizedDescription)"
            }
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
        do {
            let outputURL = try buildHighlightsReelOutputURL(from: outputTarget)
            var reelInputs: [HighlightsReelInput] = []
            var previewLines: [String] = []

            for (index, input) in inputs.enumerated() {
                let sequence = index + 1
                activeFileName = input.lastPathComponent
                statusMessage = "Analyzing \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
                let scanProgress = Double(index) / Double(max(1, inputs.count))
                progress = 0.05 + (scanProgress * 0.35)

                let session = try await extractTelemetryOffMain(
                    from: input,
                    filterMode: selectedHighlightFilterMode
                )
                if !session.highlightSegments.isEmpty {
                    reelInputs.append(
                        HighlightsReelInput(
                            inputURL: input,
                            highlightSegments: session.highlightSegments,
                            overlaySamplesByDecisecond: session.overlaySamplesByDecisecond
                        )
                    )
                    previewLines.append("[\(input.lastPathComponent)]")
                    previewLines.append(contentsOf: session.highlightSegmentLines)
                    previewLines.append("")
                }

                let completedProgress = Double(sequence) / Double(max(1, inputs.count))
                progress = 0.05 + (completedProgress * 0.35)
                await Task.yield()
            }

            activeFileName = nil
            let previewText = previewLines.joined(separator: "\n")
            progress = 0.45

            guard !reelInputs.isEmpty else {
                throw ExportError.noHighlightsSelected
            }

            highlightSegmentLines = previewLines
            highlightSegmentPreviewText = previewText
            try await exportHighlightsReel(
                inputs: reelInputs,
                outputURL: outputURL,
                onProgress: { [weak self] pct in
                    let bounded = min(1, max(0, pct))
                    self?.progress = 0.45 + (bounded * 0.55)
                    self?.statusMessage = String(format: "Building highlights reel %.0f%%", bounded * 100)
                }
            )

            progress = 1
            statusMessage = "Done: \(outputURL.lastPathComponent)"
            presentCompletion(
                title: "Highlights Reel Ready",
                message: "Created one highlights reel from \(inputs.count) selected file(s).",
                outputURLs: [outputURL]
            )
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
        let selectedFilter = filterMode
        return try await Task.detached(priority: .utility) {
            try await extractor.extract(from: input, filterMode: selectedFilter)
        }.value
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

    private func exportFullVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        let preset = AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ExportError.exportSessionUnavailable
        }

        session.shouldOptimizeForNetworkUse = false
        let outputType: AVFileType = session.supportedFileTypes.contains(.mp4)
            ? .mp4
            : (session.supportedFileTypes.first ?? .mp4)

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    private func exportHighlightsVideo(
        inputURL: URL,
        segments: [PlannedSegment],
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        let duration = try await asset.load(.duration)

        let sourceVideoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = sourceVideoTracks.first else {
            throw ExportError.missingVideoTrack
        }
        let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ExportError.compositionTrackFailed
        }
        compositionVideo.preferredTransform = try await sourceVideo.load(.preferredTransform)

        let compositionAudio: AVMutableCompositionTrack?
        if sourceAudio != nil {
            compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        } else {
            compositionAudio = nil
        }

        var cursor = CMTime.zero
        var timelineSegments: [HighlightTimelineSegment] = []
        for segment in segments {
            let start = CMTime(seconds: Double(segment.startSecond), preferredTimescale: 600)
            let endInclusive = CMTime(seconds: Double(segment.endSecond + 1), preferredTimescale: 600)
            let clampedStart = CMTimeMaximum(.zero, CMTimeMinimum(start, duration))
            let clampedEnd = CMTimeMaximum(clampedStart, CMTimeMinimum(endInclusive, duration))
            let range = CMTimeRange(start: clampedStart, end: clampedEnd)
            if range.duration <= .zero { continue }

            let outputStart = cursor
            try compositionVideo.insertTimeRange(range, of: sourceVideo, at: cursor)
            if let sourceAudio, let compositionAudio {
                try compositionAudio.insertTimeRange(range, of: sourceAudio, at: cursor)
            }
            cursor = cursor + range.duration
            timelineSegments.append(
                HighlightTimelineSegment(
                    outputStartSeconds: outputStart.seconds,
                    outputEndSeconds: cursor.seconds,
                    sourceStartSeconds: Double(segment.startSecond),
                    sampleSourceIndex: 0
                )
            )
        }

        if cursor <= .zero {
            throw ExportError.noHighlightsSelected
        }

        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.exportSessionUnavailable
        }

        session.shouldOptimizeForNetworkUse = false
        let outputType: AVFileType = session.supportedFileTypes.contains(.mp4)
            ? .mp4
            : (session.supportedFileTypes.first ?? .mp4)

        session.videoComposition = try await buildHighlightOverlayComposition(
            asset: composition,
            timelineSegments: timelineSegments,
            sampleSources: [overlaySamplesByDecisecond]
        )

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    private func exportHighlightsReel(
        inputs: [HighlightsReelInput],
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ExportError.compositionTrackFailed
        }
        let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)

        var cursor = CMTime.zero
        var timelineSegments: [HighlightTimelineSegment] = []
        var sampleSources: [[Int: OverlayTelemetrySample]] = []

        for (sourceIndex, reelInput) in inputs.enumerated() {
            sampleSources.append(reelInput.overlaySamplesByDecisecond)
            let asset = AVURLAsset(url: reelInput.inputURL)
            let duration = try await asset.load(.duration)
            let sourceVideoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let sourceVideo = sourceVideoTracks.first else {
                throw ExportError.missingVideoTrack
            }

            if sourceIndex == 0 {
                compositionVideo.preferredTransform = try await sourceVideo.load(.preferredTransform)
            }

            let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first
            for segment in reelInput.highlightSegments {
                let start = CMTime(seconds: Double(segment.startSecond), preferredTimescale: 600)
                let endInclusive = CMTime(seconds: Double(segment.endSecond + 1), preferredTimescale: 600)
                let clampedStart = CMTimeMaximum(.zero, CMTimeMinimum(start, duration))
                let clampedEnd = CMTimeMaximum(clampedStart, CMTimeMinimum(endInclusive, duration))
                let range = CMTimeRange(start: clampedStart, end: clampedEnd)
                if range.duration <= .zero { continue }

                let outputStart = cursor
                try compositionVideo.insertTimeRange(range, of: sourceVideo, at: cursor)
                if let sourceAudio, let compositionAudio {
                    try compositionAudio.insertTimeRange(range, of: sourceAudio, at: cursor)
                }

                cursor = cursor + range.duration
                timelineSegments.append(
                    HighlightTimelineSegment(
                        outputStartSeconds: outputStart.seconds,
                        outputEndSeconds: cursor.seconds,
                        sourceStartSeconds: Double(segment.startSecond),
                        sampleSourceIndex: sourceIndex
                    )
                )

                if timelineSegments.count.isMultiple(of: 24) {
                    await Task.yield()
                }
            }

            await Task.yield()
        }

        if cursor <= .zero {
            throw ExportError.noHighlightsSelected
        }

        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.exportSessionUnavailable
        }

        session.shouldOptimizeForNetworkUse = false
        let outputType: AVFileType = session.supportedFileTypes.contains(.mp4)
            ? .mp4
            : (session.supportedFileTypes.first ?? .mp4)

        session.videoComposition = try await buildHighlightOverlayComposition(
            asset: composition,
            timelineSegments: timelineSegments,
            sampleSources: sampleSources
        )

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    private func buildHighlightOverlayComposition(
        asset: AVAsset,
        timelineSegments: [HighlightTimelineSegment],
        sampleSources: [[Int: OverlayTelemetrySample]]
    ) async throws -> AVVideoComposition {
        try await AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let sourceImage = request.sourceImage
            let outputSeconds = request.compositionTime.seconds

            guard let mapped = Self.mapSourceSeconds(
                forOutputSeconds: outputSeconds,
                timelineSegments: timelineSegments
            ),
            mapped.sampleSourceIndex >= 0,
            mapped.sampleSourceIndex < sampleSources.count,
            let sample = Self.renderSampleAtSourceSeconds(
                mapped.sourceSeconds,
                from: sampleSources[mapped.sampleSourceIndex]
            )
            else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            guard let hud = Self.renderOverlayImage(sample: sample, extent: sourceImage.extent) else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            request.finish(with: hud.composited(over: sourceImage), context: nil)
        })
    }

    private nonisolated static func mapSourceSeconds(
        forOutputSeconds outputSeconds: Double,
        timelineSegments: [HighlightTimelineSegment]
    ) -> MappedSourcePoint? {
        for segment in timelineSegments {
            if outputSeconds >= segment.outputStartSeconds, outputSeconds < segment.outputEndSeconds {
                let offset = max(0, outputSeconds - segment.outputStartSeconds)
                return MappedSourcePoint(
                    sourceSeconds: segment.sourceStartSeconds + offset,
                    sampleSourceIndex: segment.sampleSourceIndex
                )
            }
        }
        return nil
    }

    private nonisolated static func renderSampleAtSourceSeconds(
        _ sourceSeconds: Double,
        from samplesByDecisecond: [Int: OverlayTelemetrySample]
    ) -> OverlayRenderSample? {
        let scaled = max(0, sourceSeconds * 10.0)
        let lowerTick = Int(floor(scaled))
        let upperTick = lowerTick + 1
        let t = scaled - Double(lowerTick)

        let current: OverlayTelemetrySample
        if let lower = samplesByDecisecond[lowerTick], let upper = samplesByDecisecond[upperTick] {
            current = OverlayTelemetrySample(
                speedMps: lower.speedMps + (upper.speedMps - lower.speedMps) * t,
                throttle: lower.throttle + (upper.throttle - lower.throttle) * t,
                brake: lower.brake + (upper.brake - lower.brake) * t,
                rpm: lower.rpm + (upper.rpm - lower.rpm) * t,
                latG: lower.latG + (upper.latG - lower.latG) * t,
                lonG: lower.lonG + (upper.lonG - lower.lonG) * t,
                steeringDeg: lower.steeringDeg + (upper.steeringDeg - lower.steeringDeg) * t
            )
        } else if let lower = samplesByDecisecond[lowerTick] {
            current = lower
        } else if let upper = samplesByDecisecond[upperTick] {
            current = upper
        } else {
            return nil
        }

        let historyWindowTicks = 15 // ~1.5 s at 10 Hz (3x longer trail).
        let historyStartTick = max(0, lowerTick - historyWindowTicks)
        var historyPoints: [GForcePoint] = []
        for tick in historyStartTick...lowerTick {
            if let sample = samplesByDecisecond[tick] {
                historyPoints.append(GForcePoint(latG: sample.latG, lonG: sample.lonG))
            }
        }

        let currentPoint = GForcePoint(latG: current.latG, lonG: current.lonG)
        historyPoints.append(currentPoint)

        let currentTotalG = hypot(current.latG, current.lonG)
        let holdWindowTicks = 5 // ~500 ms at 10 Hz.
        let holdStartTick = max(0, lowerTick - holdWindowTicks)
        var heldPeakG = currentTotalG
        if holdStartTick <= lowerTick {
            for tick in holdStartTick...lowerTick {
                if let sample = samplesByDecisecond[tick] {
                    heldPeakG = max(heldPeakG, hypot(sample.latG, sample.lonG))
                }
            }
        }

        return OverlayRenderSample(
            telemetry: current,
            gHistory: historyPoints,
            currentTotalG: currentTotalG,
            heldPeakG: heldPeakG
        )
    }

    private nonisolated static func renderOverlayImage(sample: OverlayRenderSample, extent: CGRect) -> CIImage? {
        let telemetry = sample.telemetry
        let mph = max(0, telemetry.speedMps * 2.2369362921)
        let rpm = max(0, telemetry.rpm)
        let maxRPM = 7000.0
        let rpmRatio = min(1, rpm / maxRPM)
        let steeringDeg = min(540, max(-540, telemetry.steeringDeg))

        let uiLeft: CGFloat = 26
        let uiRight: CGFloat = extent.width - 26
        let topY = extent.height - 26
        let bottomY: CGFloat = 26

        var hud = CIImage.empty()

        // Top-right brake and throttle bars.
        let meterW: CGFloat = 90
        let meterH: CGFloat = 14
        let meterGap: CGFloat = 6
        let meterX = uiRight - meterW - 12
        let topStackY = topY - 170
        for i in 0..<5 {
            let y = topStackY + CGFloat(i) * (meterH + meterGap)
            let brkBg = CIImage(color: CIColor(red: 0.4, green: 0.1, blue: 0.1, alpha: 0.35))
                .cropped(to: CGRect(x: meterX - meterW - 12, y: y, width: meterW, height: meterH))
            let thrBg = CIImage(color: CIColor(red: 0.1, green: 0.4, blue: 0.1, alpha: 0.35))
                .cropped(to: CGRect(x: meterX, y: y, width: meterW, height: meterH))
            hud = brkBg.composited(over: hud)
            hud = thrBg.composited(over: hud)

            let brkLevel = telemetry.brake * 5.0
            if brkLevel > Double(i) {
                let alpha = CGFloat(min(1.0, brkLevel - Double(i)))
                let fill = CIImage(color: CIColor(red: 0.95, green: 0.18, blue: 0.12, alpha: alpha))
                    .cropped(to: CGRect(x: meterX - meterW - 12, y: y, width: meterW, height: meterH))
                hud = fill.composited(over: hud)
            }

            let thrLevel = telemetry.throttle * 5.0
            if thrLevel > Double(i) {
                let alpha = CGFloat(min(1.0, thrLevel - Double(i)))
                let fill = CIImage(color: CIColor(red: 0.12, green: 0.85, blue: 0.25, alpha: alpha))
                    .cropped(to: CGRect(x: meterX, y: y, width: meterW, height: meterH))
                hud = fill.composited(over: hud)
            }
        }

        // Center speed.
        if let speedShadow = attributedImage(
            text: String(format: "%.0f", mph),
            font: NSFont.monospacedDigitSystemFont(ofSize: 120, weight: .bold),
            color: NSColor.black.withAlphaComponent(0.75),
            alignment: .center
        ) {
            let x = (extent.width - speedShadow.extent.width) / 2 + 2
            let y = topY - 170 - 2
            hud = speedShadow.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }
        if let speedNumber = attributedImage(
            text: String(format: "%.0f", mph),
            font: NSFont.monospacedDigitSystemFont(ofSize: 120, weight: .bold),
            color: .white,
            alignment: .center
        ) {
            let x = (extent.width - speedNumber.extent.width) / 2
            let y = topY - 170
            hud = speedNumber.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }
        if let speedUnit = attributedImage(
            text: "MPH",
            font: NSFont.monospacedSystemFont(ofSize: 34, weight: .medium),
            color: NSColor.white.withAlphaComponent(0.92),
            alignment: .center
        ) {
            let x = (extent.width - speedUnit.extent.width) / 2
            let y = topY - 230
            hud = speedUnit.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }

        // Left G-force XY circle.
        let gPanel = CGRect(x: uiLeft, y: bottomY + 14, width: 190, height: 190)
        let gDialSize = CGSize(width: 170, height: 128)
        let gDialOrigin = CGPoint(x: gPanel.minX + 10, y: gPanel.minY + 56)
        let gDialCenter = CGPoint(
            x: gDialOrigin.x + gDialSize.width * 0.5,
            y: gDialOrigin.y + gDialSize.height * 0.54
        )
        let gDialRadius = min(gDialSize.width, gDialSize.height) * 0.36
        if let gDial = renderGForceDial(
            latG: telemetry.latG,
            lonG: telemetry.lonG,
            history: sample.gHistory,
            size: gDialSize
        ) {
            let gImage = gDial.transformed(by: CGAffineTransform(translationX: gDialOrigin.x, y: gDialOrigin.y))
            hud = gImage.composited(over: hud)
        }

        let rightG = max(0, telemetry.latG)
        let leftG = max(0, -telemetry.latG)
        let downG = max(0, telemetry.lonG)
        let upG = max(0, -telemetry.lonG)
        // Keep cardinal labels outside the dial boundary.
        let cardinalOffset = gDialRadius + 14
        // Nudge labels down so E/W align visually with the dial center.
        let cardinalYOffset: CGFloat = -6
        let cardinalFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        let cardinalValues: [(CGPoint, Double)] = [
            (CGPoint(x: gDialCenter.x, y: gDialCenter.y + cardinalOffset + cardinalYOffset), upG),
            (CGPoint(x: gDialCenter.x + cardinalOffset, y: gDialCenter.y + cardinalYOffset), rightG),
            (CGPoint(x: gDialCenter.x, y: gDialCenter.y - cardinalOffset + cardinalYOffset), downG),
            (CGPoint(x: gDialCenter.x - cardinalOffset, y: gDialCenter.y + cardinalYOffset), leftG)
        ]
        for (center, value) in cardinalValues {
            if let cardinal = attributedImage(
                text: String(format: "%0.1f", value),
                font: cardinalFont,
                color: gForceColor(for: value, alpha: 0.90),
                alignment: .center
            ) {
                let x = center.x - cardinal.extent.width / 2
                let y = center.y - cardinal.extent.height / 2
                hud = cardinal.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }
        }

        if let gTotal = attributedImage(
            text: String(format: "%0.2f G", sample.heldPeakG),
            font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .semibold),
            color: gForceColor(for: sample.heldPeakG, alpha: 0.95),
            alignment: .center
        ) {
            let x = gPanel.midX - (gTotal.extent.width / 2)
            hud = gTotal.transformed(by: CGAffineTransform(translationX: x, y: gPanel.minY + 8)).composited(over: hud)
        }

        // Right steering block.
        let sPanel = CGRect(x: uiRight - 230, y: bottomY + 14, width: 230, height: 132)
        let sBg = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.40)).cropped(to: sPanel)
        hud = sBg.composited(over: hud)
        if let sTitle = attributedImage(
            text: "STEER",
            font: NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold),
            color: .white,
            alignment: .left
        ) {
            hud = sTitle.transformed(by: CGAffineTransform(translationX: sPanel.minX + 10, y: sPanel.maxY - 34)).composited(over: hud)
        }
        if let sValue = attributedImage(
            text: String(format: "%+0.0f°", steeringDeg),
            font: NSFont.monospacedDigitSystemFont(ofSize: 56, weight: .bold),
            color: .white,
            alignment: .left
        ) {
            hud = sValue.transformed(by: CGAffineTransform(translationX: sPanel.minX + 10, y: sPanel.minY + 26)).composited(over: hud)
        }

        // Bottom RPM bar.
        let rpmBar = CGRect(x: extent.width * 0.22, y: bottomY + 0, width: extent.width * 0.56, height: 52)
        let rpmBg = CIImage(color: CIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 0.84)).cropped(to: rpmBar)
        hud = rpmBg.composited(over: hud)
        // Fixed color zones, with live marker similar to motorsport overlays.
        let zone1 = CIImage(color: CIColor(red: 0.34, green: 0.78, blue: 0.97, alpha: 0.88))
            .cropped(to: CGRect(x: rpmBar.minX, y: rpmBar.minY, width: rpmBar.width * 0.58, height: rpmBar.height))
        let zone2 = CIImage(color: CIColor(red: 0.16, green: 0.30, blue: 0.38, alpha: 0.92))
            .cropped(to: CGRect(x: rpmBar.minX + rpmBar.width * 0.58, y: rpmBar.minY, width: rpmBar.width * 0.20, height: rpmBar.height))
        let zone3 = CIImage(color: CIColor(red: 0.45, green: 0.42, blue: 0.08, alpha: 0.92))
            .cropped(to: CGRect(x: rpmBar.minX + rpmBar.width * 0.78, y: rpmBar.minY, width: rpmBar.width * 0.12, height: rpmBar.height))
        let zone4 = CIImage(color: CIColor(red: 0.82, green: 0.18, blue: 0.12, alpha: 0.95))
            .cropped(to: CGRect(x: rpmBar.minX + rpmBar.width * 0.90, y: rpmBar.minY, width: rpmBar.width * 0.10, height: rpmBar.height))
        hud = zone1.composited(over: hud)
        hud = zone2.composited(over: hud)
        hud = zone3.composited(over: hud)
        hud = zone4.composited(over: hud)
        let segmentCount = 14
        for i in 0...segmentCount {
            let x = rpmBar.minX + (rpmBar.width * CGFloat(i) / CGFloat(segmentCount))
            let tick = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55))
                .cropped(to: CGRect(x: x - 1, y: rpmBar.minY, width: 2, height: rpmBar.height))
            hud = tick.composited(over: hud)
        }
        let markerX = rpmBar.minX + rpmBar.width * CGFloat(rpmRatio)
        let marker = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.95))
            .cropped(to: CGRect(x: markerX - 1.5, y: rpmBar.minY - 3, width: 3, height: rpmBar.height + 6))
        hud = marker.composited(over: hud)
        for n in 0...7 {
            if let tickLabel = attributedImage(
                text: "\(n)",
                font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold),
                color: n >= 6 ? NSColor.systemRed : NSColor.white.withAlphaComponent(0.9),
                alignment: .center
            ) {
                let x = rpmBar.minX + (rpmBar.width * CGFloat(n) / 7.0) - (tickLabel.extent.width / 2)
                let y = rpmBar.minY - 24
                hud = tickLabel.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }
        }

        if let rpmLabel = attributedImage(
            text: String(format: "RPM %.0f", rpm),
            font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .semibold),
            color: .white,
            alignment: .center
        ) {
            let x = rpmBar.midX - rpmLabel.extent.width / 2
            let y = rpmBar.maxY + 10
            hud = rpmLabel.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }

        return hud
    }

    private nonisolated static func attributedImage(
        text: String,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment
    ) -> CIImage? {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        guard let filter = CIFilter(name: "CIAttributedTextImageGenerator") else { return nil }
        filter.setValue(attributed, forKey: "inputText")
        filter.setValue(1.0, forKey: "inputScaleFactor")
        return filter.outputImage
    }

    private nonisolated static func gForceColor(for gValue: Double, alpha: CGFloat) -> NSColor {
        if gValue > 0.9 {
            return NSColor(red: 0.96, green: 0.24, blue: 0.18, alpha: alpha)
        }
        if gValue > 0.75 {
            return NSColor(red: 1.00, green: 0.85, blue: 0.22, alpha: alpha)
        }
        return NSColor.white.withAlphaComponent(alpha)
    }

    private nonisolated static func radialRing(
        center: CGPoint,
        inner: CGFloat,
        outer: CGFloat,
        color: CIColor,
        extent: CGRect
    ) -> CIImage? {
        guard let gradient = CIFilter(name: "CIRadialGradient") else { return nil }
        gradient.setValue(CIVector(x: center.x, y: center.y), forKey: "inputCenter")
        gradient.setValue(max(0, inner), forKey: "inputRadius0")
        gradient.setValue(max(inner + 0.0001, outer), forKey: "inputRadius1")
        gradient.setValue(color, forKey: "inputColor0")
        gradient.setValue(CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0), forKey: "inputColor1")
        return gradient.outputImage?.cropped(to: extent)
    }

    private nonisolated static func renderGForceDial(
        latG: Double,
        lonG: Double,
        history: [GForcePoint],
        size: CGSize
    ) -> CIImage? {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0 else { return nil }

        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)

        guard let ctx = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.54)
        let radius: CGFloat = min(size.width, size.height) * 0.36
        let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.98))
        ctx.fillEllipse(in: disc)

        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.45))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: disc)

        let midInset = radius * 0.48
        ctx.setLineWidth(1.0)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.24))
        ctx.strokeEllipse(in: disc.insetBy(dx: midInset, dy: midInset))

        ctx.beginPath()
        ctx.move(to: CGPoint(x: center.x - radius, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        ctx.move(to: CGPoint(x: center.x, y: center.y - radius))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        ctx.setLineWidth(1)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.strokePath()

        // Dial boundary is 1.0g; values above this are clipped to the edge.
        let maxDisplayG = 1.0
        if history.count > 1 {
            let bounded = history.suffix(24)
            let count = bounded.count
            for (index, point) in bounded.enumerated() {
                let px = center.x + CGFloat(min(max(point.latG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
                // Flip longitudinal display axis so acceleration trends downward and braking upward.
                let py = center.y - CGFloat(min(max(point.lonG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
                let progress = CGFloat(index + 1) / CGFloat(max(1, count))
                let alpha = 0.08 + progress * 0.34
                let dotRadius = 2.4 + progress * 1.6
                let trail = CGRect(
                    x: px - dotRadius,
                    y: py - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                ctx.setFillColor(CGColor(red: 1.0, green: 0.84, blue: 0.2, alpha: alpha))
                ctx.fillEllipse(in: trail)
            }
        }

        let px = center.x + CGFloat(min(max(latG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
        // Flip longitudinal display axis so acceleration trends downward and braking upward.
        let py = center.y - CGFloat(min(max(lonG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
        let halo = CGRect(x: px - 7.0, y: py - 7.0, width: 14, height: 14)
        let dot = CGRect(x: px - 3.8, y: py - 3.8, width: 7.6, height: 7.6)

        ctx.setFillColor(CGColor(red: 1.0, green: 0.84, blue: 0.2, alpha: 0.65))
        ctx.fillEllipse(in: halo)
        ctx.setFillColor(CGColor(red: 1.0, green: 0.93, blue: 0.35, alpha: 0.98))
        ctx.fillEllipse(in: dot)

        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }

    private func export(
        _ session: AVAssetExportSession,
        to outputURL: URL,
        as outputType: AVFileType,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        onProgress(0)

        let monitor = Task {
            for await state in session.states(updateInterval: 0.2) {
                if case let .exporting(progress) = state {
                    await MainActor.run {
                        onProgress(Double(progress.fractionCompleted))
                    }
                }
            }
        }

        do {
            try await session.export(to: outputURL, as: outputType)
            onProgress(1)
            monitor.cancel()
        } catch {
            monitor.cancel()
            throw error
        }
    }

    private func chooseOutputTarget(for inputs: [URL], mode: ProcessingMode) -> OutputTarget? {
        if mode == .highlights {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = defaultHighlightsReelOutputName(for: inputs)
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

    private func defaultHighlightsReelOutputName(for inputs: [URL]) -> String {
        if inputs.count == 1, let first = inputs.first {
            return ProcessingMode.highlights.defaultOutputName(for: first)
        }
        return "highlights.reel.mp4"
    }

    private func buildHighlightsReelOutputURL(from outputTarget: OutputTarget) throws -> URL {
        guard case let .singleFile(outputURL) = outputTarget else {
            throw ExportError.unsupportedOutputType
        }
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        return outputURL
    }

    private func buildOutputURL(for input: URL, mode: ProcessingMode, outputTarget: OutputTarget, isSingleInput: Bool) throws -> URL {
        let outputURL: URL
        switch outputTarget {
        case let .singleFile(fileURL):
            outputURL = fileURL
        case let .folder(folderURL):
            outputURL = folderURL.appendingPathComponent(mode.defaultOutputName(for: input))
        }

        if !isSingleInput && FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        return outputURL
    }

    private func discoverMP4Files(in directory: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        var results: [URL] = []
        while let next = enumerator?.nextObject() as? URL {
            if next.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame {
                results.append(next)
            }
        }
        return results
    }

    private func dedupeByPath(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var output: [URL] = []

        for url in urls {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                output.append(url)
            }
        }
        return output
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
        thumbnailByPath[pathKey] = nil

        launchQueuedQuickScansIfPossible()
        launchQueuedHighlightPreviewsIfPossible()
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
            let extractor = telemetryExtractor
            let selectedFilter = selectedHighlightFilterMode
            let task = Task.detached(priority: .utility) { [url = file.url] in
                do {
                    let session = try await extractor.extract(from: url, filterMode: selectedFilter)
                    await MainActor.run {
                        self.highlightPreviewSegmentsByPath[pathKey] = session.highlightSegments
                        self.handleHighlightPreviewFinished(for: pathKey)
                    }
                } catch {
                    await MainActor.run {
                        self.handleHighlightPreviewFinished(for: pathKey)
                    }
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

    private nonisolated static func renderThumbnailData(for url: URL, preferredSecond: Double) -> Data? {
        autoreleasepool {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 180)

            let requested = CMTime(seconds: max(0, preferredSecond), preferredTimescale: 600)
            var actual = CMTime.zero
            var cgImage: CGImage?

            if let image = try? generator.copyCGImage(at: requested, actualTime: &actual) {
                cgImage = image
            } else if let image = try? generator.copyCGImage(at: .zero, actualTime: &actual) {
                cgImage = image
            }

            guard let cgImage else { return nil }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        }
    }
}

struct DroppedFileItem: Identifiable {
    let url: URL
    var quickScanStatus: QuickScanStatus
    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()

    init(url: URL, quickScanStatus: QuickScanStatus = .pending) {
        self.url = url
        self.quickScanStatus = quickScanStatus
    }

    var id: String { pathKey }
    var pathKey: String { url.standardizedFileURL.path }
    var fileName: String { url.lastPathComponent }
    var durationLabel: String {
        guard let seconds = quickStats?.durationSeconds else { return "Duration pending" }
        let formatted = Self.durationFormatter.string(from: seconds) ?? "\(Int(seconds))s"
        return "\(formatted) total"
    }
    var maxSpeedMPHValue: Double { quickStats?.maxSpeedMPH ?? -1 }
    var maxRPMValue: Double { quickStats?.maxRPM ?? -1 }
    var maxCombinedGValue: Double { quickStats?.maxCombinedG ?? -1 }
    var wotSecondsValue: Double { quickStats?.wotSeconds ?? -1 }
    var quickStats: QuickTelemetryStats? {
        if case let .done(stats) = quickScanStatus {
            return stats
        }
        return nil
    }
    var quickScanLabel: String {
        switch quickScanStatus {
        case .pending:
            return "Queued"
        case .scanning:
            return "Scanning"
        case .done:
            return "Ready"
        case .failed:
            return "Failed"
        }
    }
    var quickStatsSummary: String {
        guard let stats = quickStats else {
            if case .failed = quickScanStatus {
                return "Stats unavailable"
            }
            return "Stats pending"
        }
        return String(
            format: "%.0f mph  |  %.0f rpm  |  WOT %.1fs  |  G %.2f",
            stats.maxSpeedMPH,
            stats.maxRPM,
            stats.wotSeconds,
            stats.maxCombinedG
        )
    }
}

enum QuickScanStatus {
    case pending
    case scanning
    case done(QuickTelemetryStats)
    case failed(String)
}

struct ProcessingCompletionSummary {
    let title: String
    let message: String
    let outputURLs: [URL]
}

private enum OutputTarget {
    case singleFile(URL)
    case folder(URL)
}

enum ExportError: LocalizedError {
    case missingVideoTrack
    case compositionTrackFailed
    case exportSessionUnavailable
    case unsupportedOutputType
    case noHighlightsSelected
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "Input has no video track"
        case .compositionTrackFailed:
            return "Failed to create composition track"
        case .exportSessionUnavailable:
            return "Failed to create export session"
        case .unsupportedOutputType:
            return "No supported output file type available"
        case .noHighlightsSelected:
            return "No highlight segments were selected"
        case let .exportFailed(message):
            return message
        }
    }
}

private struct HighlightTimelineSegment {
    let outputStartSeconds: Double
    let outputEndSeconds: Double
    let sourceStartSeconds: Double
    let sampleSourceIndex: Int
}

private struct MappedSourcePoint {
    let sourceSeconds: Double
    let sampleSourceIndex: Int
}

private struct GForcePoint {
    let latG: Double
    let lonG: Double
}

private struct OverlayRenderSample {
    let telemetry: OverlayTelemetrySample
    let gHistory: [GForcePoint]
    let currentTotalG: Double
    let heldPeakG: Double
}

private struct HighlightsReelInput {
    let inputURL: URL
    let highlightSegments: [PlannedSegment]
    let overlaySamplesByDecisecond: [Int: OverlayTelemetrySample]
}
