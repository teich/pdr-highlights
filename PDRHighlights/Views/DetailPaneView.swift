import AVKit
import SwiftUI

struct DetailPaneView: View {
    var viewModel: AppViewModel
    var primarySelectedFile: DroppedFileItem?
    var previewPlayer: AVPlayer?
    var timelineBars: [TimelineBar]
    var isHighlightAnalysisInProgress: Bool
    @Binding var selectedHighlightSegmentIndex: Int?
    var onSeekPreview: (Int) -> Void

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
                            .frame(height: 44)

                        ForEach(Array(timelineBars.enumerated()), id: \.offset) { index, bar in
                            Button {
                                selectedHighlightSegmentIndex = index
                                onSeekPreview(bar.segment.startSecond)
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
                            .accessibilityLabel("Highlight \(index + 1), starts at \(bar.segment.startSecond) seconds")
                        }
                    }
                }
                .frame(height: 44)
            }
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
