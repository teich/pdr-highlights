import SwiftUI
import AppKit
import AVKit

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()
    @State private var tableSelection: Set<String> = []
    @State private var previewPlayer: AVPlayer?
    @State private var previewPathKey: String?
    @State private var selectedHighlightSegmentIndex: Int?
    @State private var isExportModalPresented = false
    @State private var hoveredPathKey: String?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailPane
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 980, minHeight: 620)
        .onAppear {
            if let first = viewModel.droppedFiles.first {
                tableSelection = [first.pathKey]
            }
            refreshSelectedContextIfNeeded()
        }
        .onChange(of: tableSelection) { _, _ in
            refreshSelectedContextIfNeeded()
        }
        .onChange(of: viewModel.selectedHighlightFilterMode) { _, _ in
            viewModel.invalidateHighlightPreviewCache()
            refreshSelectedContextIfNeeded()
        }
        .onChange(of: viewModel.droppedFiles.map(\.pathKey)) { _, pathKeys in
            let validKeys = Set(pathKeys)
            let filtered = tableSelection.intersection(validKeys)
            if filtered.isEmpty {
                if let firstPathKey = pathKeys.first {
                    tableSelection = [firstPathKey]
                } else {
                    tableSelection = []
                }
            } else if filtered != tableSelection {
                tableSelection = filtered
            }
            refreshSelectedContextIfNeeded()
        }
        .onChange(of: viewModel.droppedFiles.map(\.quickScanLabel)) { _, _ in
            refreshSelectedContextIfNeeded()
        }
        .onChange(of: viewModel.isProcessing) { _, isProcessing in
            if isProcessing {
                isExportModalPresented = true
            }
        }
        .onChange(of: viewModel.isCompletionAlertPresented) { _, isPresented in
            if isPresented {
                isExportModalPresented = true
            }
        }
        .onDisappear {
            previewPlayer?.pause()
        }
        .sheet(isPresented: $isExportModalPresented) {
            exportProgressModal
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: $tableSelection) {
                if !viewModel.processedFiles.isEmpty {
                    sidebarSection(title: "Processed", files: viewModel.processedFiles)
                }
                if !viewModel.processingFiles.isEmpty {
                    sidebarSection(title: "Processing", files: viewModel.processingFiles)
                }
                if !viewModel.pendingFiles.isEmpty {
                    sidebarSection(title: "Pending", files: viewModel.pendingFiles)
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack {
                Button {
                    chooseFiles()
                } label: {
                    Label("Add Files", systemImage: "plus")
                }

                Spacer()

                Button("Clear", role: .destructive) {
                    viewModel.clearFiles()
                }
                .disabled(viewModel.droppedFiles.isEmpty || viewModel.isProcessing)
            }
            .padding(12)
        }
        .navigationSplitViewColumnWidth(min: 300, ideal: 340)
        .dropDestination(for: URL.self, action: { dropped, _ in
            viewModel.addDroppedURLs(dropped)
            return true
        }, isTargeted: { targeted in
            viewModel.isDropTargeted = targeted
        })
        .overlay {
            if viewModel.droppedFiles.isEmpty {
                ContentUnavailableView(
                    "No Files Yet",
                    systemImage: "film.stack",
                    description: Text("Drop MP4 files here or use Add Files")
                )
                .padding()
            }
        }
    }

    private func sidebarSection(title: String, files: [DroppedFileItem]) -> some View {
        Section {
            ForEach(files) { file in
                sidebarRow(for: file)
                    .tag(file.pathKey)
                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
            }
        } header: {
            Text("\(title) (\(files.count))")
                .padding(.bottom, 4)
        }
    }

    private func sidebarRow(for file: DroppedFileItem) -> some View {
        let isHovered = hoveredPathKey == file.pathKey
        let isFocused = tableSelection.contains(file.pathKey)

        return HStack(alignment: .center, spacing: 10) {
            Button {
                viewModel.toggleSelectedFilePathKey(file.pathKey)
            } label: {
                Image(systemName: viewModel.selectedFilePathKeys.contains(file.pathKey) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(viewModel.selectedFilePathKeys.contains(file.pathKey) ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 24, height: 40, alignment: .center)

            Group {
                if let thumbnail = viewModel.thumbnailByPath[file.pathKey] {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.18))
                        .overlay {
                            Image(systemName: "video")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 64, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(file.fileName)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 8) {
                    Text(file.durationLabel)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if let status = statusBadgeModel(for: file.quickScanStatus) {
                        statusBadge(
                            label: status.label,
                            tint: status.tint
                        )
                    }
                }
                .font(.subheadline)

                Text(file.quickStatsSummary)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(isHovered && !isFocused ? 0.10 : 0.0))
        )
        .frame(minHeight: 72)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveredPathKey = file.pathKey
            } else if hoveredPathKey == file.pathKey {
                hoveredPathKey = nil
            }
        }
        .contextMenu {
            Button("Reveal In Finder") {
                viewModel.revealInputFile(pathKey: file.pathKey)
            }
            Button("Re-Analyze") {
                viewModel.reanalyzeFile(pathKey: file.pathKey)
            }
            Divider()
            Button("Remove", role: .destructive) {
                viewModel.removeFile(pathKey: file.pathKey)
            }
        }
    }

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            previewSection
            highlightsStripSection
            controlBar
            // summarySection
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var previewSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(primarySelectedFile?.fileName ?? "No selected file")
                    .font(.headline)
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.black)
                    if let previewPlayer {
                        VideoPlayer(player: previewPlayer)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    } else {
                        ContentUnavailableView(
                            "Preview Unavailable",
                            systemImage: "play.rectangle",
                            description: Text("Select a file in the sidebar to preview")
                        )
                    }
                }
                .frame(minHeight: 320)
            }
        }
    }

    private var highlightsStripSection: some View {
        GroupBox(highlightStripTitle) {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { proxy in
                    let bars = timelineBars
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.18))
                            .frame(height: 44)

                        ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                            Button {
                                selectedHighlightSegmentIndex = index
                                seekPreview(to: bar.segment.startSecond)
                            } label: {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(selectedHighlightSegmentIndex == index ? Color.accentColor : Color.accentColor.opacity(0.75))
                                    .overlay {
                                        if selectedHighlightSegmentIndex == index {
                                            RoundedRectangle(cornerRadius: 2)
                                                .stroke(Color.white.opacity(0.8), lineWidth: 1)
                                        }
                                    }
                                    .frame(width: proxy.size.width * bar.widthRatio, height: 44)
                            }
                            .buttonStyle(.plain)
                            .offset(x: proxy.size.width * bar.startRatio, y: 0)
                        }
                    }
                }
                .frame(height: 44)
            }
        }
    }

    private var controlBar: some View {
        GroupBox {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("Mode")
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .leading)
                        Picker("Mode", selection: $viewModel.selectedMode) {
                            ForEach(ProcessingMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(width: 220, alignment: .leading)
                    }

                    if viewModel.selectedMode == .highlights {
                        HStack(spacing: 10) {
                            Text("Highlight Filter")
                                .foregroundStyle(.secondary)
                                .frame(width: 84, alignment: .leading)
                            Picker("Highlight Filter", selection: $viewModel.selectedHighlightFilterMode) {
                                ForEach(HighlightFilterMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .frame(width: 220, alignment: .leading)
                        }
                    }
                }

                Spacer()

                Button(viewModel.goButtonTitle) {
                    viewModel.process()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.extraLarge)
                .font(.title2.weight(.semibold))
                .frame(minWidth: 148, minHeight: 50)
                .padding(.vertical, 6)
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.selectedFileCount == 0 || viewModel.isProcessing)
            }
            .padding(.vertical, 2)
        }
    }

    // private var summarySection: some View {
    //     GroupBox("Output Summary") {
    //         HStack(spacing: 28) {
    //             summaryMetric(title: "Selected", value: viewModel.planSelectionSummary)
    //             summaryMetric(title: "Output", value: viewModel.planOutputSummary)
    //             summaryMetric(title: "Duration", value: viewModel.planDurationSummary)
    //             summaryMetric(title: "Peak Speed", value: viewModel.planPeakSpeedSummary)
    //             summaryMetric(title: "WOT", value: viewModel.planWOTSummary)
    //             summaryMetric(title: "Size", value: viewModel.planSizeSummary)
    //         }
    //         .frame(maxWidth: .infinity, alignment: .leading)
    //     }
    // }

    private func summaryMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.body.weight(.semibold))
                .lineLimit(1)
        }
    }

    private var primarySelectedFile: DroppedFileItem? {
        guard let key = tableSelection.first ?? viewModel.selectedFilePathKeys.first else { return nil }
        return viewModel.droppedFiles.first(where: { $0.pathKey == key })
    }

    private var timelineBars: [TimelineBar] {
        guard let file = primarySelectedFile else {
            return []
        }

        let segments = viewModel.highlightPreviewSegmentsByPath[file.pathKey] ?? []
        guard !segments.isEmpty else {
            return []
        }

        let durationFromStats = file.quickStats?.durationSeconds ?? 0
        let maxSegmentEnd = Double(max(segments.map(\.endSecond).max() ?? 1, 1))
        // Use full clip duration when available so bars stay accurate for long videos.
        let timelineDuration = max(durationFromStats, maxSegmentEnd, 1)

        return segments.map { seg in
            let startSeconds = Double(max(0, seg.startSecond))
            let endSeconds = Double(max(seg.endSecond, seg.startSecond))
            let clampedStart = min(startSeconds, timelineDuration)
            let clampedEnd = min(endSeconds + 1.0, timelineDuration)
            let widthSeconds = max(0.5, clampedEnd - clampedStart)

            let start = CGFloat(clampedStart / timelineDuration)
            let width = CGFloat(widthSeconds / timelineDuration)
            return TimelineBar(
                segment: seg,
                startRatio: start,
                widthRatio: min(max(width, 0.002), 1.0)
            )
        }
    }

    private var highlightStripTitle: String {
        isHighlightAnalysisInProgress ? "Analyzing Video" : "Detected Interesting Parts"
    }

    private var isHighlightAnalysisInProgress: Bool {
        guard let file = primarySelectedFile else { return false }
        if case .pending = file.quickScanStatus { return true }
        if case .scanning = file.quickScanStatus { return true }
        if case .done = file.quickScanStatus {
            return viewModel.highlightPreviewSegmentsByPath[file.pathKey] == nil
        }
        return false
    }

    private func refreshPreviewPlayerIfNeeded() {
        guard let file = primarySelectedFile else {
            previewPathKey = nil
            previewPlayer?.pause()
            previewPlayer = nil
            return
        }

        if previewPathKey == file.pathKey {
            return
        }

        previewPathKey = file.pathKey
        previewPlayer?.pause()
        previewPlayer = AVPlayer(url: file.url)
    }

    private func refreshSelectedContextIfNeeded() {
        refreshPreviewPlayerIfNeeded()
        guard let file = primarySelectedFile else { return }
        viewModel.requestHighlightPreview(for: file.pathKey)
        if let peakSecond = file.quickStats?.peakCombinedGSecond {
            viewModel.requestThumbnail(for: file.pathKey, preferredSecond: peakSecond)
        } else {
            viewModel.requestThumbnail(for: file.pathKey, preferredSecond: nil)
        }
        selectedHighlightSegmentIndex = nil
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.allowedContentTypes = [.mpeg4Movie]

        guard panel.runModal() == .OK else { return }
        viewModel.addDroppedURLs(panel.urls)
    }

    private func scanStatusColor(_ status: QuickScanStatus) -> Color {
        switch status {
        case .pending:
            return .secondary
        case .scanning:
            return .secondary
        case .done:
            return .secondary
        case .failed:
            return .red
        }
    }

    private func statusBadge(label: String, tint: Color) -> some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.14))
            )
    }

    private func statusBadgeModel(for status: QuickScanStatus) -> (label: String, tint: Color)? {
        switch status {
        case .pending:
            return ("Queued", .secondary)
        case .scanning:
            return ("Scanning", .orange)
        case .done:
            return nil
        case .failed:
            return ("Failed", .red)
        }
    }

    private func seekPreview(to second: Int) {
        guard let previewPlayer else { return }
        let time = CMTime(seconds: Double(max(0, second)), preferredTimescale: 600)
        previewPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private var exportProgressModal: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(viewModel.isProcessing ? "Exporting" : (viewModel.completionSummary?.title ?? "Export"))
                .font(.title3.weight(.semibold))

            if let activeFileName = viewModel.activeFileName {
                Text("Current: \(activeFileName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: viewModel.progress)
            Text(viewModel.statusMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack {
                if !viewModel.isProcessing,
                   let summary = viewModel.completionSummary,
                   !summary.outputURLs.isEmpty {
                    Button("Show in Finder") {
                        viewModel.revealInFinder(urls: summary.outputURLs)
                    }
                }

                Spacer()

                Button("OK") {
                    isExportModalPresented = false
                    viewModel.dismissCompletionAlert()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.isProcessing)
            }
        }
        .padding(20)
        .frame(minWidth: 460)
        .interactiveDismissDisabled(viewModel.isProcessing)
    }
}

private struct TimelineBar {
    let segment: PlannedSegment
    let startRatio: CGFloat
    let widthRatio: CGFloat
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
