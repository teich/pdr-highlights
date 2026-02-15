import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = AppViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("CaddyVideoOverlay")
                    .font(.largeTitle.weight(.semibold))

                Text("Drop one or more MP4 files, choose mode, then extract telemetry features.")
                    .foregroundStyle(.secondary)

                dropZone
                modeRow
                filesList
                progressSection
                resolvedChannelsPanel
                featureTimelinePanel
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

    private var resolvedChannelsPanel: some View {
        GroupBox("Resolved Required Channels") {
            if viewModel.resolvedChannelLines.isEmpty {
                Text("No channel resolution yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Spacer()
                        Button("Copy") {
                            copyResolvedChannelsToClipboard()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ScrollView {
                        Text(viewModel.resolvedChannelLines.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 80, maxHeight: 150)
                    .textSelection(.enabled)
                }
            }
        }
    }

    private var featureTimelinePanel: some View {
        GroupBox("Feature Timeline Preview") {
            if viewModel.featureTimelineLines.isEmpty {
                Text("No feature timeline yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Spacer()
                        Button("Copy") {
                            copyFeatureTimelineToClipboard()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ScrollView {
                        Text(viewModel.featureTimelineLines.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 120, maxHeight: 260)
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
        }
    }

    private func copyResolvedChannelsToClipboard() {
        let text = viewModel.resolvedChannelLines.joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func copyFeatureTimelineToClipboard() {
        let text = viewModel.featureTimelineLines.joined(separator: "\n")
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
