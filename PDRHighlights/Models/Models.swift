import Foundation

struct DroppedFileItem: Identifiable {
    let url: URL
    var quickScanStatus: QuickScanStatus

    static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .positional
        formatter.zeroFormattingBehavior = [.pad]
        return formatter
    }()

    init(url: URL, quickScanStatus: QuickScanStatus = .pending) {
        self.url = url
        self.quickScanStatus = quickScanStatus
    }

    var id: String { pathKey }
    var pathKey: String { url.standardizedFileURL.path }
    var fileName: String { url.lastPathComponent }
    var durationLabel: String {
        guard let seconds = quickStats?.durationSeconds else { return "Duration pending" }
        let formatted = Self.durationFormatter.string(from: seconds) ?? "\(Int(seconds))s"
        return "\(formatted) total"
    }
    var maxSpeedMPHValue: Double { quickStats?.maxSpeedMPH ?? -1 }
    var maxRPMValue: Double { quickStats?.maxRPM ?? -1 }
    var maxCombinedGValue: Double { quickStats?.maxCombinedG ?? -1 }
    var wotSecondsValue: Double { quickStats?.wotSeconds ?? -1 }
    var quickStats: QuickTelemetryStats? {
        if case let .done(stats) = quickScanStatus {
            return stats
        }
        return nil
    }
    var isFailed: Bool {
        if case .failed = quickScanStatus { return true }
        return false
    }
    var failureReasonUserFacing: String {
        guard case let .failed(message) = quickScanStatus else { return "" }
        let lower = message.lowercased()
        if lower.contains("adrv") || lower.contains("telemetry") || lower.contains("adco") {
            return "No PDR Data"
        }
        if lower.contains("moov") {
            return "Not a Valid MP4"
        }
        if lower.contains("empty") {
            return "Empty File"
        }
        return "Unsupported File"
    }
    var quickScanLabel: String {
        switch quickScanStatus {
        case .pending: return "Queued"
        case .scanning: return "Scanning"
        case .done: return "Ready"
        case .failed: return "Failed"
        }
    }
    var quickStatsSummary: String {
        guard let stats = quickStats else {
            if isFailed {
                return failureReasonUserFacing
            }
            return "Stats pending"
        }
        return String(
            format: "%.0f mph  |  %.0f rpm  |  WOT %.1fs  |  G %.2f",
            stats.maxSpeedMPH,
            stats.maxRPM,
            stats.wotSeconds,
            stats.maxCombinedG
        )
    }
}

enum QuickScanStatus {
    case pending
    case scanning
    case done(QuickTelemetryStats)
    case failed(String)
}

struct ProcessingCompletionSummary {
    let title: String
    let message: String
    let outputURLs: [URL]
}
