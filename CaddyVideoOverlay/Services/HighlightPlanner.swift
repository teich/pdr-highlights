import Foundation

extension BasicTelemetryExtractionService {
    nonisolated func buildContiguousBuckets(buckets: [Int: FeatureBucket]) -> [TimestampedFeatureBucket] {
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

    nonisolated func computeScores(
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
                0.75 * max(0.0, b.throttleMax - tBase) +
                0.7 * max(0.0, b.rpmMax - rpmBase) / max(1.0, rpmBase)

            // Explicitly boost clean power pulls (high throttle, low brake, rising speed).
            if b.throttleMax >= 0.88 && b.brakeMax <= 0.08 {
                score += 0.9 * (b.throttleMax - 0.88)
                score += 1.35 * max(0.0, speedDelta - 0.35)
                score += 0.4 * max(0.0, b.rpmMax - rpmBase) / max(1.0, rpmBase)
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

    nonisolated func percentile(_ values: [Double], quantile: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let clamped = min(1.0, max(0.0, quantile))
        let index = Int(Double(sorted.count - 1) * clamped)
        return sorted[min(sorted.count - 1, max(0, index))]
    }

    nonisolated func selectHighlightSegments(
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

        var expandedRuns: [(start: Int, end: Int)] = seedRuns.map { run in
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
            guard avgScore >= tuning.minimumAverageSegmentScore else { return nil }

            let latSlice = buckets[run.start...run.end].map(\.bucket.latAbsMaxG)
            let latPeakG = latSlice.max() ?? 0
            let latAverageG = latSlice.reduce(0, +) / Double(max(1, latSlice.count))
            let latSustainSeconds = latSlice.reduce(into: 0) { count, g in
                if g >= tuning.latSustainThresholdG {
                    count += 1
                }
            }
            guard latSustainSeconds >= tuning.minimumLateralSustainSeconds else { return nil }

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
                latSustainSeconds: latSustainSeconds
            )
        }

        scoredSegments.sort {
            if $0.totalScore == $1.totalScore {
                return $0.startSecond < $1.startSecond
            }
            return $0.totalScore > $1.totalScore
        }

        var selected: [HighlightSegment] = []
        var usedBudget = 0
        for segment in scoredSegments {
            if selected.count >= tuning.maximumSegments { break }
            if usedBudget + segment.durationSeconds > tuning.budgetSeconds, !selected.isEmpty { continue }
            selected.append(segment)
            usedBudget += segment.durationSeconds
        }

        return selected.sorted { $0.startSecond < $1.startSecond }
    }

    nonisolated func renderHighlightSegmentPreview(segments: [HighlightSegment]) -> [String] {
        guard !segments.isEmpty else {
            return ["No highlight segments selected from current score threshold"]
        }

        var lines: [String] = []
        lines.append("seg start end dur sum avg peak latpk latav latsus")

        for (index, segment) in segments.enumerated() {
            lines.append(
                String(
                    format: "%3d %5d %5d %3d %7.3f %6.3f %6.3f %6.3f %6.3f %6d",
                    index,
                    segment.startSecond,
                    segment.endSecond,
                    segment.durationSeconds,
                    segment.totalScore,
                    segment.averageScore,
                    segment.peakScore,
                    segment.latPeakG,
                    segment.latAverageG,
                    segment.latSustainSeconds
                )
            )
        }

        let totalDuration = segments.reduce(0) { $0 + $1.durationSeconds }
        lines.append("")
        lines.append("summary segments=\(segments.count) total_duration=\(totalDuration)s")
        return lines
    }

    nonisolated func movingAverage(values: [Double], window: Int) -> [Double] {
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

    nonisolated func highlightTuning(for filterMode: HighlightFilterMode) -> HighlightTuning {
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
                minimumLateralSustainSeconds: 2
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
                minimumLateralSustainSeconds: 1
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
}
