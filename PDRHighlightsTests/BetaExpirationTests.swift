import Foundation
import Testing
import PDRCore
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

    @Test("Expired beta blocks the export path and file analysis")
    func expiredBetaBlocksExportPath() async {
        let analyzer = StubAnalyzer()
        let exporter = StubExporter()
        let viewModel = AppViewModel(
            analyzer: analyzer,
            exportService: exporter,
            betaExpirationStatus: BetaExpirationStatus(isExpired: true, expirationDate: Date(), message: "expired")
        )

        viewModel.addDroppedURLs([URL(fileURLWithPath: "/tmp/input.mp4")])
        await viewModel.runExport(
            inputs: [URL(fileURLWithPath: "/tmp/input.mp4")],
            mode: .full,
            outputTarget: .singleFile(URL(fileURLWithPath: "/tmp/output.mp4"))
        )

        #expect(viewModel.files.isEmpty)
        #expect(await exporter.fullExportCount == 0)
        #expect(await analyzer.callCount == 0)
        #expect(viewModel.statusMessage == "expired")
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
