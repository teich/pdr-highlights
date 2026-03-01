import Foundation
import Testing
@testable import PDRHighlights

@Suite("ContentView Primary Selection")
struct ContentViewPrimarySelectionTests {
    @Test("Falls back to selected-path set when table selection is stale")
    func fallsBackWhenTableSelectionIsStale() {
        let first = DroppedFileItem(url: URL(fileURLWithPath: "/tmp/first.mp4"))
        let second = DroppedFileItem(url: URL(fileURLWithPath: "/tmp/second.mp4"))

        let selected = resolvePrimarySelectedFile(
            droppedFiles: [first, second],
            tableSelection: ["/tmp/missing.mp4"],
            selectedFilePathKeys: [second.pathKey]
        )

        #expect(selected?.pathKey == second.pathKey)
    }

    @Test("Uses table selection when it points at an existing row")
    func usesExistingTableSelection() {
        let first = DroppedFileItem(url: URL(fileURLWithPath: "/tmp/first.mp4"))
        let second = DroppedFileItem(url: URL(fileURLWithPath: "/tmp/second.mp4"))

        let selected = resolvePrimarySelectedFile(
            droppedFiles: [first, second],
            tableSelection: [second.pathKey],
            selectedFilePathKeys: [first.pathKey]
        )

        #expect(selected?.pathKey == second.pathKey)
    }

    @Test("When multiple rows are selected, uses dropped-files order for deterministic primary")
    func multipleTableSelectionsUseDroppedFilesOrder() {
        let first = DroppedFileItem(url: URL(fileURLWithPath: "/tmp/first.mp4"))
        let second = DroppedFileItem(url: URL(fileURLWithPath: "/tmp/second.mp4"))
        let third = DroppedFileItem(url: URL(fileURLWithPath: "/tmp/third.mp4"))

        let selected = resolvePrimarySelectedFile(
            droppedFiles: [first, second, third],
            tableSelection: [third.pathKey, second.pathKey],
            selectedFilePathKeys: []
        )

        #expect(selected?.pathKey == second.pathKey)
    }
}
