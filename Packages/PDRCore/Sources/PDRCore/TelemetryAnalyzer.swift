import AVFoundation
import Foundation

public enum TelemetryAnalysisError: LocalizedError, Sendable, Equatable {
    case unsupportedInput(String)
    case emptyFile
    case unreadable(String)
    case invalidMP4(String)
    case telemetryMissing(String)
    case decodeFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedInput(message),
             let .unreadable(message),
             let .invalidMP4(message),
             let .telemetryMissing(message),
             let .decodeFailed(message):
            return message
        case .emptyFile:
            return "Input file is empty"
        }
    }

    /// Short label for the sidebar badge and the skipped-files alert.
    public var userFacingReason: String {
        switch self {
        case .telemetryMissing:
            return "No PDR Data"
        case .invalidMP4:
            return "Not a Valid MP4"
        case .emptyFile:
            return "Empty File"
        case .unsupportedInput, .unreadable, .decodeFailed:
            return "Unsupported File"
        }
    }
}

public protocol TelemetryAnalyzing: Sendable {
    func analyze(_ inputURL: URL) async throws -> FileAnalysis
}

public struct TelemetryAnalyzer: TelemetryAnalyzing {
    public init() {}

    @concurrent
    public func analyze(_ inputURL: URL) async throws -> FileAnalysis {
        let fileSizeBytes = try validateAndReadFileSize(for: inputURL)
        let durationSeconds = await loadDurationSeconds(of: inputURL)
        try Task.checkCancellation()

        let decoded = try autoreleasepool {
            try decodeTelemetry(from: inputURL)
        }
        try Task.checkCancellation()

        let buckets = HighlightPlanner.buildContiguousBuckets(buckets: decoded.bucketsBySecond)
        let best = HighlightPlanner.planSegments(buckets: buckets, filterMode: .onlyBest)
        let maybe = HighlightPlanner.planSegments(buckets: buckets, filterMode: .maybeInteresting)

        return FileAnalysis(
            url: inputURL,
            fileSizeBytes: fileSizeBytes,
            durationSeconds: durationSeconds,
            stats: TelemetryStats.compute(from: decoded.overlaySamplesByDecisecond),
            overlaySamplesByDecisecond: decoded.overlaySamplesByDecisecond,
            bestSegments: best,
            maybeInterestingSegments: HighlightPlanner.mergeMaybeInteresting(maybe: maybe, best: best)
        )
    }

    private func decodeTelemetry(
        from inputURL: URL
    ) throws -> (overlaySamplesByDecisecond: [Int: OverlayTelemetrySample], bucketsBySecond: [Int: FeatureBucket]) {
        let data: Data
        do {
            data = try Data(contentsOf: inputURL, options: [.mappedIfSafe])
        } catch {
            throw TelemetryAnalysisError.unreadable("Failed to read file: \(error.localizedDescription)")
        }

        let (telemetryTrack, metadata) = try parseTelemetryTrackAndMetadata(from: data)
        let packetRecords = try MP4BoxParser.readPacketRecords(inTelemetryTrak: telemetryTrack, data: data)
        let resolved = ChannelResolver(channelsByID: metadata.channelsByID).resolveRequiredChannels()
        return TelemetryDecoder.decodeTelemetryAggregates(
            packetRecords: packetRecords,
            metadata: metadata,
            resolved: resolved
        )
    }

    private func loadDurationSeconds(of inputURL: URL) async -> Double? {
        guard let duration = try? await AVURLAsset(url: inputURL).load(.duration) else { return nil }
        return duration.seconds.isFinite ? max(0, duration.seconds) : nil
    }

    private func validateAndReadFileSize(for inputURL: URL) throws -> UInt64 {
        guard inputURL.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame else {
            throw TelemetryAnalysisError.unsupportedInput("Only MP4 files are supported")
        }

        let values: URLResourceValues
        do {
            values = try inputURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        } catch {
            throw TelemetryAnalysisError.unreadable("Failed to read file: \(error.localizedDescription)")
        }
        guard values.isRegularFile == true else {
            throw TelemetryAnalysisError.unsupportedInput("Input is not a regular file")
        }

        let fileSizeBytes = UInt64(values.fileSize ?? 0)
        guard fileSizeBytes > 0 else {
            throw TelemetryAnalysisError.emptyFile
        }
        return fileSizeBytes
    }

    private func parseTelemetryTrackAndMetadata(
        from data: Data
    ) throws -> (telemetryTrack: MP4BoxHeader, metadata: MetadataSummary) {
        let topLevel: [MP4BoxHeader]
        do {
            topLevel = try MP4BoxParser.parseBoxes(in: data, range: 0..<data.count)
        } catch {
            throw TelemetryAnalysisError.invalidMP4("Not a valid MP4 container")
        }
        guard let moov = topLevel.first(where: { $0.type == "moov" }) else {
            throw TelemetryAnalysisError.invalidMP4("MP4 metadata box 'moov' not found")
        }

        let moovChildren = try MP4BoxParser.parseBoxes(in: data, range: moov.payloadRange)
        let tracks = moovChildren.filter { $0.type == "trak" }
        if tracks.isEmpty {
            throw TelemetryAnalysisError.telemetryMissing("No track boxes found in moov")
        }

        var telemetryTrack: MP4BoxHeader?
        for trak in tracks {
            if let handlerType = try MP4BoxParser.telemetryHandlerType(inTrak: trak, data: data), handlerType == "adrv" {
                telemetryTrack = trak
                break
            }
        }

        guard let telemetryTrack else {
            throw TelemetryAnalysisError.telemetryMissing("No telemetry track with handler type 'adrv' found")
        }

        let stsdEntries = try MP4BoxParser.stsdEntryBoxes(inTelemetryTrak: telemetryTrack, data: data)
        guard let adcoEntry = stsdEntries.first(where: { $0.type == "adco" }) else {
            let types = stsdEntries.map(\.type).joined(separator: ", ")
            throw TelemetryAnalysisError.telemetryMissing("Telemetry track present but 'adco' sample entry not found (stsd: \(types))")
        }

        let metadata = try AliveDriveMetadataParser.parseAdcoMetadata(from: adcoEntry, data: data)
        return (telemetryTrack: telemetryTrack, metadata: metadata)
    }
}
