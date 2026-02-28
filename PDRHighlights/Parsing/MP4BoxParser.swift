import Foundation

extension BasicTelemetryExtractionService {
    nonisolated func telemetryHandlerType(inTrak trak: MP4BoxHeader, data: Data) throws -> String? {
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

    nonisolated func stsdEntryBoxes(inTelemetryTrak trak: MP4BoxHeader, data: Data) throws -> [MP4BoxHeader] {
        let (_, _, _, stsd, _) = try telemetrySampleTables(inTelemetryTrak: trak, data: data)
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

    nonisolated func telemetrySampleTables(
        inTelemetryTrak trak: MP4BoxHeader,
        data: Data
    ) throws -> (stbl: MP4BoxHeader, stsz: MP4BoxHeader, stsc: MP4BoxHeader, stsd: MP4BoxHeader, stts: MP4BoxHeader) {
        guard let mdia = try firstChild(named: "mdia", in: trak, data: data),
              let minf = try firstChild(named: "minf", in: mdia, data: data),
              let stbl = try firstChild(named: "stbl", in: minf, data: data),
              let stsd = try firstChild(named: "stsd", in: stbl, data: data),
              let stsz = try firstChild(named: "stsz", in: stbl, data: data),
              let stsc = try firstChild(named: "stsc", in: stbl, data: data),
              let stts = try firstChild(named: "stts", in: stbl, data: data)
        else {
            throw TelemetryExtractionError.decodeFailed("Missing required stbl child box (stsd/stsz/stsc/stts)")
        }

        return (stbl, stsz, stsc, stsd, stts)
    }

    nonisolated func extractPacketPreview(
        inTelemetryTrak trak: MP4BoxHeader,
        data: Data,
        maxSamples: Int? = 2000,
        includePreviewLines: Bool = false
    ) throws -> PacketPreviewResult {
        let (stbl, stsz, stsc, _, stts) = try telemetrySampleTables(inTelemetryTrak: trak, data: data)
        let chunkBox = try firstChild(named: "stco", in: stbl, data: data)
            ?? firstChild(named: "co64", in: stbl, data: data)

        guard let chunkBox else {
            throw TelemetryExtractionError.decodeFailed("Missing stco/co64 chunk offsets table")
        }

        let sampleSizes = try parseStszSampleSizes(stsz, data: data)
        let chunkOffsets = try parseChunkOffsets(chunkBox, data: data)
        let stscEntries = try parseStscEntries(stsc, data: data)
        let sampleLocations = try mapSamplesToOffsets(sampleSizes: sampleSizes, chunkOffsets: chunkOffsets, stscEntries: stscEntries)
        let timescale = try parseTelemetryTimescale(inTelemetryTrak: trak, data: data)
        let samplePTSSeconds = try parseSamplePTSSeconds(stts: stts, data: data, sampleCount: sampleSizes.count, timescale: timescale)

        var packetLines: [String] = []
        var packetRecords: [PacketRecord] = []
        var packetIndex = 0

        let locationsToParse: ArraySlice<SampleLocation>
        if let maxSamples {
            locationsToParse = sampleLocations.prefix(maxSamples)
        } else {
            locationsToParse = sampleLocations[...]
        }

        for (sampleIndex, location) in locationsToParse.enumerated() {
            guard location.offset >= 0,
                  location.size > 0,
                  location.offset + location.size <= data.count
            else { continue }

            let sampleData = data.subdata(in: location.offset..<(location.offset + location.size))
            let parsed = parsePacketRecords(
                in: sampleData,
                sampleIndex: sampleIndex,
                samplePTSSeconds: sampleIndex < samplePTSSeconds.count ? samplePTSSeconds[sampleIndex] : nil
            )

            for packet in parsed {
                if includePreviewLines, packetLines.count < 12 {
                    let payloadPreview = packet.payload.prefix(8).map { String(format: "%02X", $0) }.joined()
                    let headerSeconds = Double(packet.timestampTicks) / 10_000_000.0
                    let ptsPart = packet.samplePTSSeconds.map { String(format: "pts=%.6f", $0) } ?? "pts=na"
                    let deltaPart = packet.samplePTSSeconds.map { String(format: "d=%.6f", headerSeconds - $0) } ?? "d=na"
                    packetLines.append("pkt#\(packetIndex) sample#\(packet.sampleIndex) ts=\(packet.timestampTicks) \(ptsPart) \(deltaPart) flags=0x\(String(format: "%04X", packet.flags)) len=\(packet.payload.count) payload8=\(payloadPreview)")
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

    nonisolated func parsePacketRecords(in sampleData: Data, sampleIndex: Int, samplePTSSeconds: Double?) -> [PacketRecord] {
        var records: [PacketRecord] = []
        var cursor = 0

        while cursor + 14 <= sampleData.count {
            let timestamp = sampleData.readUInt64BE(at: cursor)
            let flags = sampleData.readUInt16BE(at: cursor + 8)
            let payloadLength = Int(sampleData.readUInt32BE(at: cursor + 10))
            let packetSize = 14 + payloadLength

            if payloadLength < 0 || cursor + packetSize > sampleData.count { break }

            let payload = sampleData.subdata(in: (cursor + 14)..<(cursor + packetSize))
            records.append(
                PacketRecord(
                    timestampTicks: timestamp,
                    flags: flags,
                    payload: payload,
                    sampleIndex: sampleIndex,
                    samplePTSSeconds: samplePTSSeconds
                )
            )
            cursor += packetSize
        }

        return records
    }

    nonisolated func parseTelemetryTimescale(inTelemetryTrak trak: MP4BoxHeader, data: Data) throws -> UInt32 {
        guard let mdia = try firstChild(named: "mdia", in: trak, data: data),
              let mdhd = try firstChild(named: "mdhd", in: mdia, data: data)
        else {
            throw TelemetryExtractionError.decodeFailed("Missing mdhd in telemetry track")
        }

        let lower = mdhd.payloadRange.lowerBound
        let upper = mdhd.payloadRange.upperBound
        guard lower + 4 <= upper else {
            throw TelemetryExtractionError.decodeFailed("Invalid mdhd payload")
        }

        let version = data[lower]
        if version == 1 {
            guard lower + 28 <= upper else {
                throw TelemetryExtractionError.decodeFailed("Invalid mdhd v1 payload")
            }
            return data.readUInt32BE(at: lower + 20)
        } else {
            guard lower + 20 <= upper else {
                throw TelemetryExtractionError.decodeFailed("Invalid mdhd v0 payload")
            }
            return data.readUInt32BE(at: lower + 12)
        }
    }

    nonisolated func parseSamplePTSSeconds(stts: MP4BoxHeader, data: Data, sampleCount: Int, timescale: UInt32) throws -> [Double] {
        guard timescale > 0 else {
            throw TelemetryExtractionError.decodeFailed("Invalid telemetry timescale")
        }

        let lower = stts.payloadRange.lowerBound
        let upper = stts.payloadRange.upperBound
        guard lower + 8 <= upper else {
            throw TelemetryExtractionError.decodeFailed("Invalid stts payload")
        }

        let entryCount = Int(data.readUInt32BE(at: lower + 4))
        var cursor = lower + 8
        var ptsBySample: [Double] = []
        ptsBySample.reserveCapacity(sampleCount)
        var accumulatedTicks: UInt64 = 0

        for _ in 0..<entryCount {
            guard cursor + 8 <= upper else {
                throw TelemetryExtractionError.decodeFailed("stts table truncated")
            }
            let count = Int(data.readUInt32BE(at: cursor))
            let delta = UInt64(data.readUInt32BE(at: cursor + 4))
            cursor += 8

            if count <= 0 { continue }
            for _ in 0..<count {
                if ptsBySample.count >= sampleCount { break }
                ptsBySample.append(Double(accumulatedTicks) / Double(timescale))
                accumulatedTicks += delta
            }
            if ptsBySample.count >= sampleCount { break }
        }

        if ptsBySample.count < sampleCount {
            // Pad using the last known cadence to keep indexing stable for diagnostics.
            let last = ptsBySample.last ?? 0
            let cadence = 1.0 / Double(timescale)
            var next = last + cadence
            while ptsBySample.count < sampleCount {
                ptsBySample.append(next)
                next += cadence
            }
        }

        return ptsBySample
    }

    nonisolated func parseStszSampleSizes(_ stsz: MP4BoxHeader, data: Data) throws -> [Int] {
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

    nonisolated func parseChunkOffsets(_ box: MP4BoxHeader, data: Data) throws -> [Int] {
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

    nonisolated func parseStscEntries(_ stsc: MP4BoxHeader, data: Data) throws -> [StscEntry] {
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

    nonisolated func mapSamplesToOffsets(sampleSizes: [Int], chunkOffsets: [Int], stscEntries: [StscEntry]) throws -> [SampleLocation] {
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

    nonisolated func firstChild(named type: String, in parent: MP4BoxHeader, data: Data) throws -> MP4BoxHeader? {
        let children = try parseBoxes(in: data, range: parent.payloadRange)
        return children.first(where: { $0.type == type })
    }

    nonisolated func parseBoxes(in data: Data, range: Range<Int>) throws -> [MP4BoxHeader] {
        var output: [MP4BoxHeader] = []
        var cursor = range.lowerBound

        while cursor + 8 <= range.upperBound {
            let box = try parseSingleBox(in: data, at: cursor, upperBound: range.upperBound)
            output.append(box)
            cursor += box.size
        }

        return output
    }

    nonisolated func parseSingleBox(in data: Data, at offset: Int, upperBound: Int) throws -> MP4BoxHeader {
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
            // Avoid trapping conversions when parsing very large files/ranges.
            let maxAllowedSize = upperBound - offset
            let sizeInt = Int(size32)
            guard sizeInt >= 8, sizeInt <= maxAllowedSize else {
                throw TelemetryExtractionError.decodeFailed("Invalid box size")
            }
            boxSize = sizeInt
            headerSize = 8
        }

        return MP4BoxHeader(type: type, size: boxSize, offset: offset, headerSize: headerSize)
    }
}

struct MP4BoxHeader: Sendable {
    let type: String
    let size: Int
    let offset: Int
    let headerSize: Int

    nonisolated var payloadRange: Range<Int> {
        (offset + headerSize)..<(offset + size)
    }
}

struct StscEntry {
    let firstChunk: Int
    let samplesPerChunk: Int
    let sampleDescriptionIndex: Int
}

struct SampleLocation {
    let offset: Int
    let size: Int
}

struct PacketRecord {
    let timestampTicks: UInt64
    let flags: UInt16
    let payload: Data
    let sampleIndex: Int
    let samplePTSSeconds: Double?
}

struct PacketPreviewResult {
    let sampleCount: Int
    let chunkCount: Int
    let packetPreviewLines: [String]
    let packetRecords: [PacketRecord]
}

extension Data {
    nonisolated func readUInt16BE(at offset: Int) -> UInt16 {
        let b0 = UInt16(self[offset]) << 8
        let b1 = UInt16(self[offset + 1])
        return b0 | b1
    }

    nonisolated func readUInt32BE(at offset: Int) -> UInt32 {
        let b0 = UInt32(self[offset]) << 24
        let b1 = UInt32(self[offset + 1]) << 16
        let b2 = UInt32(self[offset + 2]) << 8
        let b3 = UInt32(self[offset + 3])
        return b0 | b1 | b2 | b3
    }

    nonisolated func readUInt64BE(at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(at: offset)) << 32
        let lo = UInt64(readUInt32BE(at: offset + 4))
        return hi | lo
    }

    nonisolated func readFourCC(at offset: Int) -> String {
        let bytes = [self[offset], self[offset + 1], self[offset + 2], self[offset + 3]]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
}
