import Foundation

enum HighlightPlanner {
    static func buildContiguousBuckets(buckets: [Int: FeatureBucket]) -> [TimestampedFeatureBucket] {
        guard !buckets.isEmpty else { return [] }
        let sorted = buckets.keys.sorted()
        guard let start = sorted.first, let end = sorted.last else { return [] }

        var output: [TimestampedFeatureBucket] = []
        output.reserveCapacity(max(0, end - start + 1))

        for second in start...end {
            output.append(
                TimestampedFeatureBucket(
                    second: second,
                    bucket: buckets[second] ?? FeatureBucket()
                )
            )
        }

        return output
    }

    static func computeScores(
        buckets: [FeatureBucket],
        filterMode: HighlightFilterMode
    ) -> [Double] {
        guard !buckets.isEmpty else { return [] }
        let tuning = highlightTuning(for: filterMode)
        var scores = Array(repeating: 0.0, count: buckets.count)

        let latValues = buckets.map(\.latAbsMaxG)
        let lonValues = buckets.map(\.lonAbsMaxG)
        let gValues = buckets.map { hypot($0.latAbsMaxG, $0.lonAbsMaxG) }
        let tValues = buckets.map(\.throttleMax)
        let rpmValues = buckets.map(\.rpmMax)
        let rpmPeak = rpmValues.max() ?? 0

        let rollingLat = movingAverage(values: latValues, window: tuning.latRollingWindowSeconds)

        var latRunLengths = Array(repeating: 0, count: buckets.count)
        var activeRun = 0
        for index in buckets.indices {
            if latValues[index] >= tuning.latSustainThresholdG {
                activeRun += 1
            } else {
                activeRun = 0
            }
            latRunLengths[index] = activeRun
        }

        let gBase = percentile(gValues, quantile: tuning.gBaselineQuantile)
        let latBase = percentile(latValues, quantile: tuning.latBaselineQuantile)
        let lonBase = percentile(lonValues, quantile: tuning.lonBaselineQuantile)
        let tBase = percentile(tValues, quantile: 0.50)
        let rpmBase = percentile(rpmValues, quantile: 0.65)

        var prevThrottle = 0.0
        var prevBrake = 0.0
        var prevSpeed = buckets.first?.speedMaxMps ?? 0.0

        var wotFlags = Array(repeating: false, count: buckets.count)
        var hardPullFlags = Array(repeating: false, count: buckets.count)
        var wotRunLengths = Array(repeating: 0, count: buckets.count)
        var hardPullRunLengths = Array(repeating: 0, count: buckets.count)
        var wotRun = 0
        var hardPullRun = 0
        for index in buckets.indices {
            let b = buckets[index]
            let speedDelta = max(0.0, b.speedMaxMps - prevSpeed)
            let isWOT = b.throttleMax >= tuning.wotThrottleThreshold && b.brakeMax <= tuning.wotBrakeThreshold
            let isHardPull =
                b.throttleMax >= tuning.hardPullThrottleThreshold &&
                b.brakeMax <= tuning.hardPullBrakeThreshold &&
                speedDelta >= tuning.hardPullSpeedDeltaMps
            wotFlags[index] = isWOT
            hardPullFlags[index] = isHardPull
            wotRun = isWOT ? (wotRun + 1) : 0
            hardPullRun = isHardPull ? (hardPullRun + 1) : 0
            wotRunLengths[index] = wotRun
            hardPullRunLengths[index] = hardPullRun
            prevSpeed = b.speedMaxMps
        }
        prevSpeed = buckets.first?.speedMaxMps ?? 0.0

        for index in buckets.indices {
            let b = buckets[index]
            let g = gValues[index]
            let controlsDelta = abs(b.throttleMax - prevThrottle) + abs(b.brakeMax - prevBrake)
            let speedDelta = max(0.0, b.speedMaxMps - prevSpeed)
            prevThrottle = b.throttleMax
            prevBrake = b.brakeMax
            prevSpeed = b.speedMaxMps

            var score =
                1.9 * max(0.0, g - gBase) +
                1.2 * max(0.0, b.latAbsMaxG - latBase) +
                0.4 * max(0.0, b.lonAbsMaxG - lonBase) +
                2.1 * max(0.0, rollingLat[index] - latBase) +
                0.32 * max(0.0, Double(latRunLengths[index] - 1)) +
                0.95 * max(0.0, controlsDelta - 0.04) +
                1.1 * b.brakeMax +
                1.35 * max(0.0, b.throttleMax - tBase) +
                0.7 * max(0.0, b.rpmMax - rpmBase) / max(1.0, rpmBase)

            // Explicitly boost clean power pulls (high throttle, low brake, rising speed).
            if b.throttleMax >= 0.88 && b.brakeMax <= 0.08 {
                score += 0.9 * (b.throttleMax - 0.88)
                score += 1.35 * max(0.0, speedDelta - 0.35)
                score += 0.4 * max(0.0, b.rpmMax - rpmBase) / max(1.0, rpmBase)
            }

            if wotFlags[index] {
                score += 0.9
                score += 0.4 * max(0.0, Double(wotRunLengths[index] - 1))
            }

            if hardPullFlags[index] {
                score += 0.75
                score += 0.35 * max(0.0, Double(hardPullRunLengths[index] - 1))
            }

            if b.throttleMax < 0.15 && b.brakeMax < 0.05 && controlsDelta < 0.03 {
                score -= tuning.lowActivityPenalty
            }

            if rpmBase < 1.0 && rpmPeak > 1.0 {
                score += 0.2 * (b.rpmMax / rpmPeak)
            }

            scores[index] = score
        }

        return scores
    }

    static func percentile(_ values: [Double], quantile: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let clamped = min(1.0, max(0.0, quantile))
        let index = Int(Double(sorted.count - 1) * clamped)
        return sorted[min(sorted.count - 1, max(0, index))]
    }

    static func selectHighlightSegments(
        buckets: [TimestampedFeatureBucket],
        scores: [Double],
        filterMode: HighlightFilterMode
    ) -> [HighlightSegment] {
        guard !buckets.isEmpty, buckets.count == scores.count else { return [] }
        let tuning = highlightTuning(for: filterMode)

        let thresholdByPercentile = percentile(scores, quantile: tuning.scoreThresholdQuantile)
        let threshold = max(tuning.minimumScoreThreshold, thresholdByPercentile)

        var seedRuns: [(start: Int, end: Int)] = []
        var runStart: Int?

        for index in scores.indices {
            if scores[index] >= threshold {
                if runStart == nil { runStart = index }
            } else if let start = runStart {
                seedRuns.append((start: start, end: index - 1))
                runStart = nil
            }
        }
        if let start = runStart {
            seedRuns.append((start: start, end: scores.count - 1))
        }

        let forcedRuns = detectForcedHighlightRuns(buckets: buckets, tuning: tuning)
        let allRuns = seedRuns + forcedRuns

        var expandedRuns: [(start: Int, end: Int)] = allRuns.map { run in
            (
                start: max(0, run.start - tuning.leadInSeconds),
                end: min(scores.count - 1, run.end + tuning.tailSeconds)
            )
        }

        expandedRuns.sort { $0.start < $1.start }
        var mergedRuns: [(start: Int, end: Int)] = []
        for run in expandedRuns {
            if let last = mergedRuns.last, run.start <= last.end + 1 {
                mergedRuns[mergedRuns.count - 1] = (start: last.start, end: max(last.end, run.end))
            } else {
                mergedRuns.append(run)
            }
        }

        var scoredSegments: [HighlightSegment] = mergedRuns.compactMap { run in
            let duration = run.end - run.start + 1
            guard duration >= tuning.minimumDurationSeconds else { return nil }

            let slice = scores[run.start...run.end]
            let scoreSum = slice.reduce(0, +)
            let avgScore = scoreSum / Double(duration)
            let peakScore = slice.max() ?? 0
            let isForced = overlapsAny(run: run, forcedRuns: forcedRuns)
            if !isForced, avgScore < tuning.minimumAverageSegmentScore {
                return nil
            }

            let latSlice = buckets[run.start...run.end].map(\.bucket.latAbsMaxG)
            let latPeakG = latSlice.max() ?? 0
            let latAverageG = latSlice.reduce(0, +) / Double(max(1, latSlice.count))
            let latSustainSeconds = latSlice.reduce(into: 0) { count, g in
                if g >= tuning.latSustainThresholdG {
                    count += 1
                }
            }
            if !isForced, latSustainSeconds < tuning.minimumLateralSustainSeconds {
                return nil
            }

            let startSecond = buckets[run.start].second
            let endSecond = buckets[run.end].second

            return HighlightSegment(
                startSecond: startSecond,
                endSecond: endSecond,
                durationSeconds: duration,
                totalScore: scoreSum,
                averageScore: avgScore,
                peakScore: peakScore,
                latPeakG: latPeakG,
                latAverageG: latAverageG,
                latSustainSeconds: latSustainSeconds,
                isForced: isForced
            )
        }

        scoredSegments.sort {
            if $0.isForced != $1.isForced {
                return $0.isForced && !$1.isForced
            }
            if $0.totalScore == $1.totalScore {
                return $0.startSecond < $1.startSecond
            }
            return $0.totalScore > $1.totalScore
        }

        var selected: [HighlightSegment] = []
        var usedBudget = 0
        for segment in scoredSegments {
            if !segment.isForced {
                if selected.count >= tuning.maximumSegments { break }
                if usedBudget + segment.durationSeconds > tuning.budgetSeconds, !selected.isEmpty { continue }
            }
            selected.append(segment)
            usedBudget += segment.durationSeconds
        }

        return selected.sorted { $0.startSecond < $1.startSecond }
    }

    static func movingAverage(values: [Double], window: Int) -> [Double] {
        guard !values.isEmpty else { return [] }
        guard window > 1 else { return values }

        var output = Array(repeating: 0.0, count: values.count)
        var runningSum = 0.0
        for index in values.indices {
            runningSum += values[index]
            if index >= window {
                runningSum -= values[index - window]
            }
            let divisor = Double(min(window, index + 1))
            output[index] = runningSum / divisor
        }
        return output
    }

    static func detectForcedHighlightRuns(
        buckets: [TimestampedFeatureBucket],
        tuning: HighlightTuning
    ) -> [(start: Int, end: Int)] {
        guard !buckets.isEmpty else { return [] }

        let wotRuns = detectRuns(
            buckets: buckets,
            minimumRunLengthSeconds: tuning.minimumForcedWOTRunSeconds
        ) { bucket, _ in
            bucket.throttleMax >= tuning.wotThrottleThreshold &&
            bucket.brakeMax <= tuning.wotBrakeThreshold
        }

        let hardPullRuns = detectRuns(
            buckets: buckets,
            minimumRunLengthSeconds: tuning.minimumHardPullRunSeconds
        ) { bucket, speedDelta in
            bucket.throttleMax >= tuning.hardPullThrottleThreshold &&
            bucket.brakeMax <= tuning.hardPullBrakeThreshold &&
            speedDelta >= tuning.hardPullSpeedDeltaMps
        }

        return wotRuns + hardPullRuns
    }

    static func detectRuns(
        buckets: [TimestampedFeatureBucket],
        minimumRunLengthSeconds: Int,
        predicate: (FeatureBucket, Double) -> Bool
    ) -> [(start: Int, end: Int)] {
        guard !buckets.isEmpty else { return [] }
        var runs: [(start: Int, end: Int)] = []
        var runStart: Int?
        var previousSpeed = buckets[0].bucket.speedMaxMps

        for index in buckets.indices {
            let bucket = buckets[index].bucket
            let speedDelta = max(0.0, bucket.speedMaxMps - previousSpeed)
            let isActive = predicate(bucket, speedDelta)
            if isActive {
                if runStart == nil { runStart = index }
            } else if let start = runStart {
                if index - start >= minimumRunLengthSeconds {
                    runs.append((start: start, end: index - 1))
                }
                runStart = nil
            }
            previousSpeed = bucket.speedMaxMps
        }

        if let start = runStart, buckets.count - start >= minimumRunLengthSeconds {
            runs.append((start: start, end: buckets.count - 1))
        }

        return runs
    }

    static func overlapsAny(run: (start: Int, end: Int), forcedRuns: [(start: Int, end: Int)]) -> Bool {
        for forced in forcedRuns {
            if run.start <= forced.end && forced.start <= run.end {
                return true
            }
        }
        return false
    }

    static func highlightTuning(for filterMode: HighlightFilterMode) -> HighlightTuning {
        switch filterMode {
        case .onlyBest:
            return HighlightTuning(
                gBaselineQuantile: 0.70,
                latBaselineQuantile: 0.68,
                lonBaselineQuantile: 0.68,
                latRollingWindowSeconds: 4,
                latSustainThresholdG: 0.36,
                lowActivityPenalty: 0.45,
                scoreThresholdQuantile: 0.88,
                minimumScoreThreshold: 0.60,
                leadInSeconds: 2,
                tailSeconds: 2,
                minimumDurationSeconds: 4,
                maximumSegments: 6,
                budgetSeconds: 75,
                minimumAverageSegmentScore: 1.15,
                minimumLateralSustainSeconds: 2,
                wotThrottleThreshold: 0.98,
                wotBrakeThreshold: 0.05,
                minimumForcedWOTRunSeconds: 2,
                hardPullThrottleThreshold: 0.86,
                hardPullBrakeThreshold: 0.10,
                hardPullSpeedDeltaMps: 0.70,
                minimumHardPullRunSeconds: 2
            )
        case .maybeInteresting:
            return HighlightTuning(
                gBaselineQuantile: 0.65,
                latBaselineQuantile: 0.62,
                lonBaselineQuantile: 0.62,
                latRollingWindowSeconds: 3,
                latSustainThresholdG: 0.30,
                lowActivityPenalty: 0.30,
                scoreThresholdQuantile: 0.78,
                minimumScoreThreshold: 0.35,
                leadInSeconds: 2,
                tailSeconds: 2,
                minimumDurationSeconds: 3,
                maximumSegments: 10,
                budgetSeconds: 110,
                minimumAverageSegmentScore: 0.60,
                minimumLateralSustainSeconds: 1,
                wotThrottleThreshold: 0.96,
                wotBrakeThreshold: 0.08,
                minimumForcedWOTRunSeconds: 2,
                hardPullThrottleThreshold: 0.80,
                hardPullBrakeThreshold: 0.12,
                hardPullSpeedDeltaMps: 0.55,
                minimumHardPullRunSeconds: 2
            )
        }
    }
}

struct TimestampedFeatureBucket {
    let second: Int
    let bucket: FeatureBucket
}

struct HighlightSegment {
    let startSecond: Int
    let endSecond: Int
    let durationSeconds: Int
    let totalScore: Double
    let averageScore: Double
    let peakScore: Double
    let latPeakG: Double
    let latAverageG: Double
    let latSustainSeconds: Int
    let isForced: Bool
}

struct HighlightTuning {
    let gBaselineQuantile: Double
    let latBaselineQuantile: Double
    let lonBaselineQuantile: Double
    let latRollingWindowSeconds: Int
    let latSustainThresholdG: Double
    let lowActivityPenalty: Double
    let scoreThresholdQuantile: Double
    let minimumScoreThreshold: Double
    let leadInSeconds: Int
    let tailSeconds: Int
    let minimumDurationSeconds: Int
    let maximumSegments: Int
    let budgetSeconds: Int
    let minimumAverageSegmentScore: Double
    let minimumLateralSustainSeconds: Int
    let wotThrottleThreshold: Double
    let wotBrakeThreshold: Double
    let minimumForcedWOTRunSeconds: Int
    let hardPullThrottleThreshold: Double
    let hardPullBrakeThreshold: Double
    let hardPullSpeedDeltaMps: Double
    let minimumHardPullRunSeconds: Int
}

extension HighlightPlanner {
    static func planSegments(
        buckets: [TimestampedFeatureBucket],
        filterMode: HighlightFilterMode
    ) -> [PlannedSegment] {
        let scores = computeScores(buckets: buckets.map(\.bucket), filterMode: filterMode)
        return selectHighlightSegments(buckets: buckets, scores: scores, filterMode: filterMode).map {
            PlannedSegment(
                startSecond: $0.startSecond,
                endSecond: $0.endSecond,
                durationSeconds: $0.durationSeconds,
                totalScore: $0.totalScore,
                averageScore: $0.averageScore,
                peakScore: $0.peakScore
            )
        }
    }

    /// Merges looser "maybe" picks into the best picks. Overlaps are resolved in favor of best
    /// segments so the result never repeats footage; non-best survivors are tagged `.maybeAdditional`.
    static func mergeMaybeInteresting(
        maybe maybeSegments: [PlannedSegment],
        best bestSegments: [PlannedSegment]
    ) -> [PlannedSegment] {
        var mergedByKey: [PlannedSegmentKey: PlannedSegment] = [:]
        for segment in maybeSegments {
            mergedByKey[segment.key] = segment
        }
        for segment in bestSegments {
            mergedByKey[segment.key] = segment
        }

        let bestKeys = Set(bestSegments.map(\.key))
        let sortedSegments = mergedByKey.values.sorted {
            if $0.startSecond == $1.startSecond {
                return $0.endSecond < $1.endSecond
            }
            return $0.startSecond < $1.startSecond
        }

        var selected: [PlannedSegment] = []
        for segment in sortedSegments {
            guard let last = selected.last else {
                selected.append(segment)
                continue
            }

            if segment.startSecond <= last.endSecond {
                if isSegment(segment, preferredOver: last, bestKeys: bestKeys) {
                    selected[selected.count - 1] = segment
                }
            } else {
                selected.append(segment)
            }
        }

        return selected.map { segment in
            var tiered = segment
            tiered.tier = bestKeys.contains(segment.key) ? .best : .maybeAdditional
            return tiered
        }
    }

    private static func isSegment(
        _ candidate: PlannedSegment,
        preferredOver existing: PlannedSegment,
        bestKeys: Set<PlannedSegmentKey>
    ) -> Bool {
        let candidateIsBest = bestKeys.contains(candidate.key)
        let existingIsBest = bestKeys.contains(existing.key)
        if candidateIsBest != existingIsBest {
            return candidateIsBest
        }
        if candidate.totalScore != existing.totalScore {
            return candidate.totalScore > existing.totalScore
        }
        if candidate.durationSeconds != existing.durationSeconds {
            return candidate.durationSeconds > existing.durationSeconds
        }
        if candidate.peakScore != existing.peakScore {
            return candidate.peakScore > existing.peakScore
        }
        if candidate.startSecond != existing.startSecond {
            return candidate.startSecond < existing.startSecond
        }
        return candidate.endSecond < existing.endSecond
    }
}
