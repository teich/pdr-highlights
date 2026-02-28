import AVFoundation
import CoreImage
import Foundation

protocol ExportServicing {
    func exportFullVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws

    func exportFullVideoWithOverlay(
        inputURL: URL,
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws

    func exportHighlightsReel(
        inputs: [HighlightsReelInput],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws

    func buildOutputURL(
        for input: URL,
        mode: ProcessingMode,
        outputTarget: OutputTarget,
        isSingleInput: Bool,
        usedOutputPaths: inout Set<String>
    ) throws -> URL

    func buildHighlightsReelOutputURL(from outputTarget: OutputTarget) throws -> URL
    func defaultHighlightsReelOutputName(for inputs: [URL]) -> String
}

enum OutputTarget {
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

struct HighlightsReelInput {
    let inputURL: URL
    let highlightSegments: [PlannedSegment]
    let overlaySamplesByDecisecond: [Int: OverlayTelemetrySample]
}

struct HighlightsOverlayOptions {
    let timeOffsetSeconds: Double
    let debugHUDEnabled: Bool
}

struct ExportService {
    let outputPathService: OutputPathService

    func exportFullVideo(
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

    func exportFullVideoWithOverlay(
        inputURL: URL,
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard !videoTracks.isEmpty else {
            throw ExportError.missingVideoTrack
        }

        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.exportSessionUnavailable
        }

        session.shouldOptimizeForNetworkUse = false
        let outputType: AVFileType = session.supportedFileTypes.contains(.mp4)
            ? .mp4
            : (session.supportedFileTypes.first ?? .mp4)
        session.videoComposition = try await buildHighlightOverlayComposition(
            asset: asset,
            timelineSegments: [
                HighlightTimelineSegment(
                    outputStartSeconds: 0,
                    outputEndSeconds: max(0.001, duration.seconds),
                    sourceStartSeconds: 0,
                    sampleSourceIndex: 0
                )
            ],
            sampleSources: [overlaySamplesByDecisecond],
            sampleSourceLabels: [inputURL.lastPathComponent],
            overlayOptions: overlayOptions
        )

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    func exportHighlightsReel(
        inputs: [HighlightsReelInput],
        overlayOptions: HighlightsOverlayOptions,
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
        var sampleSourceLabels: [String] = []

        for (sourceIndex, reelInput) in inputs.enumerated() {
            sampleSources.append(reelInput.overlaySamplesByDecisecond)
            sampleSourceLabels.append(reelInput.inputURL.lastPathComponent)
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
            sampleSources: sampleSources,
            sampleSourceLabels: sampleSourceLabels,
            overlayOptions: overlayOptions
        )

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    func buildHighlightOverlayComposition(
        asset: AVAsset,
        timelineSegments: [HighlightTimelineSegment],
        sampleSources: [[Int: OverlayTelemetrySample]],
        sampleSourceLabels: [String],
        overlayOptions: HighlightsOverlayOptions
    ) async throws -> AVVideoComposition {
        let sampleBoundsBySource = sampleSources.map { OverlayRenderer.sampleBounds(for: $0) }

        return try await AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let sourceImage = request.sourceImage
            let outputSeconds = request.compositionTime.seconds

            guard let mapped = OverlayRenderer.mapSourceSeconds(
                forOutputSeconds: outputSeconds,
                timelineSegments: timelineSegments
            ),
            mapped.sampleSourceIndex >= 0,
            mapped.sampleSourceIndex < sampleSources.count,
            let sampleBounds = sampleBoundsBySource[mapped.sampleSourceIndex],
            let sample = OverlayRenderer.renderSampleAtSourceSeconds(
                max(0, mapped.sourceSeconds + overlayOptions.timeOffsetSeconds),
                from: sampleSources[mapped.sampleSourceIndex],
                sampleBounds: sampleBounds
            )
            else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            let debugInfo: OverlayFrameDebugInfo?
            if overlayOptions.debugHUDEnabled {
                let sourceLabel = mapped.sampleSourceIndex < sampleSourceLabels.count
                    ? sampleSourceLabels[mapped.sampleSourceIndex]
                    : nil
                debugInfo = OverlayFrameDebugInfo(
                    outputSeconds: outputSeconds,
                    mappedSourceSeconds: mapped.sourceSeconds,
                    adjustedSourceSeconds: max(0, mapped.sourceSeconds + overlayOptions.timeOffsetSeconds),
                    timeOffsetSeconds: overlayOptions.timeOffsetSeconds,
                    sampleSourceIndex: mapped.sampleSourceIndex,
                    sampleSourceLabel: sourceLabel
                )
            } else {
                debugInfo = nil
            }

            guard let hud = OverlayRenderer.renderOverlayImage(
                sample: sample,
                extent: sourceImage.extent,
                debugInfo: debugInfo
            ) else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            request.finish(with: hud.composited(over: sourceImage), context: nil)
        })
    }

    func export(
        _ session: AVAssetExportSession,
        to outputURL: URL,
        as outputType: AVFileType,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let tempOutputURL = temporaryExportURL(for: outputURL)
        try removeIfExists(at: tempOutputURL)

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
        let exportSession = session

        do {
            try await withTaskCancellationHandler {
                try await exportSession.export(to: tempOutputURL, as: outputType)
            } onCancel: {
                exportSession.cancelExport()
            }
            try finalizeExportedFile(tempURL: tempOutputURL, finalURL: outputURL)
            onProgress(1)
            monitor.cancel()
        } catch {
            monitor.cancel()
            try? removeIfExists(at: tempOutputURL)
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    func buildOutputURL(
        for input: URL,
        mode: ProcessingMode,
        outputTarget: OutputTarget,
        isSingleInput: Bool,
        usedOutputPaths: inout Set<String>
    ) throws -> URL {
        let outputURL: URL
        switch outputTarget {
        case let .singleFile(fileURL):
            outputURL = fileURL
        case let .folder(folderURL):
            outputURL = outputPathService.uniqueOutputURL(
                for: input,
                mode: mode,
                in: folderURL,
                usedOutputPaths: &usedOutputPaths
            )
            return outputURL
        }

        if !isSingleInput {
            usedOutputPaths.insert(outputURL.standardizedFileURL.path)
        }
        return outputURL
    }

    func buildHighlightsReelOutputURL(from outputTarget: OutputTarget) throws -> URL {
        guard case let .singleFile(outputURL) = outputTarget else {
            throw ExportError.unsupportedOutputType
        }
        return outputURL
    }

    func defaultHighlightsReelOutputName(for inputs: [URL]) -> String {
        if inputs.count == 1, let first = inputs.first {
            return ProcessingMode.highlights.defaultOutputName(for: first)
        }
        return "highlights.reel.mp4"
    }

    func finalizeExportedFile(tempURL: URL, finalURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: finalURL.path) {
            _ = try fm.replaceItemAt(finalURL, withItemAt: tempURL, backupItemName: nil, options: [])
        } else {
            do {
                try fm.moveItem(at: tempURL, to: finalURL)
            } catch {
                guard isCrossVolumeMoveError(error) else {
                    throw error
                }

                try fm.copyItem(at: tempURL, to: finalURL)
                try removeIfExists(at: tempURL)
            }
        }
    }

    private func temporaryExportURL(for outputURL: URL) -> URL {
        let directory = FileManager.default.temporaryDirectory
        let stem = outputURL.deletingPathExtension().lastPathComponent
        let ext = outputURL.pathExtension
        let token = UUID().uuidString
        let tempName = ext.isEmpty
            ? "\(stem).\(token).partial"
            : "\(stem).\(token).\(ext)"
        return directory.appendingPathComponent(tempName, isDirectory: false)
    }

    private func isCrossVolumeMoveError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == EXDEV {
            return true
        }
        guard nsError.domain == NSCocoaErrorDomain,
            let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        else {
            return false
        }
        return underlying.domain == NSPOSIXErrorDomain && underlying.code == EXDEV
    }

    private func removeIfExists(at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

extension ExportService: ExportServicing {}
