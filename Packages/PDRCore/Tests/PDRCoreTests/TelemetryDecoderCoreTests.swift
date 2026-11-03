import Foundation
import Testing
@testable import PDRCore

@Suite("Telemetry Decoder Core")
struct TelemetryDecoderCoreTests {

    @Test("Decode maps packet time to sample PTS when available")
    func decodeUsesSamplePTS() {
        let metadata = metadataFor(
            channels: [channel(id: 1, tag: "com.cosworth.channel.speed", calibration: .none)],
            rateDefinitions: [RateDefinition(intervalTicks: 10, channels: [RateChannelDefinition(channelID: 1, rawType: 2)])],
            fastestIntervalTicks: 10
        )
        let resolved = ResolvedChannels(channelIDsByKey: [.speed: 1])
        let packet = PacketRecord(
            timestampTicks: 100,
            flags: 0,
            payload: Data([7]),
            sampleIndex: 0,
            samplePTSSeconds: 0.5
        )

        let decoded = TelemetryDecoder.decodeTelemetryAggregates(packetRecords: [packet], metadata: metadata, resolved: resolved)

        #expect(decoded.overlaySamplesByDecisecond.keys.sorted() == [5])
        #expect(decoded.overlaySamplesByDecisecond[5]?.speedMps == 7)
        #expect(decoded.bucketsBySecond[0]?.speedMaxMps == 7)
    }

    @Test("Decode keeps already-decoded values when payload truncates mid-sample")
    func decodeKeepsPartialOnTruncatedPayload() {
        let metadata = metadataFor(
            channels: [
                channel(id: 1, tag: "com.cosworth.channel.speed", calibration: .none),
                channel(id: 2, tag: "com.cosworth.channel.throttle.position", calibration: .none),
            ],
            rateDefinitions: [
                RateDefinition(
                    intervalTicks: 10,
                    channels: [
                        RateChannelDefinition(channelID: 1, rawType: 2),
                        RateChannelDefinition(channelID: 2, rawType: 2),
                    ]
                ),
            ],
            fastestIntervalTicks: 10
        )
        let resolved = ResolvedChannels(channelIDsByKey: [.speed: 1, .throttle: 2])
        let packet = PacketRecord(
            timestampTicks: 10,
            flags: 0,
            payload: Data([9]), // only enough for first channel
            sampleIndex: 0,
            samplePTSSeconds: nil
        )

        let decoded = TelemetryDecoder.decodeTelemetryAggregates(packetRecords: [packet], metadata: metadata, resolved: resolved)

        #expect(decoded.overlaySamplesByDecisecond[0]?.speedMps == 9)
        #expect(decoded.overlaySamplesByDecisecond[0]?.throttle == 0)
    }

    @Test("Decode aggregates per-second maxima and keeps latest overlay values")
    func decodeAggregatesBucketsAndOverlay() {
        let metadata = metadataFor(
            channels: [
                channel(id: 1, tag: "com.cosworth.channel.speed", calibration: .none),
                channel(id: 2, tag: "com.cosworth.channel.throttle.position", calibration: .none),
                channel(id: 3, tag: "com.cosworth.channel.brake.position", calibration: .none),
                channel(id: 4, tag: "com.cosworth.channel.gear", calibration: .none),
            ],
            rateDefinitions: [
                RateDefinition(
                    intervalTicks: 10,
                    channels: [
                        RateChannelDefinition(channelID: 1, rawType: 2),
                        RateChannelDefinition(channelID: 2, rawType: 2),
                        RateChannelDefinition(channelID: 3, rawType: 2),
                        RateChannelDefinition(channelID: 4, rawType: 2),
                    ]
                ),
            ],
            fastestIntervalTicks: 10
        )
        let resolved = ResolvedChannels(channelIDsByKey: [.speed: 1, .throttle: 2, .brake: 3, .gear: 4])
        let packet = PacketRecord(
            timestampTicks: 10,
            flags: 0,
            payload: Data([
                10, 220, 0, 2, // tick 0: speed, throttle, brake, gear
                14, 250, 0, 13, // tick 1
                18, 255, 5, 3, // tick 2
            ]),
            sampleIndex: 0,
            samplePTSSeconds: nil
        )

        let decoded = TelemetryDecoder.decodeTelemetryAggregates(packetRecords: [packet], metadata: metadata, resolved: resolved)

        let sample = decoded.overlaySamplesByDecisecond[0]
        #expect(decoded.overlaySamplesByDecisecond.count == 1)
        #expect(sample?.speedMps == 18)
        #expect(sample?.throttle == 1)
        #expect(sample?.brake == 1)
        #expect(sample?.gear == 3)

        let bucket = decoded.bucketsBySecond[0]
        #expect(decoded.bucketsBySecond.count == 1)
        #expect(bucket?.speedMaxMps == 18)
        #expect(bucket?.throttleMax == 1)
        #expect(bucket?.brakeMax == 1)
        #expect(bucket?.sampleCount == 12)
    }

    @Test("applyCalibration handles numeric, bitfield, and none")
    func applyCalibrationVariants() {
        let numericChannel = channel(
            id: 10,
            tag: "numeric",
            calibration: .numeric(gain: 2, offset: 1, minRaw: 0, maxRaw: 10)
        )
        let bitfieldChannel = channel(
            id: 11,
            tag: "bitfield",
            calibration: .bitfield(mask: 0x0F)
        )
        let passthroughChannel = channel(id: 12, tag: "none", calibration: .none)

        let numeric = TelemetryDecoder.applyCalibration(
            channel: numericChannel,
            raw: RawValue(doubleValue: 12, uintValue: 12)
        )
        let bitfield = TelemetryDecoder.applyCalibration(
            channel: bitfieldChannel,
            raw: RawValue(doubleValue: 0, uintValue: 0xA5)
        )
        let passthrough = TelemetryDecoder.applyCalibration(
            channel: passthroughChannel,
            raw: RawValue(doubleValue: 3.25, uintValue: 3)
        )

        #expect(numeric == 21)
        #expect(bitfield == 5)
        #expect(passthrough == 3.25)
    }

    @Test("Overlay sample timeline forward-fills and stabilizes short neutral runs")
    func overlaySamplesForwardFillAndStabilizeNeutral() {
        let tenthSecond: UInt64 = 1_000_000
        let metadata = metadataFor(
            channels: [
                channel(id: 1, tag: "com.cosworth.channel.gear", calibration: .none),
                channel(id: 2, tag: "com.cosworth.channel.throttle.position", calibration: .numeric(gain: 0.01, offset: 0, minRaw: 0, maxRaw: 255)),
                channel(id: 3, tag: "com.cosworth.channel.speed", calibration: .none),
            ],
            rateDefinitions: [
                RateDefinition(intervalTicks: tenthSecond, channels: [RateChannelDefinition(channelID: 1, rawType: 2)]),
                RateDefinition(
                    intervalTicks: tenthSecond * 2,
                    channels: [
                        RateChannelDefinition(channelID: 2, rawType: 2),
                        RateChannelDefinition(channelID: 3, rawType: 2),
                    ]
                ),
            ],
            fastestIntervalTicks: tenthSecond
        )
        let resolved = ResolvedChannels(channelIDsByKey: [.gear: 1, .throttle: 2, .speed: 3])
        let packet = PacketRecord(
            timestampTicks: 0,
            flags: 0,
            payload: Data([
                2, 40, 0, // tick 0: gear, throttle, speed
                13, // tick 1: gear only
                13, 40, 10, // tick 2
                13, // tick 3
                3, 40, 10, // tick 4
            ]),
            sampleIndex: 0,
            samplePTSSeconds: nil
        )

        let samples = TelemetryDecoder.decodeTelemetryAggregates(packetRecords: [packet], metadata: metadata, resolved: resolved)
            .overlaySamplesByDecisecond

        #expect(samples.count == 5)
        #expect(samples[1]?.gear == 2)
        #expect(samples[2]?.gear == 2)
        #expect(samples[3]?.gear == 2)
        #expect(samples[4]?.gear == 3)
        #expect(samples[3]?.throttle == 0.4)
        #expect(samples[3]?.speedMps == 10)
    }

    @Test("Steering normalization converts radians and keeps degree-like values")
    func normalizeSteeringDegrees() {
        let radians = TelemetryDecoder.normalizeSteeringDegrees(Double.pi)
        let degrees = TelemetryDecoder.normalizeSteeringDegrees(720)

        #expect(abs(radians - 180) < 0.000_001)
        #expect(degrees == 720)
    }

    @Test("Raw payload reader supports signed and floating payload types")
    func readRawPayloadValueVariants() {
        var cursor = 0
        let signed8 = TelemetryDecoder.readRawPayloadValue(from: Data([0xFF]), at: &cursor, rawType: 1)
        #expect(signed8?.doubleValue == -1)

        cursor = 0
        let int32Bits = UInt32(bitPattern: Int32(-42))
        let signed32Bytes = Data([
            UInt8((int32Bits >> 24) & 0xFF),
            UInt8((int32Bits >> 16) & 0xFF),
            UInt8((int32Bits >> 8) & 0xFF),
            UInt8(int32Bits & 0xFF),
        ])
        let signed32 = TelemetryDecoder.readRawPayloadValue(from: signed32Bytes, at: &cursor, rawType: 5)
        #expect(signed32?.doubleValue == -42)

        cursor = 0
        let value = 12.5
        let bits = value.bitPattern
        let float64Bytes = Data([
            UInt8((bits >> 56) & 0xFF),
            UInt8((bits >> 48) & 0xFF),
            UInt8((bits >> 40) & 0xFF),
            UInt8((bits >> 32) & 0xFF),
            UInt8((bits >> 24) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8(bits & 0xFF),
        ])
        let float64 = TelemetryDecoder.readRawPayloadValue(from: float64Bytes, at: &cursor, rawType: 10)
        #expect(float64?.doubleValue == 12.5)
    }

    private func channel(id: UInt16, tag: String, calibration: CalibrationInfo) -> ChannelInfo {
        ChannelInfo(
            channelID: id,
            tag: tag,
            calibrationType: 0,
            rawType: 2,
            calibration: calibration
        )
    }

    private func metadataFor(
        channels: [ChannelInfo],
        rateDefinitions: [RateDefinition],
        fastestIntervalTicks: UInt64
    ) -> MetadataSummary {
        let byID = Dictionary(uniqueKeysWithValues: channels.map { ($0.channelID, $0) })
        return MetadataSummary(
            unitCount: 0,
            adcr: AdcrInfo(
                rateTableCount: 1,
                rateDefinitionCount: rateDefinitions.count,
                channelRawTypeByID: [:],
                rateDefinitions: rateDefinitions,
                fastestIntervalTicks: fastestIntervalTicks
            ),
            channelsByID: byID
        )
    }
}
