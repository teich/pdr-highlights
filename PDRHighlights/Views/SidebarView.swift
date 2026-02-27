import AppKit
import SwiftUI

struct SidebarView: View {
    var viewModel: AppViewModel
    @Binding var tableSelection: Set<String>
    @Binding var hoveredPathKey: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TriStateCheckbox(state: masterCheckboxState) { includeAll in
                    if includeAll {
                        viewModel.selectAll()
                    } else {
                        viewModel.deselectAll()
                    }
                }
                .frame(width: 24, height: 24)
                .disabled(viewModel.droppedFiles.isEmpty || viewModel.isBetaExpired)

                Text("Include In Export")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Text("\(viewModel.selectedFilePathKeys.count)/\(viewModel.droppedFiles.filter { !$0.isFailed }.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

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
            .onKeyPress(.space) {
                guard !viewModel.isBetaExpired else { return .ignored }
                guard let focusedPathKey = tableSelection.first else { return .ignored }
                viewModel.toggleSelectedFilePathKey(focusedPathKey)
                return .handled
            }

            Divider()

            HStack {
                Button {
                    chooseFiles()
                } label: {
                    Label("Add Files", systemImage: "plus")
                }
                .disabled(viewModel.isBetaExpired)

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
            guard !viewModel.isBetaExpired else { return false }
            viewModel.addDroppedURLs(dropped)
            return true
        }, isTargeted: { targeted in
            viewModel.isDropTargeted = targeted
        })
        .overlay {
            if viewModel.isBetaExpired {
                ContentUnavailableView(
                    "Beta Expired",
                    systemImage: "hourglass.bottomhalf.filled",
                    description: Text(viewModel.betaExpirationMessage)
                )
                .padding()
            } else if viewModel.droppedFiles.isEmpty {
                ContentUnavailableView(
                    "No Files Yet",
                    systemImage: "film.stack",
                    description: Text("Drop MP4 files here or use Add Files")
                )
                .padding()
            }
        }
    }

    private var masterCheckboxState: NSControl.StateValue {
        let selectableCount = viewModel.droppedFiles.filter { !$0.isFailed }.count
        let selected = viewModel.selectedFilePathKeys.count

        if selectableCount == 0 || selected == 0 {
            return .off
        }
        if selected >= selectableCount {
            return .on
        }
        return .mixed
    }

    private func sidebarSection(title: String, files: [DroppedFileItem]) -> some View {
        Section {
            ForEach(files) { file in
                sidebarRow(for: file)
                    .tag(file.pathKey)
                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(
                                Color.secondary.opacity(
                                    hoveredPathKey == file.pathKey && !tableSelection.contains(file.pathKey) ? 0.10 : 0.0
                                )
                            )
                    )
            }
        } header: {
            Text("\(title) (\(files.count))")
                .padding(.bottom, 4)
        }
    }

    private func sidebarRow(for file: DroppedFileItem) -> some View {
        return HStack(alignment: .center, spacing: 10) {
            Button {
                viewModel.toggleSelectedFilePathKey(file.pathKey)
            } label: {
                Image(systemName: viewModel.selectedFilePathKeys.contains(file.pathKey) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(
                        file.isFailed
                            ? Color.secondary.opacity(0.35)
                            : viewModel.selectedFilePathKeys.contains(file.pathKey) ? Color.accentColor : Color.secondary
                    )
            }
            .buttonStyle(.plain)
            .frame(width: 24, height: 40, alignment: .center)
            .disabled(file.isFailed)
            .disabled(file.isFailed || viewModel.isBetaExpired)
            .accessibilityLabel(viewModel.selectedFilePathKeys.contains(file.pathKey) ? "Deselect \(file.fileName)" : "Select \(file.fileName)")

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
                    if let status = statusBadgeModel(for: file) {
                        statusBadge(label: status.label, tint: status.tint)
                            .accessibilityLabel("Status: \(status.label)")
                            .transition(.opacity.combined(with: .scale))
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
        .frame(maxWidth: .infinity, alignment: .leading)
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
            let targetPathKeys = contextTargetPathKeys(for: file.pathKey)

            Button(contextActionTitle(single: "Reveal In Finder", plural: "Reveal in Finder", count: targetPathKeys.count)) {
                revealFilesInFinder(pathKeys: targetPathKeys)
            }
            Button(contextActionTitle(single: "Re-Analyze", plural: "Re-Analyze Selected", count: targetPathKeys.count)) {
                reanalyzeFiles(pathKeys: targetPathKeys)
            }
            .disabled(viewModel.isBetaExpired)
            Divider()
            Button(contextActionTitle(single: "Remove", plural: "Remove Selected", count: targetPathKeys.count), role: .destructive) {
                removeFiles(pathKeys: targetPathKeys)
            }
        }
    }

    private func contextTargetPathKeys(for clickedPathKey: String) -> [String] {
        let selected = tableSelection
        if selected.contains(clickedPathKey), !selected.isEmpty {
            return orderedPathKeys(from: selected)
        }
        return [clickedPathKey]
    }

    private func orderedPathKeys(from pathKeys: Set<String>) -> [String] {
        let rankByPath = Dictionary(uniqueKeysWithValues: viewModel.droppedFiles.enumerated().map { ($0.element.pathKey, $0.offset) })
        return pathKeys.sorted { (rankByPath[$0] ?? .max) < (rankByPath[$1] ?? .max) }
    }

    private func revealFilesInFinder(pathKeys: [String]) {
        let pathSet = Set(pathKeys)
        let urls = viewModel.droppedFiles
            .filter { pathSet.contains($0.pathKey) }
            .map(\.url)
        viewModel.revealInFinder(urls: urls)
    }

    private func reanalyzeFiles(pathKeys: [String]) {
        for pathKey in pathKeys {
            viewModel.reanalyzeFile(pathKey: pathKey)
        }
    }

    private func removeFiles(pathKeys: [String]) {
        for pathKey in pathKeys {
            viewModel.removeFile(pathKey: pathKey)
        }
    }

    private func contextActionTitle(single: String, plural: String, count: Int) -> String {
        count > 1 ? "\(plural) (\(count))" : single
    }

    private func chooseFiles() {
        viewModel.chooseAndAddFiles()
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

    private func statusBadgeModel(for file: DroppedFileItem) -> (label: String, tint: Color)? {
        switch file.quickScanStatus {
        case .pending:
            return ("Queued", .secondary)
        case .scanning:
            return ("Scanning", .orange)
        case .done:
            return nil
        case .failed:
            return (file.failureReasonUserFacing, .red)
        }
    }
}

private struct TriStateCheckbox: NSViewRepresentable {
    var state: NSControl.StateValue
    var onToggle: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onToggle: onToggle)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator, action: #selector(Coordinator.handleToggle(_:)))
        button.allowsMixedState = true
        button.state = state
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.onToggle = onToggle
        if nsView.state != state {
            nsView.state = state
        }
    }

    final class Coordinator: NSObject {
        var onToggle: (Bool) -> Void

        init(onToggle: @escaping (Bool) -> Void) {
            self.onToggle = onToggle
        }

        @objc func handleToggle(_ sender: NSButton) {
            onToggle(sender.state == .on)
        }
    }
}
