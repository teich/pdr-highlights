import Foundation
import Testing
@testable import PDRHighlights

@Suite("MP4 Box Parser Core")
struct MP4BoxParserCoreTests {
    private let service = BasicTelemetryExtractionService()

    @Test("Parses packet records and stops at truncated tail")
    func parsePacketRecordsStopsAtTruncatedPacket() {
        var bytes = BigEndianBytes()
        bytes.appendUInt64(100)
        bytes.appendUInt16(0x01)
        bytes.appendUInt32(3)
        bytes.append([0xAA, 0xBB, 0xCC])

        bytes.appendUInt64(200)
        bytes.appendUInt16(0x02)
        bytes.appendUInt32(1)
        bytes.append([0xDD])

        // Truncated third packet: header says payload is 4 bytes, but only 1 is present.
        bytes.appendUInt64(300)
        bytes.appendUInt16(0x03)
        bytes.appendUInt32(4)
        bytes.append([0xEE])

        let records = service.parsePacketRecords(
            in: bytes.data,
            sampleIndex: 7,
            samplePTSSeconds: 1.5
        )

        #expect(records.count == 2)
        #expect(records[0].timestampTicks == 100)
        #expect(records[0].flags == 0x01)
        #expect(records[0].payload == Data([0xAA, 0xBB, 0xCC]))
        #expect(records[1].timestampTicks == 200)
        #expect(records[1].payload == Data([0xDD]))
        #expect(records[1].samplePTSSeconds == 1.5)
    }

    @Test("Sample PTS table is padded when entries are short")
    func parseSamplePTSPadsWhenNeeded() throws {
        var payload = BigEndianBytes()
        payload.appendUInt32(0) // version + flags
        payload.appendUInt32(1) // entry_count
        payload.appendUInt32(2) // sample_count
        payload.appendUInt32(1000) // sample_delta

        let stts = MP4BoxHeader(type: "stts", size: payload.data.count, offset: 0, headerSize: 0)
        let pts = try service.parseSamplePTSSeconds(
            stts: stts,
            data: payload.data,
            sampleCount: 4,
            timescale: 1000
        )

        #expect(pts.count == 4)
        #expect(abs(pts[0] - 0.0) < 0.000_001)
        #expect(abs(pts[1] - 1.0) < 0.000_001)
        #expect(abs(pts[2] - 1.001) < 0.000_001)
        #expect(abs(pts[3] - 1.002) < 0.000_001)
    }

    @Test("co64 chunk offsets are decoded as Int values")
    func parseChunkOffsetsCo64() throws {
        var payload = BigEndianBytes()
        payload.appendUInt32(0) // version + flags
        payload.appendUInt32(2) // entry_count
        payload.appendUInt64(42)
        payload.appendUInt64(4_096)

        let box = MP4BoxHeader(type: "co64", size: payload.data.count, offset: 0, headerSize: 0)
        let offsets = try service.parseChunkOffsets(box, data: payload.data)
        #expect(offsets == [42, 4_096])
    }

    @Test("Large-size box headers parse correctly")
    func parseSingleBoxLargeSize() throws {
        var bytes = BigEndianBytes()
        bytes.appendUInt32(1) // large size marker
        bytes.appendASCII("moov")
        bytes.appendUInt64(24)
        bytes.append(Array(repeating: 0x00, count: 8))

        let box = try service.parseSingleBox(in: bytes.data, at: 0, upperBound: bytes.data.count)
        #expect(box.type == "moov")
        #expect(box.size == 24)
        #expect(box.headerSize == 16)
        #expect(box.payloadRange == 16..<24)
    }

    @Test("Invalid small box size throws decodeFailed")
    func parseSingleBoxRejectsInvalidSize() {
        var bytes = BigEndianBytes()
        bytes.appendUInt32(4) // invalid (<8)
        bytes.appendASCII("moov")

        do {
            _ = try service.parseSingleBox(in: bytes.data, at: 0, upperBound: bytes.data.count)
            Issue.record("Expected parseSingleBox to throw for invalid size")
        } catch {
            expectDecodeFailed(error, contains: "Invalid box size")
        }
    }

    @Test("stsc mapping throws when not all samples are covered")
    func mapSamplesToOffsetsThrowsWhenIncomplete() {
        do {
            _ = try service.mapSamplesToOffsets(
                sampleSizes: [2, 2, 2],
                chunkOffsets: [100],
                stscEntries: [StscEntry(firstChunk: 1, samplesPerChunk: 2, sampleDescriptionIndex: 1)]
            )
            Issue.record("Expected mapping to fail when samples are uncovered")
        } catch {
            expectDecodeFailed(error, contains: "did not cover all samples")
        }
    }

    private func expectDecodeFailed(_ error: Error, contains expectedFragment: String) {
        guard case let TelemetryExtractionError.decodeFailed(message) = error else {
            Issue.record("Expected TelemetryExtractionError.decodeFailed, got: \(error)")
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

    mutating func appendUInt16(_ value: UInt16) {
        append([
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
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

    mutating func appendASCII(_ text: String) {
        append(Array(text.utf8))
    }
}
