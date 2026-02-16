import AVFoundation
import Combine
import Foundation
import AppKit
import CoreImage

@MainActor
final class AppViewModel: ObservableObject {
    @Published var selectedMode: ProcessingMode = .full
    @Published var droppedFiles: [URL] = []
    @Published var isDropTargeted = false
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var statusMessage = "Drop MP4 files to begin"
    @Published var activeFileName: String?
    @Published var highlightSegmentLines: [String] = []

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
        highlightSegmentLines = []
        statusMessage = "Drop MP4 files to begin"
    }

    func process() {
        guard !isProcessing else { return }
        guard !droppedFiles.isEmpty else {
            statusMessage = "Drop at least one MP4 file first"
            return
        }

        guard let outputTarget = chooseOutputTarget(for: droppedFiles, mode: selectedMode) else {
            statusMessage = "Export canceled"
            return
        }

        Task {
            await runProcessing(for: droppedFiles, mode: selectedMode, outputTarget: outputTarget)
        }
    }

    private func runProcessing(for inputs: [URL], mode: ProcessingMode, outputTarget: OutputTarget) async {
        isProcessing = true
        progress = 0
        activeFileName = nil
        highlightSegmentLines = []

        defer {
            isProcessing = false
        }

        let total = Double(inputs.count)
        var successCount = 0
        var failureCount = 0

        for (index, input) in inputs.enumerated() {
            let sequence = index + 1
            activeFileName = input.lastPathComponent
            statusMessage = "Processing \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
            let fileBase = Double(index) / total
            let fileWeight = 1.0 / total

            do {
                let outputURL = try buildOutputURL(for: input, mode: mode, outputTarget: outputTarget, isSingleInput: inputs.count == 1)

                switch mode {
                case .highlights:
                    statusMessage = "Analyzing highlights \(input.lastPathComponent) (\(sequence)/\(inputs.count))"
                    let session = try await telemetryExtractor.extract(from: input)
                    highlightSegmentLines = session.highlightSegmentLines
                    guard !session.highlightSegments.isEmpty else {
                        throw ExportError.noHighlightsSelected
                    }
                    try await exportHighlightsVideo(
                        inputURL: input,
                        segments: session.highlightSegments,
                        overlaySamplesByDecisecond: session.overlaySamplesByDecisecond,
                        outputURL: outputURL,
                        onProgress: { [weak self] pct in
                            self?.updateExportProgress(
                                fileProgress: pct,
                                inputName: input.lastPathComponent,
                                sequence: sequence,
                                totalInputs: inputs.count,
                                base: fileBase,
                                weight: fileWeight
                            )
                        }
                    )

                case .full:
                    highlightSegmentLines = []
                    try await exportFullVideo(
                        inputURL: input,
                        outputURL: outputURL,
                        onProgress: { [weak self] pct in
                            self?.updateExportProgress(
                                fileProgress: pct,
                                inputName: input.lastPathComponent,
                                sequence: sequence,
                                totalInputs: inputs.count,
                                base: fileBase,
                                weight: fileWeight
                            )
                        }
                    )
                }

                successCount += 1
                progress = Double(sequence) / total
                statusMessage = "Exported: \(outputURL.lastPathComponent)"
            } catch {
                failureCount += 1
                progress = Double(sequence) / total
                statusMessage = "Skipped \(input.lastPathComponent): \(error.localizedDescription)"
            }
        }

        progress = 1
        if failureCount == 0 {
            statusMessage = "Done: \(successCount) file(s) exported"
        } else {
            statusMessage = "Done: \(successCount) exported, \(failureCount) failed"
        }
    }

    private func updateExportProgress(
        fileProgress: Double,
        inputName: String,
        sequence: Int,
        totalInputs: Int,
        base: Double,
        weight: Double
    ) {
        let bounded = min(1, max(0, fileProgress))
        progress = base + (bounded * weight)
        statusMessage = String(
            format: "Exporting %@ (%d/%d) %.0f%%",
            inputName,
            sequence,
            totalInputs,
            bounded * 100
        )
    }

    private func exportFullVideo(
        inputURL: URL,
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        let preset = AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ExportError.exportSessionUnavailable
        }

        session.shouldOptimizeForNetworkUse = false
        let outputType: AVFileType = session.supportedFileTypes.contains(.mp4)
            ? .mp4
            : (session.supportedFileTypes.first ?? .mp4)

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    private func exportHighlightsVideo(
        inputURL: URL,
        segments: [PlannedSegment],
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample],
        outputURL: URL,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: inputURL)
        let duration = try await asset.load(.duration)

        let sourceVideoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = sourceVideoTracks.first else {
            throw ExportError.missingVideoTrack
        }
        let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ExportError.compositionTrackFailed
        }
        compositionVideo.preferredTransform = try await sourceVideo.load(.preferredTransform)

        let compositionAudio: AVMutableCompositionTrack?
        if sourceAudio != nil {
            compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        } else {
            compositionAudio = nil
        }

        var cursor = CMTime.zero
        var timelineSegments: [HighlightTimelineSegment] = []
        for segment in segments {
            let start = CMTime(seconds: Double(segment.startSecond), preferredTimescale: 600)
            let endInclusive = CMTime(seconds: Double(segment.endSecond + 1), preferredTimescale: 600)
            let clampedStart = CMTimeMaximum(.zero, CMTimeMinimum(start, duration))
            let clampedEnd = CMTimeMaximum(clampedStart, CMTimeMinimum(endInclusive, duration))
            let range = CMTimeRange(start: clampedStart, end: clampedEnd)
            if range.duration <= .zero { continue }

            let outputStart = cursor
            try compositionVideo.insertTimeRange(range, of: sourceVideo, at: cursor)
            if let sourceAudio, let compositionAudio {
                try compositionAudio.insertTimeRange(range, of: sourceAudio, at: cursor)
            }
            cursor = cursor + range.duration
            timelineSegments.append(
                HighlightTimelineSegment(
                    outputStartSeconds: outputStart.seconds,
                    outputEndSeconds: cursor.seconds,
                    sourceStartSeconds: Double(segment.startSecond)
                )
            )
        }

        if cursor <= .zero {
            throw ExportError.noHighlightsSelected
        }

        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.exportSessionUnavailable
        }

        session.shouldOptimizeForNetworkUse = false
        let outputType: AVFileType = session.supportedFileTypes.contains(.mp4)
            ? .mp4
            : (session.supportedFileTypes.first ?? .mp4)

        session.videoComposition = try await buildHighlightOverlayComposition(
            asset: composition,
            timelineSegments: timelineSegments,
            overlaySamplesByDecisecond: overlaySamplesByDecisecond
        )

        try await export(session, to: outputURL, as: outputType, onProgress: onProgress)
    }

    private func buildHighlightOverlayComposition(
        asset: AVAsset,
        timelineSegments: [HighlightTimelineSegment],
        overlaySamplesByDecisecond: [Int: OverlayTelemetrySample]
    ) async throws -> AVVideoComposition {
        try await AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let sourceImage = request.sourceImage
            let outputSeconds = request.compositionTime.seconds

            guard let sourceSeconds = Self.mapSourceSeconds(
                forOutputSeconds: outputSeconds,
                timelineSegments: timelineSegments
            ),
            let sample = Self.sampleAtSourceSeconds(
                sourceSeconds,
                from: overlaySamplesByDecisecond
            )
            else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            guard let hud = Self.renderOverlayImage(sample: sample, extent: sourceImage.extent) else {
                request.finish(with: sourceImage, context: nil)
                return
            }

            request.finish(with: hud.composited(over: sourceImage), context: nil)
        })
    }

    private nonisolated static func mapSourceSeconds(
        forOutputSeconds outputSeconds: Double,
        timelineSegments: [HighlightTimelineSegment]
    ) -> Double? {
        for segment in timelineSegments {
            if outputSeconds >= segment.outputStartSeconds, outputSeconds < segment.outputEndSeconds {
                let offset = max(0, outputSeconds - segment.outputStartSeconds)
                return segment.sourceStartSeconds + offset
            }
        }
        return nil
    }

    private nonisolated static func sampleAtSourceSeconds(
        _ sourceSeconds: Double,
        from samplesByDecisecond: [Int: OverlayTelemetrySample]
    ) -> OverlayTelemetrySample? {
        let scaled = max(0, sourceSeconds * 10.0)
        let lowerTick = Int(floor(scaled))
        let upperTick = lowerTick + 1
        let t = scaled - Double(lowerTick)

        if let lower = samplesByDecisecond[lowerTick], let upper = samplesByDecisecond[upperTick] {
            return OverlayTelemetrySample(
                speedMps: lower.speedMps + (upper.speedMps - lower.speedMps) * t,
                throttle: lower.throttle + (upper.throttle - lower.throttle) * t,
                brake: lower.brake + (upper.brake - lower.brake) * t,
                rpm: lower.rpm + (upper.rpm - lower.rpm) * t,
                latG: lower.latG + (upper.latG - lower.latG) * t,
                lonG: lower.lonG + (upper.lonG - lower.lonG) * t,
                steeringDeg: lower.steeringDeg + (upper.steeringDeg - lower.steeringDeg) * t
            )
        }
        if let lower = samplesByDecisecond[lowerTick] { return lower }
        if let upper = samplesByDecisecond[upperTick] { return upper }
        return nil
    }

    private nonisolated static func renderOverlayImage(sample: OverlayTelemetrySample, extent: CGRect) -> CIImage? {
        let mph = max(0, sample.speedMps * 2.2369362921)
        let rpm = max(0, sample.rpm)
        let redline = 6500.0
        let maxRPM = 7000.0
        let rpmRatio = min(1, rpm / maxRPM)
        let steeringDeg = min(540, max(-540, sample.steeringDeg))

        let uiLeft: CGFloat = 26
        let uiRight: CGFloat = extent.width - 26
        let topY = extent.height - 26
        let bottomY: CGFloat = 26

        var hud = CIImage.empty()

        // Top-right brake and throttle bars.
        let meterW: CGFloat = 90
        let meterH: CGFloat = 14
        let meterGap: CGFloat = 6
        let meterX = uiRight - meterW - 12
        let topStackY = topY - 170
        for i in 0..<5 {
            let y = topStackY + CGFloat(i) * (meterH + meterGap)
            let brkBg = CIImage(color: CIColor(red: 0.4, green: 0.1, blue: 0.1, alpha: 0.35))
                .cropped(to: CGRect(x: meterX - meterW - 12, y: y, width: meterW, height: meterH))
            let thrBg = CIImage(color: CIColor(red: 0.1, green: 0.4, blue: 0.1, alpha: 0.35))
                .cropped(to: CGRect(x: meterX, y: y, width: meterW, height: meterH))
            hud = brkBg.composited(over: hud)
            hud = thrBg.composited(over: hud)

            let brkLevel = sample.brake * 5.0
            if brkLevel > Double(i) {
                let alpha = CGFloat(min(1.0, brkLevel - Double(i)))
                let fill = CIImage(color: CIColor(red: 0.95, green: 0.18, blue: 0.12, alpha: alpha))
                    .cropped(to: CGRect(x: meterX - meterW - 12, y: y, width: meterW, height: meterH))
                hud = fill.composited(over: hud)
            }

            let thrLevel = sample.throttle * 5.0
            if thrLevel > Double(i) {
                let alpha = CGFloat(min(1.0, thrLevel - Double(i)))
                let fill = CIImage(color: CIColor(red: 0.12, green: 0.85, blue: 0.25, alpha: alpha))
                    .cropped(to: CGRect(x: meterX, y: y, width: meterW, height: meterH))
                hud = fill.composited(over: hud)
            }
        }

        // Center speed.
        if let speedShadow = attributedImage(
            text: String(format: "%.0f", mph),
            font: NSFont.monospacedDigitSystemFont(ofSize: 120, weight: .bold),
            color: NSColor.black.withAlphaComponent(0.75),
            alignment: .center
        ) {
            let x = (extent.width - speedShadow.extent.width) / 2 + 2
            let y = topY - 170 - 2
            hud = speedShadow.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }
        if let speedNumber = attributedImage(
            text: String(format: "%.0f", mph),
            font: NSFont.monospacedDigitSystemFont(ofSize: 120, weight: .bold),
            color: .white,
            alignment: .center
        ) {
            let x = (extent.width - speedNumber.extent.width) / 2
            let y = topY - 170
            hud = speedNumber.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }
        if let speedUnit = attributedImage(
            text: "MPH",
            font: NSFont.monospacedSystemFont(ofSize: 34, weight: .medium),
            color: NSColor.white.withAlphaComponent(0.92),
            alignment: .center
        ) {
            let x = (extent.width - speedUnit.extent.width) / 2
            let y = topY - 230
            hud = speedUnit.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }

        // Left G-force XY circle.
        let gPanel = CGRect(x: uiLeft, y: bottomY + 14, width: 190, height: 190)
        let gBg = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.40)).cropped(to: gPanel)
        hud = gBg.composited(over: hud)
        if let gTitle = attributedImage(
            text: "G FORCE",
            font: NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold),
            color: .white,
            alignment: .left
        ) {
            hud = gTitle.transformed(by: CGAffineTransform(translationX: gPanel.minX + 10, y: gPanel.maxY - 34)).composited(over: hud)
        }
        if let gDial = renderGForceDial(latG: sample.latG, lonG: sample.lonG, size: CGSize(width: 170, height: 128)) {
            let gImage = gDial.transformed(by: CGAffineTransform(translationX: gPanel.minX + 10, y: gPanel.minY + 36))
            hud = gImage.composited(over: hud)
        }
        if let gValues = attributedImage(
            text: String(format: "LAT %+0.2f  LON %+0.2f", sample.latG, sample.lonG),
            font: NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .medium),
            color: NSColor.white.withAlphaComponent(0.92),
            alignment: .left
        ) {
            hud = gValues.transformed(by: CGAffineTransform(translationX: gPanel.minX + 10, y: gPanel.minY + 10)).composited(over: hud)
        }

        // Right steering block.
        let sPanel = CGRect(x: uiRight - 230, y: bottomY + 14, width: 230, height: 132)
        let sBg = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.40)).cropped(to: sPanel)
        hud = sBg.composited(over: hud)
        if let sTitle = attributedImage(
            text: "STEER",
            font: NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold),
            color: .white,
            alignment: .left
        ) {
            hud = sTitle.transformed(by: CGAffineTransform(translationX: sPanel.minX + 10, y: sPanel.maxY - 34)).composited(over: hud)
        }
        if let sValue = attributedImage(
            text: String(format: "%+0.0f°", steeringDeg),
            font: NSFont.monospacedDigitSystemFont(ofSize: 56, weight: .bold),
            color: .white,
            alignment: .left
        ) {
            hud = sValue.transformed(by: CGAffineTransform(translationX: sPanel.minX + 10, y: sPanel.minY + 26)).composited(over: hud)
        }

        // Bottom RPM bar.
        let rpmBar = CGRect(x: extent.width * 0.22, y: bottomY + 0, width: extent.width * 0.56, height: 52)
        let rpmBg = CIImage(color: CIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 0.84)).cropped(to: rpmBar)
        hud = rpmBg.composited(over: hud)
        // Fixed color zones, with live marker similar to motorsport overlays.
        let zone1 = CIImage(color: CIColor(red: 0.34, green: 0.78, blue: 0.97, alpha: 0.88))
            .cropped(to: CGRect(x: rpmBar.minX, y: rpmBar.minY, width: rpmBar.width * 0.58, height: rpmBar.height))
        let zone2 = CIImage(color: CIColor(red: 0.16, green: 0.30, blue: 0.38, alpha: 0.92))
            .cropped(to: CGRect(x: rpmBar.minX + rpmBar.width * 0.58, y: rpmBar.minY, width: rpmBar.width * 0.20, height: rpmBar.height))
        let zone3 = CIImage(color: CIColor(red: 0.45, green: 0.42, blue: 0.08, alpha: 0.92))
            .cropped(to: CGRect(x: rpmBar.minX + rpmBar.width * 0.78, y: rpmBar.minY, width: rpmBar.width * 0.12, height: rpmBar.height))
        let zone4 = CIImage(color: CIColor(red: 0.82, green: 0.18, blue: 0.12, alpha: 0.95))
            .cropped(to: CGRect(x: rpmBar.minX + rpmBar.width * 0.90, y: rpmBar.minY, width: rpmBar.width * 0.10, height: rpmBar.height))
        hud = zone1.composited(over: hud)
        hud = zone2.composited(over: hud)
        hud = zone3.composited(over: hud)
        hud = zone4.composited(over: hud)
        let segmentCount = 14
        for i in 0...segmentCount {
            let x = rpmBar.minX + (rpmBar.width * CGFloat(i) / CGFloat(segmentCount))
            let tick = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55))
                .cropped(to: CGRect(x: x - 1, y: rpmBar.minY, width: 2, height: rpmBar.height))
            hud = tick.composited(over: hud)
        }
        let markerX = rpmBar.minX + rpmBar.width * CGFloat(rpmRatio)
        let marker = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.95))
            .cropped(to: CGRect(x: markerX - 1.5, y: rpmBar.minY - 3, width: 3, height: rpmBar.height + 6))
        hud = marker.composited(over: hud)
        for n in 0...7 {
            if let tickLabel = attributedImage(
                text: "\(n)",
                font: NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold),
                color: n >= 6 ? NSColor.systemRed : NSColor.white.withAlphaComponent(0.9),
                alignment: .center
            ) {
                let x = rpmBar.minX + (rpmBar.width * CGFloat(n) / 7.0) - (tickLabel.extent.width / 2)
                let y = rpmBar.minY - 24
                hud = tickLabel.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }
        }

        if let rpmLabel = attributedImage(
            text: String(format: "RPM %.0f", rpm),
            font: NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .semibold),
            color: .white,
            alignment: .center
        ) {
            let x = rpmBar.midX - rpmLabel.extent.width / 2
            let y = rpmBar.maxY + 10
            hud = rpmLabel.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }

        return hud
    }

    private nonisolated static func attributedImage(
        text: String,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment
    ) -> CIImage? {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        guard let filter = CIFilter(name: "CIAttributedTextImageGenerator") else { return nil }
        filter.setValue(attributed, forKey: "inputText")
        filter.setValue(1.0, forKey: "inputScaleFactor")
        return filter.outputImage
    }

    private nonisolated static func radialRing(
        center: CGPoint,
        inner: CGFloat,
        outer: CGFloat,
        color: CIColor,
        extent: CGRect
    ) -> CIImage? {
        guard let gradient = CIFilter(name: "CIRadialGradient") else { return nil }
        gradient.setValue(CIVector(x: center.x, y: center.y), forKey: "inputCenter")
        gradient.setValue(max(0, inner), forKey: "inputRadius0")
        gradient.setValue(max(inner + 0.0001, outer), forKey: "inputRadius1")
        gradient.setValue(color, forKey: "inputColor0")
        gradient.setValue(CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0), forKey: "inputColor1")
        return gradient.outputImage?.cropped(to: extent)
    }

    private nonisolated static func renderGForceDial(latG: Double, lonG: Double, size: CGSize) -> CIImage? {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0 else { return nil }

        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)

        guard let ctx = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.54)
        let radius: CGFloat = min(size.width, size.height) * 0.36
        let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.98))
        ctx.fillEllipse(in: disc)

        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.45))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: disc)

        let midInset = radius * 0.48
        ctx.setLineWidth(1.0)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.24))
        ctx.strokeEllipse(in: disc.insetBy(dx: midInset, dy: midInset))

        ctx.beginPath()
        ctx.move(to: CGPoint(x: center.x - radius, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        ctx.move(to: CGPoint(x: center.x, y: center.y - radius))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        ctx.setLineWidth(1)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
        ctx.strokePath()

        let maxDisplayG = 1.8
        let px = center.x + CGFloat(min(max(latG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
        let py = center.y + CGFloat(min(max(lonG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
        let halo = CGRect(x: px - 7.0, y: py - 7.0, width: 14, height: 14)
        let dot = CGRect(x: px - 3.8, y: py - 3.8, width: 7.6, height: 7.6)

        ctx.setFillColor(CGColor(red: 1.0, green: 0.84, blue: 0.2, alpha: 0.65))
        ctx.fillEllipse(in: halo)
        ctx.setFillColor(CGColor(red: 1.0, green: 0.93, blue: 0.35, alpha: 0.98))
        ctx.fillEllipse(in: dot)

        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }

    private func export(
        _ session: AVAssetExportSession,
        to outputURL: URL,
        as outputType: AVFileType,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        onProgress(0)

        let monitor = Task {
            for await state in session.states(updateInterval: 0.2) {
                if case let .exporting(progress) = state {
                    await MainActor.run {
                        onProgress(Double(progress.fractionCompleted))
                    }
                }
            }
        }

        do {
            try await session.export(to: outputURL, as: outputType)
            onProgress(1)
            monitor.cancel()
        } catch {
            monitor.cancel()
            throw error
        }
    }

    private func chooseOutputTarget(for inputs: [URL], mode: ProcessingMode) -> OutputTarget? {
        if inputs.count == 1 {
            let input = inputs[0]
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = mode.defaultOutputName(for: input)
            panel.title = "Save Output"
            panel.message = "Choose where to save the exported video"
            return panel.runModal() == .OK ? panel.url.map(OutputTarget.singleFile) : nil
        }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "Choose Output Folder"
        panel.message = "One output file will be written per input file"

        guard panel.runModal() == .OK, let folderURL = panel.urls.first else {
            return nil
        }
        return .folder(folderURL)
    }

    private func buildOutputURL(for input: URL, mode: ProcessingMode, outputTarget: OutputTarget, isSingleInput: Bool) throws -> URL {
        let outputURL: URL
        switch outputTarget {
        case let .singleFile(fileURL):
            outputURL = fileURL
        case let .folder(folderURL):
            outputURL = folderURL.appendingPathComponent(mode.defaultOutputName(for: input))
        }

        if !isSingleInput && FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        return outputURL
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

private enum OutputTarget {
    case singleFile(URL)
    case folder(URL)
}

enum ExportError: LocalizedError {
    case missingVideoTrack
    case compositionTrackFailed
    case exportSessionUnavailable
    case unsupportedOutputType
    case noHighlightsSelected
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "Input has no video track"
        case .compositionTrackFailed:
            return "Failed to create composition track"
        case .exportSessionUnavailable:
            return "Failed to create export session"
        case .unsupportedOutputType:
            return "No supported output file type available"
        case .noHighlightsSelected:
            return "No highlight segments were selected"
        case let .exportFailed(message):
            return message
        }
    }
}

private struct HighlightTimelineSegment {
    let outputStartSeconds: Double
    let outputEndSeconds: Double
    let sourceStartSeconds: Double
}
