import AVKit
import SwiftUI

struct ContentView: View {
    var viewModel: AppViewModel
    @State private var tableSelection: Set<String> = []
    @State private var previewPlayer: AVPlayer?
    @State private var previewPathKey: String?
    @State private var selectedHighlightSegmentIndex: Int?
    @State private var isExportModalPresented = false
    @State private var hoveredPathKey: String?

    var body: some View {
        NavigationSplitView {
            SidebarView(
                viewModel: viewModel,
                tableSelection: $tableSelection,
                hoveredPathKey: $hoveredPathKey
            )
        } detail: {
            DetailPaneView(
                viewModel: viewModel,
                primarySelectedFile: primarySelectedFile,
                previewPlayer: previewPlayer,
                timelineBars: timelineBars,
                isHighlightAnalysisInProgress: isHighlightAnalysisInProgress,
                selectedHighlightSegmentIndex: $selectedHighlightSegmentIndex,
                onSeekPreview: { seekPreview(to: $0) },
                onToggleHighlightSegmentInclusion: { segment in
                    guard let pathKey = primarySelectedFile?.pathKey else { return }
                    viewModel.toggleHighlightSegmentIncluded(pathKey: pathKey, segment: segment)
                }
            )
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
            ExportProgressSheet(
                viewModel: viewModel,
                isPresented: $isExportModalPresented
            )
        }
        .alert("Some Files Were Skipped", isPresented: Binding(
            get: { viewModel.isRejectionAlertPresented },
            set: { if !$0 { viewModel.dismissRejectionAlert() } }
        )) {
            Button("OK") {
                viewModel.dismissRejectionAlert()
            }
        } message: {
            Text(viewModel.rejectedFileSummaries.joined(separator: "\n"))
        }
    }

    // MARK: - Computed State

    private var primarySelectedFile: DroppedFileItem? {
        if let selectedKey = tableSelection.first {
            return viewModel.droppedFiles.first(where: { $0.pathKey == selectedKey })
        }
        return viewModel.droppedFiles.first(where: { viewModel.selectedFilePathKeys.contains($0.pathKey) })
    }

    private var timelineBars: [TimelineBar] {
        guard let file = primarySelectedFile else { return [] }

        let segments = viewModel.highlightPreviewSegmentsByPath[file.pathKey] ?? []
        guard !segments.isEmpty else { return [] }

        let durationFromStats = file.quickStats?.durationSeconds ?? 0
        let maxSegmentEnd = Double(max(segments.map(\.endSecond).max() ?? 1, 1))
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
                widthRatio: min(max(width, 0.002), 1.0),
                tier: viewModel.highlightTier(pathKey: file.pathKey, segment: seg),
                isIncludedInExport: viewModel.isHighlightSegmentIncluded(pathKey: file.pathKey, segment: seg)
            )
        }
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

    // MARK: - Coordination

    private func refreshPreviewPlayerIfNeeded() {
        guard let file = primarySelectedFile else {
            previewPathKey = nil
            previewPlayer?.pause()
            previewPlayer = nil
            return
        }

        if previewPathKey == file.pathKey { return }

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

    private func seekPreview(to second: Int) {
        guard let previewPlayer else { return }
        let time = CMTime(seconds: Double(max(0, second)), preferredTimescale: 600)
        previewPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(viewModel: AppViewModel())
    }
}
