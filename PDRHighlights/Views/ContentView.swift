import AVKit
import SwiftUI

struct ContentView: View {
    var viewModel: AppViewModel
    @State private var tableSelection: Set<String> = []
    @State private var previewPlayer: AVPlayer?
    @State private var previewPathKey: String?
    @State private var previewProgressObserver: Any?
    @State private var previewProgressObserverPlayer: AVPlayer?
    @State private var previewTimeControlObservation: NSKeyValueObservation?
    @State private var previewCurrentSecond: Double?
    @State private var isPreviewPlaying = false
    @State private var previewPlaybackController = PreviewClipPlaybackController()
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
                timelineDurationSeconds: timelineDurationSeconds,
                previewCurrentSecond: previewCurrentSecond,
                isPreviewPlaying: isPreviewPlaying,
                isHighlightAnalysisInProgress: isHighlightAnalysisInProgress,
                selectedHighlightSegmentIndex: $selectedHighlightSegmentIndex,
                onPlayPreviewSegment: { playPreview(segment: $0) },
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
            cancelPendingPreviewClipPlayback()
            clearPreviewPlaybackObservers()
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
        resolvePrimarySelectedFile(
            droppedFiles: viewModel.droppedFiles,
            tableSelection: tableSelection,
            selectedFilePathKeys: viewModel.selectedFilePathKeys
        )
    }

    private var timelineBars: [TimelineBar] {
        guard let file = primarySelectedFile else { return [] }

        let segments = viewModel.highlightPreviewSegmentsByPath[file.pathKey] ?? []
        guard !segments.isEmpty else { return [] }

        let timelineDuration = timelineDurationSeconds ?? 1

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

    private var timelineDurationSeconds: Double? {
        guard let file = primarySelectedFile else { return nil }

        let segments = viewModel.highlightPreviewSegmentsByPath[file.pathKey] ?? []
        guard !segments.isEmpty else { return nil }

        let durationFromStats = file.quickStats?.durationSeconds ?? 0
        let maxSegmentEnd = Double(max(segments.map(\.endSecond).max() ?? 1, 1))
        return max(durationFromStats, maxSegmentEnd, 1)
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
            cancelPendingPreviewClipPlayback()
            clearPreviewPlaybackObservers()
            previewPathKey = nil
            previewPlayer?.pause()
            previewPlayer = nil
            return
        }

        if previewPathKey == file.pathKey {
            if previewProgressObserver == nil {
                installPreviewPlaybackObservers()
            }
            return
        }

        previewPathKey = file.pathKey
        cancelPendingPreviewClipPlayback()
        clearPreviewPlaybackObservers()
        previewPlayer?.pause()
        previewPlayer = AVPlayer(url: file.url)
        installPreviewPlaybackObservers()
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

    private func playPreview(segment: PlannedSegment) {
        guard let previewPlayer else { return }
        previewPlaybackController.play(segment: segment, player: previewPlayer) { clipStart in
            previewCurrentSecond = clipStart
        }
    }

    private func installPreviewPlaybackObservers() {
        guard let previewPlayer else { return }
        clearPreviewPlaybackObservers()

        previewProgressObserverPlayer = previewPlayer
        previewCurrentSecond = currentSecond(for: previewPlayer)
        isPreviewPlaying = previewPlayer.timeControlStatus != .paused

        previewProgressObserver = previewPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak previewPlayer] time in
            guard let previewPlayer else { return }
            if time.seconds.isFinite {
                previewCurrentSecond = max(0, time.seconds)
            }
            isPreviewPlaying = previewPlayer.timeControlStatus != .paused
        }

        previewTimeControlObservation = previewPlayer.observe(\.timeControlStatus, options: [.initial, .new]) { player, _ in
            DispatchQueue.main.async {
                isPreviewPlaying = player.timeControlStatus != .paused
                previewCurrentSecond = currentSecond(for: player)
            }
        }
    }

    private func clearPreviewPlaybackObservers() {
        if let previewProgressObserver, let observerPlayer = previewProgressObserverPlayer {
            observerPlayer.removeTimeObserver(previewProgressObserver)
        }
        previewProgressObserver = nil
        previewProgressObserverPlayer = nil
        previewTimeControlObservation = nil
        previewCurrentSecond = nil
        isPreviewPlaying = false
    }

    private func currentSecond(for player: AVPlayer) -> Double? {
        let second = player.currentTime().seconds
        guard second.isFinite else { return nil }
        return max(0, second)
    }

    private func cancelPendingPreviewClipPlayback() {
        previewPlaybackController.cancel(player: previewPlayer)
    }
}

@preconcurrency
protocol PreviewPlaybackControlling: AnyObject {
    func pause()
    func play()
    func seek(
        to time: CMTime,
        toleranceBefore: CMTime,
        toleranceAfter: CMTime,
        completionHandler: @escaping (Bool) -> Void
    )
    func addPeriodicTimeObserver(
        forInterval interval: CMTime,
        queue: DispatchQueue?,
        using block: @escaping (CMTime) -> Void
    ) -> Any
    func removeTimeObserver(_ observer: Any)
}

extension AVPlayer: @preconcurrency PreviewPlaybackControlling {}

@MainActor
final class PreviewClipPlaybackController {
    private var playbackGeneration = 0
    private var stopObserver: Any?

    func cancel(player: PreviewPlaybackControlling?) {
        playbackGeneration += 1
        clearStopObserver(player: player)
    }

    func play(
        segment: PlannedSegment,
        player: PreviewPlaybackControlling,
        setCurrentSecond: (Double) -> Void
    ) {
        playbackGeneration += 1
        let generation = playbackGeneration
        clearStopObserver(player: player)
        player.pause()

        let clipStart = Double(max(0, segment.startSecond))
        let clipEnd = max(clipStart, Double(max(segment.endSecond, segment.startSecond)) + 1)
        let startTime = CMTime(seconds: clipStart, preferredTimescale: 600)
        let endTime = CMTime(seconds: clipEnd, preferredTimescale: 600)
        setCurrentSecond(clipStart)

        player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
            guard let self, let player, finished else { return }
            guard generation == self.playbackGeneration else { return }

            self.stopObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
                queue: .main
            ) { [weak self, weak player] time in
                guard let self, let player else { return }
                guard generation == self.playbackGeneration else { return }
                guard time >= endTime else { return }
                player.pause()
                player.seek(to: endTime, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
                self.clearStopObserver(player: player)
            }

            player.play()
        }
    }

    private func clearStopObserver(player: PreviewPlaybackControlling?) {
        guard let stopObserver else { return }
        player?.removeTimeObserver(stopObserver)
        self.stopObserver = nil
    }
}

func resolvePrimarySelectedFile(
    droppedFiles: [DroppedFileItem],
    tableSelection: Set<String>,
    selectedFilePathKeys: Set<String>
) -> DroppedFileItem? {
    if let selected = droppedFiles.first(where: { tableSelection.contains($0.pathKey) }) {
        return selected
    }
    return droppedFiles.first(where: { selectedFilePathKeys.contains($0.pathKey) })
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView(viewModel: AppViewModel())
    }
}
