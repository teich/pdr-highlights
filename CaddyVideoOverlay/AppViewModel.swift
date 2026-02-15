import AVFoundation
import Combine
import Foundation
import AppKit

@MainActor
final class AppViewModel: ObservableObject {
    @Published var selectedMode: ProcessingMode = .full
    @Published var droppedFiles: [URL] = []
    @Published var isDropTargeted = false
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var statusMessage = "Drop MP4 files to begin"
    @Published var activeFileName: String?
    @Published var highlightSegmentLines: [String] = []

    private let telemetryExtractor: TelemetryExtractionService = BasicTelemetryExtractionService()

    func addDroppedURLs(_ urls: [URL]) {
        var collected: [URL] = []

        for url in urls {
            if url.hasDirectoryPath {
                collected.append(contentsOf: discoverMP4Files(in: url))
            } else if url.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame {
                collected.append(url)
            }
        }

        let deduped = dedupeByPath(droppedFiles + collected)
        droppedFiles = deduped.sorted { $0.lastPathComponent < $1.lastPathComponent }

        if collected.isEmpty {
            statusMessage = "No MP4 files found in drop"
        } else {
            statusMessage = "\(droppedFiles.count) file(s) ready"
        }
    }

    func clearFiles() {
        guard !isProcessing else { return }
        droppedFiles.removeAll()
        progress = 0
        activeFileName = nil
        highlightSegmentLines = []
        statusMessage = "Drop MP4 files to begin"
    }

    func process() {
        guard !isProcessing else { return }
        guard !droppedFiles.isEmpty else {
            statusMessage = "Drop at least one MP4 file first"
            return
        }

        guard let outputTarget = chooseOutputTarget(for: droppedFiles, mode: selectedMode) else {
            statusMessage = "Export canceled"
            return
        }

        Task {
            await runProcessing(for: droppedFiles, mode: selectedMode, outputTarget: outputTarget)
        }
    }

    private func runProcessing(for inputs: [URL], mode: ProcessingMode, outputTarget: OutputTarget) async {
        isProcessing = true
        progress = 0
        activeFileName = nil
        highlightSegmentLines = []

        defer {
            isProcessing = false
        }

        let total = Double(inputs.count)
        var successCount = 0
        var failureCount = 0

        for (index, input) in inputs.enumerated() {
            let sequence = index + 1
            activeFileName = input.lastPathComponent
            statusMessage = "Processing \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
            let fileBase = Double(index) / total
            let fileWeight = 1.0 / total

            do {
                let outputURL = try buildOutputURL(for: input, mode: mode, outputTarget: outputTarget, isSingleInput: inputs.count == 1)

                switch mode {
                case .highlights:
                    statusMessage = "Analyzing highlights \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
                    let session = try await telemetryExtractor.extract(from: input)
                    highlightSegmentLines = session.highlightSegmentLines
                    guard !session.highlightSegments.isEmpty else {
                        throw ExportError.noHighlightsSelected
                    }
                    try await exportHighlightsVideo(
                        inputURL: input,
                        segments: session.highlightSegments,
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

                case .full:
                    highlightSegmentLines = []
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
                }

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
            statusMessage = "Done: \(successCount) file(s) exported"
        } else {
            statusMessage = "Done: \(successCount) exported, \(failureCount) failed"
        }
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

    private func exportFullVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        let preset = AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ExportError.exportSessionUnavailable
        }

        session.outputURL = outputURL
        session.shouldOptimizeForNetworkUse = false
        if session.supportedFileTypes.contains(.mp4) {
            session.outputFileType = .mp4
        } else if let first = session.supportedFileTypes.first {
            session.outputFileType = first
        } else {
            throw ExportError.unsupportedOutputType
        }

        try await export(session, onProgress: onProgress)
    }

    private func exportHighlightsVideo(
        inputURL: URL,
        segments: [PlannedSegment],
        outputURL: URL,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        let duration = asset.duration

        guard let sourceVideo = asset.tracks(withMediaType: .video).first else {
            throw ExportError.missingVideoTrack
        }
        let sourceAudio = asset.tracks(withMediaType: .audio).first

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ExportError.compositionTrackFailed
        }
        compositionVideo.preferredTransform = sourceVideo.preferredTransform

        let compositionAudio: AVMutableCompositionTrack?
        if sourceAudio != nil {
            compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        } else {
            compositionAudio = nil
        }

        var cursor = CMTime.zero
        for segment in segments {
            let start = CMTime(seconds: Double(segment.startSecond), preferredTimescale: 600)
            let endInclusive = CMTime(seconds: Double(segment.endSecond + 1), preferredTimescale: 600)
            let clampedStart = CMTimeMaximum(.zero, CMTimeMinimum(start, duration))
            let clampedEnd = CMTimeMaximum(clampedStart, CMTimeMinimum(endInclusive, duration))
            let range = CMTimeRange(start: clampedStart, end: clampedEnd)
            if range.duration <= .zero { continue }

            try compositionVideo.insertTimeRange(range, of: sourceVideo, at: cursor)
            if let sourceAudio, let compositionAudio {
                try compositionAudio.insertTimeRange(range, of: sourceAudio, at: cursor)
            }
            cursor = cursor + range.duration
        }

        if cursor <= .zero {
            throw ExportError.noHighlightsSelected
        }

        let presets = AVAssetExportSession.exportPresets(compatibleWith: composition)
        let preset = presets.contains(AVAssetExportPresetHEVCHighestQuality)
            ? AVAssetExportPresetHEVCHighestQuality
            : AVAssetExportPresetHighestQuality

        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else {
            throw ExportError.exportSessionUnavailable
        }

        session.outputURL = outputURL
        session.shouldOptimizeForNetworkUse = false
        if session.supportedFileTypes.contains(.mp4) {
            session.outputFileType = .mp4
        } else if let first = session.supportedFileTypes.first {
            session.outputFileType = first
        } else {
            throw ExportError.unsupportedOutputType
        }

        try await export(session, onProgress: onProgress)
    }

    private func export(
        _ session: AVAssetExportSession,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        await onProgress(0)
        let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
            Task { @MainActor in
                onProgress(Double(session.progress))
            }
        }

        try await withCheckedThrowingContinuation { continuation in
            session.exportAsynchronously {
                timer.invalidate()
                switch session.status {
                case .completed:
                    Task { @MainActor in
                        onProgress(1)
                    }
                    continuation.resume(returning: ())
                case .failed:
                    continuation.resume(throwing: session.error ?? ExportError.exportFailed("Unknown export failure"))
                case .cancelled:
                    continuation.resume(throwing: ExportError.exportFailed("Export canceled"))
                default:
                    continuation.resume(throwing: ExportError.exportFailed("Export ended in status: \(session.status.rawValue)"))
                }
            }
        }
    }

    private func chooseOutputTarget(for inputs: [URL], mode: ProcessingMode) -> OutputTarget? {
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
