import Foundation

struct TelemetrySession: Sendable {
    let inputURL: URL
    let fileSizeBytes: UInt64
    let topLevelBoxCount: Int
    let topLevelBoxTypes: [String]
    let telemetrySampleCount: Int
    let telemetryChunkCount: Int
    let packetPreviewLines: [String]
}

enum ProcessingStepState: String {
    case pending
    case running
    case passed
    case failed
}

enum TelemetryExtractionStep: String, CaseIterable, Identifiable {
    case validateExtension
    case openFile
    case parseTopLevelBoxes
    case locateMoov
    case locateTelemetryTrack
    case locateAdco
    case extractionReady

    var id: String { rawValue }

    var title: String {
        switch self {
        case .validateExtension:
            return "Validate MP4 Extension"
        case .openFile:
            return "Open File"
        case .parseTopLevelBoxes:
            return "Parse MP4 Top-Level Boxes"
        case .locateMoov:
            return "Locate moov Box"
        case .locateTelemetryTrack:
            return "Locate Telemetry Track (adrv)"
        case .locateAdco:
            return "Locate adco Sample Entry"
        case .extractionReady:
            return "Extraction Preflight Complete"
        }
    }
}

struct TelemetryStepUpdate: Sendable {
    let step: TelemetryExtractionStep
    let state: ProcessingStepState
    let detail: String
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
    func extract(
        from inputURL: URL,
        onStep: @escaping @Sendable (TelemetryStepUpdate) -> Void
    ) async throws -> TelemetrySession
}

struct BasicTelemetryExtractionService: TelemetryExtractionService {
    func extract(
        from inputURL: URL,
        onStep: @escaping @Sendable (TelemetryStepUpdate) -> Void
    ) async throws -> TelemetrySession {
        onStep(.init(step: .validateExtension, state: .running, detail: "Checking file extension"))
        guard inputURL.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame else {
            onStep(.init(step: .validateExtension, state: .failed, detail: "File is not .mp4"))
            throw TelemetryExtractionError.unsupportedInput("Only MP4 files are supported")
        }
        onStep(.init(step: .validateExtension, state: .passed, detail: "Extension is .mp4"))

        onStep(.init(step: .openFile, state: .running, detail: "Reading input file"))
        let values = try inputURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            onStep(.init(step: .openFile, state: .failed, detail: "Input is not a regular file"))
            throw TelemetryExtractionError.unsupportedInput("Input is not a regular file")
        }

        let fileSizeBytes = UInt64(values.fileSize ?? 0)
        guard fileSizeBytes > 0 else {
            onStep(.init(step: .openFile, state: .failed, detail: "Input file is empty"))
            throw TelemetryExtractionError.decodeFailed("Input file is empty")
        }

        let data: Data
        do {
            data = try Data(contentsOf: inputURL, options: [.mappedIfSafe])
        } catch {
            onStep(.init(step: .openFile, state: .failed, detail: "Read failed"))
            throw TelemetryExtractionError.decodeFailed("Failed to read file: \(error.localizedDescription)")
        }
        onStep(.init(step: .openFile, state: .passed, detail: "Read \(fileSizeBytes) bytes"))

        onStep(.init(step: .parseTopLevelBoxes, state: .running, detail: "Scanning MP4 top-level boxes"))
        let topLevel = try parseBoxes(in: data, range: 0..<data.count)
        let topLevelTypes = topLevel.map { $0.type }
        onStep(
            .init(
                step: .parseTopLevelBoxes,
                state: .passed,
                detail: "Found \(topLevel.count) boxes: \(topLevelTypes.joined(separator: ", "))"
            )
        )

        onStep(.init(step: .locateMoov, state: .running, detail: "Finding moov"))
        guard let moov = topLevel.first(where: { $0.type == "moov" }) else {
            onStep(.init(step: .locateMoov, state: .failed, detail: "moov not found"))
            throw TelemetryExtractionError.decodeFailed("MP4 metadata box 'moov' not found")
        }
        onStep(.init(step: .locateMoov, state: .passed, detail: "moov at offset \(moov.offset)"))

        onStep(.init(step: .locateTelemetryTrack, state: .running, detail: "Searching trak/mdia/hdlr for adrv"))
        let moovChildren = try parseBoxes(in: data, range: moov.payloadRange)
        let tracks = moovChildren.filter { $0.type == "trak" }
        if tracks.isEmpty {
            onStep(.init(step: .locateTelemetryTrack, state: .failed, detail: "No trak boxes in moov"))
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
            onStep(.init(step: .locateTelemetryTrack, state: .failed, detail: "No hdlr handler type adrv"))
            throw TelemetryExtractionError.telemetryMissing("No telemetry track with handler type 'adrv' found")
        }

        onStep(
            .init(
                step: .locateTelemetryTrack,
                state: .passed,
                detail: "Found telemetry track in \(tracks.count) trak box(es)"
            )
        )

        onStep(.init(step: .locateAdco, state: .running, detail: "Reading stsd sample entries"))
        let sampleTypes = try sampleEntryTypes(inTelemetryTrak: telemetryTrack, data: data)
        guard sampleTypes.contains("adco") else {
            onStep(
                .init(
                    step: .locateAdco,
                    state: .failed,
                    detail: "stsd entries: \(sampleTypes.joined(separator: ", "))"
                )
            )
            throw TelemetryExtractionError.telemetryMissing("Telemetry track present but 'adco' sample entry not found")
        }

        onStep(
            .init(
                step: .locateAdco,
                state: .passed,
                detail: "stsd entries include adco: \(sampleTypes.joined(separator: ", "))"
            )
        )

        let preview = try extractPacketPreview(inTelemetryTrak: telemetryTrack, data: data)
        let summary = "samples=\(preview.sampleCount), chunks=\(preview.chunkCount), packets_previewed=\(preview.packetPreviewLines.count)"
        onStep(.init(step: .extractionReady, state: .passed, detail: summary))

        return TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: fileSizeBytes,
            topLevelBoxCount: topLevel.count,
            topLevelBoxTypes: topLevelTypes,
            telemetrySampleCount: preview.sampleCount,
            telemetryChunkCount: preview.chunkCount,
            packetPreviewLines: preview.packetPreviewLines
        )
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

        let handlerTypeOffset = hdlr.payloadRange.lowerBound + 8
        return data.readFourCC(at: handlerTypeOffset)
    }

    private func sampleEntryTypes(inTelemetryTrak trak: MP4BoxHeader, data: Data) throws -> [String] {
        let (_, _, _, stsd) = try telemetrySampleTables(inTelemetryTrak: trak, data: data)
        guard stsd.payloadRange.count >= 8 else {
            throw TelemetryExtractionError.decodeFailed("Invalid stsd payload size")
        }

        let entryCountOffset = stsd.payloadRange.lowerBound + 4
        let entryCount = Int(data.readUInt32BE(at: entryCountOffset))
        var cursor = stsd.payloadRange.lowerBound + 8
        let upper = stsd.payloadRange.upperBound

        var types: [String] = []
        for _ in 0..<entryCount {
            guard cursor + 8 <= upper else {
                throw TelemetryExtractionError.decodeFailed("Invalid stsd entry bounds")
            }

            let entry = try parseSingleBox(in: data, at: cursor, upperBound: upper)
            types.append(entry.type)
            cursor += entry.size
        }

        return types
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

        let sampleLocations = try mapSamplesToOffsets(
            sampleSizes: sampleSizes,
            chunkOffsets: chunkOffsets,
            stscEntries: stscEntries
        )

        var packetPreviewLines: [String] = []
        var packetIndex = 0

        for location in sampleLocations.prefix(4) {
            guard location.offset >= 0,
                  location.size > 0,
                  location.offset + location.size <= data.count
            else {
                continue
            }

            let sampleData = data.subdata(in: location.offset..<(location.offset + location.size))
            let packets = parsePacketHeaders(in: sampleData, startPacketIndex: packetIndex, maxCount: 4)
            packetIndex += packets.count
            packetPreviewLines.append(contentsOf: packets)

            if packetPreviewLines.count >= 8 {
                break
            }
        }

        return PacketPreviewResult(
            sampleCount: sampleSizes.count,
            chunkCount: chunkOffsets.count,
            packetPreviewLines: packetPreviewLines
        )
    }

    private func parseStszSampleSizes(_ stsz: MP4BoxHeader, data: Data) throws -> [Int] {
        let lower = stsz.payloadRange.lowerBound
        let upper = stsz.payloadRange.upperBound

        guard lower + 12 <= upper else {
            throw TelemetryExtractionError.decodeFailed("Invalid stsz payload")
        }

        let fixedSampleSize = Int(data.readUInt32BE(at: lower + 4))
        let sampleCount = Int(data.readUInt32BE(at: lower + 8))
        guard sampleCount >= 0 else {
            throw TelemetryExtractionError.decodeFailed("Invalid stsz sample count")
        }

        if fixedSampleSize > 0 {
            return Array(repeating: fixedSampleSize, count: sampleCount)
        }

        var sizes: [Int] = []
        sizes.reserveCapacity(sampleCount)

        var cursor = lower + 12
        for _ in 0..<sampleCount {
            guard cursor + 4 <= upper else {
                throw TelemetryExtractionError.decodeFailed("stsz sample size table truncated")
            }
            sizes.append(Int(data.readUInt32BE(at: cursor)))
            cursor += 4
        }

        return sizes
    }

    private func parseChunkOffsets(_ box: MP4BoxHeader, data: Data) throws -> [Int] {
        let lower = box.payloadRange.lowerBound
        let upper = box.payloadRange.upperBound

        guard lower + 8 <= upper else {
            throw TelemetryExtractionError.decodeFailed("Invalid \(box.type) payload")
        }

        let entryCount = Int(data.readUInt32BE(at: lower + 4))
        var offsets: [Int] = []
        offsets.reserveCapacity(entryCount)

        var cursor = lower + 8
        if box.type == "stco" {
            for _ in 0..<entryCount {
                guard cursor + 4 <= upper else {
                    throw TelemetryExtractionError.decodeFailed("stco table truncated")
                }
                offsets.append(Int(data.readUInt32BE(at: cursor)))
                cursor += 4
            }
        } else {
            for _ in 0..<entryCount {
                guard cursor + 8 <= upper else {
                    throw TelemetryExtractionError.decodeFailed("co64 table truncated")
                }
                let value = data.readUInt64BE(at: cursor)
                guard value <= UInt64(Int.max) else {
                    throw TelemetryExtractionError.decodeFailed("co64 chunk offset too large")
                }
                offsets.append(Int(value))
                cursor += 8
            }
        }

        return offsets
    }

    private func parseStscEntries(_ stsc: MP4BoxHeader, data: Data) throws -> [StscEntry] {
        let lower = stsc.payloadRange.lowerBound
        let upper = stsc.payloadRange.upperBound

        guard lower + 8 <= upper else {
            throw TelemetryExtractionError.decodeFailed("Invalid stsc payload")
        }

        let entryCount = Int(data.readUInt32BE(at: lower + 4))
        var entries: [StscEntry] = []
        entries.reserveCapacity(entryCount)

        var cursor = lower + 8
        for _ in 0..<entryCount {
            guard cursor + 12 <= upper else {
                throw TelemetryExtractionError.decodeFailed("stsc table truncated")
            }

            let firstChunk = Int(data.readUInt32BE(at: cursor))
            let samplesPerChunk = Int(data.readUInt32BE(at: cursor + 4))
            let descriptionIndex = Int(data.readUInt32BE(at: cursor + 8))

            entries.append(
                StscEntry(
                    firstChunk: firstChunk,
                    samplesPerChunk: samplesPerChunk,
                    sampleDescriptionIndex: descriptionIndex
                )
            )

            cursor += 12
        }

        return entries
    }

    private func mapSamplesToOffsets(
        sampleSizes: [Int],
        chunkOffsets: [Int],
        stscEntries: [StscEntry]
    ) throws -> [SampleLocation] {
        guard !stscEntries.isEmpty else {
            throw TelemetryExtractionError.decodeFailed("stsc has no entries")
        }

        var result: [SampleLocation] = []
        result.reserveCapacity(sampleSizes.count)

        var sampleIndex = 0

        for entryIndex in stscEntries.indices {
            let current = stscEntries[entryIndex]
            let nextFirstChunk = entryIndex + 1 < stscEntries.count
                ? stscEntries[entryIndex + 1].firstChunk
                : chunkOffsets.count + 1

            let startChunk = current.firstChunk
            let endChunk = nextFirstChunk - 1

            if startChunk < 1 || endChunk < startChunk {
                continue
            }

            for chunkNumber in startChunk...min(endChunk, chunkOffsets.count) {
                let chunkBase = chunkOffsets[chunkNumber - 1]
                var intraChunkOffset = 0

                for _ in 0..<current.samplesPerChunk {
                    guard sampleIndex < sampleSizes.count else {
                        break
                    }

                    let sampleSize = sampleSizes[sampleIndex]
                    result.append(SampleLocation(offset: chunkBase + intraChunkOffset, size: sampleSize))
                    sampleIndex += 1
                    intraChunkOffset += sampleSize
                }
            }
        }

        if result.count < sampleSizes.count {
            throw TelemetryExtractionError.decodeFailed("stsc mapping did not cover all samples")
        }

        return result
    }

    private func parsePacketHeaders(in sampleData: Data, startPacketIndex: Int, maxCount: Int) -> [String] {
        var lines: [String] = []
        var cursor = 0
        var packetNumber = startPacketIndex

        while cursor + 14 <= sampleData.count && lines.count < maxCount {
            let timestamp = sampleData.readUInt64BE(at: cursor)
            let flags = sampleData.readUInt16BE(at: cursor + 8)
            let payloadLength = Int(sampleData.readUInt32BE(at: cursor + 10))
            let packetSize = 14 + payloadLength

            if payloadLength < 0 || cursor + packetSize > sampleData.count {
                lines.append("pkt#\(packetNumber) malformed packet header near byte \(cursor)")
                break
            }

            let payloadStart = cursor + 14
            let previewEnd = min(payloadStart + 8, payloadStart + payloadLength)
            let payloadPreview = sampleData[payloadStart..<previewEnd].map { String(format: "%02X", $0) }.joined()

            lines.append(
                "pkt#\(packetNumber) ts=\(timestamp) flags=0x\(String(format: "%04X", flags)) len=\(payloadLength) payload8=\(payloadPreview)"
            )

            cursor += packetSize
            packetNumber += 1
        }

        return lines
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
            guard offset + 16 <= upperBound else {
                throw TelemetryExtractionError.decodeFailed("Invalid large-size box header")
            }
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

        return MP4BoxHeader(
            type: type,
            size: boxSize,
            offset: offset,
            headerSize: headerSize
        )
    }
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

private struct PacketPreviewResult {
    let sampleCount: Int
    let chunkCount: Int
    let packetPreviewLines: [String]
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
