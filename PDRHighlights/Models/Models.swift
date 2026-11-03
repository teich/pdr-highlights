import AppKit
import Foundation
import PDRCore

enum FileStatus {
    case queued
    case analyzing
    case ready(FileAnalysis)
    case failed(TelemetryAnalysisError)
}

/// Everything the app tracks about one dropped file.
struct FileItem: Identifiable {
    let id: String
    let url: URL
    var status: FileStatus = .queued
    var isIncluded = true
    var excludedSegmentKeys: Set<PlannedSegmentKey> = []
    var thumbnail: NSImage?

    init(url: URL, status: FileStatus = .queued, isIncluded: Bool = true) {
        self.id = Self.id(for: url)
        self.url = url
        self.status = status
        self.isIncluded = isIncluded
    }

    static func id(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()

    var fileName: String { url.lastPathComponent }

    var analysis: FileAnalysis? {
        if case let .ready(analysis) = status { return analysis }
        return nil
    }

    var isFailed: Bool {
        if case .failed = status { return true }
        return false
    }

    var isPending: Bool {
        switch status {
        case .queued, .analyzing: return true
        case .ready, .failed: return false
        }
    }

    var failureReason: String? {
        if case let .failed(error) = status { return error.userFacingReason }
        return nil
    }

    func highlights(for filterMode: HighlightFilterMode) -> [PlannedSegment] {
        analysis?.highlights(for: filterMode) ?? []
    }

    func includedHighlights(from segments: [PlannedSegment]) -> [PlannedSegment] {
        guard !excludedSegmentKeys.isEmpty else { return segments }
        return segments.filter { !excludedSegmentKeys.contains($0.key) }
    }

    var durationLabel: String {
        guard let seconds = analysis?.durationSeconds else { return "Duration pending" }
        let formatted = Self.durationFormatter.string(from: seconds) ?? "\(Int(seconds))s"
        return "\(formatted) total"
    }

    var statsSummary: String {
        if let failureReason { return failureReason }
        guard let stats = analysis?.stats else { return "Stats pending" }
        return String(
            format: "%.0f mph  |  %.0f rpm  |  WOT %.1fs  |  G %.2f",
            stats.maxSpeedMPH,
            stats.maxRPM,
            stats.wotSeconds,
            stats.maxCombinedG
        )
    }
}

struct ProcessingCompletionSummary {
    let title: String
    let message: String
    let outputURLs: [URL]
}
