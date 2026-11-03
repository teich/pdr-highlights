import Foundation

public enum ProcessingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case full
    case highlights

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .full:
            return "Full Per File"
        case .highlights:
            return "Highlights Reel"
        }
    }

    public var segmentedTitle: String {
        switch self {
        case .full:
            return "Full"
        case .highlights:
            return "Highlights"
        }
    }

    public var detail: String {
        switch self {
        case .full:
            return "Export one full overlay video per selected file."
        case .highlights:
            return "Create one combined highlights reel from all selected files."
        }
    }

    public func defaultOutputName(for inputURL: URL) -> String {
        let stem = inputURL.deletingPathExtension().lastPathComponent
        switch self {
        case .full:
            return "\(stem).full.overlay.mp4"
        case .highlights:
            return "\(stem).highlights.mp4"
        }
    }
}

public enum HighlightFilterMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case onlyBest
    case maybeInteresting

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .onlyBest:
            return "Only Best Clips"
        case .maybeInteresting:
            return "Maybe Interesting"
        }
    }

    public var detail: String {
        switch self {
        case .onlyBest:
            return "Higher confidence scoring with stricter segment selection."
        case .maybeInteresting:
            return "Looser filtering to include more possible moments."
        }
    }
}

public enum HighlightTier: Sendable, Equatable {
    case best
    case maybeAdditional
}

public struct PlannedSegmentKey: Hashable, Sendable {
    public let startSecond: Int
    public let endSecond: Int

    public init(startSecond: Int, endSecond: Int) {
        self.startSecond = startSecond
        self.endSecond = endSecond
    }
}

/// A contiguous span of source seconds chosen for the highlights reel. `endSecond` is inclusive.
public struct PlannedSegment: Sendable, Equatable {
    public let startSecond: Int
    public let endSecond: Int
    public let durationSeconds: Int
    public let totalScore: Double
    public let averageScore: Double
    public let peakScore: Double
    public var tier: HighlightTier

    public init(
        startSecond: Int,
        endSecond: Int,
        durationSeconds: Int,
        totalScore: Double,
        averageScore: Double,
        peakScore: Double,
        tier: HighlightTier = .best
    ) {
        self.startSecond = startSecond
        self.endSecond = endSecond
        self.durationSeconds = durationSeconds
        self.totalScore = totalScore
        self.averageScore = averageScore
        self.peakScore = peakScore
        self.tier = tier
    }

    public var key: PlannedSegmentKey {
        PlannedSegmentKey(startSecond: startSecond, endSecond: endSecond)
    }
}

public struct OverlayTelemetrySample: Sendable, Equatable {
    public let speedMps: Double
    public let throttle: Double
    public let brake: Double
    public let rpm: Double
    public let gear: Int
    public let latG: Double
    public let lonG: Double
    public let steeringDeg: Double

    public init(
        speedMps: Double,
        throttle: Double,
        brake: Double,
        rpm: Double,
        gear: Int,
        latG: Double,
        lonG: Double,
        steeringDeg: Double
    ) {
        self.speedMps = speedMps
        self.throttle = throttle
        self.brake = brake
        self.rpm = rpm
        self.gear = gear
        self.latG = latG
        self.lonG = lonG
        self.steeringDeg = steeringDeg
    }
}

/// Whole-file summary numbers shown in the sidebar and plan summary.
public struct TelemetryStats: Sendable, Equatable {
    public let maxSpeedMPH: Double
    public let maxRPM: Double
    public let maxCombinedG: Double
    public let peakCombinedGSecond: Double?
    public let wotSeconds: Double

    public init(
        maxSpeedMPH: Double,
        maxRPM: Double,
        maxCombinedG: Double,
        peakCombinedGSecond: Double?,
        wotSeconds: Double
    ) {
        self.maxSpeedMPH = maxSpeedMPH
        self.maxRPM = maxRPM
        self.maxCombinedG = maxCombinedG
        self.peakCombinedGSecond = peakCombinedGSecond
        self.wotSeconds = wotSeconds
    }

    static func compute(from samplesByDecisecond: [Int: OverlayTelemetrySample]) -> TelemetryStats {
        var maxSpeedMps = 0.0
        var maxRPM = 0.0
        var peakCombinedGTick: Int?
        var maxCombinedG = 0.0
        var wotTicks = 0
        for (tick, sample) in samplesByDecisecond {
            maxSpeedMps = max(maxSpeedMps, sample.speedMps)
            maxRPM = max(maxRPM, sample.rpm)
            let g = hypot(sample.latG, sample.lonG)
            if g > maxCombinedG {
                maxCombinedG = g
                peakCombinedGTick = tick
            }
            if sample.throttle >= 0.98, sample.brake <= 0.05 {
                wotTicks += 1
            }
        }

        return TelemetryStats(
            maxSpeedMPH: max(0, maxSpeedMps * 2.2369362921),
            maxRPM: max(0, maxRPM),
            maxCombinedG: max(0, maxCombinedG),
            peakCombinedGSecond: peakCombinedGTick.map { Double($0) / 10.0 },
            wotSeconds: Double(wotTicks) / 10.0
        )
    }
}

/// Everything the app needs about one input file, produced by a single pass over its telemetry.
public struct FileAnalysis: Sendable {
    public let url: URL
    public let fileSizeBytes: UInt64
    public let durationSeconds: Double?
    public let stats: TelemetryStats
    public let overlaySamplesByDecisecond: [Int: OverlayTelemetrySample]
    public let bestSegments: [PlannedSegment]
    /// Best segments merged with the looser "maybe" picks, non-overlapping, tier-tagged.
    public let maybeInterestingSegments: [PlannedSegment]

    public init(
        url: URL,
        fileSizeBytes: UInt64,
        durationSeconds: Double?,
        stats: TelemetryStats,
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        bestSegments: [PlannedSegment],
        maybeInterestingSegments: [PlannedSegment]
    ) {
        self.url = url
        self.fileSizeBytes = fileSizeBytes
        self.durationSeconds = durationSeconds
        self.stats = stats
        self.overlaySamplesByDecisecond = overlaySamplesByDecisecond
        self.bestSegments = bestSegments
        self.maybeInterestingSegments = maybeInterestingSegments
    }

    public func highlights(for filterMode: HighlightFilterMode) -> [PlannedSegment] {
        switch filterMode {
        case .onlyBest:
            return bestSegments
        case .maybeInteresting:
            return maybeInterestingSegments
        }
    }
}
