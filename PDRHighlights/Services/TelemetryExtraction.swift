import AVFoundation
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

struct PlannedSegmentKey: Hashable, Sendable {
    let startSecond: Int
    let endSecond: Int
}

extension PlannedSegment {
    var key: PlannedSegmentKey {
        PlannedSegmentKey(startSecond: startSecond, endSecond: endSecond)
    }
}

struct OverlayTelemetrySample: Sendable {
    let speedMps: Double
    let throttle: Double
    let brake: Double
    let rpm: Double
    let gear: Int
    let latG: Double
    let lonG: Double
    let steeringDeg: Double
}

struct QuickTelemetryStats: Sendable {
    let maxSpeedMPH: Double
    let maxRPM: Double
    let maxCombinedG: Double
    let peakCombinedGSecond: Double?
    let wotSeconds: Double
    let durationSeconds: Double?
    let fileSizeBytes: UInt64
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
    nonisolated func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession
    nonisolated func quickScan(from inputURL: URL) async throws -> QuickTelemetryStats
    nonisolated func extractMaybeAndBest(from inputURL: URL) async throws -> (maybe: TelemetrySession, best: TelemetrySession)
}

extension TelemetryExtractionService {
    nonisolated func extractMaybeAndBest(from inputURL: URL) async throws -> (maybe: TelemetrySession, best: TelemetrySession) {
        // Default fallback keeps compatibility for stubs and alternate extractors.
        let maybe = try await extract(from: inputURL, filterMode: .maybeInteresting)
        let best = try await extract(from: inputURL, filterMode: .onlyBest)
        return (maybe: maybe, best: best)
    }
}

private struct TelemetryDecodeLimits {
    let maxSamples: Int
    let maxPackets: Int
    let includeHighlightPlanningInputs: Bool
    let includeTimingDebugData: Bool

    nonisolated static let full = TelemetryDecodeLimits(
        maxSamples: 2_000,
        maxPackets: 2_500,
        includeHighlightPlanningInputs: true,
        includeTimingDebugData: true
    )

    nonisolated static let quickScan = TelemetryDecodeLimits(
        maxSamples: 700,
        maxPackets: 2_000,
        includeHighlightPlanningInputs: false,
        includeTimingDebugData: false
    )
}

private struct ParsedTelemetryData {
    let inputURL: URL
    let fileSizeBytes: UInt64
    let packetRecords: [PacketRecord]
    let headerMinusPTSSeconds: Double?
    let overlaySamplesByDecisecond: [Int: OverlayTelemetrySample]
    let contiguousBuckets: [TimestampedFeatureBucket]
}

struct BasicTelemetryExtractionService: TelemetryExtractionService {
    nonisolated func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        let parsed = try parseTelemetryData(from: inputURL, limits: .full)
        return buildTelemetrySession(from: parsed, filterMode: filterMode)
    }

    nonisolated func extractMaybeAndBest(from inputURL: URL) async throws -> (maybe: TelemetrySession, best: TelemetrySession) {
        let parsed = try parseTelemetryData(from: inputURL, limits: .full)
        let maybe = buildTelemetrySession(from: parsed, filterMode: .maybeInteresting)
        let best = buildTelemetrySession(from: parsed, filterMode: .onlyBest)
        return (maybe: maybe, best: best)
    }

    nonisolated func quickScan(from inputURL: URL) async throws -> QuickTelemetryStats {
        let asset = AVURLAsset(url: inputURL)
        let durationSeconds: Double?
        do {
            let duration = try await asset.load(.duration)
            durationSeconds = duration.seconds.isFinite ? max(0, duration.seconds) : nil
        } catch {
            durationSeconds = nil
        }

        let parsed = try parseTelemetryData(from: inputURL, limits: .quickScan)
        let overlaySamplesByDecisecond = parsed.overlaySamplesByDecisecond

        var maxSpeedMps = 0.0
        var maxRPM = 0.0
        var peakCombinedGTick: Int?
        var maxCombinedG = 0.0
        var wotTicks = 0
        for (tick, sample) in overlaySamplesByDecisecond {
            maxSpeedMps = max(maxSpeedMps, sample.speedMps)
            maxRPM = max(maxRPM, sample.rpm)
            let g = hypot(sample.latG, sample.lonG)
            if g > maxCombinedG {
                maxCombinedG = g
                peakCombinedGTick = tick
            }
            if sample.throttle >= 0.98, sample.brake <= 0.05 {
                wotTicks += 1
            }
        }

        return QuickTelemetryStats(
            maxSpeedMPH: max(0, maxSpeedMps * 2.2369362921),
            maxRPM: max(0, maxRPM),
            maxCombinedG: max(0, maxCombinedG),
            peakCombinedGSecond: peakCombinedGTick.map { Double($0) / 10.0 },
            wotSeconds: Double(wotTicks) / 10.0,
            durationSeconds: durationSeconds,
            fileSizeBytes: parsed.fileSizeBytes
        )
    }

    nonisolated private func buildTelemetrySession(
        from parsed: ParsedTelemetryData,
        filterMode: HighlightFilterMode
    ) -> TelemetrySession {
        let scores = computeScores(
            buckets: parsed.contiguousBuckets.map(\.bucket),
            filterMode: filterMode
        )
        let highlightSegments = selectHighlightSegments(
            buckets: parsed.contiguousBuckets,
            scores: scores,
            filterMode: filterMode
        )
        let highlightSegmentLines = renderHighlightSegmentPreview(segments: highlightSegments)
        let timingDebugLines = renderTimingDebugPreview(
            packetRecords: parsed.packetRecords,
            overlaySamplesByDecisecond: parsed.overlaySamplesByDecisecond,
            headerMinusPTSSeconds: parsed.headerMinusPTSSeconds
        )
        let outputLines = highlightSegmentLines
            + [""]
            + ["timing debug"]
            + timingDebugLines

        return TelemetrySession(
            inputURL: parsed.inputURL,
            fileSizeBytes: parsed.fileSizeBytes,
            highlightSegmentLines: outputLines,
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
            overlaySamplesByDecisecond: parsed.overlaySamplesByDecisecond
        )
    }

    nonisolated private func parseTelemetryData(
        from inputURL: URL,
        limits: TelemetryDecodeLimits
    ) throws -> ParsedTelemetryData {
        let fileSizeBytes = try validateAndReadFileSize(for: inputURL)

        return try autoreleasepool {
            let data = try readMappedData(from: inputURL)
            let (telemetryTrack, metadata) = try parseTelemetryTrackAndMetadata(from: data)
            let preview = try extractPacketPreview(
                inTelemetryTrak: telemetryTrack,
                data: data,
                maxSamples: limits.maxSamples,
                includePreviewLines: false
            )
            let resolver = ChannelResolver(channelsByID: metadata.channelsByID)
            let resolved = resolver.resolveRequiredChannels()
            let decoded = decodeTelemetryAggregates(
                packetRecords: preview.packetRecords,
                metadata: metadata,
                resolved: resolved,
                maxPackets: limits.maxPackets,
                includeFeatureBuckets: limits.includeHighlightPlanningInputs
            )
            let overlaySamplesByDecisecond = decoded.overlaySamplesByDecisecond
            let packetRecordsForOutput = limits.includeTimingDebugData ? preview.packetRecords : []
            let headerMinusPTSSeconds = limits.includeTimingDebugData
                ? estimateHeaderMinusPTSSeconds(packetRecords: preview.packetRecords)
                : nil

            let contiguousBuckets: [TimestampedFeatureBucket]
            if limits.includeHighlightPlanningInputs {
                let buckets = decoded.bucketsBySecond
                contiguousBuckets = buildContiguousBuckets(buckets: buckets)
            } else {
                contiguousBuckets = []
            }

            return ParsedTelemetryData(
                inputURL: inputURL,
                fileSizeBytes: fileSizeBytes,
                packetRecords: packetRecordsForOutput,
                headerMinusPTSSeconds: headerMinusPTSSeconds,
                overlaySamplesByDecisecond: overlaySamplesByDecisecond,
                contiguousBuckets: contiguousBuckets
            )
        }
    }

    nonisolated private func validateAndReadFileSize(for inputURL: URL) throws -> UInt64 {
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
        return fileSizeBytes
    }

    nonisolated private func readMappedData(from inputURL: URL) throws -> Data {
        do {
            return try Data(contentsOf: inputURL, options: [.mappedIfSafe])
        } catch {
            throw TelemetryExtractionError.decodeFailed("Failed to read file: \(error.localizedDescription)")
        }
    }

    nonisolated private func parseTelemetryTrackAndMetadata(
        from data: Data
    ) throws -> (telemetryTrack: MP4BoxHeader, metadata: MetadataSummary) {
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
        return (telemetryTrack: telemetryTrack, metadata: metadata)
    }

    nonisolated func renderTimingDebugPreview(
        packetRecords: [PacketRecord],
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        headerMinusPTSSeconds: Double?
    ) -> [String] {
        guard !packetRecords.isEmpty else {
            return ["no packets decoded"]
        }

        var lines: [String] = []
        let headerSeconds = packetRecords.map { Double($0.timestampTicks) / 10_000_000.0 }
        let minHeader = headerSeconds.min() ?? 0
        let maxHeader = headerSeconds.max() ?? 0

        let ptsValues = packetRecords.compactMap(\.samplePTSSeconds)
        let minPTS = ptsValues.min()
        let maxPTS = ptsValues.max()

        let deltas = packetRecords.compactMap { packet -> Double? in
            guard let pts = packet.samplePTSSeconds else { return nil }
            return (Double(packet.timestampTicks) / 10_000_000.0) - pts
        }
        let avgDelta = deltas.isEmpty ? nil : deltas.reduce(0, +) / Double(deltas.count)
        let minDelta = deltas.min()
        let maxDelta = deltas.max()

        lines.append(String(format: "packets=%d overlay_ticks=%d", packetRecords.count, overlaySamplesByDecisecond.count))
        lines.append(String(format: "header_time_range=%.3f..%.3f sec", minHeader, maxHeader))
        if let minPTS, let maxPTS {
            lines.append(String(format: "sample_pts_range=%.3f..%.3f sec", minPTS, maxPTS))
        } else {
            lines.append("sample_pts_range=na")
        }
        if let avgDelta, let minDelta, let maxDelta {
            lines.append(String(format: "header_minus_pts avg=%.3f min=%.3f max=%.3f sec", avgDelta, minDelta, maxDelta))
        } else {
            lines.append("header_minus_pts=na")
        }
        if let headerMinusPTSSeconds {
            lines.append(String(format: "applied_mapping=per_packet_pts (median_header_minus_pts=%.3f sec)", headerMinusPTSSeconds))
        } else {
            lines.append("applied_mapping=header_time_only (no packet pts mapping)")
        }

        if let minOverlay = overlaySamplesByDecisecond.keys.min(), let maxOverlay = overlaySamplesByDecisecond.keys.max() {
            lines.append(String(format: "overlay_time_range=%.3f..%.3f sec", Double(minOverlay) / 10.0, Double(maxOverlay) / 10.0))
        } else {
            lines.append("overlay_time_range=na")
        }

        lines.append("packet rows: idx sample pts header d(sec)")
        for (idx, packet) in packetRecords.prefix(8).enumerated() {
            let header = Double(packet.timestampTicks) / 10_000_000.0
            if let pts = packet.samplePTSSeconds {
                lines.append(String(format: "%3d %6d %8.3f %8.3f %+7.3f", idx, packet.sampleIndex, pts, header, header - pts))
            } else {
                lines.append("\(idx) \(packet.sampleIndex) na \(String(format: "%.3f", header)) na")
            }
        }

        return lines
    }

    nonisolated func estimateHeaderMinusPTSSeconds(packetRecords: [PacketRecord]) -> Double? {
        let deltas = packetRecords.compactMap { packet -> Double? in
            guard let pts = packet.samplePTSSeconds else { return nil }
            return (Double(packet.timestampTicks) / 10_000_000.0) - pts
        }
        guard !deltas.isEmpty else { return nil }

        // Use median for robustness against startup/transient outliers.
        let sorted = deltas.sorted()
        return sorted[sorted.count / 2]
    }

}
