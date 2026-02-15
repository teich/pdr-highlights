import Foundation

struct TelemetrySession: Sendable {
    let inputURL: URL
    let fileSizeBytes: UInt64
    let highlightSegmentLines: [String]
    let highlightSegments: [PlannedSegment]
    let overlaySamplesByDecisecond: [Int: OverlayTelemetrySample]
}

struct PlannedSegment: Sendable {
    let startSecond: Int
    let endSecond: Int
    let durationSeconds: Int
    let totalScore: Double
    let averageScore: Double
    let peakScore: Double
}

struct OverlayTelemetrySample: Sendable {
    let speedMps: Double
    let throttle: Double
    let brake: Double
    let rpm: Double
}

enum TelemetryExtractionError: LocalizedError, Sendable {
    case unsupportedInput(String)
    case telemetryMissing(String)
    case decodeFailed(String)

    var errorDescription: String? {
        switch self {
        case let .unsupportedInput(message):
            return message
        case let .telemetryMissing(message):
            return message
        case let .decodeFailed(message):
            return message
        }
    }
}

protocol TelemetryExtractionService: Sendable {
    func extract(from inputURL: URL) async throws -> TelemetrySession
}

struct BasicTelemetryExtractionService: TelemetryExtractionService {
    func extract(from inputURL: URL) async throws -> TelemetrySession {
        guard inputURL.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame else {
            throw TelemetryExtractionError.unsupportedInput("Only MP4 files are supported")
        }

        let values = try inputURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw TelemetryExtractionError.unsupportedInput("Input is not a regular file")
        }

        let fileSizeBytes = UInt64(values.fileSize ?? 0)
        guard fileSizeBytes > 0 else {
            throw TelemetryExtractionError.decodeFailed("Input file is empty")
        }

        let data: Data
        do {
            data = try Data(contentsOf: inputURL, options: [.mappedIfSafe])
        } catch {
            throw TelemetryExtractionError.decodeFailed("Failed to read file: \(error.localizedDescription)")
        }

        let topLevel = try parseBoxes(in: data, range: 0..<data.count)
        guard let moov = topLevel.first(where: { $0.type == "moov" }) else {
            throw TelemetryExtractionError.decodeFailed("MP4 metadata box 'moov' not found")
        }

        let moovChildren = try parseBoxes(in: data, range: moov.payloadRange)
        let tracks = moovChildren.filter { $0.type == "trak" }
        if tracks.isEmpty {
            throw TelemetryExtractionError.telemetryMissing("No track boxes found in moov")
        }

        var telemetryTrack: MP4BoxHeader?
        for trak in tracks {
            if let handlerType = try telemetryHandlerType(inTrak: trak, data: data), handlerType == "adrv" {
                telemetryTrack = trak
                break
            }
        }

        guard let telemetryTrack else {
            throw TelemetryExtractionError.telemetryMissing("No telemetry track with handler type 'adrv' found")
        }

        let stsdEntries = try stsdEntryBoxes(inTelemetryTrak: telemetryTrack, data: data)
        guard let adcoEntry = stsdEntries.first(where: { $0.type == "adco" }) else {
            let types = stsdEntries.map(\.type).joined(separator: ", ")
            throw TelemetryExtractionError.telemetryMissing("Telemetry track present but 'adco' sample entry not found (stsd: \(types))")
        }

        let metadata = try parseAdcoMetadata(from: adcoEntry, data: data)
        let preview = try extractPacketPreview(inTelemetryTrak: telemetryTrack, data: data)

        let resolver = ChannelResolver(channelsByID: metadata.channelsByID)
        let resolved = resolver.resolveRequiredChannels()

        let observations = decodeObservations(
            packetRecords: preview.packetRecords,
            metadata: metadata,
            resolved: resolved,
            maxPackets: 2500
        )

        let buckets = buildFeatureBuckets(from: observations)
        let contiguousBuckets = buildContiguousBuckets(buckets: buckets)
        let scores = computeScores(buckets: contiguousBuckets.map(\.bucket))
        let highlightSegments = selectHighlightSegments(
            buckets: contiguousBuckets,
            scores: scores
        )
        let highlightSegmentLines = renderHighlightSegmentPreview(segments: highlightSegments)
        let overlaySamplesByDecisecond = buildOverlaySamplesByDecisecond(observations: observations)

        return TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: fileSizeBytes,
            highlightSegmentLines: highlightSegmentLines,
            highlightSegments: highlightSegments.map {
                PlannedSegment(
                    startSecond: $0.startSecond,
                    endSecond: $0.endSecond,
                    durationSeconds: $0.durationSeconds,
                    totalScore: $0.totalScore,
                    averageScore: $0.averageScore,
                    peakScore: $0.peakScore
                )
            },
            overlaySamplesByDecisecond: overlaySamplesByDecisecond
        )
    }
}
