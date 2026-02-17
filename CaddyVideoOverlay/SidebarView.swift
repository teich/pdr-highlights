import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    var viewModel: AppViewModel
    @Binding var tableSelection: Set<String>
    @Binding var hoveredPathKey: String?

    var body: some View {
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
                        statusBadge(label: status.label, tint: status.tint)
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
}
