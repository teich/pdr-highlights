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
    var onSeekPreview: (Int) -> Void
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
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.18))
                            .frame(height: timelineBarHeight)

                        ForEach(Array(timelineBars.enumerated()), id: \.offset) { index, bar in
                            let visualWidth = max(proxy.size.width * bar.widthRatio, 1)
                            let hitWidth = min(proxy.size.width, max(visualWidth, minimumTimelineHitWidth))
                            let visualStart = proxy.size.width * bar.startRatio
                            let centeredHitStart = visualStart - ((hitWidth - visualWidth) / 2)
                            let clampedHitStart = min(max(0, centeredHitStart), max(0, proxy.size.width - hitWidth))

                            Button {
                                selectedHighlightSegmentIndex = index
                                onSeekPreview(bar.segment.startSecond)
                            } label: {
                                ZStack {
                                    Color.clear
                                        .frame(width: hitWidth, height: timelineBarHeight)

                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(segmentFillColor(for: bar, isSelected: selectedHighlightSegmentIndex == index))
                                        .overlay {
                                            if selectedHighlightSegmentIndex == index {
                                                RoundedRectangle(cornerRadius: 2)
                                                    .stroke(Color.white.opacity(0.8), lineWidth: 1)
                                            }
                                        }
                                        .frame(width: visualWidth, height: timelineBarHeight)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(bar.isIncludedInExport ? "Exclude from Export" : "Include in Export") {
                                    onToggleHighlightSegmentInclusion(bar.segment)
                                }
                            }
                            .offset(x: clampedHitStart, y: 0)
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
