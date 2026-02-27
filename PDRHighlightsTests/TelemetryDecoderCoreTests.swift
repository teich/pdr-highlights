import Foundation
import Testing
@testable import PDRHighlights

@Suite("Telemetry Decoder Core")
struct TelemetryDecoderCoreTests {
    private let service = BasicTelemetryExtractionService()

    @Test("decodeObservations maps packet time to sample PTS when available")
    func decodeObservationsUsesSamplePTS() {
        let metadata = metadataFor(
            channels: [channel(id: 1, tag: "com.cosworth.channel.speed", calibration: .none)],
            rateDefinitions: [RateDefinition(intervalTicks: 10, channels: [RateChannelDefinition(channelID: 1, rawType: 2)])],
            fastestIntervalTicks: 10
        )
        let resolved = ResolvedChannels(channelIDsByKey: [.speed: 1], summaryLines: [])
        let packet = PacketRecord(
            timestampTicks: 100,
            flags: 0,
            payload: Data([7]),
            sampleIndex: 0,
            samplePTSSeconds: 0.5
        )

        let observations = service.decodeObservations(
            packetRecords: [packet],
            metadata: metadata,
            resolved: resolved,
            maxPackets: 1
        )

        #expect(observations.count == 1)
        #expect(observations[0].timestampTicks == 5_000_000)
        #expect(observations[0].channelID == 1)
        #expect(observations[0].calibratedValue == 7)
    }

    @Test("decodeObservations returns already-decoded rows when payload truncates mid-sample")
    func decodeObservationsReturnsPartialOnTruncatedPayload() {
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
        let resolved = ResolvedChannels(channelIDsByKey: [.speed: 1, .throttle: 2], summaryLines: [])
        let packet = PacketRecord(
            timestampTicks: 10,
            flags: 0,
            payload: Data([9]), // only enough for first channel
            sampleIndex: 0,
            samplePTSSeconds: nil
        )

        let observations = service.decodeObservations(
            packetRecords: [packet],
            metadata: metadata,
            resolved: resolved,
            maxPackets: 1
        )

        #expect(observations.count == 1)
        #expect(observations[0].channelID == 1)
        #expect(observations[0].calibratedValue == 9)
    }

    @Test("aggregate decode matches legacy observation pipeline")
    func aggregateDecodeMatchesLegacyPipeline() {
        let channels = [
            channel(id: 1, tag: "com.cosworth.channel.speed", calibration: .none),
            channel(id: 2, tag: "com.cosworth.channel.throttle.position", calibration: .none),
            channel(id: 3, tag: "com.cosworth.channel.brake.position", calibration: .none),
            channel(id: 4, tag: "com.cosworth.channel.gear", calibration: .none),
        ]
        let metadata = metadataFor(
            channels: channels,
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
        let resolved = ResolvedChannels(
            channelIDsByKey: [
                .speed: 1,
                .throttle: 2,
                .brake: 3,
                .gear: 4,
            ],
            summaryLines: []
        )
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

        let aggregates = service.decodeTelemetryAggregates(
            packetRecords: [packet],
            metadata: metadata,
            resolved: resolved,
            maxPackets: 1,
            includeFeatureBuckets: true
        )
        let observations = service.decodeObservations(
            packetRecords: [packet],
            metadata: metadata,
            resolved: resolved,
            maxPackets: 1
        )
        let expectedOverlay = service.buildOverlaySamplesByDecisecond(observations: observations)
        let expectedBuckets = service.buildFeatureBuckets(from: observations)

        #expect(aggregates.overlaySamplesByDecisecond.count == expectedOverlay.count)
        #expect(aggregates.bucketsBySecond.count == expectedBuckets.count)
        for (tick, sample) in expectedOverlay {
            guard let actual = aggregates.overlaySamplesByDecisecond[tick] else {
                Issue.record("Missing aggregate overlay sample at tick \(tick)")
                continue
            }
            #expect(abs(actual.speedMps - sample.speedMps) < 0.000_001)
            #expect(abs(actual.throttle - sample.throttle) < 0.000_001)
            #expect(abs(actual.brake - sample.brake) < 0.000_001)
            #expect(abs(actual.rpm - sample.rpm) < 0.000_001)
            #expect(actual.gear == sample.gear)
            #expect(abs(actual.latG - sample.latG) < 0.000_001)
            #expect(abs(actual.lonG - sample.lonG) < 0.000_001)
            #expect(abs(actual.steeringDeg - sample.steeringDeg) < 0.000_001)
        }
        for (second, bucket) in expectedBuckets {
            guard let actual = aggregates.bucketsBySecond[second] else {
                Issue.record("Missing aggregate feature bucket at second \(second)")
                continue
            }
            #expect(abs(actual.speedMaxMps - bucket.speedMaxMps) < 0.000_001)
            #expect(abs(actual.throttleMax - bucket.throttleMax) < 0.000_001)
            #expect(abs(actual.brakeMax - bucket.brakeMax) < 0.000_001)
            #expect(abs(actual.rpmMax - bucket.rpmMax) < 0.000_001)
            #expect(abs(actual.latAbsMaxG - bucket.latAbsMaxG) < 0.000_001)
            #expect(abs(actual.lonAbsMaxG - bucket.lonAbsMaxG) < 0.000_001)
            #expect(actual.sampleCount == bucket.sampleCount)
        }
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

        let numeric = service.applyCalibration(
            channel: numericChannel,
            raw: RawValue(doubleValue: 12, uintValue: 12)
        )
        let bitfield = service.applyCalibration(
            channel: bitfieldChannel,
            raw: RawValue(doubleValue: 0, uintValue: 0xA5)
        )
        let passthrough = service.applyCalibration(
            channel: passthroughChannel,
            raw: RawValue(doubleValue: 3.25, uintValue: 3)
        )

        #expect(numeric == 21)
        #expect(bitfield == 5)
        #expect(passthrough == 3.25)
    }

    @Test("Overlay sample timeline forward-fills and stabilizes short neutral runs")
    func overlaySamplesForwardFillAndStabilizeNeutral() {
        let observations = [
            obs(tick: 0, id: 1, tag: "com.cosworth.channel.gear", value: 2),
            obs(tick: 1, id: 1, tag: "com.cosworth.channel.gear", value: 13),
            obs(tick: 2, id: 1, tag: "com.cosworth.channel.gear", value: 13),
            obs(tick: 3, id: 1, tag: "com.cosworth.channel.gear", value: 13),
            obs(tick: 4, id: 1, tag: "com.cosworth.channel.gear", value: 3),
            obs(tick: 0, id: 2, tag: "com.cosworth.channel.throttle.position", value: 0.4),
            obs(tick: 2, id: 3, tag: "com.cosworth.channel.speed", value: 10),
        ]

        let samples = service.buildOverlaySamplesByDecisecond(observations: observations)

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
        let radians = service.normalizeSteeringDegrees(Double.pi)
        let degrees = service.normalizeSteeringDegrees(720)

        #expect(abs(radians - 180) < 0.000_001)
        #expect(degrees == 720)
    }

    @Test("Raw payload reader supports signed and floating payload types")
    func readRawPayloadValueVariants() {
        var cursor = 0
        let signed8 = service.readRawPayloadValue(from: Data([0xFF]), at: &cursor, rawType: 1)
        #expect(signed8?.doubleValue == -1)

        cursor = 0
        let int32Bits = UInt32(bitPattern: Int32(-42))
        let signed32Bytes = Data([
            UInt8((int32Bits >> 24) & 0xFF),
            UInt8((int32Bits >> 16) & 0xFF),
            UInt8((int32Bits >> 8) & 0xFF),
            UInt8(int32Bits & 0xFF),
        ])
        let signed32 = service.readRawPayloadValue(from: signed32Bytes, at: &cursor, rawType: 5)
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
        let float64 = service.readRawPayloadValue(from: float64Bytes, at: &cursor, rawType: 10)
        #expect(float64?.doubleValue == 12.5)
    }

    private func obs(tick: Int, id: UInt16, tag: String, value: Double) -> TelemetryObservation {
        TelemetryObservation(
            timestampTicks: UInt64(tick) * 1_000_000,
            channelID: id,
            channelTag: tag,
            calibratedValue: value
        )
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
