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
}

struct BasicTelemetryExtractionService: TelemetryExtractionService {
    nonisolated func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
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

        return try autoreleasepool {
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
            let headerMinusPTSSeconds = estimateHeaderMinusPTSSeconds(packetRecords: preview.packetRecords)

            let buckets = buildFeatureBuckets(from: observations)
            let contiguousBuckets = buildContiguousBuckets(buckets: buckets)
            let scores = computeScores(
                buckets: contiguousBuckets.map(\.bucket),
                filterMode: filterMode
            )
            let highlightSegments = selectHighlightSegments(
                buckets: contiguousBuckets,
                scores: scores,
                filterMode: filterMode
            )
            let highlightSegmentLines = renderHighlightSegmentPreview(segments: highlightSegments)
            let overlaySamplesByDecisecond = buildOverlaySamplesByDecisecond(observations: observations)
            let timingDebugLines = renderTimingDebugPreview(
                packetRecords: preview.packetRecords,
                overlaySamplesByDecisecond: overlaySamplesByDecisecond,
                headerMinusPTSSeconds: headerMinusPTSSeconds
            )
            let outputLines = highlightSegmentLines
                + [""]
                + ["timing debug"]
                + timingDebugLines

            return TelemetrySession(
                inputURL: inputURL,
                fileSizeBytes: fileSizeBytes,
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
                overlaySamplesByDecisecond: overlaySamplesByDecisecond
            )
        }
    }

    nonisolated func quickScan(from inputURL: URL) async throws -> QuickTelemetryStats {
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

        let asset = AVURLAsset(url: inputURL)
        let durationSeconds: Double?
        do {
            let duration = try await asset.load(.duration)
            durationSeconds = duration.seconds.isFinite ? max(0, duration.seconds) : nil
        } catch {
            durationSeconds = nil
        }

        return try autoreleasepool {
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
            let preview = try extractPacketPreview(inTelemetryTrak: telemetryTrack, data: data, maxSamples: 700)

            let resolver = ChannelResolver(channelsByID: metadata.channelsByID)
            let resolved = resolver.resolveRequiredChannels()
            let observations = decodeObservations(
                packetRecords: preview.packetRecords,
                metadata: metadata,
                resolved: resolved,
                maxPackets: 2_000
            )
            let overlaySamplesByDecisecond = buildOverlaySamplesByDecisecond(observations: observations)

            let maxSpeedMps = overlaySamplesByDecisecond.values.map(\.speedMps).max() ?? 0
            let maxRPM = overlaySamplesByDecisecond.values.map(\.rpm).max() ?? 0
            var peakCombinedGTick: Int?
            let maxCombinedG = overlaySamplesByDecisecond.reduce(into: 0.0) { acc, pair in
                let tick = pair.key
                let sample = pair.value
                let g = hypot(sample.latG, sample.lonG)
                if g > acc {
                    acc = g
                    peakCombinedGTick = tick
                }
            }
            let wotTicks = overlaySamplesByDecisecond.values.reduce(into: 0) { acc, sample in
                if sample.throttle >= 0.98, sample.brake <= 0.05 {
                    acc += 1
                }
            }

            return QuickTelemetryStats(
                maxSpeedMPH: max(0, maxSpeedMps * 2.2369362921),
                maxRPM: max(0, maxRPM),
                maxCombinedG: max(0, maxCombinedG),
                peakCombinedGSecond: peakCombinedGTick.map { Double($0) / 10.0 },
                wotSeconds: Double(wotTicks) / 10.0,
                durationSeconds: durationSeconds,
                fileSizeBytes: fileSizeBytes
            )
        }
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
