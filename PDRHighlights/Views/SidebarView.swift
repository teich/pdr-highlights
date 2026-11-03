import AppKit
import PDRCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    var viewModel: AppViewModel
    @State private var hoveredFileID: FileItem.ID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TriStateCheckbox(state: masterCheckboxState) { includeAll in
                    if includeAll {
                        viewModel.includeAll()
                    } else {
                        viewModel.excludeAll()
                    }
                }
                .frame(width: 24, height: 24)
                .disabled(viewModel.files.isEmpty || viewModel.isBetaExpired)

                Text("Include In Export")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Text("\(viewModel.includedFileCount)/\(viewModel.includableFiles.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            List(selection: sidebarSelection) {
                if !viewModel.readyFiles.isEmpty {
                    sidebarSection(title: "Processed", files: viewModel.readyFiles)
                }
                if !viewModel.analyzingFiles.isEmpty {
                    sidebarSection(title: "Processing", files: viewModel.analyzingFiles)
                }
                if !viewModel.queuedFiles.isEmpty {
                    sidebarSection(title: "Pending", files: viewModel.queuedFiles)
                }
                if !viewModel.failedFiles.isEmpty {
                    sidebarSection(title: "Skipped", files: viewModel.failedFiles)
                }
            }
            .listStyle(.sidebar)
            .onKeyPress(.space) {
                guard !viewModel.isBetaExpired else { return .ignored }
                guard let focused = viewModel.primaryFile, viewModel.sidebarSelection.contains(focused.id) else { return .ignored }
                viewModel.toggleIncluded(focused.id)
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
                .disabled(viewModel.files.isEmpty || viewModel.isProcessing)
            }
            .padding(12)
        }
        .navigationSplitViewColumnWidth(min: 300, ideal: 340)
        .fileImporter(
            isPresented: Binding(
                get: { viewModel.isAddFilesDialogPresented },
                set: { viewModel.isAddFilesDialogPresented = $0 }
            ),
            allowedContentTypes: [.mpeg4Movie, .folder],
            allowsMultipleSelection: true
        ) { result in
            viewModel.handleAddFilesDialogResult(result)
        }
        .fileDialogMessage("Choose MP4 files or folders containing them")
        .fileDialogConfirmationLabel("Add")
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
            } else if viewModel.files.isEmpty {
                ContentUnavailableView(
                    "No Files Yet",
                    systemImage: "film.stack",
                    description: Text("Drop MP4 files here or use Add Files")
                )
                .padding()
            }
        }
    }

    private var sidebarSelection: Binding<Set<FileItem.ID>> {
        Binding(
            get: { viewModel.sidebarSelection },
            set: { viewModel.sidebarSelection = $0 }
        )
    }

    private var masterCheckboxState: NSControl.StateValue {
        let selectableCount = viewModel.includableFiles.count
        let selected = viewModel.includedFileCount

        if selectableCount == 0 || selected == 0 {
            return .off
        }
        if selected >= selectableCount {
            return .on
        }
        return .mixed
    }

    private func sidebarSection(title: String, files: [FileItem]) -> some View {
        Section {
            ForEach(files) { file in
                sidebarRow(for: file)
                    .tag(file.id)
                    .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(
                                Color.secondary.opacity(
                                    hoveredFileID == file.id && !viewModel.sidebarSelection.contains(file.id) ? 0.10 : 0.0
                                )
                            )
                    )
            }
        } header: {
            Text("\(title) (\(files.count))")
                .padding(.bottom, 4)
        }
    }

    private func sidebarRow(for file: FileItem) -> some View {
        return HStack(alignment: .center, spacing: 10) {
            Button {
                viewModel.toggleIncluded(file.id)
            } label: {
                Image(systemName: file.isIncluded ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(
                        file.isFailed
                            ? Color.secondary.opacity(0.35)
                            : file.isIncluded ? Color.accentColor : Color.secondary
                    )
            }
            .buttonStyle(.plain)
            .frame(width: 24, height: 40, alignment: .center)
            .disabled(file.isFailed || viewModel.isBetaExpired)
            .accessibilityLabel(file.isIncluded ? "Deselect \(file.fileName)" : "Select \(file.fileName)")

            Group {
                if let thumbnail = file.thumbnail {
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

                Text(file.statsSummary)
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
                hoveredFileID = file.id
            } else if hoveredFileID == file.id {
                hoveredFileID = nil
            }
        }
        .contextMenu {
            let targets = contextTargets(for: file.id)

            Button(contextActionTitle(single: "Reveal In Finder", plural: "Reveal in Finder", count: targets.count)) {
                viewModel.revealInFinder(urls: viewModel.files.filter { targets.contains($0.id) }.map(\.url))
            }
            Button(contextActionTitle(single: "Re-Analyze", plural: "Re-Analyze Selected", count: targets.count)) {
                viewModel.reanalyze(ids: targets)
            }
            .disabled(viewModel.isBetaExpired)
            Divider()
            Button(contextActionTitle(single: "Remove", plural: "Remove Selected", count: targets.count), role: .destructive) {
                viewModel.removeFiles(ids: targets)
            }
        }
    }

    /// A right-click acts on the whole highlighted selection when the clicked row is part of it.
    private func contextTargets(for clickedID: FileItem.ID) -> Set<FileItem.ID> {
        viewModel.sidebarSelection.contains(clickedID) ? viewModel.sidebarSelection : [clickedID]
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

    private func statusBadgeModel(for file: FileItem) -> (label: String, tint: Color)? {
        switch file.status {
        case .queued:
            return ("Queued", .secondary)
        case .analyzing:
            return ("Scanning", .orange)
        case .ready:
            return nil
        case let .failed(error):
            return (error.userFacingReason, .red)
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
