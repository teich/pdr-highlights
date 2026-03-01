import AppKit
import CoreImage
import CoreText
import Foundation

struct GForcePoint {
    let latG: Double
    let lonG: Double
}

struct OverlayRenderSample {
    let telemetry: OverlayTelemetrySample
    let gHistory: [GForcePoint]
    let currentTotalG: Double
    let heldPeakG: Double
}

struct OverlayFrameDebugInfo {
    let outputSeconds: Double
    let mappedSourceSeconds: Double
    let adjustedSourceSeconds: Double
    let timeOffsetSeconds: Double
    let sampleSourceIndex: Int
    let sampleSourceLabel: String?
}

struct MappedSourcePoint {
    let sourceSeconds: Double
    let sampleSourceIndex: Int
}

struct HighlightTimelineSegment {
    let outputStartSeconds: Double
    let outputEndSeconds: Double
    let sourceStartSeconds: Double
    let sampleSourceIndex: Int
}

struct OverlaySampleBounds {
    let minTick: Int
    let maxTick: Int
}

enum OverlayRenderer {
    private enum OverlayFontFallback {
        case monospacedDigits
        case monospacedText
    }

    private static let overlayFontResourceName = "OverpassMono-VariableFont_wght"

    private nonisolated static let overlayFontMetadata: (postScriptName: String, weightAxisID: Int?)? = {
        guard let fontURL = Bundle.main.url(
            forResource: overlayFontResourceName,
            withExtension: "ttf",
            subdirectory: "Fonts"
        ) ?? Bundle.main.url(forResource: overlayFontResourceName, withExtension: "ttf") else {
            return nil
        }

        CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)

        guard
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor],
            let descriptor = descriptors.first,
            let postScriptName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String
        else {
            return nil
        }

        guard let probeFont = NSFont(name: postScriptName, size: 24) else {
            return (postScriptName: postScriptName, weightAxisID: nil)
        }

        let weightAxisID = (CTFontCopyVariationAxes(probeFont as CTFont) as? [[CFString: Any]])?
            .first(where: { axis in
                let axisName = axis[kCTFontVariationAxisNameKey] as? String
                return axisName?.localizedCaseInsensitiveContains("weight") == true
            })?[kCTFontVariationAxisIdentifierKey] as? NSNumber

        return (postScriptName: postScriptName, weightAxisID: weightAxisID?.intValue)
    }()

    nonisolated static func mapSourceSeconds(
        forOutputSeconds outputSeconds: Double,
        timelineSegments: [HighlightTimelineSegment]
    ) -> MappedSourcePoint? {
        for segment in timelineSegments {
            if outputSeconds >= segment.outputStartSeconds, outputSeconds < segment.outputEndSeconds {
                let offset = max(0, outputSeconds - segment.outputStartSeconds)
                return MappedSourcePoint(
                    sourceSeconds: segment.sourceStartSeconds + offset,
                    sampleSourceIndex: segment.sampleSourceIndex
                )
            }
        }
        return nil
    }

    nonisolated static func renderSampleAtSourceSeconds(
        _ sourceSeconds: Double,
        from samplesByDecisecond: [Int: OverlayTelemetrySample],
        sampleBounds: OverlaySampleBounds? = nil
    ) -> OverlayRenderSample? {
        guard
            let resolvedBounds = sampleBounds ?? OverlayRenderer.sampleBounds(for: samplesByDecisecond),
            let firstSample = samplesByDecisecond[resolvedBounds.minTick],
            let lastSample = samplesByDecisecond[resolvedBounds.maxTick]
        else {
            return nil
        }

        let scaled = max(0, sourceSeconds * 10.0)
        let lowerTick = Int(floor(scaled))
        let upperTick = lowerTick + 1
        let t = scaled - Double(lowerTick)
        let clampedTick = min(max(lowerTick, resolvedBounds.minTick), resolvedBounds.maxTick)

        let current: OverlayTelemetrySample
        if let lower = samplesByDecisecond[lowerTick], let upper = samplesByDecisecond[upperTick] {
            let currentGear = t < 0.5 ? lower.gear : upper.gear
            current = OverlayTelemetrySample(
                speedMps: lower.speedMps + (upper.speedMps - lower.speedMps) * t,
                throttle: lower.throttle + (upper.throttle - lower.throttle) * t,
                brake: lower.brake + (upper.brake - lower.brake) * t,
                rpm: lower.rpm + (upper.rpm - lower.rpm) * t,
                gear: currentGear,
                latG: lower.latG + (upper.latG - lower.latG) * t,
                lonG: lower.lonG + (upper.lonG - lower.lonG) * t,
                steeringDeg: lower.steeringDeg + (upper.steeringDeg - lower.steeringDeg) * t
            )
        } else if let lower = samplesByDecisecond[lowerTick] {
            current = lower
        } else if let upper = samplesByDecisecond[upperTick] {
            current = upper
        } else if lowerTick < resolvedBounds.minTick {
            current = firstSample
        } else if lowerTick > resolvedBounds.maxTick {
            current = lastSample
        } else {
            return nil
        }

        let historyWindowTicks = 15
        let historyStartTick = max(resolvedBounds.minTick, clampedTick - historyWindowTicks)
        var historyPoints: [GForcePoint] = []
        for tick in historyStartTick...clampedTick {
            if let sample = samplesByDecisecond[tick] {
                historyPoints.append(GForcePoint(latG: sample.latG, lonG: sample.lonG))
            }
        }

        let currentPoint = GForcePoint(latG: current.latG, lonG: current.lonG)
        if let last = historyPoints.last {
            let latDelta = abs(last.latG - currentPoint.latG)
            let lonDelta = abs(last.lonG - currentPoint.lonG)
            if latDelta > 0.000_001 || lonDelta > 0.000_001 {
                historyPoints.append(currentPoint)
            }
        } else {
            historyPoints.append(currentPoint)
        }

        let currentTotalG = hypot(current.latG, current.lonG)
        let holdWindowTicks = 5
        let holdStartTick = max(resolvedBounds.minTick, clampedTick - holdWindowTicks)
        var heldPeakG = currentTotalG
        if holdStartTick <= clampedTick {
            for tick in holdStartTick...clampedTick {
                if let sample = samplesByDecisecond[tick] {
                    heldPeakG = max(heldPeakG, hypot(sample.latG, sample.lonG))
                }
            }
        }

        return OverlayRenderSample(
            telemetry: current,
            gHistory: historyPoints,
            currentTotalG: currentTotalG,
            heldPeakG: heldPeakG
        )
    }

    nonisolated static func sampleBounds(
        for samplesByDecisecond: [Int: OverlayTelemetrySample]
    ) -> OverlaySampleBounds? {
        guard
            let minTick = samplesByDecisecond.keys.min(),
            let maxTick = samplesByDecisecond.keys.max()
        else {
            return nil
        }
        return OverlaySampleBounds(minTick: minTick, maxTick: maxTick)
    }

    nonisolated static func layoutScale(for extent: CGRect) -> CGFloat {
        let baseWidth: CGFloat = 1920
        let baseHeight: CGFloat = 1080
        guard extent.width > 0, extent.height > 0 else { return 1 }
        let fittedScale = min(extent.width / baseWidth, extent.height / baseHeight)
        return max(0.4, fittedScale)
    }

    nonisolated static func renderOverlayImage(
        sample: OverlayRenderSample,
        extent: CGRect,
        debugInfo: OverlayFrameDebugInfo? = nil,
        staticHUD: CIImage? = nil
    ) -> CIImage? {
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = layoutScale(for: extent)
        func px(_ value: CGFloat) -> CGFloat { value * scale }

        let telemetry = sample.telemetry
        let mph = max(0, telemetry.speedMps * 2.2369362921)
        let rpm = max(0, telemetry.rpm)
        let maxRPM = 7000.0
        let rpmRatio = min(1, rpm / maxRPM)
        let steeringDeg = min(540, max(-540, telemetry.steeringDeg))

        let uiInset = px(26)
        let uiLeft = uiInset
        let uiRight = extent.width - uiInset
        let topY = extent.height - uiInset
        let bottomY = uiInset
        let topRowY = topY - px(170)
        let largeNumericWeight: NSFont.Weight = .bold
        let largeNumericVariationWeight: CGFloat = 700

        var hud = staticHUD ?? CIImage.empty()
        let drawsStaticElements = staticHUD == nil

        // Top-right gear and brake/throttle bars.
        let gearText = (telemetry.gear > 0 && telemetry.gear != 13) ? "\(telemetry.gear)" : "N"
        if let gearShadow = attributedImage(
            text: gearText,
            font: overlayFont(
                size: px(138),
                weight: largeNumericWeight,
                variationWeight: largeNumericVariationWeight,
                fallback: .monospacedDigits
            ),
            color: NSColor.black.withAlphaComponent(0.70),
            alignment: .right
        ) {
            let x = uiRight - gearShadow.extent.width + px(2)
            let y = topRowY - px(2)
            hud = gearShadow.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }
        if let gearValue = attributedImage(
            text: gearText,
            font: overlayFont(
                size: px(138),
                weight: largeNumericWeight,
                variationWeight: largeNumericVariationWeight,
                fallback: .monospacedDigits
            ),
            color: .white,
            alignment: .right
        ) {
            let x = uiRight - gearValue.extent.width
            let y = topRowY
            hud = gearValue.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }

        let meterW = px(90)
        let meterH = px(14)
        let meterGap = px(6)
        let gearColumnWidth = px(148)
        let meterX = uiRight - gearColumnWidth - meterW - px(18)
        let topStackY = topRowY + px(52)
        for i in 0..<5 {
            let y = topStackY + CGFloat(i) * (meterH + meterGap)
            if drawsStaticElements {
                let brkBg = CIImage(color: CIColor(red: 0.4, green: 0.1, blue: 0.1, alpha: 0.35))
                    .cropped(to: CGRect(x: meterX - meterW - px(12), y: y, width: meterW, height: meterH))
                let thrBg = CIImage(color: CIColor(red: 0.1, green: 0.4, blue: 0.1, alpha: 0.35))
                    .cropped(to: CGRect(x: meterX, y: y, width: meterW, height: meterH))
                hud = brkBg.composited(over: hud)
                hud = thrBg.composited(over: hud)
            }

            let brkLevel = telemetry.brake * 5.0
            if brkLevel > Double(i) {
                let alpha = CGFloat(min(1.0, brkLevel - Double(i)))
                let fill = CIImage(color: CIColor(red: 0.95, green: 0.18, blue: 0.12, alpha: alpha))
                    .cropped(to: CGRect(x: meterX - meterW - px(12), y: y, width: meterW, height: meterH))
                hud = fill.composited(over: hud)
            }

            let thrLevel = telemetry.throttle * 5.0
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
            font: overlayFont(
                size: px(128),
                weight: largeNumericWeight,
                variationWeight: largeNumericVariationWeight,
                fallback: .monospacedDigits
            ),
            color: NSColor.black.withAlphaComponent(0.75),
            alignment: .center
        ) {
            let x = (extent.width - speedShadow.extent.width) / 2 + px(2)
            let y = topRowY - px(2)
            hud = speedShadow.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }
        if let speedNumber = attributedImage(
            text: String(format: "%.0f", mph),
            font: overlayFont(
                size: px(128),
                weight: largeNumericWeight,
                variationWeight: largeNumericVariationWeight,
                fallback: .monospacedDigits
            ),
            color: .white,
            alignment: .center
        ) {
            let x = (extent.width - speedNumber.extent.width) / 2
            let y = topRowY
            hud = speedNumber.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }
        if drawsStaticElements {
            if let speedUnit = attributedImage(
                text: "MPH",
                font: overlayFont(size: px(34), weight: .medium, variationWeight: 470, fallback: .monospacedText),
                color: NSColor.white.withAlphaComponent(0.92),
                alignment: .center
            ) {
                let x = (extent.width - speedUnit.extent.width) / 2
                let y = topRowY - px(38)
                hud = speedUnit.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }
        }

        // Left G-force XY circle.
        let gPanel = CGRect(x: uiLeft, y: bottomY + px(14), width: px(190), height: px(190))
        let gDialSize = CGSize(
            width: max(1, px(170).rounded(.toNearestOrEven)),
            height: max(1, px(128).rounded(.toNearestOrEven))
        )
        let gDialOrigin = CGPoint(x: gPanel.minX + px(10), y: gPanel.minY + px(56))
        let gDialCenter = CGPoint(
            x: gDialOrigin.x + gDialSize.width * 0.5,
            y: gDialOrigin.y + gDialSize.height * 0.54
        )
        let gDialRadius = min(gDialSize.width, gDialSize.height) * 0.36
        if let gDial = renderGForceDial(
            latG: telemetry.latG,
            lonG: telemetry.lonG,
            history: sample.gHistory,
            size: gDialSize
        ) {
            let gImage = gDial.transformed(by: CGAffineTransform(translationX: gDialOrigin.x, y: gDialOrigin.y))
            hud = gImage.composited(over: hud)
        }

        let rightG = max(0, telemetry.latG)
        let leftG = max(0, -telemetry.latG)
        let downG = max(0, telemetry.lonG)
        let upG = max(0, -telemetry.lonG)
        let cardinalOffset = gDialRadius + px(14)
        let cardinalYOffset = -px(6)
        let cardinalFont = overlayFont(size: px(13), weight: .semibold, variationWeight: 520, fallback: .monospacedDigits)
        let cardinalValues: [(CGPoint, Double)] = [
            (CGPoint(x: gDialCenter.x, y: gDialCenter.y + cardinalOffset + cardinalYOffset), upG),
            (CGPoint(x: gDialCenter.x + cardinalOffset, y: gDialCenter.y + cardinalYOffset), rightG),
            (CGPoint(x: gDialCenter.x, y: gDialCenter.y - cardinalOffset + cardinalYOffset), downG),
            (CGPoint(x: gDialCenter.x - cardinalOffset, y: gDialCenter.y + cardinalYOffset), leftG)
        ]
        for (center, value) in cardinalValues {
            if let cardinal = attributedImage(
                text: String(format: "%0.1f", value),
                font: cardinalFont,
                color: gForceColor(for: value, alpha: 0.90),
                alignment: .center
            ) {
                let x = center.x - cardinal.extent.width / 2
                let y = center.y - cardinal.extent.height / 2
                hud = cardinal.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }
        }

        if let gTotal = attributedImage(
            text: String(format: "%0.2f G", sample.heldPeakG),
            font: overlayFont(size: px(30), weight: .semibold, variationWeight: 550, fallback: .monospacedDigits),
            color: gForceColor(for: sample.heldPeakG, alpha: 0.95),
            alignment: .center
        ) {
            let x = gPanel.midX - (gTotal.extent.width / 2)
            hud = gTotal.transformed(by: CGAffineTransform(translationX: x, y: gPanel.minY + px(8))).composited(over: hud)
        }

        // Right steering block.
        let sPanel = CGRect(x: uiRight - px(230), y: bottomY + px(14), width: px(230), height: px(132))
        if drawsStaticElements {
            let sBg = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.40)).cropped(to: sPanel)
            hud = sBg.composited(over: hud)
            if let sTitle = attributedImage(
                text: "STEER",
                font: overlayFont(size: px(20), weight: .semibold, variationWeight: 580, fallback: .monospacedText),
                color: .white,
                alignment: .left
            ) {
                hud = sTitle.transformed(by: CGAffineTransform(translationX: sPanel.minX + px(10), y: sPanel.maxY - px(34))).composited(over: hud)
            }
        }
        if let sValue = attributedImage(
            text: String(format: "%+0.0f°", steeringDeg),
            font: overlayFont(size: px(56), weight: .bold, variationWeight: 680, fallback: .monospacedDigits),
            color: .white,
            alignment: .left
        ) {
            hud = sValue.transformed(by: CGAffineTransform(translationX: sPanel.minX + px(10), y: sPanel.minY + px(26))).composited(over: hud)
        }

        // Bottom RPM bar.
        let rpmBar = CGRect(x: extent.width * 0.22, y: bottomY, width: extent.width * 0.56, height: px(52))
        if drawsStaticElements {
            let rpmBg = CIImage(color: CIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 0.84)).cropped(to: rpmBar)
            hud = rpmBg.composited(over: hud)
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
            let tickWidth = max(1, px(2))
            for i in 0...segmentCount {
                let x = rpmBar.minX + (rpmBar.width * CGFloat(i) / CGFloat(segmentCount))
                let tick = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55))
                    .cropped(to: CGRect(x: x - tickWidth / 2, y: rpmBar.minY, width: tickWidth, height: rpmBar.height))
                hud = tick.composited(over: hud)
            }
        }
        let markerX = rpmBar.minX + rpmBar.width * CGFloat(rpmRatio)
        let markerWidth = max(1, px(3))
        let marker = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.95))
            .cropped(to: CGRect(x: markerX - markerWidth / 2, y: rpmBar.minY - px(3), width: markerWidth, height: rpmBar.height + px(6)))
        hud = marker.composited(over: hud)
        if drawsStaticElements {
            for n in 0...7 {
                if let tickLabel = attributedImage(
                    text: "\(n)",
                    font: overlayFont(size: px(16), weight: .semibold, variationWeight: 530, fallback: .monospacedDigits),
                    color: n >= 6 ? NSColor.systemRed : NSColor.white.withAlphaComponent(0.9),
                    alignment: .center
                ) {
                    let x = rpmBar.minX + (rpmBar.width * CGFloat(n) / 7.0) - (tickLabel.extent.width / 2)
                    let y = rpmBar.minY - px(24)
                    hud = tickLabel.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
                }
            }
        }

        if let rpmLabel = attributedImage(
            text: String(format: "RPM %.0f", rpm),
            font: overlayFont(size: px(30), weight: .semibold, variationWeight: 560, fallback: .monospacedDigits),
            color: .white,
            alignment: .center
        ) {
            let x = rpmBar.midX - rpmLabel.extent.width / 2
            let y = rpmBar.maxY + px(10)
            hud = rpmLabel.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }

        if let debugInfo {
            let panel = CGRect(
                x: px(22),
                y: extent.height - px(108),
                width: min(extent.width * 0.72, px(760)),
                height: px(84)
            )
            let panelBG = CIImage(color: CIColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 0.68)).cropped(to: panel)
            hud = panelBG.composited(over: hud)

            let sourceLabel = debugInfo.sampleSourceLabel ?? "source_\(debugInfo.sampleSourceIndex + 1)"
            let line1 = String(
                format: "SRC %d  %@",
                debugInfo.sampleSourceIndex + 1,
                sourceLabel
            )
            let line2 = String(
                format: "OUT %.3fs  MAP %.3fs  ADJ %.3fs  OFF %+0.3fs",
                debugInfo.outputSeconds,
                debugInfo.mappedSourceSeconds,
                debugInfo.adjustedSourceSeconds,
                debugInfo.timeOffsetSeconds
            )

            if let text1 = attributedImage(
                text: line1,
                font: overlayFont(size: px(18), weight: .semibold, variationWeight: 540, fallback: .monospacedText),
                color: NSColor.white.withAlphaComponent(0.97),
                alignment: .left
            ) {
                let x = panel.minX + px(12)
                let y = panel.maxY - px(34)
                hud = text1.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }

            if let text2 = attributedImage(
                text: line2,
                font: overlayFont(size: px(17), weight: .regular, variationWeight: 420, fallback: .monospacedDigits),
                color: NSColor.white.withAlphaComponent(0.95),
                alignment: .left
            ) {
                let x = panel.minX + px(12)
                let y = panel.minY + px(10)
                hud = text2.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }
        }

        return hud
    }

    nonisolated static func renderStaticOverlayImage(extent: CGRect) -> CIImage {
        guard extent.width > 0, extent.height > 0 else { return CIImage.empty() }

        let scale = layoutScale(for: extent)
        func px(_ value: CGFloat) -> CGFloat { value * scale }

        let uiRight = extent.width - px(26)
        let topY = extent.height - px(26)
        let bottomY = px(26)
        let topRowY = topY - px(170)
        let meterW = px(90)
        let meterH = px(14)
        let meterGap = px(6)
        let gearColumnWidth = px(148)
        let meterX = uiRight - gearColumnWidth - meterW - px(18)
        let topStackY = topRowY + px(52)
        let sPanel = CGRect(x: uiRight - px(230), y: bottomY + px(14), width: px(230), height: px(132))
        let rpmBar = CGRect(x: extent.width * 0.22, y: bottomY, width: extent.width * 0.56, height: px(52))

        var hud = CIImage.empty()

        for i in 0..<5 {
            let y = topStackY + CGFloat(i) * (meterH + meterGap)
            let brkBg = CIImage(color: CIColor(red: 0.4, green: 0.1, blue: 0.1, alpha: 0.35))
                .cropped(to: CGRect(x: meterX - meterW - px(12), y: y, width: meterW, height: meterH))
            let thrBg = CIImage(color: CIColor(red: 0.1, green: 0.4, blue: 0.1, alpha: 0.35))
                .cropped(to: CGRect(x: meterX, y: y, width: meterW, height: meterH))
            hud = brkBg.composited(over: hud)
            hud = thrBg.composited(over: hud)
        }

        if let speedUnit = attributedImage(
            text: "MPH",
            font: overlayFont(size: px(34), weight: .medium, variationWeight: 470, fallback: .monospacedText),
            color: NSColor.white.withAlphaComponent(0.92),
            alignment: .center
        ) {
            let x = (extent.width - speedUnit.extent.width) / 2
            let y = topRowY - px(38)
            hud = speedUnit.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
        }

        let sBg = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.40)).cropped(to: sPanel)
        hud = sBg.composited(over: hud)
        if let sTitle = attributedImage(
            text: "STEER",
            font: overlayFont(size: px(20), weight: .semibold, variationWeight: 580, fallback: .monospacedText),
            color: .white,
            alignment: .left
        ) {
            hud = sTitle.transformed(by: CGAffineTransform(translationX: sPanel.minX + px(10), y: sPanel.maxY - px(34))).composited(over: hud)
        }

        let rpmBg = CIImage(color: CIColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 0.84)).cropped(to: rpmBar)
        hud = rpmBg.composited(over: hud)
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
        let tickWidth = max(1, px(2))
        for i in 0...segmentCount {
            let x = rpmBar.minX + (rpmBar.width * CGFloat(i) / CGFloat(segmentCount))
            let tick = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55))
                .cropped(to: CGRect(x: x - tickWidth / 2, y: rpmBar.minY, width: tickWidth, height: rpmBar.height))
            hud = tick.composited(over: hud)
        }

        for n in 0...7 {
            if let tickLabel = attributedImage(
                text: "\(n)",
                font: overlayFont(size: px(16), weight: .semibold, variationWeight: 530, fallback: .monospacedDigits),
                color: n >= 6 ? NSColor.systemRed : NSColor.white.withAlphaComponent(0.9),
                alignment: .center
            ) {
                let x = rpmBar.minX + (rpmBar.width * CGFloat(n) / 7.0) - (tickLabel.extent.width / 2)
                let y = rpmBar.minY - px(24)
                hud = tickLabel.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: hud)
            }
        }

        return hud
    }

    private nonisolated static func overlayFont(
        size: CGFloat,
        weight: NSFont.Weight,
        variationWeight: CGFloat,
        fallback: OverlayFontFallback
    ) -> NSFont {
        if
            let metadata = overlayFontMetadata,
            let base = NSFont(name: metadata.postScriptName, size: size)
        {
            if let weightAxisID = metadata.weightAxisID {
                let clampedWeight = max(100, min(900, variationWeight))
                let variedDescriptor = base.fontDescriptor.addingAttributes([
                    .variation: [NSNumber(value: weightAxisID): NSNumber(value: Double(clampedWeight))]
                ])
                if let varied = NSFont(descriptor: variedDescriptor, size: size) {
                    return varied
                }
            }

            let weightedDescriptor = base.fontDescriptor.addingAttributes([
                .traits: [NSFontDescriptor.TraitKey.weight: weight]
            ])
            if let weighted = NSFont(descriptor: weightedDescriptor, size: size) {
                return weighted
            }
            return base
        }

        switch fallback {
        case .monospacedDigits:
            return NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        case .monospacedText:
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
    }

    nonisolated static func attributedImage(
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

    nonisolated static func gForceColor(for gValue: Double, alpha: CGFloat) -> NSColor {
        if gValue > 0.9 {
            return NSColor(red: 0.96, green: 0.24, blue: 0.18, alpha: alpha)
        }
        if gValue > 0.75 {
            return NSColor(red: 1.00, green: 0.85, blue: 0.22, alpha: alpha)
        }
        return NSColor.white.withAlphaComponent(alpha)
    }

    nonisolated static func renderGForceDial(
        latG: Double,
        lonG: Double,
        history: [GForcePoint],
        size: CGSize
    ) -> CIImage? {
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

        let maxDisplayG = 1.0
        if history.count > 1 {
            let bounded = history.suffix(24)
            let count = bounded.count
            for (index, point) in bounded.enumerated() {
                let px = center.x + CGFloat(min(max(point.latG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
                let py = center.y - CGFloat(min(max(point.lonG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
                let progress = CGFloat(index + 1) / CGFloat(max(1, count))
                let alpha = 0.08 + progress * 0.34
                let dotRadius = 2.4 + progress * 1.6
                let trail = CGRect(
                    x: px - dotRadius,
                    y: py - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                ctx.setFillColor(CGColor(red: 1.0, green: 0.84, blue: 0.2, alpha: alpha))
                ctx.fillEllipse(in: trail)
            }
        }

        let px = center.x + CGFloat(min(max(latG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
        let py = center.y - CGFloat(min(max(lonG, -maxDisplayG), maxDisplayG) / maxDisplayG) * radius
        let halo = CGRect(x: px - 7.0, y: py - 7.0, width: 14, height: 14)
        let dot = CGRect(x: px - 3.8, y: py - 3.8, width: 7.6, height: 7.6)

        ctx.setFillColor(CGColor(red: 1.0, green: 0.84, blue: 0.2, alpha: 0.65))
        ctx.fillEllipse(in: halo)
        ctx.setFillColor(CGColor(red: 1.0, green: 0.93, blue: 0.35, alpha: 0.98))
        ctx.fillEllipse(in: dot)

        guard let cg = ctx.makeImage() else { return nil }
        return CIImage(cgImage: cg)
    }
}
