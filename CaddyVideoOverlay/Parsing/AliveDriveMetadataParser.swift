import Foundation

extension BasicTelemetryExtractionService {
    nonisolated func parseAdcoMetadata(from adco: MP4BoxHeader, data: Data) throws -> MetadataSummary {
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

    nonisolated func parseAdud(_ box: MP4BoxHeader, data: Data) throws -> [UInt16: String] {
        var reader = BinaryReader(data: data, range: box.payloadRange)
        var units: [UInt16: String] = [:]

        while reader.remaining > 0 {
            let id = try reader.readUInt16()
            let tag = try reader.readNullTerminatedUTF8()
            units[id] = tag
        }

        return units
    }

    nonisolated func parseAdcr(_ box: MP4BoxHeader, data: Data) throws -> AdcrInfo {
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

    nonisolated func parseAdcp(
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

    nonisolated func parseCalibration(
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

    nonisolated func numericByteSize(for dataType: UInt8) -> Int {
        switch dataType {
        case 1, 2: return 1
        case 3, 4: return 2
        case 5, 6, 9: return 4
        case 7, 8, 10: return 8
        default: return 4
        }
    }
}

struct RateChannelDefinition {
    let channelID: UInt16
    let rawType: UInt8
}

struct RateDefinition {
    let intervalTicks: UInt64
    let channels: [RateChannelDefinition]
}

struct AdcrInfo {
    let rateTableCount: Int
    let rateDefinitionCount: Int
    let channelRawTypeByID: [UInt16: UInt8]
    let rateDefinitions: [RateDefinition]
    let fastestIntervalTicks: UInt64
}

enum CalibrationInfo {
    case numeric(gain: Double, offset: Double, minRaw: Double, maxRaw: Double)
    case bitfield(mask: UInt64)
    case none
}

struct ChannelInfo {
    let channelID: UInt16
    let tag: String
    let calibrationType: UInt8
    let rawType: UInt8?
    let calibration: CalibrationInfo
}

struct MetadataSummary {
    let unitCount: Int
    let adcr: AdcrInfo
    let channelsByID: [UInt16: ChannelInfo]
}

struct RawValue {
    let doubleValue: Double
    let uintValue: UInt64
}

struct BinaryReader {
    let data: Data
    let upperBound: Int
    private(set) var cursor: Int

    nonisolated init(data: Data, range: Range<Int>) {
        self.data = data
        self.upperBound = range.upperBound
        self.cursor = range.lowerBound
    }

    nonisolated var remaining: Int { max(0, upperBound - cursor) }

    nonisolated mutating func readUInt8() throws -> UInt8 {
        try ensure(1)
        let value = data[cursor]
        cursor += 1
        return value
    }

    nonisolated mutating func readUInt16() throws -> UInt16 {
        try ensure(2)
        let value = data.readUInt16BE(at: cursor)
        cursor += 2
        return value
    }

    nonisolated mutating func readUInt64() throws -> UInt64 {
        try ensure(8)
        let value = data.readUInt64BE(at: cursor)
        cursor += 8
        return value
    }

    nonisolated mutating func readFloat64BE() throws -> Double {
        try ensure(8)
        let bits = data.readUInt64BE(at: cursor)
        cursor += 8
        return Double(bitPattern: bits)
    }

    nonisolated mutating func readNumericDouble(_ dataType: UInt8) throws -> Double {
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

    nonisolated mutating func readUnsignedValue(byteCount: Int) throws -> UInt64 {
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

    nonisolated mutating func readNullTerminatedUTF8() throws -> String {
        var end = cursor
        while end < upperBound, data[end] != 0 { end += 1 }
        guard end < upperBound else {
            throw TelemetryExtractionError.decodeFailed("Missing null-terminated string terminator")
        }

        let strData = data[cursor..<end]
        cursor = end + 1
        return String(data: strData, encoding: .utf8) ?? ""
    }

    nonisolated private mutating func ensure(_ count: Int) throws {
        guard cursor + count <= upperBound else {
            throw TelemetryExtractionError.decodeFailed("Binary read out of bounds")
        }
    }
}
