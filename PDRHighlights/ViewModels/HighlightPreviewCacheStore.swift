import AppKit
import Foundation

enum HighlightPreviewCacheStore {
    static func isSegmentIncluded(
        pathKey: String,
        segmentKey: PlannedSegmentKey,
        excludedByPath: [String: Set<PlannedSegmentKey>]
    ) -> Bool {
        !excludedByPath[pathKey, default: []].contains(segmentKey)
    }

    static func highlightTier(
        pathKey: String,
        segmentKey: PlannedSegmentKey,
        tierByPath: [String: [PlannedSegmentKey: HighlightTier]]
    ) -> HighlightTier {
        tierByPath[pathKey]?[segmentKey] ?? .best
    }

    static func toggleSegmentIncluded(
        pathKey: String,
        segmentKey: PlannedSegmentKey,
        excludedByPath: inout [String: Set<PlannedSegmentKey>]
    ) {
        var excluded = excludedByPath[pathKey, default: []]
        if excluded.contains(segmentKey) {
            excluded.remove(segmentKey)
        } else {
            excluded.insert(segmentKey)
        }
        excludedByPath[pathKey] = excluded
    }

    static func includedSegments(
        pathKey: String,
        from segments: [PlannedSegment],
        excludedByPath: [String: Set<PlannedSegmentKey>]
    ) -> [PlannedSegment] {
        let excluded = excludedByPath[pathKey, default: []]
        guard !excluded.isEmpty else { return segments }
        return segments.filter { !excluded.contains($0.key) }
    }

    static func pruneExcludedHighlights(
        for pathKey: String,
        segments: [PlannedSegment],
        excludedByPath: inout [String: Set<PlannedSegmentKey>]
    ) {
        let validKeys = Set(segments.map(\.key))
        guard !validKeys.isEmpty else {
            excludedByPath[pathKey] = nil
            return
        }

        let filtered = excludedByPath[pathKey, default: []].intersection(validKeys)
        excludedByPath[pathKey] = filtered.isEmpty ? nil : filtered
    }

    static func removePath(
        _ pathKey: String,
        previewSegmentsByPath: inout [String: [PlannedSegment]],
        tierByPath: inout [String: [PlannedSegmentKey: HighlightTier]],
        excludedByPath: inout [String: Set<PlannedSegmentKey>],
        thumbnailByPath: inout [String: NSImage]
    ) {
        previewSegmentsByPath[pathKey] = nil
        tierByPath[pathKey] = nil
        excludedByPath[pathKey] = nil
        thumbnailByPath[pathKey] = nil
    }

    static func clearAll(
        previewSegmentsByPath: inout [String: [PlannedSegment]],
        tierByPath: inout [String: [PlannedSegmentKey: HighlightTier]],
        excludedByPath: inout [String: Set<PlannedSegmentKey>],
        thumbnailByPath: inout [String: NSImage]
    ) {
        previewSegmentsByPath.removeAll()
        tierByPath.removeAll()
        excludedByPath.removeAll()
        thumbnailByPath.removeAll()
    }

    static func clearHighlightsOnly(
        previewSegmentsByPath: inout [String: [PlannedSegment]],
        tierByPath: inout [String: [PlannedSegmentKey: HighlightTier]],
        excludedByPath: inout [String: Set<PlannedSegmentKey>]
    ) {
        previewSegmentsByPath.removeAll()
        tierByPath.removeAll()
        excludedByPath.removeAll()
    }

    static func retainOnly(
        validPathKeys: Set<String>,
        previewSegmentsByPath: inout [String: [PlannedSegment]],
        tierByPath: inout [String: [PlannedSegmentKey: HighlightTier]],
        excludedByPath: inout [String: Set<PlannedSegmentKey>],
        thumbnailByPath: inout [String: NSImage]
    ) {
        previewSegmentsByPath = previewSegmentsByPath.filter { validPathKeys.contains($0.key) }
        tierByPath = tierByPath.filter { validPathKeys.contains($0.key) }
        excludedByPath = excludedByPath.filter { validPathKeys.contains($0.key) }
        thumbnailByPath = thumbnailByPath.filter { validPathKeys.contains($0.key) }
    }
}
