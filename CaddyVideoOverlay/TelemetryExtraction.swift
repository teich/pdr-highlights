import Foundation

struct TelemetrySession: Sendable {
    let inputURL: URL
    let fileSizeBytes: UInt64
    let highlightSegmentLines: [String]
    let highlightSegments: [PlannedSegment]
    let overlaySamplesBySecond: [Int: OverlayTelemetrySample]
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
        let overlaySamplesBySecond = buildOverlaySamplesBySecond(buckets: buckets)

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
            overlaySamplesBySecond: overlaySamplesBySecond
        )
    }

    private func decodeObservations(
        packetRecords: [PacketRecord],
        metadata: MetadataSummary,
        resolved: ResolvedChannels,
        maxPackets: Int
    ) -> [Observation] {
        guard !packetRecords.isEmpty else { return [] }

        var wantedIDs = Set<UInt16>()
        for (_, channelID) in resolved.channelIDsByKey {
            wantedIDs.insert(channelID)
        }

        var observations: [Observation] = []
        let fastest = max(UInt64(1), metadata.adcr.fastestIntervalTicks)

        for packet in packetRecords.prefix(maxPackets) {
            if packet.payload.isEmpty { continue }

            var cursor = 0
            var tick = 0

            while cursor < packet.payload.count {
                let sampleTimestamp = packet.timestampTicks + UInt64(tick) * fastest
                var consumedAny = false

                for rateDef in metadata.adcr.rateDefinitions {
                    guard rateDef.intervalTicks > 0 else { continue }
                    if sampleTimestamp % rateDef.intervalTicks != 0 { continue }

                    for channelDef in rateDef.channels {
                        guard let raw = readRawPayloadValue(from: packet.payload, at: &cursor, rawType: channelDef.rawType) else {
                            return observations
                        }

                        consumedAny = true

                        guard wantedIDs.contains(channelDef.channelID),
                              let channel = metadata.channelsByID[channelDef.channelID]
                        else {
                            continue
                        }

                        let calibrated = applyCalibration(channel: channel, raw: raw)
                        observations.append(
                            Observation(
                                timestampTicks: sampleTimestamp,
                                channelID: channelDef.channelID,
                                channelTag: channel.tag,
                                calibratedValue: calibrated
                            )
                        )
                    }
                }

                if !consumedAny { break }
                tick += 1
            }
        }

        return observations
    }

    private func buildFeatureBuckets(from observations: [Observation]) -> [Int: FeatureBucket] {
        var buckets: [Int: FeatureBucket] = [:]

        for obs in observations {
            let second = Int(obs.timestampTicks / 10_000_000)
            var bucket = buckets[second] ?? FeatureBucket()

            let tag = obs.channelTag
            let value = obs.calibratedValue

            if tag.hasSuffix("throttle.position") {
                bucket.throttleMax = max(bucket.throttleMax, clamp(value, min: 0, max: 1))
            } else if tag.hasSuffix("brake.position") {
                bucket.brakeMax = max(bucket.brakeMax, clamp(value, min: 0, max: 1))
            } else if tag.hasSuffix("enginespeed") || tag.hasSuffix(".rpm") {
                let rpm = value * 60.0 / (2.0 * Double.pi)
                bucket.rpmMax = max(bucket.rpmMax, rpm)
            } else if tag.contains("accelerometer.vehicle.x") || tag.contains("lateralacceleration") {
                let g = abs(value / 9.80665)
                bucket.latAbsMaxG = max(bucket.latAbsMaxG, g)
            } else if tag.contains("accelerometer.vehicle.y") || tag.contains("longitudinalacceleration") {
                let g = abs(value / 9.80665)
                bucket.lonAbsMaxG = max(bucket.lonAbsMaxG, g)
            } else if tag.hasSuffix("channel.speed") || tag.hasSuffix("location.speed") || tag.hasSuffix("gps.speed") {
                let mps = max(0, value)
                bucket.speedMaxMps = max(bucket.speedMaxMps, mps)
            }

            bucket.sampleCount += 1
            buckets[second] = bucket
        }

        return buckets
    }

    private func buildContiguousBuckets(buckets: [Int: FeatureBucket]) -> [TimestampedFeatureBucket] {
        guard !buckets.isEmpty else { return [] }
        let sorted = buckets.keys.sorted()
        guard let start = sorted.first, let end = sorted.last else { return [] }

        var output: [TimestampedFeatureBucket] = []
        output.reserveCapacity(max(0, end - start + 1))

        for second in start...end {
            output.append(
                TimestampedFeatureBucket(
                    second: second,
                    bucket: buckets[second] ?? FeatureBucket()
                )
            )
        }

        return output
    }

    private func buildOverlaySamplesBySecond(buckets: [Int: FeatureBucket]) -> [Int: OverlayTelemetrySample] {
        var output: [Int: OverlayTelemetrySample] = [:]
        output.reserveCapacity(buckets.count)

        for (second, bucket) in buckets {
            output[second] = OverlayTelemetrySample(
                speedMps: bucket.speedMaxMps,
                throttle: bucket.throttleMax,
                brake: bucket.brakeMax,
                rpm: bucket.rpmMax
            )
        }
        return output
    }

    private func computeScores(buckets: [FeatureBucket]) -> [Double] {
        guard !buckets.isEmpty else { return [] }
        var scores = Array(repeating: 0.0, count: buckets.count)

        let gValues = buckets.map { hypot($0.latAbsMaxG, $0.lonAbsMaxG) }
        let tValues = buckets.map(\.throttleMax)
        let rpmValues = buckets.map(\.rpmMax)
        let rpmPeak = rpmValues.max() ?? 0

        let gBase = percentile(gValues, quantile: 0.65)
        let tBase = percentile(tValues, quantile: 0.50)
        let rpmBase = percentile(rpmValues, quantile: 0.65)

        var prevThrottle = 0.0
        var prevBrake = 0.0

        for index in buckets.indices {
            let b = buckets[index]
            let g = gValues[index]
            let controlsDelta = abs(b.throttleMax - prevThrottle) + abs(b.brakeMax - prevBrake)
            prevThrottle = b.throttleMax
            prevBrake = b.brakeMax

            var score =
                2.8 * max(0.0, g - gBase) +
                1.4 * max(0.0, controlsDelta - 0.04) +
                1.2 * b.brakeMax +
                0.8 * max(0.0, b.throttleMax - tBase) +
                0.8 * max(0.0, b.rpmMax - rpmBase) / max(1.0, rpmBase)

            if b.throttleMax < 0.15 && b.brakeMax < 0.05 && controlsDelta < 0.03 {
                score -= 0.35
            }

            if rpmBase < 1.0 && rpmPeak > 1.0 {
                score += 0.2 * (b.rpmMax / rpmPeak)
            }

            scores[index] = score
        }

        return scores
    }

    private func percentile(_ values: [Double], quantile: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let clamped = min(1.0, max(0.0, quantile))
        let index = Int(Double(sorted.count - 1) * clamped)
        return sorted[min(sorted.count - 1, max(0, index))]
    }

    private func selectHighlightSegments(
        buckets: [TimestampedFeatureBucket],
        scores: [Double]
    ) -> [HighlightSegment] {
        guard !buckets.isEmpty, buckets.count == scores.count else { return [] }

        let p80 = percentile(scores, quantile: 0.80)
        let threshold = max(0.35, p80)
        let leadIn = 2
        let tail = 2
        let minDuration = 3
        let maxSegments = 8
        let budgetSeconds = 90

        var seedRuns: [(start: Int, end: Int)] = []
        var runStart: Int?

        for index in scores.indices {
            if scores[index] >= threshold {
                if runStart == nil { runStart = index }
            } else if let start = runStart {
                seedRuns.append((start: start, end: index - 1))
                runStart = nil
            }
        }
        if let start = runStart {
            seedRuns.append((start: start, end: scores.count - 1))
        }

        var expandedRuns: [(start: Int, end: Int)] = seedRuns.map { run in
            (
                start: max(0, run.start - leadIn),
                end: min(scores.count - 1, run.end + tail)
            )
        }

        expandedRuns.sort { $0.start < $1.start }
        var mergedRuns: [(start: Int, end: Int)] = []
        for run in expandedRuns {
            if let last = mergedRuns.last, run.start <= last.end + 1 {
                mergedRuns[mergedRuns.count - 1] = (start: last.start, end: max(last.end, run.end))
            } else {
                mergedRuns.append(run)
            }
        }

        var scoredSegments: [HighlightSegment] = mergedRuns.compactMap { run in
            let duration = run.end - run.start + 1
            guard duration >= minDuration else { return nil }

            let slice = scores[run.start...run.end]
            let scoreSum = slice.reduce(0, +)
            let avgScore = scoreSum / Double(duration)
            let peakScore = slice.max() ?? 0
            let startSecond = buckets[run.start].second
            let endSecond = buckets[run.end].second

            return HighlightSegment(
                startSecond: startSecond,
                endSecond: endSecond,
                durationSeconds: duration,
                totalScore: scoreSum,
                averageScore: avgScore,
                peakScore: peakScore
            )
        }

        scoredSegments.sort {
            if $0.totalScore == $1.totalScore {
                return $0.startSecond < $1.startSecond
            }
            return $0.totalScore > $1.totalScore
        }

        var selected: [HighlightSegment] = []
        var usedBudget = 0
        for segment in scoredSegments {
            if selected.count >= maxSegments { break }
            if usedBudget + segment.durationSeconds > budgetSeconds, !selected.isEmpty { continue }
            selected.append(segment)
            usedBudget += segment.durationSeconds
        }

        return selected.sorted { $0.startSecond < $1.startSecond }
    }

    private func renderHighlightSegmentPreview(segments: [HighlightSegment]) -> [String] {
        guard !segments.isEmpty else {
            return ["No highlight segments selected from current score threshold"]
        }

        var lines: [String] = []
        lines.append("seg start end dur sum avg peak")

        for (index, segment) in segments.enumerated() {
            lines.append(
                String(
                    format: "%3d %5d %5d %3d %7.3f %6.3f %6.3f",
                    index,
                    segment.startSecond,
                    segment.endSecond,
                    segment.durationSeconds,
                    segment.totalScore,
                    segment.averageScore,
                    segment.peakScore
                )
            )
        }

        let totalDuration = segments.reduce(0) { $0 + $1.durationSeconds }
        lines.append("")
        lines.append("summary segments=\(segments.count) total_duration=\(totalDuration)s")
        return lines
    }

    private func clamp(_ value: Double, min: Double, max: Double) -> Double {
        Swift.max(min, Swift.min(max, value))
    }

    private func applyCalibration(channel: ChannelInfo, raw: RawValue) -> Double {
        switch channel.calibration {
        case let .numeric(gain, offset, minRaw, maxRaw):
            let clamped = min(max(raw.doubleValue, minRaw), maxRaw)
            return clamped * gain + offset
        case let .bitfield(mask):
            return Double(raw.uintValue & mask)
        case .none:
            return raw.doubleValue
        }
    }

    private func readRawPayloadValue(from data: Data, at cursor: inout Int, rawType: UInt8) -> RawValue? {
        let size = numericByteSize(for: rawType)
        guard cursor + size <= data.count else {
            return nil
        }

        let offset = cursor
        cursor += size

        switch rawType {
        case 1:
            let v = Int8(bitPattern: data[offset])
            return RawValue(doubleValue: Double(v), uintValue: UInt64(bitPattern: Int64(v)))
        case 2:
            let v = data[offset]
            return RawValue(doubleValue: Double(v), uintValue: UInt64(v))
        case 3:
            let u = data.readUInt16BE(at: offset)
            let v = Int16(bitPattern: u)
            return RawValue(doubleValue: Double(v), uintValue: UInt64(bitPattern: Int64(v)))
        case 4:
            let v = data.readUInt16BE(at: offset)
            return RawValue(doubleValue: Double(v), uintValue: UInt64(v))
        case 5:
            let u = data.readUInt32BE(at: offset)
            let v = Int32(bitPattern: u)
            return RawValue(doubleValue: Double(v), uintValue: UInt64(bitPattern: Int64(v)))
        case 6:
            let v = data.readUInt32BE(at: offset)
            return RawValue(doubleValue: Double(v), uintValue: UInt64(v))
        case 7:
            let u = data.readUInt64BE(at: offset)
            let v = Int64(bitPattern: u)
            return RawValue(doubleValue: Double(v), uintValue: UInt64(bitPattern: v))
        case 8:
            let v = data.readUInt64BE(at: offset)
            return RawValue(doubleValue: Double(v), uintValue: v)
        case 9:
            let bits = data.readUInt32BE(at: offset)
            return RawValue(doubleValue: Double(Float(bitPattern: bits)), uintValue: UInt64(bits))
        case 10:
            let bits = data.readUInt64BE(at: offset)
            return RawValue(doubleValue: Double(bitPattern: bits), uintValue: bits)
        default:
            return nil
        }
    }

    private func parseAdcoMetadata(from adco: MP4BoxHeader, data: Data) throws -> MetadataSummary {
        guard adco.payloadRange.count >= 8 else {
            throw TelemetryExtractionError.decodeFailed("Invalid adco sample entry payload")
        }

        let childRange = (adco.payloadRange.lowerBound + 8)..<adco.payloadRange.upperBound
        let children = try parseBoxes(in: data, range: childRange)

        let adud = children.first(where: { $0.type == "adud" })
        let adcr = children.first(where: { $0.type == "adcr" })
        let adcp = children.first(where: { $0.type == "adcp" })

        guard let adcr, let adcp else {
            throw TelemetryExtractionError.decodeFailed("adco missing required adcr/adcp boxes")
        }

        let units = try adud.map { try parseAdud($0, data: data) } ?? [:]
        let adcrInfo = try parseAdcr(adcr, data: data)
        let channelsByID = try parseAdcp(adcp, data: data, channelRawTypeByID: adcrInfo.channelRawTypeByID)

        return MetadataSummary(unitCount: units.count, adcr: adcrInfo, channelsByID: channelsByID)
    }

    private func parseAdud(_ box: MP4BoxHeader, data: Data) throws -> [UInt16: String] {
        var reader = BinaryReader(data: data, range: box.payloadRange)
        var units: [UInt16: String] = [:]

        while reader.remaining > 0 {
            let id = try reader.readUInt16()
            let tag = try reader.readNullTerminatedUTF8()
            units[id] = tag
        }

        return units
    }

    private func parseAdcr(_ box: MP4BoxHeader, data: Data) throws -> AdcrInfo {
        var reader = BinaryReader(data: data, range: box.payloadRange)

        let tableCount = Int(try reader.readUInt8())
        var rateDefinitionCount = 0
        var channelRawTypeByID: [UInt16: UInt8] = [:]
        var rateDefinitions: [RateDefinition] = []
        var fastest: UInt64 = .max

        for _ in 0..<tableCount {
            _ = try reader.readUInt8() // rateTableId
            let numRateDefs = Int(try reader.readUInt8())
            rateDefinitionCount += numRateDefs

            for _ in 0..<numRateDefs {
                let interval = try reader.readUInt64()
                fastest = min(fastest, interval)
                let numChannels = Int(try reader.readUInt16())

                var channels: [RateChannelDefinition] = []
                channels.reserveCapacity(numChannels)

                for _ in 0..<numChannels {
                    let channelID = try reader.readUInt16()
                    let rawType = try reader.readUInt8()
                    channelRawTypeByID[channelID] = rawType
                    channels.append(RateChannelDefinition(channelID: channelID, rawType: rawType))
                }

                rateDefinitions.append(RateDefinition(intervalTicks: interval, channels: channels))
            }
        }

        return AdcrInfo(
            rateTableCount: tableCount,
            rateDefinitionCount: rateDefinitionCount,
            channelRawTypeByID: channelRawTypeByID,
            rateDefinitions: rateDefinitions,
            fastestIntervalTicks: fastest == .max ? 1 : fastest
        )
    }

    private func parseAdcp(
        _ box: MP4BoxHeader,
        data: Data,
        channelRawTypeByID: [UInt16: UInt8]
    ) throws -> [UInt16: ChannelInfo] {
        var reader = BinaryReader(data: data, range: box.payloadRange)
        var channels: [UInt16: ChannelInfo] = [:]

        while reader.remaining > 0 {
            let channelID = try reader.readUInt16()
            let tag = try reader.readNullTerminatedUTF8()
            _ = try reader.readUInt16() // quantityId

            let calibrationType = try reader.readUInt8()
            let calibratedDataType = try reader.readUInt8()
            let rawType = channelRawTypeByID[channelID]

            let calibration = try parseCalibration(
                reader: &reader,
                calibrationType: calibrationType,
                calibratedDataType: calibratedDataType,
                rawDataType: rawType
            )

            channels[channelID] = ChannelInfo(
                channelID: channelID,
                tag: tag,
                calibrationType: calibrationType,
                rawType: rawType,
                calibration: calibration
            )
        }

        return channels
    }

    private func parseCalibration(
        reader: inout BinaryReader,
        calibrationType: UInt8,
        calibratedDataType: UInt8,
        rawDataType: UInt8?
    ) throws -> CalibrationInfo {
        switch calibrationType {
        case 1:
            let gain = try reader.readFloat64BE()
            let offset = try reader.readFloat64BE()
            let rawType = rawDataType ?? calibratedDataType
            let minRaw = try reader.readNumericDouble(rawType)
            let maxRaw = try reader.readNumericDouble(rawType)
            return .numeric(gain: gain, offset: offset, minRaw: minRaw, maxRaw: maxRaw)

        case 2:
            let valueSize = numericByteSize(for: calibratedDataType)
            let numBitFields = Int(try reader.readUInt8())
            var firstMask: UInt64 = .max

            for bitFieldIndex in 0..<numBitFields {
                _ = try reader.readNullTerminatedUTF8()
                let mask = try reader.readUnsignedValue(byteCount: valueSize)
                if bitFieldIndex == 0 { firstMask = mask }

                _ = try reader.readNullTerminatedUTF8()
                _ = try reader.readUnsignedValue(byteCount: valueSize)

                let numEntries = Int(try reader.readUInt8())
                for _ in 0..<numEntries {
                    _ = try reader.readNullTerminatedUTF8()
                    _ = try reader.readUnsignedValue(byteCount: valueSize)
                }
            }

            return .bitfield(mask: firstMask)

        default:
            return .none
        }
    }

    private func numericByteSize(for dataType: UInt8) -> Int {
        switch dataType {
        case 1, 2: return 1
        case 3, 4: return 2
        case 5, 6, 9: return 4
        case 7, 8, 10: return 8
        default: return 4
        }
    }

    private func telemetryHandlerType(inTrak trak: MP4BoxHeader, data: Data) throws -> String? {
        guard let mdia = try firstChild(named: "mdia", in: trak, data: data),
              let hdlr = try firstChild(named: "hdlr", in: mdia, data: data)
        else {
            return nil
        }

        guard hdlr.payloadRange.count >= 12 else {
            throw TelemetryExtractionError.decodeFailed("Invalid hdlr payload size")
        }

        return data.readFourCC(at: hdlr.payloadRange.lowerBound + 8)
    }

    private func stsdEntryBoxes(inTelemetryTrak trak: MP4BoxHeader, data: Data) throws -> [MP4BoxHeader] {
        let (_, _, _, stsd) = try telemetrySampleTables(inTelemetryTrak: trak, data: data)
        guard stsd.payloadRange.count >= 8 else {
            throw TelemetryExtractionError.decodeFailed("Invalid stsd payload size")
        }

        let entryCount = Int(data.readUInt32BE(at: stsd.payloadRange.lowerBound + 4))
        var cursor = stsd.payloadRange.lowerBound + 8
        var entries: [MP4BoxHeader] = []

        for _ in 0..<entryCount {
            let entry = try parseSingleBox(in: data, at: cursor, upperBound: stsd.payloadRange.upperBound)
            entries.append(entry)
            cursor += entry.size
        }

        return entries
    }

    private func telemetrySampleTables(
        inTelemetryTrak trak: MP4BoxHeader,
        data: Data
    ) throws -> (stbl: MP4BoxHeader, stsz: MP4BoxHeader, stsc: MP4BoxHeader, stsd: MP4BoxHeader) {
        guard let mdia = try firstChild(named: "mdia", in: trak, data: data),
              let minf = try firstChild(named: "minf", in: mdia, data: data),
              let stbl = try firstChild(named: "stbl", in: minf, data: data),
              let stsd = try firstChild(named: "stsd", in: stbl, data: data),
              let stsz = try firstChild(named: "stsz", in: stbl, data: data),
              let stsc = try firstChild(named: "stsc", in: stbl, data: data)
        else {
            throw TelemetryExtractionError.decodeFailed("Missing required stbl child box (stsd/stsz/stsc)")
        }

        return (stbl, stsz, stsc, stsd)
    }

    private func extractPacketPreview(inTelemetryTrak trak: MP4BoxHeader, data: Data) throws -> PacketPreviewResult {
        let (stbl, stsz, stsc, _) = try telemetrySampleTables(inTelemetryTrak: trak, data: data)
        let chunkBox = try firstChild(named: "stco", in: stbl, data: data)
            ?? firstChild(named: "co64", in: stbl, data: data)

        guard let chunkBox else {
            throw TelemetryExtractionError.decodeFailed("Missing stco/co64 chunk offsets table")
        }

        let sampleSizes = try parseStszSampleSizes(stsz, data: data)
        let chunkOffsets = try parseChunkOffsets(chunkBox, data: data)
        let stscEntries = try parseStscEntries(stsc, data: data)
        let sampleLocations = try mapSamplesToOffsets(sampleSizes: sampleSizes, chunkOffsets: chunkOffsets, stscEntries: stscEntries)

        var packetLines: [String] = []
        var packetRecords: [PacketRecord] = []
        var packetIndex = 0

        for location in sampleLocations.prefix(2000) {
            guard location.offset >= 0,
                  location.size > 0,
                  location.offset + location.size <= data.count
            else { continue }

            let sampleData = data.subdata(in: location.offset..<(location.offset + location.size))
            let parsed = parsePacketRecords(in: sampleData)

            for packet in parsed {
                if packetLines.count < 12 {
                    let payloadPreview = packet.payload.prefix(8).map { String(format: "%02X", $0) }.joined()
                    packetLines.append("pkt#\(packetIndex) ts=\(packet.timestampTicks) flags=0x\(String(format: "%04X", packet.flags)) len=\(packet.payload.count) payload8=\(payloadPreview)")
                }
                packetRecords.append(packet)
                packetIndex += 1
            }
        }

        return PacketPreviewResult(
            sampleCount: sampleSizes.count,
            chunkCount: chunkOffsets.count,
            packetPreviewLines: packetLines,
            packetRecords: packetRecords
        )
    }

    private func parsePacketRecords(in sampleData: Data) -> [PacketRecord] {
        var records: [PacketRecord] = []
        var cursor = 0

        while cursor + 14 <= sampleData.count {
            let timestamp = sampleData.readUInt64BE(at: cursor)
            let flags = sampleData.readUInt16BE(at: cursor + 8)
            let payloadLength = Int(sampleData.readUInt32BE(at: cursor + 10))
            let packetSize = 14 + payloadLength

            if payloadLength < 0 || cursor + packetSize > sampleData.count { break }

            let payload = sampleData.subdata(in: (cursor + 14)..<(cursor + packetSize))
            records.append(PacketRecord(timestampTicks: timestamp, flags: flags, payload: payload))
            cursor += packetSize
        }

        return records
    }

    private func parseStszSampleSizes(_ stsz: MP4BoxHeader, data: Data) throws -> [Int] {
        let lower = stsz.payloadRange.lowerBound
        let upper = stsz.payloadRange.upperBound
        guard lower + 12 <= upper else { throw TelemetryExtractionError.decodeFailed("Invalid stsz payload") }

        let fixedSize = Int(data.readUInt32BE(at: lower + 4))
        let count = Int(data.readUInt32BE(at: lower + 8))

        if fixedSize > 0 { return Array(repeating: fixedSize, count: count) }

        var sizes: [Int] = []
        var cursor = lower + 12
        for _ in 0..<count {
            guard cursor + 4 <= upper else { throw TelemetryExtractionError.decodeFailed("stsz sample size table truncated") }
            sizes.append(Int(data.readUInt32BE(at: cursor)))
            cursor += 4
        }
        return sizes
    }

    private func parseChunkOffsets(_ box: MP4BoxHeader, data: Data) throws -> [Int] {
        let lower = box.payloadRange.lowerBound
        let upper = box.payloadRange.upperBound
        guard lower + 8 <= upper else { throw TelemetryExtractionError.decodeFailed("Invalid \(box.type) payload") }

        let entryCount = Int(data.readUInt32BE(at: lower + 4))
        var offsets: [Int] = []
        var cursor = lower + 8

        if box.type == "stco" {
            for _ in 0..<entryCount {
                guard cursor + 4 <= upper else { throw TelemetryExtractionError.decodeFailed("stco table truncated") }
                offsets.append(Int(data.readUInt32BE(at: cursor)))
                cursor += 4
            }
        } else {
            for _ in 0..<entryCount {
                guard cursor + 8 <= upper else { throw TelemetryExtractionError.decodeFailed("co64 table truncated") }
                let value = data.readUInt64BE(at: cursor)
                guard value <= UInt64(Int.max) else { throw TelemetryExtractionError.decodeFailed("co64 chunk offset too large") }
                offsets.append(Int(value))
                cursor += 8
            }
        }

        return offsets
    }

    private func parseStscEntries(_ stsc: MP4BoxHeader, data: Data) throws -> [StscEntry] {
        let lower = stsc.payloadRange.lowerBound
        let upper = stsc.payloadRange.upperBound
        guard lower + 8 <= upper else { throw TelemetryExtractionError.decodeFailed("Invalid stsc payload") }

        let entryCount = Int(data.readUInt32BE(at: lower + 4))
        var entries: [StscEntry] = []
        var cursor = lower + 8

        for _ in 0..<entryCount {
            guard cursor + 12 <= upper else { throw TelemetryExtractionError.decodeFailed("stsc table truncated") }
            entries.append(
                StscEntry(
                    firstChunk: Int(data.readUInt32BE(at: cursor)),
                    samplesPerChunk: Int(data.readUInt32BE(at: cursor + 4)),
                    sampleDescriptionIndex: Int(data.readUInt32BE(at: cursor + 8))
                )
            )
            cursor += 12
        }

        return entries
    }

    private func mapSamplesToOffsets(sampleSizes: [Int], chunkOffsets: [Int], stscEntries: [StscEntry]) throws -> [SampleLocation] {
        guard !stscEntries.isEmpty else { throw TelemetryExtractionError.decodeFailed("stsc has no entries") }

        var result: [SampleLocation] = []
        var sampleIndex = 0

        for i in stscEntries.indices {
            let current = stscEntries[i]
            let nextFirstChunk = i + 1 < stscEntries.count ? stscEntries[i + 1].firstChunk : chunkOffsets.count + 1
            let startChunk = current.firstChunk
            let endChunk = min(nextFirstChunk - 1, chunkOffsets.count)
            if startChunk < 1 || endChunk < startChunk { continue }

            for chunkNumber in startChunk...endChunk {
                let base = chunkOffsets[chunkNumber - 1]
                var intra = 0
                for _ in 0..<current.samplesPerChunk {
                    guard sampleIndex < sampleSizes.count else { break }
                    let size = sampleSizes[sampleIndex]
                    result.append(SampleLocation(offset: base + intra, size: size))
                    intra += size
                    sampleIndex += 1
                }
            }
        }

        if result.count < sampleSizes.count {
            throw TelemetryExtractionError.decodeFailed("stsc mapping did not cover all samples")
        }

        return result
    }

    private func firstChild(named type: String, in parent: MP4BoxHeader, data: Data) throws -> MP4BoxHeader? {
        let children = try parseBoxes(in: data, range: parent.payloadRange)
        return children.first(where: { $0.type == type })
    }

    private func parseBoxes(in data: Data, range: Range<Int>) throws -> [MP4BoxHeader] {
        var output: [MP4BoxHeader] = []
        var cursor = range.lowerBound

        while cursor + 8 <= range.upperBound {
            let box = try parseSingleBox(in: data, at: cursor, upperBound: range.upperBound)
            output.append(box)
            cursor += box.size
        }

        return output
    }

    private func parseSingleBox(in data: Data, at offset: Int, upperBound: Int) throws -> MP4BoxHeader {
        guard offset + 8 <= upperBound else {
            throw TelemetryExtractionError.decodeFailed("Invalid MP4 box header bounds")
        }

        let size32 = data.readUInt32BE(at: offset)
        let type = data.readFourCC(at: offset + 4)

        let boxSize: Int
        let headerSize: Int

        if size32 == 1 {
            guard offset + 16 <= upperBound else { throw TelemetryExtractionError.decodeFailed("Invalid large-size box header") }
            let size64 = data.readUInt64BE(at: offset + 8)
            guard size64 >= 16, size64 <= UInt64(upperBound - offset) else {
                throw TelemetryExtractionError.decodeFailed("Invalid large-size box length")
            }
            boxSize = Int(size64)
            headerSize = 16
        } else if size32 == 0 {
            boxSize = upperBound - offset
            headerSize = 8
        } else {
            guard size32 >= 8, size32 <= UInt32(upperBound - offset) else {
                throw TelemetryExtractionError.decodeFailed("Invalid box size")
            }
            boxSize = Int(size32)
            headerSize = 8
        }

        return MP4BoxHeader(type: type, size: boxSize, offset: offset, headerSize: headerSize)
    }
}

private enum RequiredChannelKey: String, CaseIterable {
    case speed
    case throttle
    case brake
    case engineSpeed
    case latAccel
    case lonAccel

    var aliases: [String] {
        switch self {
        case .speed:
            return ["com.cosworth.channel.speed", "com.cosworth.channel.location.speed", "com.cosworth.channel.gps.speed"]
        case .throttle:
            return ["com.cosworth.channel.throttle.position", "com.cosworth.channel.accelpos", "com.cosworth.channel.accelerator"]
        case .brake:
            return ["com.cosworth.channel.brake.position", "com.cosworth.channel.brakepos"]
        case .engineSpeed:
            return ["com.cosworth.channel.enginespeed", "com.cosworth.channel.rpm"]
        case .latAccel:
            return ["com.cosworth.channel.accelerometer.vehicle.x", "com.cosworth.channel.lateralacceleration"]
        case .lonAccel:
            return ["com.cosworth.channel.accelerometer.vehicle.y", "com.cosworth.channel.longitudinalacceleration"]
        }
    }
}

private struct ChannelResolver {
    let channelsByID: [UInt16: ChannelInfo]

    func resolveRequiredChannels() -> ResolvedChannels {
        var byKey: [RequiredChannelKey: UInt16] = [:]
        var lines: [String] = []

        for key in RequiredChannelKey.allCases {
            let resolved = channelsByID.values.first { channel in
                key.aliases.contains(channel.tag)
            }

            if let resolved {
                byKey[key] = resolved.channelID
                lines.append("\(key.rawValue): ch#\(resolved.channelID) \(resolved.tag)")
            } else {
                lines.append("\(key.rawValue): missing")
            }
        }

        return ResolvedChannels(channelIDsByKey: byKey, summaryLines: lines)
    }
}

private struct ResolvedChannels {
    let channelIDsByKey: [RequiredChannelKey: UInt16]
    let summaryLines: [String]
}

private struct Observation {
    let timestampTicks: UInt64
    let channelID: UInt16
    let channelTag: String
    let calibratedValue: Double
}

private struct FeatureBucket {
    var speedMaxMps: Double = 0
    var throttleMax: Double = 0
    var brakeMax: Double = 0
    var rpmMax: Double = 0
    var latAbsMaxG: Double = 0
    var lonAbsMaxG: Double = 0
    var sampleCount: Int = 0
}

private struct TimestampedFeatureBucket {
    let second: Int
    let bucket: FeatureBucket
}

private struct HighlightSegment {
    let startSecond: Int
    let endSecond: Int
    let durationSeconds: Int
    let totalScore: Double
    let averageScore: Double
    let peakScore: Double
}

private struct MP4BoxHeader: Sendable {
    let type: String
    let size: Int
    let offset: Int
    let headerSize: Int

    var payloadRange: Range<Int> {
        (offset + headerSize)..<(offset + size)
    }
}

private struct StscEntry {
    let firstChunk: Int
    let samplesPerChunk: Int
    let sampleDescriptionIndex: Int
}

private struct SampleLocation {
    let offset: Int
    let size: Int
}

private struct PacketRecord {
    let timestampTicks: UInt64
    let flags: UInt16
    let payload: Data
}

private struct PacketPreviewResult {
    let sampleCount: Int
    let chunkCount: Int
    let packetPreviewLines: [String]
    let packetRecords: [PacketRecord]
}

private struct RateChannelDefinition {
    let channelID: UInt16
    let rawType: UInt8
}

private struct RateDefinition {
    let intervalTicks: UInt64
    let channels: [RateChannelDefinition]
}

private struct AdcrInfo {
    let rateTableCount: Int
    let rateDefinitionCount: Int
    let channelRawTypeByID: [UInt16: UInt8]
    let rateDefinitions: [RateDefinition]
    let fastestIntervalTicks: UInt64
}

private enum CalibrationInfo {
    case numeric(gain: Double, offset: Double, minRaw: Double, maxRaw: Double)
    case bitfield(mask: UInt64)
    case none
}

private struct ChannelInfo {
    let channelID: UInt16
    let tag: String
    let calibrationType: UInt8
    let rawType: UInt8?
    let calibration: CalibrationInfo
}

private struct MetadataSummary {
    let unitCount: Int
    let adcr: AdcrInfo
    let channelsByID: [UInt16: ChannelInfo]
}

private struct RawValue {
    let doubleValue: Double
    let uintValue: UInt64
}

private struct BinaryReader {
    let data: Data
    let upperBound: Int
    private(set) var cursor: Int

    init(data: Data, range: Range<Int>) {
        self.data = data
        self.upperBound = range.upperBound
        self.cursor = range.lowerBound
    }

    var remaining: Int { max(0, upperBound - cursor) }

    mutating func readUInt8() throws -> UInt8 {
        try ensure(1)
        let value = data[cursor]
        cursor += 1
        return value
    }

    mutating func readUInt16() throws -> UInt16 {
        try ensure(2)
        let value = data.readUInt16BE(at: cursor)
        cursor += 2
        return value
    }

    mutating func readUInt64() throws -> UInt64 {
        try ensure(8)
        let value = data.readUInt64BE(at: cursor)
        cursor += 8
        return value
    }

    mutating func readFloat64BE() throws -> Double {
        try ensure(8)
        let bits = data.readUInt64BE(at: cursor)
        cursor += 8
        return Double(bitPattern: bits)
    }

    mutating func readNumericDouble(_ dataType: UInt8) throws -> Double {
        switch dataType {
        case 1: return Double(Int8(bitPattern: try readUInt8()))
        case 2: return Double(try readUInt8())
        case 3: return Double(Int16(bitPattern: try readUInt16()))
        case 4: return Double(try readUInt16())
        case 5:
            try ensure(4)
            let u = data.readUInt32BE(at: cursor)
            cursor += 4
            return Double(Int32(bitPattern: u))
        case 6:
            try ensure(4)
            let u = data.readUInt32BE(at: cursor)
            cursor += 4
            return Double(u)
        case 7:
            try ensure(8)
            let u = data.readUInt64BE(at: cursor)
            cursor += 8
            return Double(Int64(bitPattern: u))
        case 8:
            try ensure(8)
            let u = data.readUInt64BE(at: cursor)
            cursor += 8
            return Double(u)
        case 9:
            try ensure(4)
            let u = data.readUInt32BE(at: cursor)
            cursor += 4
            return Double(Float(bitPattern: u))
        case 10:
            return try readFloat64BE()
        default:
            return 0
        }
    }

    mutating func readUnsignedValue(byteCount: Int) throws -> UInt64 {
        switch byteCount {
        case 1: return UInt64(try readUInt8())
        case 2: return UInt64(try readUInt16())
        case 4:
            try ensure(4)
            let u = data.readUInt32BE(at: cursor)
            cursor += 4
            return UInt64(u)
        case 8:
            return try readUInt64()
        default:
            throw TelemetryExtractionError.decodeFailed("Unsupported unsigned value size: \(byteCount)")
        }
    }

    mutating func readNullTerminatedUTF8() throws -> String {
        var end = cursor
        while end < upperBound, data[end] != 0 { end += 1 }
        guard end < upperBound else {
            throw TelemetryExtractionError.decodeFailed("Missing null-terminated string terminator")
        }

        let strData = data[cursor..<end]
        cursor = end + 1
        return String(data: strData, encoding: .utf8) ?? ""
    }

    private func ensure(_ count: Int) throws {
        guard cursor + count <= upperBound else {
            throw TelemetryExtractionError.decodeFailed("Binary read out of bounds")
        }
    }
}

private extension Data {
    func readUInt16BE(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[offset]) << 8
        let b1 = UInt16(self[offset + 1])
        return b0 | b1
    }

    func readUInt32BE(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[offset]) << 24
        let b1 = UInt32(self[offset + 1]) << 16
        let b2 = UInt32(self[offset + 2]) << 8
        let b3 = UInt32(self[offset + 3])
        return b0 | b1 | b2 | b3
    }

    func readUInt64BE(at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(at: offset)) << 32
        let lo = UInt64(readUInt32BE(at: offset + 4))
        return hi | lo
    }

    func readFourCC(at offset: Int) -> String {
        let bytes = [self[offset], self[offset + 1], self[offset + 2], self[offset + 3]]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
}
