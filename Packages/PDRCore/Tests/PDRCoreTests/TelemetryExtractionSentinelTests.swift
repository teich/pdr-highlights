import Foundation
import Testing
@testable import PDRCore

@Suite("Telemetry Analyzer Sentinels")
struct TelemetryExtractionSentinelTests {
    private let analyzer = TelemetryAnalyzer()

    @Test("Valid telemetry MP4 analyzes to non-empty overlay samples and whole-file stats")
    func validTelemetryFileAnalyzes() async throws {
        let fileURL = try writeTempMP4(data: makeTelemetryMP4())
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let analysis = try await analyzer.analyze(fileURL)

        #expect(analysis.fileSizeBytes > 0)
        #expect(!analysis.overlaySamplesByDecisecond.isEmpty)
        #expect(analysis.stats.maxSpeedMPH > 0)
    }

    @Test("Empty file reports emptyFile with Empty File reason")
    func emptyFileReportsEmptyFile() async throws {
        let fileURL = try writeTempMP4(data: Data())
        defer { try? FileManager.default.removeItem(at: fileURL) }

        await #expect(throws: TelemetryAnalysisError.emptyFile) {
            _ = try await analyzer.analyze(fileURL)
        }
        #expect(TelemetryAnalysisError.emptyFile.userFacingReason == "Empty File")
    }

    @Test("Garbage bytes report invalidMP4 with Not a Valid MP4 reason")
    func garbageReportsInvalidMP4() async throws {
        let fileURL = try writeTempMP4(data: Data([0, 0, 0, 3, 1, 2, 3, 4, 5, 6]))
        defer { try? FileManager.default.removeItem(at: fileURL) }

        do {
            _ = try await analyzer.analyze(fileURL)
            Issue.record("Expected invalidMP4")
        } catch let error as TelemetryAnalysisError {
            #expect(error.userFacingReason == "Not a Valid MP4")
        }
    }

    @Test("Error reasons map to sidebar labels")
    func errorReasonLabels() {
        #expect(TelemetryAnalysisError.telemetryMissing("x").userFacingReason == "No PDR Data")
        #expect(TelemetryAnalysisError.invalidMP4("x").userFacingReason == "Not a Valid MP4")
        #expect(TelemetryAnalysisError.decodeFailed("x").userFacingReason == "Unsupported File")
    }

    @Test("MP4 without telemetry track returns telemetryMissing")
    func nonTelemetryMP4ReturnsTelemetryMissing() async throws {
        let fileURL = try writeTempMP4(data: makeMP4WithoutTelemetryTrack())
        defer { try? FileManager.default.removeItem(at: fileURL) }

        do {
            _ = try await analyzer.analyze(fileURL)
            Issue.record("Expected telemetryMissing for non-telemetry MP4")
        } catch let error as TelemetryAnalysisError {
            guard case let .telemetryMissing(message) = error else {
                Issue.record("Expected telemetryMissing, got \(error)")
                return
            }
            #expect(message.contains("No telemetry track"))
            #expect(error.userFacingReason == "No PDR Data")
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test("Truncated telemetry metadata fails gracefully without crash")
    func truncatedTelemetryMetadataFailsGracefully() async throws {
        let fileURL = try writeTempMP4(data: makeTruncatedTelemetryMP4())
        defer { try? FileManager.default.removeItem(at: fileURL) }

        do {
            _ = try await analyzer.analyze(fileURL)
            Issue.record("Expected decode failure for truncated telemetry metadata")
        } catch let error as TelemetryAnalysisError {
            guard case let .decodeFailed(message) = error else {
                Issue.record("Expected decodeFailed, got \(error)")
                return
            }
            #expect(message.contains("Missing required stbl child box"))
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    private func writeTempMP4(data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
        let url = directory.appendingPathComponent("PDRHighlights-Sentinel-\(UUID().uuidString).mp4")
        try data.write(to: url, options: .atomic)
        return url
    }

    private func makeTelemetryMP4() -> Data {
        let samplePayload = Data([55])
        let packet = packetRecord(timestampTicks: 0, flags: 0, payload: samplePayload)
        let sampleSize = packet.count

        // Build once to compute chunk offset deterministically.
        let initialMoov = moovBox(
            handlerType: "adrv",
            includeSampleTables: true,
            stcoChunkOffset: 0,
            sampleSize: sampleSize,
            adcpChannelTag: "com.cosworth.channel.speed"
        )
        let mdat = box(type: "mdat", payload: packet)
        let mdatPayloadOffset = initialMoov.count + 8

        let moov = moovBox(
            handlerType: "adrv",
            includeSampleTables: true,
            stcoChunkOffset: mdatPayloadOffset,
            sampleSize: sampleSize,
            adcpChannelTag: "com.cosworth.channel.speed"
        )
        return moov + mdat
    }

    private func makeMP4WithoutTelemetryTrack() -> Data {
        moovBox(
            handlerType: "vide",
            includeSampleTables: false,
            stcoChunkOffset: 0,
            sampleSize: 0,
            adcpChannelTag: "com.cosworth.channel.speed"
        )
    }

    private func makeTruncatedTelemetryMP4() -> Data {
        moovBox(
            handlerType: "adrv",
            includeSampleTables: false,
            stcoChunkOffset: 0,
            sampleSize: 0,
            adcpChannelTag: "com.cosworth.channel.speed"
        )
    }

    private func moovBox(
        handlerType: String,
        includeSampleTables: Bool,
        stcoChunkOffset: Int,
        sampleSize: Int,
        adcpChannelTag: String
    ) -> Data {
        let hdlr = hdlrBox(handlerType: handlerType)
        let mdhd = mdhdBox(timescale: 1_000, duration: 1_000)

        let mdiaPayload: Data
        if includeSampleTables {
            let stsd = stsdBox(
                adcr: adcrBox(),
                adcp: adcpBox(channelID: 1, tag: adcpChannelTag)
            )
            let stsz = stszBox(fixedSampleSize: sampleSize, sampleCount: 1)
            let stsc = stscBox(firstChunk: 1, samplesPerChunk: 1, sampleDescriptionIndex: 1)
            let stts = sttsBox(sampleCount: 1, sampleDelta: 1_000)
            let stco = stcoBox(offsets: [stcoChunkOffset])
            let stbl = box(type: "stbl", payload: stsd + stsz + stsc + stts + stco)
            let minf = box(type: "minf", payload: stbl)
            mdiaPayload = mdhd + hdlr + minf
        } else {
            mdiaPayload = mdhd + hdlr
        }

        let mdia = box(type: "mdia", payload: mdiaPayload)
        let trak = box(type: "trak", payload: mdia)
        return box(type: "moov", payload: trak)
    }

    private func hdlrBox(handlerType: String) -> Data {
        var payload = Data(repeating: 0, count: 8)
        payload.append(Data(handlerType.utf8))
        return box(type: "hdlr", payload: payload)
    }

    private func mdhdBox(timescale: UInt32, duration: UInt32) -> Data {
        var payload = Data(repeating: 0, count: 20)
        payload[0] = 0 // version 0
        writeUInt32(timescale, into: &payload, at: 12)
        writeUInt32(duration, into: &payload, at: 16)
        return box(type: "mdhd", payload: payload)
    }

    private func stsdBox(adcr: Data, adcp: Data) -> Data {
        let adcoPayload = Data(repeating: 0, count: 8) + adcr + adcp
        let adco = box(type: "adco", payload: adcoPayload)

        var payload = Data()
        payload.append(u32(0)) // version + flags
        payload.append(u32(1)) // entry count
        payload.append(adco)
        return box(type: "stsd", payload: payload)
    }

    private func adcrBox() -> Data {
        var payload = Data()
        payload.append(u8(1)) // tableCount
        payload.append(u8(0)) // rateTableId
        payload.append(u8(1)) // numRateDefs
        payload.append(u64(1)) // intervalTicks
        payload.append(u16(1)) // numChannels
        payload.append(u16(1)) // channelID
        payload.append(u8(2)) // rawType uint8
        return box(type: "adcr", payload: payload)
    }

    private func adcpBox(channelID: UInt16, tag: String) -> Data {
        var payload = Data()
        payload.append(u16(channelID))
        payload.append(Data(tag.utf8))
        payload.append(u8(0)) // null terminator
        payload.append(u16(0)) // quantityId
        payload.append(u8(0)) // calibrationType -> .none
        payload.append(u8(2)) // calibratedDataType
        return box(type: "adcp", payload: payload)
    }

    private func stszBox(fixedSampleSize: Int, sampleCount: Int) -> Data {
        var payload = Data()
        payload.append(u32(0)) // version + flags
        payload.append(u32(UInt32(fixedSampleSize)))
        payload.append(u32(UInt32(sampleCount)))
        return box(type: "stsz", payload: payload)
    }

    private func stscBox(firstChunk: UInt32, samplesPerChunk: UInt32, sampleDescriptionIndex: UInt32) -> Data {
        var payload = Data()
        payload.append(u32(0)) // version + flags
        payload.append(u32(1)) // entryCount
        payload.append(u32(firstChunk))
        payload.append(u32(samplesPerChunk))
        payload.append(u32(sampleDescriptionIndex))
        return box(type: "stsc", payload: payload)
    }

    private func sttsBox(sampleCount: UInt32, sampleDelta: UInt32) -> Data {
        var payload = Data()
        payload.append(u32(0)) // version + flags
        payload.append(u32(1)) // entryCount
        payload.append(u32(sampleCount))
        payload.append(u32(sampleDelta))
        return box(type: "stts", payload: payload)
    }

    private func stcoBox(offsets: [Int]) -> Data {
        var payload = Data()
        payload.append(u32(0)) // version + flags
        payload.append(u32(UInt32(offsets.count)))
        for offset in offsets {
            payload.append(u32(UInt32(offset)))
        }
        return box(type: "stco", payload: payload)
    }

    private func packetRecord(timestampTicks: UInt64, flags: UInt16, payload: Data) -> Data {
        var data = Data()
        data.append(u64(timestampTicks))
        data.append(u16(flags))
        data.append(u32(UInt32(payload.count)))
        data.append(payload)
        return data
    }

    private func box(type: String, payload: Data) -> Data {
        var data = Data()
        data.append(u32(UInt32(8 + payload.count)))
        data.append(Data(type.utf8))
        data.append(payload)
        return data
    }

    private func u8(_ value: UInt8) -> Data {
        Data([value])
    }

    private func u16(_ value: UInt16) -> Data {
        Data([
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }

    private func u32(_ value: UInt32) -> Data {
        Data([
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }

    private func u64(_ value: UInt64) -> Data {
        var data = Data()
        data.append(u32(UInt32((value >> 32) & 0xFFFF_FFFF)))
        data.append(u32(UInt32(value & 0xFFFF_FFFF)))
        return data
    }

    private func writeUInt32(_ value: UInt32, into data: inout Data, at offset: Int) {
        data[offset] = UInt8((value >> 24) & 0xFF)
        data[offset + 1] = UInt8((value >> 16) & 0xFF)
        data[offset + 2] = UInt8((value >> 8) & 0xFF)
        data[offset + 3] = UInt8(value & 0xFF)
    }
}
