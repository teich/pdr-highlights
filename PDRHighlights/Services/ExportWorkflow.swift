import Foundation
import PDRCore

/// Runs one export (full-per-file or highlights reel) and reports progress in order on the main actor.
@MainActor
final class ExportWorkflow {
    enum Update: Equatable {
        case status(String)
        case progress(Double)
        case activeFile(String?)
    }

    struct Result {
        let statusMessage: String
        let progress: Double?
        let completion: ProcessingCompletionSummary?
    }

    typealias AnalysisProvider = (URL) async throws -> FileAnalysis

    private let exporter: any ExportServicing
    private let outputPaths: OutputPathService

    init(exporter: any ExportServicing, outputPaths: OutputPathService = OutputPathService()) {
        self.exporter = exporter
        self.outputPaths = outputPaths
    }

    func runFullExports(
        inputs: [URL],
        outputFolder: URL,
        overlayOptions: HighlightsOverlayOptions,
        analysis: AnalysisProvider,
        onUpdate: @escaping @MainActor (Update) -> Void
    ) async -> Result {
        let total = Double(max(1, inputs.count))
        var exportedURLs: [URL] = []
        var failureCount = 0
        var usedOutputPaths: Set<String> = []
        var didCancel = false

        for (index, input) in inputs.enumerated() {
            if Task.isCancelled {
                didCancel = true
                break
            }

            let sequence = index + 1
            let fileBase = Double(index) / total
            onUpdate(.activeFile(input.lastPathComponent))
            onUpdate(.status("Processing \(input.lastPathComponent) (\(sequence)/\(inputs.count))"))

            do {
                let outputURL = outputPaths.uniqueOutputURL(
                    for: input,
                    mode: .full,
                    in: outputFolder,
                    usedOutputPaths: &usedOutputPaths
                )
                let fileAnalysis = try await analysis(input)
                try Task.checkCancellation()
                try await reportingProgress({ onProgress in
                    try await self.exporter.exportFullVideoWithOverlay(
                        inputURL: input,
                        overlaySamplesByDecisecond: fileAnalysis.overlaySamplesByDecisecond,
                        overlayOptions: overlayOptions,
                        outputURL: outputURL,
                        onProgress: onProgress
                    )
                }, onProgress: { pct in
                    onUpdate(.progress(fileBase + pct / total))
                    onUpdate(.status(String(
                        format: "Exporting %@ (%d/%d) %.0f%%",
                        input.lastPathComponent,
                        sequence,
                        inputs.count,
                        pct * 100
                    )))
                })
                try Task.checkCancellation()
                exportedURLs.append(outputURL)
                onUpdate(.progress(Double(sequence) / total))
                onUpdate(.status("Exported: \(outputURL.lastPathComponent)"))
            } catch is CancellationError {
                didCancel = true
                break
            } catch {
                failureCount += 1
                onUpdate(.progress(Double(sequence) / total))
                onUpdate(.status("Skipped \(input.lastPathComponent): \(error.localizedDescription)"))
            }
        }

        let successCount = exportedURLs.count
        if didCancel || Task.isCancelled {
            guard successCount > 0 else {
                return Result(statusMessage: "Export canceled", progress: nil, completion: nil)
            }
            return Result(
                statusMessage: "Export canceled after \(successCount) file(s)",
                progress: nil,
                completion: ProcessingCompletionSummary(
                    title: "Export Canceled",
                    message: "Canceled after exporting \(successCount) file(s).",
                    outputURLs: exportedURLs
                )
            )
        }

        let statusMessage = failureCount == 0
            ? "Done: \(successCount) full file(s) exported"
            : "Done: \(successCount) exported, \(failureCount) failed"
        let completion = successCount == 0 ? nil : ProcessingCompletionSummary(
            title: "Export Complete",
            message: failureCount == 0
                ? "Exported \(successCount) full video file(s)."
                : "Exported \(successCount) file(s). \(failureCount) file(s) failed.",
            outputURLs: exportedURLs
        )
        return Result(statusMessage: statusMessage, progress: 1, completion: completion)
    }

    func runHighlightsReelExport(
        inputs: [URL],
        outputFolder: URL,
        filterMode: HighlightFilterMode,
        overlayOptions: HighlightsOverlayOptions,
        analysis: AnalysisProvider,
        includedSegments: (URL, [PlannedSegment]) -> [PlannedSegment],
        onUpdate: @escaping @MainActor (Update) -> Void
    ) async -> Result {
        do {
            let total = Double(max(1, inputs.count))
            var reelInputs: [HighlightsReelInput] = []

            for (index, input) in inputs.enumerated() {
                try Task.checkCancellation()
                onUpdate(.activeFile(input.lastPathComponent))
                onUpdate(.status("Preparing \(input.lastPathComponent) (\(index + 1)/\(inputs.count))"))
                onUpdate(.progress(0.05 + Double(index) / total * 0.35))

                // A file that fails analysis is skipped; the reel is built from the rest.
                if let fileAnalysis = try? await analysis(input) {
                    let segments = includedSegments(input, fileAnalysis.highlights(for: filterMode))
                    if !segments.isEmpty {
                        reelInputs.append(HighlightsReelInput(
                            inputURL: input,
                            highlightSegments: segments,
                            overlaySamplesByDecisecond: fileAnalysis.overlaySamplesByDecisecond
                        ))
                    }
                }
                onUpdate(.progress(0.05 + Double(index + 1) / total * 0.35))
            }

            onUpdate(.activeFile(nil))
            try Task.checkCancellation()
            guard !reelInputs.isEmpty else {
                throw ExportError.noHighlightsSelected
            }

            // Name the file only now, so a file created meanwhile in the folder is not overwritten.
            let outputURL = outputPaths.uniqueHighlightsReelURL(for: inputs, in: outputFolder)
            onUpdate(.progress(0.45))
            try await reportingProgress({ onProgress in
                try await self.exporter.exportHighlightsReel(
                    inputs: reelInputs,
                    overlayOptions: overlayOptions,
                    outputURL: outputURL,
                    onProgress: onProgress
                )
            }, onProgress: { pct in
                onUpdate(.progress(0.45 + pct * 0.55))
                onUpdate(.status(String(format: "Exporting highlights reel %.0f%%", pct * 100)))
            })
            try Task.checkCancellation()

            return Result(
                statusMessage: "Done: \(outputURL.lastPathComponent)",
                progress: 1,
                completion: ProcessingCompletionSummary(
                    title: "Highlights Reel Ready",
                    message: "Created one highlights reel from \(inputs.count) selected file(s).",
                    outputURLs: [outputURL]
                )
            )
        } catch is CancellationError {
            return Result(statusMessage: "Highlights reel export canceled", progress: nil, completion: nil)
        } catch {
            return Result(statusMessage: "Highlights reel failed: \(error.localizedDescription)", progress: 1, completion: nil)
        }
    }

    /// Exporters report progress from background threads. Funnel it through a stream and drain
    /// the stream before returning, so no stale progress update can land after the final status.
    private func reportingProgress(
        _ operation: (@escaping @Sendable (Double) -> Void) async throws -> Void,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let (stream, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let consumer = Task { @MainActor in
            for await value in stream {
                onProgress(min(1, max(0, value)))
            }
        }

        do {
            try await operation { continuation.yield($0) }
        } catch {
            continuation.finish()
            await consumer.value
            throw error
        }
        continuation.finish()
        await consumer.value
    }
}
