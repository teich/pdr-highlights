import Foundation

protocol TelemetrySessionProviding: Sendable {
    func extractTelemetry(
        from input: URL,
        filterMode: HighlightFilterMode
    ) async throws -> TelemetrySession

    func extractTelemetryForFilterWithTiering(
        from input: URL,
        filterMode: HighlightFilterMode
    ) async throws -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier])

    func mergeMaybeInterestingSession(
        maybeSession: TelemetrySession,
        bestSession: TelemetrySession
    ) -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier])

    func renderPreviewLines(for segments: [PlannedSegment]) -> [String]
}

struct TelemetrySessionProvider: TelemetrySessionProviding {
    private let telemetryExtractor: TelemetryExtractionService

    init(telemetryExtractor: TelemetryExtractionService) {
        self.telemetryExtractor = telemetryExtractor
    }

    func extractTelemetry(
        from input: URL,
        filterMode: HighlightFilterMode
    ) async throws -> TelemetrySession {
        let extractor = telemetryExtractor
        let extractionTask = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try await extractor.extract(from: input, filterMode: filterMode)
        }
        return try await withTaskCancellationHandler {
            try await extractionTask.value
        } onCancel: {
            extractionTask.cancel()
        }
    }

    func extractTelemetryForFilterWithTiering(
        from input: URL,
        filterMode: HighlightFilterMode
    ) async throws -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier]) {
        switch filterMode {
        case .onlyBest:
            let session = try await extractTelemetry(from: input, filterMode: .onlyBest)
            let tiers = Dictionary(uniqueKeysWithValues: session.highlightSegments.map { ($0.key, HighlightTier.best) })
            return (session: session, tierBySegmentKey: tiers)
        case .maybeInteresting:
            let pair = try await extractMaybeAndBest(from: input)
            return mergeMaybeInterestingSession(maybeSession: pair.maybe, bestSession: pair.best)
        }
    }

    func mergeMaybeInterestingSession(
        maybeSession: TelemetrySession,
        bestSession: TelemetrySession
    ) -> (session: TelemetrySession, tierBySegmentKey: [PlannedSegmentKey: HighlightTier]) {
        var mergedByKey: [PlannedSegmentKey: PlannedSegment] = [:]
        for segment in maybeSession.highlightSegments {
            mergedByKey[segment.key] = segment
        }
        for segment in bestSession.highlightSegments {
            mergedByKey[segment.key] = segment
        }

        let bestKeys = Set(bestSession.highlightSegments.map(\.key))
        let sortedSegments = mergedByKey.values.sorted {
            if $0.startSecond == $1.startSecond {
                return $0.endSecond < $1.endSecond
            }
            return $0.startSecond < $1.startSecond
        }
        let mergedSegments = makeNonOverlappingSegments(from: sortedSegments, bestKeys: bestKeys)

        let tiers = Dictionary(uniqueKeysWithValues: mergedSegments.map { segment in
            (segment.key, bestKeys.contains(segment.key) ? HighlightTier.best : HighlightTier.maybeAdditional)
        })

        let mergedSession = TelemetrySession(
            inputURL: maybeSession.inputURL,
            fileSizeBytes: maybeSession.fileSizeBytes,
            highlightSegmentLines: renderPreviewLines(for: mergedSegments),
            highlightSegments: mergedSegments,
            overlaySamplesByDecisecond: maybeSession.overlaySamplesByDecisecond
        )
        return (session: mergedSession, tierBySegmentKey: tiers)
    }

    func renderPreviewLines(for segments: [PlannedSegment]) -> [String] {
        if segments.isEmpty {
            return ["No highlight segments selected from current score threshold"]
        }

        var lines: [String] = []
        for (index, segment) in segments.enumerated() {
            lines.append(
                String(
                    format: "#%02d start=%4ds end=%4ds duration=%3ds total=%7.3f avg=%6.3f peak=%6.3f",
                    index + 1,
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
        lines.append("summary segments=\(segments.count) total_duration=\(totalDuration)s")
        return lines
    }

    private func extractMaybeAndBest(
        from input: URL
    ) async throws -> (maybe: TelemetrySession, best: TelemetrySession) {
        let extractor = telemetryExtractor
        let extractionTask = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try await extractor.extractMaybeAndBest(from: input)
        }
        return try await withTaskCancellationHandler {
            try await extractionTask.value
        } onCancel: {
            extractionTask.cancel()
        }
    }

    private func makeNonOverlappingSegments(
        from sortedSegments: [PlannedSegment],
        bestKeys: Set<PlannedSegmentKey>
    ) -> [PlannedSegment] {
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

        return selected
    }

    private func isSegment(
        _ candidate: PlannedSegment,
        preferredOver existing: PlannedSegment,
        bestKeys: Set<PlannedSegmentKey>
    ) -> Bool {
        let candidateIsBest = bestKeys.contains(candidate.key)
        let existingIsBest = bestKeys.contains(existing.key)
        if candidateIsBest != existingIsBest {
            return candidateIsBest && !existingIsBest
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
