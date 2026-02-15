import Combine
import Foundation

@MainActor
final class AppViewModel: ObservableObject {
    @Published var selectedMode: ProcessingMode = .full
    @Published var droppedFiles: [URL] = []
    @Published var isDropTargeted = false
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var statusMessage = "Drop MP4 files to begin"
    @Published var activeFileName: String?
    @Published var resolvedChannelLines: [String] = []
    @Published var featureTimelineLines: [String] = []

    private let telemetryExtractor: TelemetryExtractionService = BasicTelemetryExtractionService()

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
        activeFileName = nil
        resolvedChannelLines = []
        featureTimelineLines = []
        statusMessage = "Drop MP4 files to begin"
    }

    func processValidationOnly() {
        guard !isProcessing else { return }
        guard !droppedFiles.isEmpty else {
            statusMessage = "Drop at least one MP4 file first"
            return
        }

        Task {
            await runExtraction(for: droppedFiles)
        }
    }

    private func runExtraction(for inputs: [URL]) async {
        isProcessing = true
        progress = 0
        activeFileName = nil
        resolvedChannelLines = []
        featureTimelineLines = []

        defer {
            isProcessing = false
        }

        let total = Double(inputs.count)
        var successCount = 0
        var failureCount = 0

        for (index, input) in inputs.enumerated() {
            let sequence = index + 1
            activeFileName = input.lastPathComponent
            resolvedChannelLines = []
            featureTimelineLines = []
            statusMessage = "Extracting features from \(input.lastPathComponent) (\(sequence)/\(inputs.count))"

            do {
                let session = try await telemetryExtractor.extract(from: input)
                resolvedChannelLines = session.resolvedChannelLines
                featureTimelineLines = session.featureTimelineLines

                successCount += 1
                progress = Double(sequence) / total
                statusMessage = "Feature timeline ready: \(input.lastPathComponent)"
            } catch {
                failureCount += 1
                progress = Double(sequence) / total
                statusMessage = "Skipped \(input.lastPathComponent): \(error.localizedDescription)"
            }
        }

        progress = 1
        if failureCount == 0 {
            statusMessage = "Done: \(successCount) file(s) extracted"
        } else {
            statusMessage = "Done: \(successCount) succeeded, \(failureCount) failed"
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
}
