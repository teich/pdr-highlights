import Foundation
import Testing
@testable import PDRCore

@Suite("Alive Metadata Parser Core")
struct AliveDriveMetadataParserCoreTests {

    @Test("numericByteSize returns expected width per data type")
    func numericByteSizeMapping() {
        #expect(AliveDriveMetadataParser.numericByteSize(for: 1) == 1)
        #expect(AliveDriveMetadataParser.numericByteSize(for: 4) == 2)
        #expect(AliveDriveMetadataParser.numericByteSize(for: 6) == 4)
        #expect(AliveDriveMetadataParser.numericByteSize(for: 10) == 8)
        #expect(AliveDriveMetadataParser.numericByteSize(for: 255) == 4)
    }

    @Test("Numeric calibration uses raw data type and preserves coefficients")
    func parseCalibrationNumeric() throws {
        var bytes = BigEndianBytes()
        bytes.appendFloat64(2.5) // gain
        bytes.appendFloat64(-1.0) // offset
        bytes.append([10]) // minRaw for rawType UInt8
        bytes.append([20]) // maxRaw for rawType UInt8

        var reader = BinaryReader(data: bytes.data, range: 0..<bytes.data.count)
        let calibration = try AliveDriveMetadataParser.parseCalibration(
            reader: &reader,
            calibrationType: 1,
            calibratedDataType: 10,
            rawDataType: 2
        )

        guard case let .numeric(gain, offset, minRaw, maxRaw) = calibration else {
            Issue.record("Expected numeric calibration")
            return
        }

        #expect(abs(gain - 2.5) < 0.000_001)
        #expect(abs(offset - (-1.0)) < 0.000_001)
        #expect(minRaw == 10)
        #expect(maxRaw == 20)
    }

    @Test("Bitfield calibration uses first mask value")
    func parseCalibrationBitfield() throws {
        var bytes = BigEndianBytes()
        bytes.append([2]) // numBitFields

        bytes.appendASCII("maskA")
        bytes.append([0]) // null
        bytes.append([0x0F]) // first mask
        bytes.appendASCII("valueA")
        bytes.append([0])
        bytes.append([0xF0]) // value
        bytes.append([1]) // num entries
        bytes.appendASCII("entry1")
        bytes.append([0])
        bytes.append([0x01])

        bytes.appendASCII("maskB")
        bytes.append([0])
        bytes.append([0x03]) // second mask (ignored for result)
        bytes.appendASCII("valueB")
        bytes.append([0])
        bytes.append([0x00])
        bytes.append([0]) // no entries

        var reader = BinaryReader(data: bytes.data, range: 0..<bytes.data.count)
        let calibration = try AliveDriveMetadataParser.parseCalibration(
            reader: &reader,
            calibrationType: 2,
            calibratedDataType: 2,
            rawDataType: nil
        )

        guard case let .bitfield(mask) = calibration else {
            Issue.record("Expected bitfield calibration")
            return
        }
        #expect(mask == 0x0F)
    }

    @Test("BinaryReader throws when null-terminated UTF8 is missing terminator")
    func binaryReaderThrowsForMissingNullTerminator() {
        let data = Data("unterminated".utf8)
        var reader = BinaryReader(data: data, range: 0..<data.count)

        do {
            _ = try reader.readNullTerminatedUTF8()
            Issue.record("Expected readNullTerminatedUTF8 to throw")
        } catch {
            expectDecodeFailed(error, contains: "Missing null-terminated string terminator")
        }
    }

    @Test("BinaryReader rejects unsupported unsigned byte widths")
    func binaryReaderRejectsUnsupportedUnsignedWidth() {
        var reader = BinaryReader(data: Data(), range: 0..<0)

        do {
            _ = try reader.readUnsignedValue(byteCount: 3)
            Issue.record("Expected readUnsignedValue(byteCount: 3) to throw")
        } catch {
            expectDecodeFailed(error, contains: "Unsupported unsigned value size")
        }
    }

    private func expectDecodeFailed(_ error: Error, contains expectedFragment: String) {
        guard case let TelemetryAnalysisError.decodeFailed(message) = error else {
            Issue.record("Expected TelemetryAnalysisError.decodeFailed, got: \(error)")
            return
        }
        #expect(message.contains(expectedFragment))
    }
}

private struct BigEndianBytes {
    private(set) var data = Data()

    mutating func append(_ bytes: [UInt8]) {
        data.append(contentsOf: bytes)
    }

    mutating func appendUInt32(_ value: UInt32) {
        append([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }

    mutating func appendUInt64(_ value: UInt64) {
        appendUInt32(UInt32((value >> 32) & 0xFFFF_FFFF))
        appendUInt32(UInt32(value & 0xFFFF_FFFF))
    }

    mutating func appendFloat64(_ value: Double) {
        appendUInt64(value.bitPattern)
    }

    mutating func appendASCII(_ text: String) {
        append(Array(text.utf8))
    }
}
