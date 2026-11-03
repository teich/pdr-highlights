import AVFoundation
import Foundation
import Testing
@testable import PDRCore

@Suite("Export Service End-to-End")
struct ExportServiceEndToEndTests {
    private actor ProgressLog {
        private(set) var values: [Double] = []
        func append(_ value: Double) { values.append(value) }
    }

    private let samples: [Int: OverlayTelemetrySample] = Dictionary(uniqueKeysWithValues: (0...40).map { tick in
        (tick, OverlayTelemetrySample(
            speedMps: Double(tick), throttle: 0.8, brake: 0, rpm: 4_000, gear: 3, latG: 0.4, lonG: 0.1, steeringDeg: 5
        ))
    })

    @Test("Full overlay export writes a playable file with the source duration")
    func fullOverlayExport() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try await makeSourceVideo(in: folder, seconds: 2)
        let output = folder.appendingPathComponent("out.mp4")
        let progress = ProgressLog()

        try await ExportService().exportFullVideoWithOverlay(
            inputURL: input,
            overlaySamplesByDecisecond: samples,
            overlayOptions: HighlightsOverlayOptions(timeOffsetSeconds: 0, debugHUDEnabled: false),
            outputURL: output,
            onProgress: { value in Task { await progress.append(value) } }
        )

        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration).seconds
        #expect(try await !asset.loadTracks(withMediaType: .video).isEmpty)
        #expect(abs(duration - 2) < 0.2)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await progress.values.last == 1)
    }

    @Test("Highlights reel export concatenates the chosen segments")
    func highlightsReelExport() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try await makeSourceVideo(in: folder, seconds: 4)
        let output = folder.appendingPathComponent("reel.mp4")
        let segments = [
            PlannedSegment(startSecond: 0, endSecond: 0, durationSeconds: 1, totalScore: 1, averageScore: 1, peakScore: 1),
            PlannedSegment(startSecond: 2, endSecond: 2, durationSeconds: 1, totalScore: 1, averageScore: 1, peakScore: 1),
        ]

        try await ExportService().exportHighlightsReel(
            inputs: [HighlightsReelInput(inputURL: input, highlightSegments: segments, overlaySamplesByDecisecond: samples)],
            overlayOptions: HighlightsOverlayOptions(timeOffsetSeconds: 0.65, debugHUDEnabled: true),
            outputURL: output,
            onProgress: { _ in }
        )

        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        #expect(abs(duration - 2) < 0.2)
    }

    @Test("Cancelling an export throws CancellationError and leaves no output")
    func cancelledExportLeavesNoOutput() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try await makeSourceVideo(in: folder, seconds: 2)
        let output = folder.appendingPathComponent("out.mp4")
        let samples = self.samples

        let task = Task {
            try await ExportService().exportFullVideoWithOverlay(
                inputURL: input,
                overlaySamplesByDecisecond: samples,
                overlayOptions: HighlightsOverlayOptions(timeOffsetSeconds: 0, debugHUDEnabled: false),
                outputURL: output,
                onProgress: { _ in }
            )
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test("Cancelling mid-export throws CancellationError without crashing the writer")
    func cancelledMidExport() async throws {
        let folder = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = try await makeSourceVideo(in: folder, seconds: 10)
        let output = folder.appendingPathComponent("out.mp4")
        let samples = self.samples
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)

        let task = Task {
            try await ExportService().exportFullVideoWithOverlay(
                inputURL: input,
                overlaySamplesByDecisecond: samples,
                overlayOptions: HighlightsOverlayOptions(timeOffsetSeconds: 0, debugHUDEnabled: false),
                outputURL: output,
                onProgress: { value in
                    if value > 0 { startedContinuation.yield() }
                }
            )
        }
        for await _ in started { break }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: - Fixtures

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PDRCoreExport-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes a small solid-color H.264 clip at 30 fps.
    private func makeSourceVideo(in folder: URL, seconds: Int) async throws -> URL {
        let url = folder.appendingPathComponent("source.mp4")
        let size = 128
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size,
            AVVideoHeightKey: size,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: size,
            kCVPixelBufferHeightKey as String: size,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<(seconds * 30) {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(1))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixelBuffer = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            memset(CVPixelBufferGetBaseAddress(pixelBuffer), Int32(frame * 4 % 255), CVPixelBufferGetDataSize(pixelBuffer))
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            #expect(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
        }

        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }
}
