import AVKit
import SwiftUI

struct DetailPaneView: View {
    private let timelineBarHeight: CGFloat = 44
    private let minimumTimelineHitWidth: CGFloat = 18

    var viewModel: AppViewModel
    var primarySelectedFile: DroppedFileItem?
    var previewPlayer: AVPlayer?
    var timelineBars: [TimelineBar]
    var isHighlightAnalysisInProgress: Bool
    @Binding var selectedHighlightSegmentIndex: Int?
    var onPlayPreviewSegment: (PlannedSegment) -> Void
    var onToggleHighlightSegmentInclusion: (PlannedSegment) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            previewSection
            highlightsStripSection
            controlBar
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
                        PreviewPlayerView(player: previewPlayer)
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
                                onPlayPreviewSegment(bar.segment)
                            } label: {
                                Color.clear
                                    .frame(width: hitWidth, height: timelineBarHeight)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .allowsHitTesting(layout.hitWidth > 0)
                            .contextMenu {
                                Button(bar.isIncludedInExport ? "Exclude from Export" : "Include in Export") {
                                    onToggleHighlightSegmentInclusion(bar.segment)
                                }
                            }
                            .offset(x: layout.hitStart, y: 0)
                            .accessibilityLabel("Highlight \(index + 1), starts at \(bar.segment.startSecond) seconds")
                            .accessibilityValue(bar.isIncludedInExport ? "Included in export" : "Excluded from export")
                        }
                    }
                }
                .frame(height: timelineBarHeight)
            }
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
        GroupBox {
            @Bindable var vm = viewModel
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("Mode")
                            .foregroundStyle(.secondary)
                            .frame(width: 84, alignment: .leading)
                        Picker("Mode", selection: $vm.selectedMode) {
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
                            Picker("Highlight Filter", selection: $vm.selectedHighlightFilterMode) {
                                ForEach(HighlightFilterMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .frame(width: 220, alignment: .leading)
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(.easeInOut, value: viewModel.selectedMode)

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
                .accessibilityHint("Export selected files with the chosen mode")
            }
            .padding(.vertical, 2)
        }
    }

    private var highlightStripTitle: String {
        isHighlightAnalysisInProgress ? "Analyzing Video" : "Detected Interesting Parts"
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
