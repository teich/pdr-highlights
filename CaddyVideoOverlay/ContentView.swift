import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("CaddyVideoOverlay")
                    .font(.largeTitle.weight(.semibold))

                Text("Drop one or more MP4 files, choose mode, then process.")
                    .foregroundStyle(.secondary)

                dropZone

                modeRow

                filesList

                progressSection

                stepChecklist

                decodedPreview

                actionRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .frame(minWidth: 760, minHeight: 580)
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(viewModel.isDropTargeted ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(viewModel.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 2, dash: [7]))
            )
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 28, weight: .medium))
                    Text("Drag MP4 files here")
                        .font(.headline)
                    Text("Folders are accepted and scanned for .mp4 files")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 170)
            .dropDestination(for: URL.self, action: { dropped, _ in
                viewModel.addDroppedURLs(dropped)
                return true
            }, isTargeted: { targeted in
                viewModel.isDropTargeted = targeted
            })
    }

    private var modeRow: some View {
        HStack {
            Text("Mode")
                .font(.headline)

            Picker("Mode", selection: $viewModel.selectedMode) {
                ForEach(ProcessingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 280)

            Spacer()
        }
    }

    private var filesList: some View {
        GroupBox("Files (\(viewModel.droppedFiles.count))") {
            if viewModel.droppedFiles.isEmpty {
                Text("No files dropped yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } else {
                List(viewModel.droppedFiles, id: \.path) { url in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.lastPathComponent)
                        Text(url.deletingLastPathComponent().path(percentEncoded: false))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(minHeight: 190)
            }
        }
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: viewModel.progress)
            Text(viewModel.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var stepChecklist: some View {
        GroupBox("Processing Steps") {
            VStack(alignment: .leading, spacing: 8) {
                Text(viewModel.activeFileName.map { "Current: \($0)" } ?? "Current: none")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                ForEach(viewModel.extractionSteps) { item in
                    HStack(alignment: .top, spacing: 10) {
                        stepIcon(for: item.state)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.step.title)
                                .font(.subheadline.weight(.medium))
                            if !item.detail.isEmpty {
                                Text(item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    private var decodedPreview: some View {
        GroupBox("Decoded Payload Preview") {
            if viewModel.decodedPreviewLines.isEmpty {
                Text("No preview yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Spacer()
                        Button("Copy") {
                            copyDecodedPreviewToClipboard()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(viewModel.decodedPreviewLines.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(.caption, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 90, maxHeight: 180)
                    .textSelection(.enabled)
                }
            }
        }
    }

    private var actionRow: some View {
        HStack {
            Button("Clear") {
                viewModel.clearFiles()
            }
            .disabled(viewModel.droppedFiles.isEmpty || viewModel.isProcessing)

            Spacer()

            Button("Process") {
                viewModel.processValidationOnly()
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.droppedFiles.isEmpty || viewModel.isProcessing)

            Button("Debug Copy") {
                viewModel.processDebugCopy()
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.droppedFiles.isEmpty || viewModel.isProcessing)
        }
    }

    @ViewBuilder
    private func stepIcon(for state: ProcessingStepState) -> some View {
        switch state {
        case .pending:
            Image(systemName: "circle")
                .foregroundStyle(.secondary)
        case .running:
            ProgressView()
                .controlSize(.small)
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private func copyDecodedPreviewToClipboard() {
        let text = viewModel.decodedPreviewLines.joined(separator: "\n")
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
