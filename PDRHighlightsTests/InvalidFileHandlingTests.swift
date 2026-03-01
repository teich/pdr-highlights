import Foundation
import Testing
@testable import PDRHighlights

@Suite("DroppedFileItem Failure Mapping")
struct DroppedFileItemFailureMappingTests {
    @Test("Maps telemetry parser failures to user-facing No PDR Data reason")
    func mapsTelemetryFailureReason() {
        let item = DroppedFileItem(
            url: URL(fileURLWithPath: "/tmp/lap.mp4"),
            quickScanStatus: .failed("No telemetry track (adrv/adco)")
        )

        #expect(item.isFailed)
        #expect(item.failureReasonUserFacing == "No PDR Data")
        #expect(item.quickStatsSummary == "No PDR Data")
    }

    @Test("Maps moov parse failures to user-facing Not a Valid MP4 reason")
    func mapsMoovFailureReason() {
        let item = DroppedFileItem(
            url: URL(fileURLWithPath: "/tmp/lap.mp4"),
            quickScanStatus: .failed("Missing required moov child box")
        )

        #expect(item.failureReasonUserFacing == "Not a Valid MP4")
        #expect(item.quickStatsSummary == "Not a Valid MP4")
    }

    @Test("Maps unknown failures to user-facing Unsupported File reason")
    func mapsUnknownFailureReason() {
        let item = DroppedFileItem(
            url: URL(fileURLWithPath: "/tmp/lap.mp4"),
            quickScanStatus: .failed("Some unrecognized parse failure")
        )

        #expect(item.failureReasonUserFacing == "Unsupported File")
    }
}

@MainActor
@Suite("AppViewModel Invalid File Handling")
struct AppViewModelInvalidFileHandlingTests {
    @Test("selectedInputURLs excludes files with failed quick scans")
    func selectedInputURLsExcludesFailedFiles() {
        let viewModel = AppViewModel()
        let ok = makeDoneItem(name: "ok.mp4")
        let failed = makeFailedItem(name: "bad.mp4", message: "No telemetry track")
        viewModel.droppedFiles = [ok, failed]
        viewModel.selectedFilePathKeys = [ok.pathKey, failed.pathKey]

        #expect(viewModel.selectedInputURLs == [ok.url])
    }

    @Test("Select-all and row toggles skip failed files")
    func selectAllAndToggleSkipFailedFiles() {
        let viewModel = AppViewModel()
        let ok = makeDoneItem(name: "ok.mp4")
        let failed = makeFailedItem(name: "bad.mp4", message: "No telemetry track")
        viewModel.droppedFiles = [ok, failed]
        viewModel.selectedFilePathKeys = []

        viewModel.selectAll()
        #expect(viewModel.selectedFilePathKeys == [ok.pathKey])

        viewModel.toggleSelectedFilePathKey(failed.pathKey)
        #expect(viewModel.selectedFilePathKeys == [ok.pathKey])
    }

    @Test("Dismiss rejection alert clears state")
    func dismissRejectionAlertClearsState() {
        let viewModel = AppViewModel()
        viewModel.rejectedFileSummaries = ["bad.mp4: No PDR Data"]
        viewModel.isRejectionAlertPresented = true

        viewModel.dismissRejectionAlert()

        #expect(viewModel.rejectedFileSummaries.isEmpty)
        #expect(viewModel.isRejectionAlertPresented == false)
    }

    private func makeDoneItem(name: String) -> DroppedFileItem {
        DroppedFileItem(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            quickScanStatus: .done(
                QuickTelemetryStats(
                    maxSpeedMPH: 100,
                    maxRPM: 7000,
                    maxCombinedG: 1.2,
                    peakCombinedGSecond: 3,
                    wotSeconds: 1,
                    durationSeconds: 10,
                    fileSizeBytes: 1_000
                )
            )
        )
    }

    private func makeFailedItem(name: String, message: String) -> DroppedFileItem {
        DroppedFileItem(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            quickScanStatus: .failed(message)
        )
    }
}
