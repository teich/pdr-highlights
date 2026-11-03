import AVKit
import PDRCore
import SwiftUI
import UniformTypeIdentifiers

struct DetailPaneView: View {
    private let timelineBarHeight: CGFloat = 44
    private let minimumTimelineHitWidth: CGFloat = 18

    var viewModel: AppViewModel
    var preview: PreviewPlayerModel
    @Binding var selectedHighlightSegmentIndex: Int?

    private var primaryFile: FileItem? { viewModel.primaryFile }
    private var previewCurrentSecond: Double? { preview.currentSecond }
    private var isPreviewPlaying: Bool { preview.isPlaying }
    private var isHighlightAnalysisInProgress: Bool { primaryFile?.isPending ?? false }

    private var timelineDurationSeconds: Double? {
        guard let file = primaryFile else { return nil }
        let segments = file.highlights(for: viewModel.highlightFilterMode)
        guard !segments.isEmpty else { return nil }
        let maxSegmentEnd = Double(segments.map(\.endSecond).max() ?? 1)
        return max(file.analysis?.durationSeconds ?? 0, maxSegmentEnd, 1)
    }

    private var timelineBars: [TimelineBar] {
        guard let file = primaryFile, let timelineDuration = timelineDurationSeconds else { return [] }
        return file.highlights(for: viewModel.highlightFilterMode).map { segment in
            let clampedStart = min(Double(max(0, segment.startSecond)), timelineDuration)
            let clampedEnd = min(Double(max(segment.endSecond, segment.startSecond)) + 1.0, timelineDuration)
            let widthSeconds = max(0.5, clampedEnd - clampedStart)
            return TimelineBar(
                segment: segment,
                startRatio: CGFloat(clampedStart / timelineDuration),
                widthRatio: min(max(CGFloat(widthSeconds / timelineDuration), 0.002), 1.0),
                tier: segment.tier,
                isIncludedInExport: !file.excludedSegmentKeys.contains(segment.key)
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if viewModel.isBetaExpired {
                betaExpirationBanner
            }
            modeSection
            previewSection
            if viewModel.selectedMode == .highlights {
                highlightsStripSection
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            controlBar
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut, value: viewModel.selectedMode)
        .fileImporter(
            isPresented: Binding(
                get: { viewModel.isExportFolderDialogPresented },
                set: { viewModel.isExportFolderDialogPresented = $0 }
            ),
            allowedContentTypes: [.folder]
        ) { result in
            viewModel.handleExportFolderDialogResult(result)
        }
        .fileDialogMessage(exportFolderDialogMessage)
        .fileDialogConfirmationLabel("Export Here")
    }

    private var exportFolderDialogMessage: String {
        let what = viewModel.selectedMode == .highlights ? "the highlights reel" : "one overlay video per file"
        return "Choose a folder for \(what). Files are named automatically and never replace existing files."
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Processing Mode")
                .font(.headline)
            Picker("Processing Mode", selection: selectedModeBinding) {
                ForEach(ProcessingMode.allCases) { mode in
                    Text(mode.segmentedTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 340, alignment: .leading)
            .disabled(viewModel.isBetaExpired)

            Text(viewModel.selectedMode.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var previewSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(primaryFile?.fileName ?? "No selected file")
                    .font(.headline)
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.black)
                    if let player = preview.player {
                        PreviewPlayerView(player: player)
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
        VStack(alignment: .leading, spacing: 8) {
            Text(highlightStripTitle)
                .font(.headline)
            GeometryReader { proxy in
                let layouts = TimelineBarLayoutCalculator.makeLayouts(
                    for: timelineBars,
                    totalWidth: proxy.size.width,
                    minimumHitWidth: minimumTimelineHitWidth
                )

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.18))
                        .frame(height: timelineBarHeight)

                    ForEach(timelineBars.indices, id: \.self) { index in
                        let bar = timelineBars[index]
                        let layout = layouts[index]

                        RoundedRectangle(cornerRadius: 2)
                            .fill(segmentFillColor(for: bar, isSelected: selectedHighlightSegmentIndex == index))
                            .overlay {
                                if selectedHighlightSegmentIndex == index {
                                    RoundedRectangle(cornerRadius: 2)
                                        .stroke(Color.white.opacity(0.8), lineWidth: 1)
                                }
                            }
                            .frame(width: layout.visualWidth, height: timelineBarHeight)
                            .offset(x: layout.visualStart, y: 0)
                    }

                    ForEach(timelineBars.indices, id: \.self) { index in
                        let bar = timelineBars[index]
                        let layout = layouts[index]
                        let hitWidth = max(layout.hitWidth, 1)

                        Button {
                            selectedHighlightSegmentIndex = index
                            preview.play(segment: bar.segment)
                        } label: {
                            Color.clear
                                .frame(width: hitWidth, height: timelineBarHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .allowsHitTesting(layout.hitWidth > 0)
                        .contextMenu {
                            Button(bar.isIncludedInExport ? "Exclude from Export" : "Include in Export") {
                                if let file = primaryFile {
                                    viewModel.toggleSegmentIncluded(bar.segment, in: file.id)
                                }
                            }
                        }
                        .offset(x: layout.hitStart, y: 0)
                        .accessibilityLabel("Highlight \(index + 1), starts at \(bar.segment.startSecond) seconds")
                        .accessibilityValue(bar.isIncludedInExport ? "Included in export" : "Excluded from export")
                    }

                    if let playheadX = playheadXPosition(totalWidth: proxy.size.width) {
                        playheadIndicator(x: playheadX)
                    }
                }
            }
            .frame(height: timelineBarHeight)
        }
    }

    private func segmentFillColor(for bar: TimelineBar, isSelected: Bool) -> Color {
        guard bar.isIncludedInExport else {
            return isSelected ? Color.orange.opacity(0.9) : Color.orange.opacity(0.45)
        }

        switch bar.tier {
        case .best:
            return isSelected ? Color.green.opacity(0.95) : Color.green.opacity(0.75)
        case .maybeAdditional:
            return isSelected ? Color.blue.opacity(0.95) : Color.blue.opacity(0.72)
        }
    }

    private var controlBar: some View {
        VStack(spacing: 10) {
            Divider()
            HStack(alignment: .center, spacing: 16) {
                if viewModel.selectedMode == .highlights {
                    HStack(spacing: 10) {
                        Text("Highlight Filter")
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        Picker("Highlight Filter", selection: selectedHighlightFilterBinding) {
                            ForEach(HighlightFilterMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(width: 220, alignment: .leading)
                        .disabled(viewModel.isBetaExpired)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer()

                Button(viewModel.exportButtonTitle) {
                    viewModel.process()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.extraLarge)
                .font(.title2.weight(.semibold))
                .frame(minWidth: 148, minHeight: 50)
                .padding(.vertical, 6)
                .keyboardShortcut(.defaultAction)
                .disabled(viewModel.includedFileCount == 0 || viewModel.isProcessing || viewModel.isBetaExpired)
                .accessibilityHint("Export selected files with the chosen mode")
            }
            .padding(.vertical, 2)
        }
    }

    private var betaExpirationBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(viewModel.betaExpirationMessage)
                .font(.callout.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.orange.opacity(0.16))
        )
    }

    private var selectedModeBinding: Binding<ProcessingMode> {
        Binding(
            get: { viewModel.selectedMode },
            set: { viewModel.selectedMode = $0 }
        )
    }

    private var selectedHighlightFilterBinding: Binding<HighlightFilterMode> {
        Binding(
            get: { viewModel.highlightFilterMode },
            set: { viewModel.highlightFilterMode = $0 }
        )
    }

    private var highlightStripTitle: String {
        isHighlightAnalysisInProgress ? "Analyzing Video" : "Detected Interesting Parts"
    }

    private func playheadXPosition(totalWidth: CGFloat) -> CGFloat? {
        guard isPreviewPlaying,
            let previewCurrentSecond,
            let timelineDurationSeconds,
            timelineDurationSeconds > 0 else {
            return nil
        }

        let ratio = min(max(previewCurrentSecond / timelineDurationSeconds, 0), 1)
        return CGFloat(ratio) * max(0, totalWidth)
    }

    @ViewBuilder
    private func playheadIndicator(x: CGFloat) -> some View {
        VStack(spacing: 2) {
            Circle()
                .fill(Color.white)
                .frame(width: 6, height: 6)
            Rectangle()
                .fill(Color.white)
                .frame(width: 2, height: timelineBarHeight + 6)
        }
        .shadow(color: Color.black.opacity(0.45), radius: 1.5, x: 0, y: 0)
        .offset(x: x - 1, y: -6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .zIndex(3)
    }
}

struct TimelineBar {
    let segment: PlannedSegment
    let startRatio: CGFloat
    let widthRatio: CGFloat
    let tier: HighlightTier
    let isIncludedInExport: Bool
}

struct TimelineBarLayout {
    let visualStart: CGFloat
    let visualWidth: CGFloat
    let hitStart: CGFloat
    let hitWidth: CGFloat
}

enum TimelineBarLayoutCalculator {
    static func makeLayouts(
        for bars: [TimelineBar],
        totalWidth: CGFloat,
        minimumHitWidth: CGFloat
    ) -> [TimelineBarLayout] {
        guard !bars.isEmpty else { return [] }

        let safeTotalWidth = max(totalWidth, 0)
        guard safeTotalWidth > 0 else {
            return bars.map { _ in
                TimelineBarLayout(visualStart: 0, visualWidth: 0, hitStart: 0, hitWidth: 0)
            }
        }

        var visualStarts = [CGFloat](repeating: 0, count: bars.count)
        var visualWidths = [CGFloat](repeating: 0, count: bars.count)
        var hitStarts = [CGFloat](repeating: 0, count: bars.count)
        var hitEnds = [CGFloat](repeating: 0, count: bars.count)

        for (index, bar) in bars.enumerated() {
            let visualWidth = max(safeTotalWidth * bar.widthRatio, 1)
            let desiredHitWidth = min(safeTotalWidth, max(visualWidth, minimumHitWidth))
            let desiredVisualStart = safeTotalWidth * bar.startRatio
            let centeredHitStart = desiredVisualStart - ((desiredHitWidth - visualWidth) / 2)
            let clampedHitStart = min(max(0, centeredHitStart), max(0, safeTotalWidth - desiredHitWidth))
            let renderedVisualStart = clampedHitStart + ((desiredHitWidth - visualWidth) / 2)

            visualStarts[index] = renderedVisualStart
            visualWidths[index] = visualWidth
            hitStarts[index] = clampedHitStart
            hitEnds[index] = clampedHitStart + desiredHitWidth
        }

        if bars.count > 1 {
            for index in 0..<(bars.count - 1) {
                if hitEnds[index] > hitStarts[index + 1] {
                    let split = (hitEnds[index] + hitStarts[index + 1]) / 2
                    hitEnds[index] = split
                    hitStarts[index + 1] = split
                }
            }
        }

        return bars.indices.map { index in
            let clampedHitStart = min(max(0, hitStarts[index]), safeTotalWidth)
            let clampedHitEnd = min(max(clampedHitStart, hitEnds[index]), safeTotalWidth)
            return TimelineBarLayout(
                visualStart: visualStarts[index],
                visualWidth: visualWidths[index],
                hitStart: clampedHitStart,
                hitWidth: max(0, clampedHitEnd - clampedHitStart)
            )
        }
    }
}

private struct PreviewPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
