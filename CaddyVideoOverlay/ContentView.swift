import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()
    @State private var sortOrder: [KeyPathComparator<DroppedFileItem>] = [
        KeyPathComparator(\.fileName, order: .forward)
    ]
    @State private var tableSelection: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("CaddyVideoOverlay")
                    .font(.largeTitle.weight(.semibold))

                Text("Drop files, choose mode, then go.")
                    .foregroundStyle(.secondary)

                filesList
                modeAndGoSection
                progressSection
                if viewModel.selectedMode == .highlights {
                    highlightSegmentsPanel
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .frame(minWidth: 760, minHeight: 560)
        .onAppear {
            tableSelection = viewModel.selectedFilePathKeys
        }
        .onChange(of: tableSelection) { _, newSelection in
            viewModel.setSelectedFilePathKeys(newSelection)
        }
        .onChange(of: viewModel.selectedFilePathKeys) { _, newSelection in
            if newSelection != tableSelection {
                tableSelection = newSelection
            }
        }
        .onChange(of: viewModel.droppedFiles.map(\.pathKey)) { _, pathKeys in
            let validKeys = Set(pathKeys)
            let filtered = tableSelection.intersection(validKeys)
            if filtered != tableSelection {
                tableSelection = filtered
            }
        }
        .alert(
            viewModel.completionSummary?.title ?? "Done",
            isPresented: $viewModel.isCompletionAlertPresented,
            presenting: viewModel.completionSummary
        ) { summary in
            if !summary.outputURLs.isEmpty {
                Button("Show in Finder") {
                    viewModel.revealInFinder(urls: summary.outputURLs)
                }
            }
            Button("OK", role: .cancel) {
                viewModel.dismissCompletionAlert()
            }
        } message: { summary in
            Text(summary.message)
        }
    }

    private var filesList: some View {
        GroupBox("1. Files (\(viewModel.droppedFiles.count), selected \(viewModel.selectedFileCount))") {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(viewModel.isDropTargeted ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.04))
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        viewModel.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.22),
                        style: StrokeStyle(lineWidth: viewModel.isDropTargeted ? 1.6 : 1, dash: viewModel.droppedFiles.isEmpty ? [6] : [])
                    )

                if viewModel.droppedFiles.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 28, weight: .medium))
                        Text("Drop MP4 files here")
                            .font(.headline)
                        Text("Shift-click and command-click work once files are listed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                } else {
                    Table(sortedDroppedFiles, selection: $tableSelection, sortOrder: $sortOrder) {
                        TableColumn("File", value: \.fileName) { file in
                            Text(file.fileName)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .width(min: 150, ideal: 180, max: 280)

                        TableColumn("Max MPH", value: \.maxSpeedMPHValue) { file in
                            if file.quickStats != nil {
                                Text(String(format: "%.0f", file.maxSpeedMPHValue))
                            } else {
                                Text("—")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .width(84)

                        TableColumn("Max RPM", value: \.maxRPMValue) { file in
                            if file.quickStats != nil {
                                Text(String(format: "%.0f", file.maxRPMValue))
                            } else {
                                Text("—")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .width(92)

                        TableColumn("WOT (s)", value: \.wotSecondsValue) { file in
                            if file.quickStats != nil {
                                Text(String(format: "%.1f", file.wotSecondsValue))
                            } else {
                                Text("—")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .width(84)

                        TableColumn("Scan", value: \.quickScanLabel) { file in
                            scanStatusCell(for: file.quickScanStatus)
                        }
                        .width(86)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                }
            }
            .frame(minHeight: 210)
            .dropDestination(for: URL.self, action: { dropped, _ in
                viewModel.addDroppedURLs(dropped)
                return true
            }, isTargeted: { targeted in
                viewModel.isDropTargeted = targeted
            })
        }
    }

    private var modeAndGoSection: some View {
        GroupBox("2. Mode And Go") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Picker("Mode", selection: $viewModel.selectedMode) {
                        ForEach(ProcessingMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)

                    Spacer()

                    Button(viewModel.goButtonTitle) {
                        viewModel.process()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(viewModel.selectedFileCount == 0 || viewModel.isProcessing)
                }

                Text(viewModel.selectedMode.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Divider()

                Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 10) {
                    GridRow {
                        planMetricView(title: "Output", value: viewModel.planOutputSummary)
                        planMetricView(title: "Selected", value: viewModel.planSelectionSummary)
                        planMetricView(title: "Length", value: viewModel.planDurationSummary)
                    }
                    GridRow {
                        planMetricView(title: "WOT", value: viewModel.planWOTSummary)
                        planMetricView(title: "Peak Speed", value: viewModel.planPeakSpeedSummary)
                        planMetricView(title: "Size", value: viewModel.planSizeSummary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack {
                    Button("Clear Files", role: .destructive) {
                        viewModel.clearFiles()
                    }
                    .disabled(viewModel.droppedFiles.isEmpty || viewModel.isProcessing)
                    Spacer()
                }
            }
        }
    }

    private func planMetricView(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(minWidth: 140, alignment: .leading)
    }

    @ViewBuilder
    private func scanStatusCell(for status: QuickScanStatus) -> some View {
        switch status {
        case .pending:
            Text("Queued")
                .foregroundStyle(.secondary)
        case .scanning:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Scanning")
                    .foregroundStyle(.secondary)
            }
        case .done:
            Text("Ready")
                .foregroundStyle(.secondary)
        case .failed:
            Text("Failed")
                .foregroundStyle(.red)
        }
    }

    private var sortedDroppedFiles: [DroppedFileItem] {
        var files = viewModel.droppedFiles
        if !sortOrder.isEmpty {
            files.sort(using: sortOrder)
        }
        return files
    }

    private var progressSection: some View {
        GroupBox("3. Status") {
            VStack(alignment: .leading, spacing: 6) {
                if let activeFileName = viewModel.activeFileName {
                    Text("Current: \(activeFileName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: viewModel.progress)
                Text(viewModel.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var highlightSegmentsPanel: some View {
        GroupBox("Highlights Preview") {
            if viewModel.highlightSegmentPreviewText.isEmpty {
                Text("No highlight segment preview yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Spacer()
                        Button("Copy") {
                            copyHighlightSegmentsToClipboard()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ScrollView {
                        Text(viewModel.highlightSegmentPreviewText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 100, maxHeight: 220)
                    .textSelection(.enabled)
                }
            }
        }
    }

    private func copyHighlightSegmentsToClipboard() {
        let text = viewModel.highlightSegmentPreviewText
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
