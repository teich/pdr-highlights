import Foundation
import Testing
@testable import PDRHighlights

@MainActor
@Suite("Beta Expiration")
struct BetaExpirationTests {
    @Test("Expiration date is build date plus validity days")
    func expirationDateFromBuildDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let expirationDate = BetaExpirationPolicy.expirationDate(
            from: "2026-02-27",
            validityDays: 90,
            calendar: calendar
        )

        let expected = date(
            year: 2026,
            month: 5,
            day: 28,
            hour: 0,
            minute: 0,
            second: 0,
            calendar: calendar
        )
        #expect(expirationDate == expected)
    }

    @Test("Expired beta blocks full export path")
    func expiredBetaBlocksFullExportPath() async {
        let telemetrySpy = BetaTestTelemetryExtractor()
        let exportSpy = BetaTestExportService()
        let expiredStatus = BetaExpirationStatus(
            isExpired: true,
            expirationDate: Date(),
            message: "expired"
        )

        let viewModel = AppViewModel(
            telemetryExtractor: telemetrySpy,
            exportService: exportSpy,
            betaExpirationStatus: expiredStatus
        )

        await viewModel.runFullExports(
            inputs: [URL(fileURLWithPath: "/tmp/input.mp4")],
            outputTarget: .singleFile(URL(fileURLWithPath: "/tmp/output.mp4"))
        )

        #expect(exportSpy.exportFullVideoWithOverlayCallCount == 0)
        #expect(telemetrySpy.extractCallCount == 0)
    }

    private func date(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int,
        calendar: Calendar
    ) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        components.timeZone = calendar.timeZone
        return calendar.date(from: components)
    }
}

private final class BetaTestTelemetryExtractor: @unchecked Sendable, TelemetryExtractionService {
    var extractCallCount = 0

    func extract(from inputURL: URL, filterMode: HighlightFilterMode) async throws -> TelemetrySession {
        extractCallCount += 1
        return TelemetrySession(
            inputURL: inputURL,
            fileSizeBytes: 1,
            highlightSegmentLines: [],
            highlightSegments: [],
            overlaySamplesByDecisecond: [:]
        )
    }

    func quickScan(from inputURL: URL) async throws -> QuickTelemetryStats {
        QuickTelemetryStats(
            maxSpeedMPH: 0,
            maxRPM: 0,
            maxCombinedG: 0,
            peakCombinedGSecond: nil,
            wotSeconds: 0,
            durationSeconds: 0,
            fileSizeBytes: 1
        )
    }
}

private final class BetaTestExportService: @unchecked Sendable, ExportServicing {
    var exportFullVideoWithOverlayCallCount = 0

    func exportFullVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        onProgress(1)
    }

    func exportFullVideoWithOverlay(
        inputURL: URL,
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        exportFullVideoWithOverlayCallCount += 1
        onProgress(1)
    }

    func exportHighlightsReel(
        inputs: [HighlightsReelInput],
        overlayOptions: HighlightsOverlayOptions,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        onProgress(1)
    }

    func buildOutputURL(
        for input: URL,
        mode: ProcessingMode,
        outputTarget: OutputTarget,
        isSingleInput: Bool,
        usedOutputPaths: inout Set<String>
    ) throws -> URL {
        switch outputTarget {
        case let .singleFile(url):
            return url
        case let .folder(folder):
            return folder.appendingPathComponent("out.mp4")
        }
    }

    func buildHighlightsReelOutputURL(from outputTarget: OutputTarget) throws -> URL {
        switch outputTarget {
        case let .singleFile(url):
            return url
        case let .folder(folder):
            return folder.appendingPathComponent("highlights.mp4")
        }
    }

    func defaultHighlightsReelOutputName(for inputs: [URL]) -> String {
        "highlights.reel.mp4"
    }
}
