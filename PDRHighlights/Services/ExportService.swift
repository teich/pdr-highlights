@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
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

struct ParallelExportConfig {
    let workerCount: Int
    let queueDepth: Int
    let progressUpdateInterval: TimeInterval

    static var `default`: ParallelExportConfig {
        let available = ProcessInfo.processInfo.activeProcessorCount
        let workers = min(8, max(4, available - 1))
        return ParallelExportConfig(
            workerCount: workers,
            queueDepth: workers * 2,
            progressUpdateInterval: 0.1
        )
    }
}

private struct OverlayExportJob {
    let asset: AVAsset
    let duration: CMTime
    let timelineSegments: [HighlightTimelineSegment]
    let sampleSources: [[Int: OverlayTelemetrySample]]
    let sampleSourceLabels: [String]
    let overlayOptions: HighlightsOverlayOptions
}

private struct RenderedFrame {
    let index: Int
    let presentationTime: CMTime
    let pixelBuffer: CVPixelBuffer
}

private final class WorkerContextBox: @unchecked Sendable {
    let context: CIContext

    init(context: CIContext) {
        self.context = context
    }
}

private final class OverlayRenderSharedState: @unchecked Sendable {
    nonisolated let timelineSegments: [HighlightTimelineSegment]
    nonisolated let sampleSources: [[Int: OverlayTelemetrySample]]
    nonisolated let sampleBoundsBySource: [OverlaySampleBounds?]
    nonisolated let sampleSourceLabels: [String]
    nonisolated let overlayOptions: HighlightsOverlayOptions
    nonisolated let staticHUD: CIImage
    nonisolated let pixelBufferAttributes: [String: Any]
    nonisolated let colorSpace: CGColorSpace

    init(
        timelineSegments: [HighlightTimelineSegment],
        sampleSources: [[Int: OverlayTelemetrySample]],
        sampleBoundsBySource: [OverlaySampleBounds?],
        sampleSourceLabels: [String],
        overlayOptions: HighlightsOverlayOptions,
        staticHUD: CIImage,
        pixelBufferAttributes: [String: Any],
        colorSpace: CGColorSpace
    ) {
        self.timelineSegments = timelineSegments
        self.sampleSources = sampleSources
        self.sampleBoundsBySource = sampleBoundsBySource
        self.sampleSourceLabels = sampleSourceLabels
        self.overlayOptions = overlayOptions
        self.staticHUD = staticHUD
        self.pixelBufferAttributes = pixelBufferAttributes
        self.colorSpace = colorSpace
    }
}

private final class ReaderWriterCancellationBox: @unchecked Sendable {
    let videoReader: AVAssetReader
    let audioReader: AVAssetReader?
    let writer: AVAssetWriter

    init(videoReader: AVAssetReader, audioReader: AVAssetReader?, writer: AVAssetWriter) {
        self.videoReader = videoReader
        self.audioReader = audioReader
        self.writer = writer
    }
}

private final class WriterBox: @unchecked Sendable {
    let writer: AVAssetWriter

    init(writer: AVAssetWriter) {
        self.writer = writer
    }
}

private final class ExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession

    init(session: AVAssetExportSession) {
        self.session = session
    }
}

struct ExportService {
    let outputPathService: OutputPathService
    private let parallelConfig: ParallelExportConfig

    init(
        outputPathService: OutputPathService,
        parallelConfig: ParallelExportConfig = .default
    ) {
        self.outputPathService = outputPathService
        self.parallelConfig = parallelConfig
    }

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

        let job = OverlayExportJob(
            asset: asset,
            duration: duration,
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

        try await exportOverlayJob(job, to: outputURL, onProgress: onProgress)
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

        let job = OverlayExportJob(
            asset: composition,
            duration: cursor,
            timelineSegments: timelineSegments,
            sampleSources: sampleSources,
            sampleSourceLabels: sampleSourceLabels,
            overlayOptions: overlayOptions
        )

        try await exportOverlayJob(job, to: outputURL, onProgress: onProgress)
    }

    private func exportOverlayJob(
        _ job: OverlayExportJob,
        to outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let tempOutputURL = temporaryExportURL(for: outputURL)
        try removeIfExists(at: tempOutputURL)

        onProgress(0)

        do {
            try await runOverlayPipeline(
                job: job,
                outputURL: tempOutputURL,
                onProgress: onProgress
            )
            try finalizeExportedFile(tempURL: tempOutputURL, finalURL: outputURL)
            onProgress(1)
        } catch {
            try? removeIfExists(at: tempOutputURL)
            if Task.isCancelled {
                throw CancellationError()
            }
            throw error
        }
    }

    private func runOverlayPipeline(
        job: OverlayExportJob,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let videoTrack = try await requirePrimaryVideoTrack(in: job.asset)
        let audioTrack = try await job.asset.loadTracks(withMediaType: .audio).first

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFrameRate = Double(try await videoTrack.load(.nominalFrameRate))
        let sourceEstimatedDataRate = Double(try await videoTrack.load(.estimatedDataRate))

        let width = max(1, Int(naturalSize.width.rounded(.up)))
        let height = max(1, Int(naturalSize.height.rounded(.up)))
        let renderSize = CGSize(width: width, height: height)

        let videoReader = try AVAssetReader(asset: job.asset)
        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
        )
        // Frames are rendered on concurrent tasks, so each sample must own its backing data.
        videoOutput.alwaysCopiesSampleData = true
        guard videoReader.canAdd(videoOutput) else {
            throw ExportError.exportFailed("Failed to configure video reader output")
        }
        videoReader.add(videoOutput)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: makeVideoOutputSettings(
                size: renderSize,
                nominalFrameRate: nominalFrameRate,
                sourceEstimatedDataRate: sourceEstimatedDataRate
            )
        )
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = preferredTransform
        guard writer.canAdd(videoInput) else {
            throw ExportError.exportFailed("Failed to configure video writer input")
        }
        writer.add(videoInput)

        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]

        let pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: pixelBufferAttributes
        )

        var audioPipeline: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)?
        if let audioTrack, let formatHint = try await audioTrack.load(.formatDescriptions).first {
            let nextAudioReader = try AVAssetReader(asset: job.asset)
            let nextAudioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            nextAudioOutput.alwaysCopiesSampleData = false

            let nextAudioInput = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: nil,
                sourceFormatHint: formatHint
            )
            nextAudioInput.expectsMediaDataInRealTime = false

            if nextAudioReader.canAdd(nextAudioOutput), writer.canAdd(nextAudioInput) {
                nextAudioReader.add(nextAudioOutput)
                writer.add(nextAudioInput)
                audioPipeline = (nextAudioReader, nextAudioOutput, nextAudioInput)
            }
        }

        let sampleBoundsBySource = job.sampleSources.map { OverlayRenderer.sampleBounds(for: $0) }
        let staticHUD = OverlayRenderer.renderStaticOverlayImage(
            extent: CGRect(origin: .zero, size: renderSize)
        )

        let sharedState = OverlayRenderSharedState(
            timelineSegments: job.timelineSegments,
            sampleSources: job.sampleSources,
            sampleBoundsBySource: sampleBoundsBySource,
            sampleSourceLabels: job.sampleSourceLabels,
            overlayOptions: job.overlayOptions,
            staticHUD: staticHUD,
            pixelBufferAttributes: pixelBufferAttributes,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let renderInFlightLimit = Self.renderInFlightLimit(
            workerCount: parallelConfig.workerCount,
            queueDepth: parallelConfig.queueDepth
        )
        let workerContexts = (0..<renderInFlightLimit).map { _ in
            WorkerContextBox(context: CIContext(options: [.cacheIntermediates: false]))
        }

        guard writer.startWriting() else {
            throw ExportError.exportFailed(Self.errorMessage(prefix: "Failed to start writer", error: writer.error))
        }
        guard videoReader.startReading() else {
            throw ExportError.exportFailed(Self.errorMessage(prefix: "Failed to start video reader", error: videoReader.error))
        }
        if let audioPipeline, !audioPipeline.reader.startReading() {
            throw ExportError.exportFailed(
                Self.errorMessage(
                    prefix: "Failed to start audio reader",
                    error: audioPipeline.reader.error
                )
            )
        }
        let cancellationBox = ReaderWriterCancellationBox(
            videoReader: videoReader,
            audioReader: audioPipeline?.reader,
            writer: writer
        )

        writer.startSession(atSourceTime: .zero)

        let totalSeconds = max(0.001, job.duration.seconds)
        var nextFrameIndex = 0
        var nextWriteIndex = 0
        var pending: [Int: RenderedFrame] = [:]
        var lastProgressUpdate = Date.distantPast
        var lastAppendedVideoTime: CMTime?

        func appendFrame(_ frame: RenderedFrame) async throws {
            while !videoInput.isReadyForMoreMediaData {
                try Task.checkCancellation()
                if writer.status == .failed {
                    throw ExportError.exportFailed(Self.errorMessage(prefix: "Writer failed while waiting for video input", error: writer.error))
                }
                if writer.status == .cancelled {
                    throw CancellationError()
                }
                try await Task.sleep(nanoseconds: 1_000_000)
            }

            var presentationTime = frame.presentationTime
            if let lastTime = lastAppendedVideoTime, CMTimeCompare(presentationTime, lastTime) <= 0 {
                presentationTime = CMTimeAdd(lastTime, CMTime(value: 1, timescale: 60_000))
            }

            if !pixelBufferAdaptor.append(frame.pixelBuffer, withPresentationTime: presentationTime) {
                throw ExportError.exportFailed(Self.errorMessage(prefix: "Failed while appending video", error: writer.error))
            }
            lastAppendedVideoTime = presentationTime

            let now = Date()
            if now.timeIntervalSince(lastProgressUpdate) >= parallelConfig.progressUpdateInterval {
                lastProgressUpdate = now
                let progress = min(0.999, max(0, presentationTime.seconds / totalSeconds))
                await MainActor.run {
                    onProgress(progress)
                }
            }
        }

        func flushPendingFrames() async throws {
            while let frame = pending.removeValue(forKey: nextWriteIndex) {
                try await appendFrame(frame)
                nextWriteIndex += 1
            }
        }

        do {
            try await withTaskCancellationHandler {
                let audioTask: Task<Void, Error>? = audioPipeline.map { audioPipeline in
                    Task(priority: .userInitiated) {
                        try await copyAudioSamples(
                            from: audioPipeline.output,
                            to: audioPipeline.input,
                            writer: writer
                        )
                        audioPipeline.input.markAsFinished()
                    }
                }

                try await withThrowingTaskGroup(of: RenderedFrame.self) { group in
                    var inFlight = 0

                    while let sampleBuffer = videoOutput.copyNextSampleBuffer() {
                        try Task.checkCancellation()

                        let frameIndex = nextFrameIndex
                        nextFrameIndex += 1
                        let worker = workerContexts[frameIndex % workerContexts.count]

                        group.addTask {
                            try Self.renderFrame(
                                index: frameIndex,
                                sampleBuffer: sampleBuffer,
                                sharedState: sharedState,
                                context: worker.context
                            )
                        }
                        inFlight += 1

                        while inFlight >= renderInFlightLimit {
                            guard let rendered = try await group.next() else { break }
                            inFlight -= 1
                            pending[rendered.index] = rendered
                            try await flushPendingFrames()
                        }
                    }

                    while inFlight > 0 {
                        guard let rendered = try await group.next() else { break }
                        inFlight -= 1
                        pending[rendered.index] = rendered
                        try await flushPendingFrames()
                    }
                }

                if videoReader.status == .failed {
                    throw ExportError.exportFailed(
                        Self.errorMessage(prefix: "Video reader failed", error: videoReader.error)
                    )
                }

                videoInput.markAsFinished()

                if let audioPipeline {
                    try await audioTask?.value

                    if audioPipeline.reader.status == .failed {
                        throw ExportError.exportFailed(
                            Self.errorMessage(prefix: "Audio reader failed", error: audioPipeline.reader.error)
                        )
                    }
                }

                try await finishWriting(writer)

                if writer.status == .failed {
                    throw ExportError.exportFailed(Self.errorMessage(prefix: "Writer failed", error: writer.error))
                }
            } onCancel: {
                cancellationBox.videoReader.cancelReading()
                cancellationBox.audioReader?.cancelReading()
                cancellationBox.writer.cancelWriting()
            }
        } catch {
            videoReader.cancelReading()
            audioPipeline?.reader.cancelReading()
            writer.cancelWriting()
            throw error
        }
    }

    private func requirePrimaryVideoTrack(in asset: AVAsset) async throws -> AVAssetTrack {
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let first = videoTracks.first else {
            throw ExportError.missingVideoTrack
        }
        return first
    }

    private func makeVideoOutputSettings(
        size: CGSize,
        nominalFrameRate: Double,
        sourceEstimatedDataRate: Double
    ) -> [String: Any] {
        let fps = max(24, nominalFrameRate > 0 ? nominalFrameRate : 30)
        let pixelCount = max(1, size.width * size.height)
        let baselineBitRate = pixelCount * fps * 0.20
        let sourceBitRate = max(0, sourceEstimatedDataRate)
        let sourceTargetBitRate = sourceBitRate > 0 ? sourceBitRate * 1.10 : 0
        let selectedBitRate = max(baselineBitRate, sourceTargetBitRate)
        let averageBitRate = Int(max(10_000_000, min(120_000_000, selectedBitRate)))

        return [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: averageBitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
    }

    private func copyAudioSamples(
        from output: AVAssetReaderTrackOutput,
        to input: AVAssetWriterInput,
        writer: AVAssetWriter
    ) async throws {
        while let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()

            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                if writer.status == .failed {
                    throw ExportError.exportFailed(Self.errorMessage(prefix: "Writer failed while waiting for audio input", error: writer.error))
                }
                if writer.status == .cancelled {
                    throw CancellationError()
                }
                try await Task.sleep(nanoseconds: 1_000_000)
            }

            if !input.append(sampleBuffer) {
                throw ExportError.exportFailed(Self.errorMessage(prefix: "Failed while appending audio", error: writer.error))
            }
        }
    }

    private func finishWriting(_ writer: AVAssetWriter) async throws {
        let box = WriterBox(writer: writer)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.writer.finishWriting {
                if let error = box.writer.error {
                    continuation.resume(throwing: ExportError.exportFailed(error.localizedDescription))
                    return
                }
                continuation.resume(returning: ())
            }
        }
    }

    private nonisolated static func createPixelBuffer(
        width: Int,
        height: Int,
        sharedState: OverlayRenderSharedState
    ) throws -> CVPixelBuffer {
        var fallbackBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            sharedState.pixelBufferAttributes as CFDictionary,
            &fallbackBuffer
        )
        guard status == kCVReturnSuccess, let fallbackBuffer else {
            throw ExportError.exportFailed("Failed to allocate render buffer")
        }
        return fallbackBuffer
    }

    private nonisolated static func errorMessage(prefix: String, error: Error?) -> String {
        if let error {
            return "\(prefix): \(error.localizedDescription)"
        }
        return prefix
    }

    nonisolated static func renderInFlightLimit(workerCount: Int, queueDepth: Int) -> Int {
        let normalizedWorkers = max(1, workerCount)
        let normalizedDepth = max(1, queueDepth)
        return min(normalizedWorkers, normalizedDepth)
    }

    private nonisolated static func renderFrame(
        index: Int,
        sampleBuffer: CMSampleBuffer,
        sharedState: OverlayRenderSharedState,
        context: CIContext
    ) throws -> RenderedFrame {
        guard let sourceBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            throw ExportError.exportFailed("Video sample is missing image buffer")
        }

        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let sourceImage = CIImage(cvPixelBuffer: sourceBuffer)
        let normalizedSourceImage = sourceImage.transformed(
            by: CGAffineTransform(
                translationX: -sourceImage.extent.origin.x,
                y: -sourceImage.extent.origin.y
            )
        )
        let overlayExtent = CGRect(origin: .zero, size: normalizedSourceImage.extent.size)
        let outputSeconds = max(0, presentationTime.seconds)
        let cachedStaticHUD: CIImage? = {
            let hudExtent = sharedState.staticHUD.extent
            let sizeMatches = abs(hudExtent.width - overlayExtent.width) < 0.5
                && abs(hudExtent.height - overlayExtent.height) < 0.5
            return sizeMatches ? sharedState.staticHUD : nil
        }()

        let outputImage: CIImage
        if let mapped = OverlayRenderer.mapSourceSeconds(
            forOutputSeconds: outputSeconds,
            timelineSegments: sharedState.timelineSegments
        ),
        mapped.sampleSourceIndex >= 0,
        mapped.sampleSourceIndex < sharedState.sampleSources.count,
        let sampleBounds = sharedState.sampleBoundsBySource[mapped.sampleSourceIndex],
        let sample = OverlayRenderer.renderSampleAtSourceSeconds(
            max(0, mapped.sourceSeconds + sharedState.overlayOptions.timeOffsetSeconds),
            from: sharedState.sampleSources[mapped.sampleSourceIndex],
            sampleBounds: sampleBounds
        ) {
            let debugInfo: OverlayFrameDebugInfo?
            if sharedState.overlayOptions.debugHUDEnabled {
                let sourceLabel = mapped.sampleSourceIndex < sharedState.sampleSourceLabels.count
                    ? sharedState.sampleSourceLabels[mapped.sampleSourceIndex]
                    : nil
                debugInfo = OverlayFrameDebugInfo(
                    outputSeconds: outputSeconds,
                    mappedSourceSeconds: mapped.sourceSeconds,
                    adjustedSourceSeconds: max(0, mapped.sourceSeconds + sharedState.overlayOptions.timeOffsetSeconds),
                    timeOffsetSeconds: sharedState.overlayOptions.timeOffsetSeconds,
                    sampleSourceIndex: mapped.sampleSourceIndex,
                    sampleSourceLabel: sourceLabel
                )
            } else {
                debugInfo = nil
            }

            if let hud = OverlayRenderer.renderOverlayImage(
                sample: sample,
                extent: overlayExtent,
                debugInfo: debugInfo,
                staticHUD: cachedStaticHUD
            ) {
                outputImage = hud.composited(over: normalizedSourceImage)
            } else {
                outputImage = normalizedSourceImage
            }
        } else {
            outputImage = normalizedSourceImage
        }

        let renderBuffer = try Self.createPixelBuffer(
            width: CVPixelBufferGetWidth(sourceBuffer),
            height: CVPixelBufferGetHeight(sourceBuffer),
            sharedState: sharedState
        )
        context.render(
            outputImage,
            to: renderBuffer,
            bounds: overlayExtent,
            colorSpace: sharedState.colorSpace
        )

        return RenderedFrame(
            index: index,
            presentationTime: presentationTime,
            pixelBuffer: renderBuffer
        )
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
        let exportSessionBox = ExportSessionBox(session: exportSession)

        do {
            try await withTaskCancellationHandler {
                try await exportSession.export(to: tempOutputURL, as: outputType)
            } onCancel: {
                exportSessionBox.session.cancelExport()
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
