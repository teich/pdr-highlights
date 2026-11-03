import Foundation

private enum TelemetrySignalKind {
    case throttle
    case brake
    case rpm
    case gear
    case speed
    case latAccel
    case lonAccel
    case steering
}

enum TelemetryDecoder {
    static func decodeTelemetryAggregates(
        packetRecords: [PacketRecord],
        metadata: MetadataSummary,
        resolved: ResolvedChannels
    ) -> (overlaySamplesByDecisecond: [Int: OverlayTelemetrySample], bucketsBySecond: [Int: FeatureBucket]) {
        guard !packetRecords.isEmpty else {
            return (overlaySamplesByDecisecond: [:], bucketsBySecond: [:])
        }

        var channelsByWantedID: [UInt16: ChannelInfo] = [:]
        channelsByWantedID.reserveCapacity(resolved.channelIDsByKey.count)
        for (_, channelID) in resolved.channelIDsByKey {
            guard let channel = metadata.channelsByID[channelID] else { continue }
            channelsByWantedID[channelID] = channel
        }

        var signalKindByChannelID: [UInt16: TelemetrySignalKind] = [:]
        signalKindByChannelID.reserveCapacity(channelsByWantedID.count)
        for (channelID, channel) in channelsByWantedID {
            if let kind = signalKind(for: channel.tag, channelID: channelID) {
                signalKindByChannelID[channelID] = kind
            }
        }

        var partialByDecisecond: [Int: PartialOverlaySample] = [:]
        partialByDecisecond.reserveCapacity(max(1, packetRecords.count))
        var minDecisecond: Int?
        var maxDecisecond: Int?
        var bucketsBySecond: [Int: FeatureBucket] = [:]


        let fastest = max(UInt64(1), metadata.adcr.fastestIntervalTicks)
        for packet in packetRecords {
            if packet.payload.isEmpty { continue }

            var cursor = 0
            var tick = 0
            let packetBaseMediaTicks = packet.samplePTSSeconds.map { Int64(($0 * 10_000_000.0).rounded()) }
            let packetTimestampTicks = Int64(min(packet.timestampTicks, UInt64(Int64.max)))
            let fastestTicks = Int64(min(fastest, UInt64(Int64.max)))

            while cursor < packet.payload.count {
                let tickOffset = Int64(tick) * fastestTicks
                let rawSampleTimestamp = UInt64(max(Int64(0), packetTimestampTicks + tickOffset))
                let mappedSampleTimestamp: UInt64
                if let packetBaseMediaTicks {
                    mappedSampleTimestamp = UInt64(max(Int64(0), packetBaseMediaTicks + tickOffset))
                } else {
                    mappedSampleTimestamp = rawSampleTimestamp
                }
                var consumedAny = false

                for rateDef in metadata.adcr.rateDefinitions {
                    guard rateDef.intervalTicks > 0 else { continue }
                    if rawSampleTimestamp % rateDef.intervalTicks != 0 { continue }

                    for channelDef in rateDef.channels {
                        guard let raw = readRawPayloadValue(from: packet.payload, at: &cursor, rawType: channelDef.rawType) else {
                            let overlaySamples = finalizeOverlaySamples(
                                partialByDecisecond: partialByDecisecond,
                                minTick: minDecisecond,
                                maxTick: maxDecisecond
                            )
                            return (
                                overlaySamplesByDecisecond: overlaySamples,
                                bucketsBySecond: bucketsBySecond
                            )
                        }
                        consumedAny = true

                        guard let channel = channelsByWantedID[channelDef.channelID] else {
                            continue
                        }

                        let calibrated = applyCalibration(channel: channel, raw: raw)
                        let decisecond = Int(mappedSampleTimestamp / 1_000_000)
                        var partial = partialByDecisecond[decisecond] ?? PartialOverlaySample()
                        if let signalKind = signalKindByChannelID[channelDef.channelID] {
                            applyToOverlay(
                                partial: &partial,
                                signalKind: signalKind,
                                calibratedValue: calibrated
                            )
                        }
                        partialByDecisecond[decisecond] = partial
                        minDecisecond = min(minDecisecond ?? decisecond, decisecond)
                        maxDecisecond = max(maxDecisecond ?? decisecond, decisecond)

                        let second = Int(mappedSampleTimestamp / 10_000_000)
                        var bucket = bucketsBySecond[second] ?? FeatureBucket()
                        if let signalKind = signalKindByChannelID[channelDef.channelID] {
                            applyToFeatureBucket(
                                bucket: &bucket,
                                signalKind: signalKind,
                                calibratedValue: calibrated
                            )
                        }
                        bucket.sampleCount += 1
                        bucketsBySecond[second] = bucket
                    }
                }

                if !consumedAny { break }
                tick += 1
            }
        }

        let overlaySamples = finalizeOverlaySamples(
            partialByDecisecond: partialByDecisecond,
            minTick: minDecisecond,
            maxTick: maxDecisecond
        )
        return (
            overlaySamplesByDecisecond: overlaySamples,
            bucketsBySecond: bucketsBySecond
        )
    }

    private static func finalizeOverlaySamples(
        partialByDecisecond: [Int: PartialOverlaySample],
        minTick: Int?,
        maxTick: Int?
    ) -> [Int: OverlayTelemetrySample] {
        guard let minTick, let maxTick else { return [:] }

        var output: [Int: OverlayTelemetrySample] = [:]
        output.reserveCapacity(maxTick - minTick + 1)

        var current = OverlayTelemetrySample(speedMps: 0, throttle: 0, brake: 0, rpm: 0, gear: 0, latG: 0, lonG: 0, steeringDeg: 0)
        for tick in minTick...maxTick {
            if let partial = partialByDecisecond[tick] {
                current = current.applying(partial)
            }
            output[tick] = current
        }

        return stabilizeNeutralGearBlips(output, minTick: minTick, maxTick: maxTick)
    }

    private static func signalKind(for channelTag: String, channelID: UInt16) -> TelemetrySignalKind? {
        if channelTag.hasSuffix("throttle.position") {
            return .throttle
        }
        if channelTag.hasSuffix("brake.position") {
            return .brake
        }
        if channelTag.hasSuffix("enginespeed") || channelTag.hasSuffix(".rpm") {
            return .rpm
        }
        if channelTag == "com.cosworth.channel.gear" || channelTag.hasSuffix(".gear") {
            return .gear
        }
        if channelTag.hasSuffix("channel.speed") || channelTag.hasSuffix("location.speed") || channelTag.hasSuffix("gps.speed") {
            return .speed
        }
        if channelTag.contains("accelerometer.vehicle.x") || channelTag.contains("lateralacceleration") {
            return .latAccel
        }
        if channelTag.contains("accelerometer.vehicle.y") || channelTag.contains("longitudinalacceleration") {
            return .lonAccel
        }
        if (channelTag.contains("steering") && channelTag.contains("angle")) || channelID == 43 {
            return .steering
        }
        return nil
    }

    private static func applyToOverlay(
        partial: inout PartialOverlaySample,
        signalKind: TelemetrySignalKind,
        calibratedValue: Double
    ) {
        switch signalKind {
        case .throttle:
            partial.throttle = clamp(calibratedValue, min: 0, max: 1)
        case .brake:
            partial.brake = clamp(calibratedValue, min: 0, max: 1)
        case .rpm:
            partial.rpm = calibratedValue * 60.0 / (2.0 * Double.pi)
        case .gear:
            partial.gear = Int(calibratedValue.rounded())
        case .speed:
            partial.speedMps = max(0, calibratedValue)
        case .latAccel:
            partial.latG = calibratedValue / 9.80665
        case .lonAccel:
            partial.lonG = calibratedValue / 9.80665
        case .steering:
            partial.steeringDeg = normalizeSteeringDegrees(calibratedValue)
        }
    }

    private static func applyToFeatureBucket(
        bucket: inout FeatureBucket,
        signalKind: TelemetrySignalKind,
        calibratedValue: Double
    ) {
        switch signalKind {
        case .throttle:
            bucket.throttleMax = max(bucket.throttleMax, clamp(calibratedValue, min: 0, max: 1))
        case .brake:
            bucket.brakeMax = max(bucket.brakeMax, clamp(calibratedValue, min: 0, max: 1))
        case .rpm:
            let rpm = calibratedValue * 60.0 / (2.0 * Double.pi)
            bucket.rpmMax = max(bucket.rpmMax, rpm)
        case .speed:
            bucket.speedMaxMps = max(bucket.speedMaxMps, max(0, calibratedValue))
        case .latAccel:
            let g = abs(calibratedValue / 9.80665)
            bucket.latAbsMaxG = max(bucket.latAbsMaxG, g)
        case .lonAccel:
            let g = abs(calibratedValue / 9.80665)
            bucket.lonAbsMaxG = max(bucket.lonAbsMaxG, g)
        case .gear, .steering:
            break
        }
    }

    static func clamp(_ value: Double, min: Double, max: Double) -> Double {
        Swift.max(min, Swift.min(max, value))
    }

    static func normalizeSteeringDegrees(_ value: Double) -> Double {
        if abs(value) <= Double.pi * 1.5 {
            return value * 180.0 / Double.pi
        }
        return value
    }

    static func stabilizeNeutralGearBlips(
        _ samples: [Int: OverlayTelemetrySample],
        minTick: Int,
        maxTick: Int
    ) -> [Int: OverlayTelemetrySample] {
        guard minTick <= maxTick else { return samples }

        // Gear value 13 appears to be neutral on manual cars.
        // Keep prior gear during short neutral blips that occur while shifting.
        let transientNeutralMaxTicks = 6 // 0.6s at 10 Hz
        var stabilized = samples
        var tick = minTick
        while tick <= maxTick {
            guard let sample = stabilized[tick] else {
                tick += 1
                continue
            }

            if isNeutralGear(sample.gear) {
                let runStart = tick
                var cursor = tick
                while cursor <= maxTick,
                      let candidate = stabilized[cursor],
                      isNeutralGear(candidate.gear) {
                    cursor += 1
                }
                let runEnd = cursor - 1
                let runLength = runEnd - runStart + 1

                if runLength <= transientNeutralMaxTicks,
                   runStart > minTick,
                   let previous = stabilized[runStart - 1],
                   !isNeutralGear(previous.gear) {
                    for replacementTick in runStart...runEnd {
                        guard let original = stabilized[replacementTick] else { continue }
                        stabilized[replacementTick] = original.replacing(gear: previous.gear)
                    }
                }

                tick = cursor
                continue
            }

            tick += 1
        }

        return stabilized
    }

    static func isNeutralGear(_ gear: Int) -> Bool {
        gear <= 0 || gear == 13
    }

    static func applyCalibration(channel: ChannelInfo, raw: RawValue) -> Double {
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

    static func readRawPayloadValue(from data: Data, at cursor: inout Int, rawType: UInt8) -> RawValue? {
        let size = AliveDriveMetadataParser.numericByteSize(for: rawType)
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
}

enum RequiredChannelKey: String, CaseIterable {
    case speed
    case throttle
    case brake
    case engineSpeed
    case gear
    case latAccel
    case lonAccel
    case steeringAngle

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
        case .gear:
            return ["com.cosworth.channel.gear"]
        case .latAccel:
            return ["com.cosworth.channel.accelerometer.vehicle.x", "com.cosworth.channel.lateralacceleration"]
        case .lonAccel:
            return ["com.cosworth.channel.accelerometer.vehicle.y", "com.cosworth.channel.longitudinalacceleration"]
        case .steeringAngle:
            return [
                "com.cosworth.channel.steeringangle",
                "com.cosworth.channel.steerangle",
                "com.cosworth.channel.steering.angle",
                "com.cosworth.channel.steer.angle",
                "com.cosworth.channel.steeringwheelangle"
            ]
        }
    }
}

struct ChannelResolver {
    let channelsByID: [UInt16: ChannelInfo]

    func resolveRequiredChannels() -> ResolvedChannels {
        var byKey: [RequiredChannelKey: UInt16] = [:]

        for key in RequiredChannelKey.allCases {
            let resolved = channelsByID.values.first { channel in
                key.aliases.contains(channel.tag)
            }

            if let resolved {
                byKey[key] = resolved.channelID
            } else if key == .steeringAngle, let fallback = channelsByID[43] {
                byKey[key] = fallback.channelID
            }
        }

        return ResolvedChannels(channelIDsByKey: byKey)
    }
}

struct ResolvedChannels {
    let channelIDsByKey: [RequiredChannelKey: UInt16]
}

struct FeatureBucket {
    var speedMaxMps: Double = 0
    var throttleMax: Double = 0
    var brakeMax: Double = 0
    var rpmMax: Double = 0
    var latAbsMaxG: Double = 0
    var lonAbsMaxG: Double = 0
    var sampleCount: Int = 0

    init() {}
}

private struct PartialOverlaySample {
    var speedMps: Double?
    var throttle: Double?
    var brake: Double?
    var rpm: Double?
    var gear: Int?
    var latG: Double?
    var lonG: Double?
    var steeringDeg: Double?

    init() {}
}

private extension OverlayTelemetrySample {
    func applying(_ partial: PartialOverlaySample) -> OverlayTelemetrySample {
        OverlayTelemetrySample(
            speedMps: partial.speedMps ?? speedMps,
            throttle: partial.throttle ?? throttle,
            brake: partial.brake ?? brake,
            rpm: partial.rpm ?? rpm,
            gear: partial.gear ?? gear,
            latG: partial.latG ?? latG,
            lonG: partial.lonG ?? lonG,
            steeringDeg: partial.steeringDeg ?? steeringDeg
        )
    }

    func replacing(gear newGear: Int) -> OverlayTelemetrySample {
        OverlayTelemetrySample(
            speedMps: speedMps,
            throttle: throttle,
            brake: brake,
            rpm: rpm,
            gear: newGear,
            latG: latG,
            lonG: lonG,
            steeringDeg: steeringDeg
        )
    }
}
