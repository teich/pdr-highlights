import AVFoundation
import Combine
import Foundation
import AppKit
import CoreImage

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
                        overlaySamplesByDecisecond: session.overlaySamplesByDecisecond,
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
                    sourceStartSeconds: Double(segment.startSecond)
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
            overlaySamplesByDecisecond: overlaySamplesByDecisecond
        )

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    private func buildHighlightOverlayComposition(
        asset: AVAsset,
        timelineSegments: [HighlightTimelineSegment],
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample]
    ) async throws -> AVVideoComposition {
        try await AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let sourceImage = request.sourceImage
            let outputSeconds = request.compositionTime.seconds

            guard let sourceSeconds = Self.mapSourceSeconds(
                forOutputSeconds: outputSeconds,
                timelineSegments: timelineSegments
            ),
            let sample = Self.sampleAtSourceSeconds(
                sourceSeconds,
                from: overlaySamplesByDecisecond
            )
            else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            let hudText = String(
                format: "RPM %.0f   SPD %.1f m/s   THR %.0f%%   BRK %.0f%%",
                sample.rpm,
                sample.speedMps,
                sample.throttle * 100,
                sample.brake * 100
            )

            guard let hud = Self.renderOverlayImage(text: hudText, extent: sourceImage.extent) else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            request.finish(with: hud.composited(over: sourceImage), context: nil)
        })
    }

    private nonisolated static func mapSourceSeconds(
        forOutputSeconds outputSeconds: Double,
        timelineSegments: [HighlightTimelineSegment]
    ) -> Double? {
        for segment in timelineSegments {
            if outputSeconds >= segment.outputStartSeconds, outputSeconds < segment.outputEndSeconds {
                let offset = max(0, outputSeconds - segment.outputStartSeconds)
                return segment.sourceStartSeconds + offset
            }
        }
        return nil
    }

    private nonisolated static func sampleAtSourceSeconds(
        _ sourceSeconds: Double,
        from samplesByDecisecond: [Int: OverlayTelemetrySample]
    ) -> OverlayTelemetrySample? {
        let scaled = max(0, sourceSeconds * 10.0)
        let lowerTick = Int(floor(scaled))
        let upperTick = lowerTick + 1
        let t = scaled - Double(lowerTick)

        if let lower = samplesByDecisecond[lowerTick], let upper = samplesByDecisecond[upperTick] {
            return OverlayTelemetrySample(
                speedMps: lower.speedMps + (upper.speedMps - lower.speedMps) * t,
                throttle: lower.throttle + (upper.throttle - lower.throttle) * t,
                brake: lower.brake + (upper.brake - lower.brake) * t,
                rpm: lower.rpm + (upper.rpm - lower.rpm) * t
            )
        }
        if let lower = samplesByDecisecond[lowerTick] { return lower }
        if let upper = samplesByDecisecond[upperTick] { return upper }
        return nil
    }

    private nonisolated static func renderOverlayImage(text: String, extent: CGRect) -> CIImage? {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)

        guard let filter = CIFilter(name: "CIAttributedTextImageGenerator") else { return nil }
        filter.setValue(attributed, forKey: "inputText")
        filter.setValue(1.0, forKey: "inputScaleFactor")
        guard let textImage = filter.outputImage else { return nil }

        let hudWidth = min(max(420, textImage.extent.width + 28), max(420, extent.width - 40))
        let hudHeight = max(56, textImage.extent.height + 22)
        let hudRect = CGRect(x: 20, y: extent.height - hudHeight - 20, width: hudWidth, height: hudHeight)

        let bg = CIImage(color: CIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.62))
            .cropped(to: hudRect)
        let positionedText = textImage.transformed(by:
            CGAffineTransform(translationX: hudRect.minX + 14, y: hudRect.minY + 10)
        )

        return positionedText.composited(over: bg)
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

private struct HighlightTimelineSegment {
    let outputStartSeconds: Double
    let outputEndSeconds: Double
    let sourceStartSeconds: Double
}
