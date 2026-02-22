import Foundation

extension BasicTelemetryExtractionService {
    nonisolated func decodeObservations(
        packetRecords: [PacketRecord],
        metadata: MetadataSummary,
        resolved: ResolvedChannels,
        maxPackets: Int
    ) -> [TelemetryObservation] {
        guard !packetRecords.isEmpty else { return [] }

        var wantedIDs = Set<UInt16>()
        for (_, channelID) in resolved.channelIDsByKey {
            wantedIDs.insert(channelID)
        }

        var observations: [TelemetryObservation] = []
        let fastest = max(UInt64(1), metadata.adcr.fastestIntervalTicks)

        for packet in packetRecords.prefix(maxPackets) {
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
                            TelemetryObservation(
                                timestampTicks: mappedSampleTimestamp,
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

    nonisolated func buildFeatureBuckets(from observations: [TelemetryObservation]) -> [Int: FeatureBucket] {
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

    nonisolated func buildOverlaySamplesByDecisecond(observations: [TelemetryObservation]) -> [Int: OverlayTelemetrySample] {
        guard !observations.isEmpty else { return [:] }

        var partialByDecisecond: [Int: PartialOverlaySample] = [:]
        partialByDecisecond.reserveCapacity(observations.count / 4)

        for obs in observations {
            let decisecond = Int(obs.timestampTicks / 1_000_000)
            var partial = partialByDecisecond[decisecond] ?? PartialOverlaySample()
            let tag = obs.channelTag
            let value = obs.calibratedValue

            if tag.hasSuffix("throttle.position") {
                partial.throttle = clamp(value, min: 0, max: 1)
            } else if tag.hasSuffix("brake.position") {
                partial.brake = clamp(value, min: 0, max: 1)
            } else if tag.hasSuffix("enginespeed") || tag.hasSuffix(".rpm") {
                partial.rpm = value * 60.0 / (2.0 * Double.pi)
            } else if tag == "com.cosworth.channel.gear" || tag.hasSuffix(".gear") {
                partial.gear = Int(value.rounded())
            } else if tag.hasSuffix("channel.speed") || tag.hasSuffix("location.speed") || tag.hasSuffix("gps.speed") {
                partial.speedMps = max(0, value)
            } else if tag.contains("accelerometer.vehicle.x") || tag.contains("lateralacceleration") {
                partial.latG = value / 9.80665
            } else if tag.contains("accelerometer.vehicle.y") || tag.contains("longitudinalacceleration") {
                partial.lonG = value / 9.80665
            } else if (tag.contains("steering") && tag.contains("angle")) || obs.channelID == 43 {
                partial.steeringDeg = normalizeSteeringDegrees(value)
            }

            partialByDecisecond[decisecond] = partial
        }

        guard let minTick = partialByDecisecond.keys.min(),
              let maxTick = partialByDecisecond.keys.max() else {
            return [:]
        }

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

    nonisolated func clamp(_ value: Double, min: Double, max: Double) -> Double {
        Swift.max(min, Swift.min(max, value))
    }

    nonisolated func normalizeSteeringDegrees(_ value: Double) -> Double {
        if abs(value) <= Double.pi * 1.5 {
            return value * 180.0 / Double.pi
        }
        return value
    }

    nonisolated func stabilizeNeutralGearBlips(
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

    nonisolated func isNeutralGear(_ gear: Int) -> Bool {
        gear <= 0 || gear == 13
    }

    nonisolated func applyCalibration(channel: ChannelInfo, raw: RawValue) -> Double {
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

    nonisolated func readRawPayloadValue(from data: Data, at cursor: inout Int, rawType: UInt8) -> RawValue? {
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

    nonisolated var aliases: [String] {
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

    nonisolated func resolveRequiredChannels() -> ResolvedChannels {
        var byKey: [RequiredChannelKey: UInt16] = [:]
        var lines: [String] = []

        for key in RequiredChannelKey.allCases {
            let resolved = channelsByID.values.first { channel in
                key.aliases.contains(channel.tag)
            }

            if let resolved {
                byKey[key] = resolved.channelID
                lines.append("\(key.rawValue): ch#\(resolved.channelID) \(resolved.tag)")
            } else if key == .steeringAngle, let fallback = channelsByID[43] {
                byKey[key] = fallback.channelID
                lines.append("\(key.rawValue): ch#\(fallback.channelID) \(fallback.tag) (fallback)")
            } else {
                lines.append("\(key.rawValue): missing")
            }
        }

        return ResolvedChannels(channelIDsByKey: byKey, summaryLines: lines)
    }
}

struct ResolvedChannels {
    let channelIDsByKey: [RequiredChannelKey: UInt16]
    let summaryLines: [String]
}

struct TelemetryObservation {
    let timestampTicks: UInt64
    let channelID: UInt16
    let channelTag: String
    let calibratedValue: Double
}

struct FeatureBucket {
    var speedMaxMps: Double = 0
    var throttleMax: Double = 0
    var brakeMax: Double = 0
    var rpmMax: Double = 0
    var latAbsMaxG: Double = 0
    var lonAbsMaxG: Double = 0
    var sampleCount: Int = 0

    nonisolated init() {}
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

    nonisolated init() {}
}

private extension OverlayTelemetrySample {
    nonisolated func applying(_ partial: PartialOverlaySample) -> OverlayTelemetrySample {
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

    nonisolated func replacing(gear newGear: Int) -> OverlayTelemetrySample {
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
