import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class AppViewModel: ObservableObject {
    @Published var selectedMode: ProcessingMode = .full
    @Published var droppedFiles: [URL] = []
    @Published var isDropTargeted = false
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var statusMessage = "Drop MP4 files to begin"
    @Published var activeFileName: String?
    @Published var extractionSteps: [ExtractionStepViewState] = ExtractionStepViewState.defaultSteps()
    @Published var decodedPreviewLines: [String] = []
    private let telemetryExtractor: TelemetryExtractionService = BasicTelemetryExtractionService()
    private let renderService: RenderService = PassthroughRenderService()

    func addDroppedURLs(_ urls: [URL]) {
        var collected: [URL] = []

        for url in urls {
            if url.hasDirectoryPath {
                collected.append(contentsOf: discoverMP4Files(in: url))
            } else if url.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame {
                collected.append(url)
            }
        }

        let deduped = dedupeByPath(droppedFiles + collected)
        droppedFiles = deduped.sorted { $0.lastPathComponent < $1.lastPathComponent }

        if collected.isEmpty {
            statusMessage = "No MP4 files found in drop"
        } else {
            statusMessage = "\(droppedFiles.count) file(s) ready"
        }
    }

    func clearFiles() {
        guard !isProcessing else { return }
        droppedFiles.removeAll()
        progress = 0
        statusMessage = "Drop MP4 files to begin"
    }

    func process() {
        processValidationOnly()
    }

    func processValidationOnly() {
        guard !isProcessing else { return }
        guard !droppedFiles.isEmpty else {
            statusMessage = "Drop at least one MP4 file first"
            return
        }

        Task {
            await runProcessing(for: droppedFiles, renderOutput: false)
        }
    }

    func processDebugCopy() {
        guard !isProcessing else { return }
        guard !droppedFiles.isEmpty else {
            statusMessage = "Drop at least one MP4 file first"
            return
        }

        if droppedFiles.count == 1 {
            processSingleFileDebugCopy()
        } else {
            processMultipleFilesDebugCopy()
        }
    }

    private func processSingleFileDebugCopy() {
        guard let input = droppedFiles.first else { return }

        let panel = NSSavePanel()
        panel.title = "Save Output"
        panel.nameFieldStringValue = selectedMode.defaultOutputName(for: input)
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let outputURL = panel.url else {
            statusMessage = "Debug copy cancelled"
            return
        }

        Task {
            await runProcessing(for: [input], singleOutputURL: outputURL, renderOutput: true)
        }
    }

    private func processMultipleFilesDebugCopy() {
        let panel = NSOpenPanel()
        panel.title = "Choose Output Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let outputDirectory = panel.url else {
            statusMessage = "Debug copy cancelled"
            return
        }

        Task {
            await runProcessing(for: droppedFiles, outputDirectory: outputDirectory, renderOutput: true)
        }
    }

    private func runProcessing(
        for inputs: [URL],
        singleOutputURL: URL? = nil,
        outputDirectory: URL? = nil,
        renderOutput: Bool
    ) async {
        isProcessing = true
        progress = 0
        extractionSteps = ExtractionStepViewState.defaultSteps()
        decodedPreviewLines = []
        activeFileName = nil

        defer {
            isProcessing = false
        }

        let total = Double(inputs.count)

        var successCount = 0
        var failureCount = 0

        for (index, input) in inputs.enumerated() {
            let sequence = index + 1
            activeFileName = input.lastPathComponent
            extractionSteps = ExtractionStepViewState.defaultSteps()
            decodedPreviewLines = []
            statusMessage = "Validating \(input.lastPathComponent) (\(sequence)/\(inputs.count))"

            let session: TelemetrySession
            do {
                session = try await telemetryExtractor.extract(
                    from: input,
                    onStep: { [weak self] update in
                        Task { @MainActor [weak self] in
                            self?.applyStepUpdate(update)
                        }
                    }
                )
            } catch {
                failureCount += 1
                statusMessage = "Skipped \(input.lastPathComponent): \(error.localizedDescription)"
                progress = Double(sequence) / total
                continue
            }

            decodedPreviewLines = [
                "samples=\(session.telemetrySampleCount) chunks=\(session.telemetryChunkCount)"
            ] + session.packetPreviewLines

            if renderOutput {
                statusMessage = "Debug copy \(input.lastPathComponent) (\(sequence)/\(inputs.count))"

                for step in 1...24 {
                    try? await Task.sleep(for: .milliseconds(70))
                    let itemProgress = Double(step) / 24.0
                    progress = (Double(index) + itemProgress) / total
                }

                let outputURL: URL
                if let singleOutputURL {
                    outputURL = singleOutputURL
                } else if let outputDirectory {
                    let requestedURL = outputDirectory.appendingPathComponent(
                        selectedMode.defaultOutputName(for: input)
                    )
                    outputURL = resolveUniqueOutputURL(requestedURL)
                } else {
                    let requestedURL = input.deletingLastPathComponent().appendingPathComponent(
                        selectedMode.defaultOutputName(for: input)
                    )
                    outputURL = resolveUniqueOutputURL(requestedURL)
                }

                do {
                    try await renderService.render(inputURL: input, outputURL: outputURL)
                    successCount += 1
                    statusMessage = "Wrote: \(outputURL.lastPathComponent)"
                } catch {
                    failureCount += 1
                    statusMessage = "Failed \(input.lastPathComponent): \(error.localizedDescription)"
                }
            } else {
                successCount += 1
                progress = Double(sequence) / total
                statusMessage = "Validated: \(input.lastPathComponent)"
            }
        }

        progress = 1
        if renderOutput {
            if failureCount == 0 {
                statusMessage = "Debug copy done: \(successCount) file(s)"
            } else {
                statusMessage = "Debug copy done: \(successCount) succeeded, \(failureCount) failed"
            }
        } else {
            if failureCount == 0 {
                statusMessage = "Validation done: \(successCount) file(s)"
            } else {
                statusMessage = "Validation done: \(successCount) passed, \(failureCount) failed"
            }
        }
    }

    private func discoverMP4Files(in directory: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )

        var results: [URL] = []
        while let next = enumerator?.nextObject() as? URL {
            if next.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame {
                results.append(next)
            }
        }
        return results
    }

    private func dedupeByPath(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var output: [URL] = []

        for url in urls {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                output.append(url)
            }
        }
        return output
    }

    private func applyStepUpdate(_ update: TelemetryStepUpdate) {
        guard let index = extractionSteps.firstIndex(where: { $0.step == update.step }) else { return }
        extractionSteps[index].state = update.state
        extractionSteps[index].detail = update.detail
    }

    private func resolveUniqueOutputURL(_ baseURL: URL) -> URL {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: baseURL.path) else {
            return baseURL
        }

        let folder = baseURL.deletingLastPathComponent()
        let ext = baseURL.pathExtension
        let stem = baseURL.deletingPathExtension().lastPathComponent

        var index = 2
        while true {
            let candidateName: String
            if ext.isEmpty {
                candidateName = "\(stem)-\(index)"
            } else {
                candidateName = "\(stem)-\(index).\(ext)"
            }

            let candidate = folder.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}

struct ExtractionStepViewState: Identifiable {
    let step: TelemetryExtractionStep
    var state: ProcessingStepState
    var detail: String

    var id: String { step.id }

    static func defaultSteps() -> [ExtractionStepViewState] {
        TelemetryExtractionStep.allCases.map {
            ExtractionStepViewState(step: $0, state: .pending, detail: "")
        }
    }
}
