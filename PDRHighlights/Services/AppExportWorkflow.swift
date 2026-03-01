import Foundation

@MainActor
struct ExportWorkflowHooks {
    let setStatusMessage: (String) -> Void
    let setProgress: (Double) -> Void
    let setActiveFileName: (String?) -> Void
    let setHighlightPreview: ([String], String) -> Void
}

struct ExportWorkflowCompletion {
    let title: String
    let message: String
    let outputURLs: [URL]
}

struct ExportWorkflowResult {
    let statusMessage: String
    let progress: Double?
    let completion: ExportWorkflowCompletion?
}

@MainActor
final class AppExportWorkflow {
    private let telemetrySessionProvider: any TelemetrySessionProviding
    private let exportService: any ExportServicing

    init(
        telemetrySessionProvider: any TelemetrySessionProviding,
        exportService: any ExportServicing
    ) {
        self.telemetrySessionProvider = telemetrySessionProvider
        self.exportService = exportService
    }

    func runFullExports(
        inputs: [URL],
        outputTarget: OutputTarget,
        overlayTimeOffsetMilliseconds: Double,
        hooks: ExportWorkflowHooks
    ) async -> ExportWorkflowResult {
        let total = max(1, inputs.count)
        let totalDouble = Double(total)
        var successCount = 0
        var failureCount = 0
        var exportedURLs: [URL] = []
        var usedOutputPaths: Set<String> = []
        var didCancel = false

        for (index, input) in inputs.enumerated() {
            if Task.isCancelled {
                didCancel = true
                break
            }

            let sequence = index + 1
            hooks.setActiveFileName(input.lastPathComponent)
            hooks.setStatusMessage("Processing \(input.lastPathComponent) (\(sequence)/\(inputs.count))")
            let fileBase = Double(index) / totalDouble
            let fileWeight = 1.0 / totalDouble

            do {
                try Task.checkCancellation()
                let outputURL = try exportService.buildOutputURL(
                    for: input,
                    mode: .full,
                    outputTarget: outputTarget,
                    isSingleInput: inputs.count == 1,
                    usedOutputPaths: &usedOutputPaths
                )
                let telemetry = try await telemetrySessionProvider.extractTelemetry(from: input, filterMode: .onlyBest)
                let overlayOptions = HighlightsOverlayOptions(
                    timeOffsetSeconds: overlayTimeOffsetMilliseconds / 1000.0,
                    debugHUDEnabled: false
                )
                try await exportService.exportFullVideoWithOverlay(
                    inputURL: input,
                    overlaySamplesByDecisecond: telemetry.overlaySamplesByDecisecond,
                    overlayOptions: overlayOptions,
                    outputURL: outputURL,
                    onProgress: { pct in
                        let bounded = min(1, max(0, pct))
                        Task { @MainActor in
                            hooks.setProgress(fileBase + (bounded * fileWeight))
                            hooks.setStatusMessage(
                                String(
                                    format: "Exporting %@ (%d/%d) %.0f%%",
                                    input.lastPathComponent,
                                    sequence,
                                    inputs.count,
                                    bounded * 100
                                )
                            )
                        }
                    }
                )
                try Task.checkCancellation()
                exportedURLs.append(outputURL)
                successCount += 1
                hooks.setProgress(Double(sequence) / totalDouble)
                hooks.setStatusMessage("Exported: \(outputURL.lastPathComponent)")
            } catch is CancellationError {
                didCancel = true
                break
            } catch {
                failureCount += 1
                hooks.setProgress(Double(sequence) / totalDouble)
                hooks.setStatusMessage("Skipped \(input.lastPathComponent): \(error.localizedDescription)")
            }
        }

        if didCancel || Task.isCancelled {
            if successCount > 0 {
                return ExportWorkflowResult(
                    statusMessage: "Export canceled after \(successCount) file(s)",
                    progress: nil,
                    completion: ExportWorkflowCompletion(
                        title: "Export Canceled",
                        message: "Canceled after exporting \(successCount) file(s).",
                        outputURLs: exportedURLs
                    )
                )
            }
            return ExportWorkflowResult(statusMessage: "Export canceled", progress: nil, completion: nil)
        }

        let finalStatus: String
        if failureCount == 0 {
            finalStatus = "Done: \(successCount) full file(s) exported"
        } else {
            finalStatus = "Done: \(successCount) exported, \(failureCount) failed"
        }

        let completion: ExportWorkflowCompletion?
        if successCount > 0 {
            completion = ExportWorkflowCompletion(
                title: "Export Complete",
                message: failureCount == 0
                    ? "Exported \(successCount) full video file(s)."
                    : "Exported \(successCount) file(s). \(failureCount) file(s) failed.",
                outputURLs: exportedURLs
            )
        } else {
            completion = nil
        }

        return ExportWorkflowResult(statusMessage: finalStatus, progress: 1, completion: completion)
    }

    func runHighlightsReelExport(
        inputs: [URL],
        outputTarget: OutputTarget,
        selectedHighlightFilterMode: HighlightFilterMode,
        overlayTimeOffsetMilliseconds: Double,
        isOverlayTimingDebugHUDEnabled: Bool,
        includedSegments: (URL, [PlannedSegment]) -> [PlannedSegment],
        hooks: ExportWorkflowHooks
    ) async -> ExportWorkflowResult {
        do {
            try Task.checkCancellation()
            let outputURL = try exportService.buildHighlightsReelOutputURL(from: outputTarget)
            var reelInputs: [HighlightsReelInput] = []
            var previewLines: [String] = []
            let overlayOptions = HighlightsOverlayOptions(
                timeOffsetSeconds: overlayTimeOffsetMilliseconds / 1000.0,
                debugHUDEnabled: isOverlayTimingDebugHUDEnabled
            )

            for (index, input) in inputs.enumerated() {
                try Task.checkCancellation()
                let sequence = index + 1
                hooks.setActiveFileName(input.lastPathComponent)
                hooks.setStatusMessage("Preparing \(input.lastPathComponent) (\(sequence)/\(inputs.count))")
                let scanProgress = Double(index) / Double(max(1, inputs.count))
                hooks.setProgress(0.05 + (scanProgress * 0.35))

                do {
                    let preview = try await telemetrySessionProvider.extractTelemetryForFilterWithTiering(
                        from: input,
                        filterMode: selectedHighlightFilterMode
                    )
                    let session = preview.session
                    let includedForInput = includedSegments(input, session.highlightSegments)
                    if !includedForInput.isEmpty {
                        reelInputs.append(
                            HighlightsReelInput(
                                inputURL: input,
                                highlightSegments: includedForInput,
                                overlaySamplesByDecisecond: session.overlaySamplesByDecisecond
                            )
                        )
                        previewLines.append("[\(input.lastPathComponent)]")
                        previewLines.append("Included \(includedForInput.count) of \(session.highlightSegments.count) highlight(s)")
                        previewLines.append(contentsOf: telemetrySessionProvider.renderPreviewLines(for: includedForInput))
                        previewLines.append("")
                    }
                } catch {
                    previewLines.append("[\(input.lastPathComponent)] Skipped: \(error.localizedDescription)")
                    previewLines.append("")
                }

                let completedProgress = Double(sequence) / Double(max(1, inputs.count))
                hooks.setProgress(0.05 + (completedProgress * 0.35))
                try Task.checkCancellation()
                await Task.yield()
            }

            hooks.setActiveFileName(nil)
            let previewText = previewLines.joined(separator: "\n")
            hooks.setProgress(0.45)

            try Task.checkCancellation()
            guard !reelInputs.isEmpty else {
                throw ExportError.noHighlightsSelected
            }

            hooks.setHighlightPreview(previewLines, previewText)
            try await exportService.exportHighlightsReel(
                inputs: reelInputs,
                overlayOptions: overlayOptions,
                outputURL: outputURL,
                onProgress: { pct in
                    let bounded = min(1, max(0, pct))
                    Task { @MainActor in
                        hooks.setProgress(0.45 + (bounded * 0.55))
                        hooks.setStatusMessage(String(format: "Exporting highlights reel %.0f%%", bounded * 100))
                    }
                }
            )

            try Task.checkCancellation()
            return ExportWorkflowResult(
                statusMessage: "Done: \(outputURL.lastPathComponent)",
                progress: 1,
                completion: ExportWorkflowCompletion(
                    title: "Highlights Reel Ready",
                    message: "Created one highlights reel from \(inputs.count) selected file(s).",
                    outputURLs: [outputURL]
                )
            )
        } catch is CancellationError {
            return ExportWorkflowResult(
                statusMessage: "Highlights reel export canceled",
                progress: nil,
                completion: nil
            )
        } catch {
            return ExportWorkflowResult(
                statusMessage: "Highlights reel failed: \(error.localizedDescription)",
                progress: 1,
                completion: nil
            )
        }
    }
}
