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

    nonisolated func computeScores(buckets: [FeatureBucket]) -> [Double] {
        guard !buckets.isEmpty else { return [] }
        var scores = Array(repeating: 0.0, count: buckets.count)

        let gValues = buckets.map { hypot($0.latAbsMaxG, $0.lonAbsMaxG) }
        let tValues = buckets.map(\.throttleMax)
        let rpmValues = buckets.map(\.rpmMax)
        let rpmPeak = rpmValues.max() ?? 0

        let gBase = percentile(gValues, quantile: 0.65)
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
                2.8 * max(0.0, g - gBase) +
                1.4 * max(0.0, controlsDelta - 0.04) +
                1.2 * b.brakeMax +
                0.8 * max(0.0, b.throttleMax - tBase) +
                0.8 * max(0.0, b.rpmMax - rpmBase) / max(1.0, rpmBase)

            // Explicitly boost clean power pulls (high throttle, low brake, rising speed).
            if b.throttleMax >= 0.88 && b.brakeMax <= 0.08 {
                score += 0.9 * (b.throttleMax - 0.88)
                score += 1.6 * max(0.0, speedDelta - 0.35)
                score += 0.4 * max(0.0, b.rpmMax - rpmBase) / max(1.0, rpmBase)
            }

            if b.throttleMax < 0.15 && b.brakeMax < 0.05 && controlsDelta < 0.03 {
                score -= 0.35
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
        scores: [Double]
    ) -> [HighlightSegment] {
        guard !buckets.isEmpty, buckets.count == scores.count else { return [] }

        let p80 = percentile(scores, quantile: 0.80)
        let threshold = max(0.35, p80)
        let leadIn = 2
        let tail = 2
        let minDuration = 3
        let maxSegments = 8
        let budgetSeconds = 90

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
                start: max(0, run.start - leadIn),
                end: min(scores.count - 1, run.end + tail)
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
            guard duration >= minDuration else { return nil }

            let slice = scores[run.start...run.end]
            let scoreSum = slice.reduce(0, +)
            let avgScore = scoreSum / Double(duration)
            let peakScore = slice.max() ?? 0
            let startSecond = buckets[run.start].second
            let endSecond = buckets[run.end].second

            return HighlightSegment(
                startSecond: startSecond,
                endSecond: endSecond,
                durationSeconds: duration,
                totalScore: scoreSum,
                averageScore: avgScore,
                peakScore: peakScore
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
            if selected.count >= maxSegments { break }
            if usedBudget + segment.durationSeconds > budgetSeconds, !selected.isEmpty { continue }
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
        lines.append("seg start end dur sum avg peak")

        for (index, segment) in segments.enumerated() {
            lines.append(
                String(
                    format: "%3d %5d %5d %3d %7.3f %6.3f %6.3f",
                    index,
                    segment.startSecond,
                    segment.endSecond,
                    segment.durationSeconds,
                    segment.totalScore,
                    segment.averageScore,
                    segment.peakScore
                )
            )
        }

        let totalDuration = segments.reduce(0) { $0 + $1.durationSeconds }
        lines.append("")
        lines.append("summary segments=\(segments.count) total_duration=\(totalDuration)s")
        return lines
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
}
