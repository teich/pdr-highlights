import Foundation
import Testing
@testable import PDRHighlights

@Suite("Overlay Renderer Core")
struct OverlayRendererCoreTests {
    @Test("Output timeline seconds map to source timeline segments")
    func mapSourceSeconds() {
        let segments = [
            HighlightTimelineSegment(
                outputStartSeconds: 0,
                outputEndSeconds: 5,
                sourceStartSeconds: 10,
                sampleSourceIndex: 0
            ),
            HighlightTimelineSegment(
                outputStartSeconds: 5,
                outputEndSeconds: 8,
                sourceStartSeconds: 20,
                sampleSourceIndex: 1
            ),
        ]

        let first = OverlayRenderer.mapSourceSeconds(forOutputSeconds: 2, timelineSegments: segments)
        let second = OverlayRenderer.mapSourceSeconds(forOutputSeconds: 6, timelineSegments: segments)
        let outside = OverlayRenderer.mapSourceSeconds(forOutputSeconds: 8, timelineSegments: segments)

        #expect(first?.sampleSourceIndex == 0)
        #expect(first?.sourceSeconds == 12)
        #expect(second?.sampleSourceIndex == 1)
        #expect(second?.sourceSeconds == 21)
        #expect(outside == nil)
    }

    @Test("Sample interpolation blends values and uses nearest-half gear")
    func renderSampleInterpolation() throws {
        let samples: [Int: OverlayTelemetrySample] = [
            0: OverlayTelemetrySample(speedMps: 0, throttle: 0, brake: 0, rpm: 1000, gear: 2, latG: 0, lonG: 0, steeringDeg: 0),
            1: OverlayTelemetrySample(speedMps: 10, throttle: 1, brake: 0.5, rpm: 2000, gear: 3, latG: 1, lonG: -1, steeringDeg: 20),
        ]

        let rendered = try #require(OverlayRenderer.renderSampleAtSourceSeconds(0.05, from: samples))
        let telemetry = rendered.telemetry

        #expect(abs(telemetry.speedMps - 5) < 0.000_001)
        #expect(abs(telemetry.throttle - 0.5) < 0.000_001)
        #expect(abs(telemetry.brake - 0.25) < 0.000_001)
        #expect(abs(telemetry.rpm - 1500) < 0.000_001)
        #expect(telemetry.gear == 3)
        #expect(abs(telemetry.latG - 0.5) < 0.000_001)
        #expect(abs(telemetry.lonG - (-0.5)) < 0.000_001)
        #expect(abs(telemetry.steeringDeg - 10) < 0.000_001)
        #expect(rendered.gHistory.count >= 2)
    }

    @Test("Sample rendering falls back to nearest tick when only one side exists")
    func renderSampleNearestFallback() throws {
        let lowerOnly: [Int: OverlayTelemetrySample] = [
            0: OverlayTelemetrySample(speedMps: 7, throttle: 0, brake: 0, rpm: 0, gear: 4, latG: 0, lonG: 0, steeringDeg: 0),
        ]
        let upperOnly: [Int: OverlayTelemetrySample] = [
            1: OverlayTelemetrySample(speedMps: 9, throttle: 0, brake: 0, rpm: 0, gear: 5, latG: 0, lonG: 0, steeringDeg: 0),
        ]

        let lower = try #require(OverlayRenderer.renderSampleAtSourceSeconds(0.00, from: lowerOnly))
        let upper = try #require(OverlayRenderer.renderSampleAtSourceSeconds(0.00, from: upperOnly))

        #expect(lower.telemetry.speedMps == 7)
        #expect(lower.telemetry.gear == 4)
        #expect(upper.telemetry.speedMps == 9)
        #expect(upper.telemetry.gear == 5)
    }

    @Test("Sample rendering returns nil when no nearby samples exist")
    func renderSampleReturnsNilWithoutAnySamples() {
        let rendered = OverlayRenderer.renderSampleAtSourceSeconds(1.0, from: [:])
        #expect(rendered == nil)
    }

    @Test("Sample rendering clamps to first and last tick outside decoded bounds")
    func renderSampleClampsToBounds() throws {
        let samples: [Int: OverlayTelemetrySample] = [
            10: OverlayTelemetrySample(speedMps: 7, throttle: 0.1, brake: 0, rpm: 1000, gear: 2, latG: 0, lonG: 0, steeringDeg: 0),
            11: OverlayTelemetrySample(speedMps: 9, throttle: 0.2, brake: 0, rpm: 1100, gear: 3, latG: 0.1, lonG: -0.1, steeringDeg: 10),
        ]
        let bounds = OverlayRenderer.sampleBounds(for: samples)

        let before = try #require(
            OverlayRenderer.renderSampleAtSourceSeconds(-1.0, from: samples, sampleBounds: bounds)
        )
        let after = try #require(
            OverlayRenderer.renderSampleAtSourceSeconds(99.0, from: samples, sampleBounds: bounds)
        )

        #expect(before.telemetry.speedMps == 7)
        #expect(before.telemetry.gear == 2)
        #expect(after.telemetry.speedMps == 9)
        #expect(after.telemetry.gear == 3)
    }

    @Test("Sample history does not duplicate current point on decisecond boundaries")
    func sampleHistoryDoesNotDuplicateCurrentBoundaryPoint() throws {
        let samples: [Int: OverlayTelemetrySample] = [
            0: OverlayTelemetrySample(speedMps: 0, throttle: 0, brake: 0, rpm: 0, gear: 1, latG: 0.25, lonG: -0.30, steeringDeg: 0),
            1: OverlayTelemetrySample(speedMps: 1, throttle: 0, brake: 0, rpm: 0, gear: 1, latG: 0.40, lonG: -0.45, steeringDeg: 0),
        ]

        let rendered = try #require(OverlayRenderer.renderSampleAtSourceSeconds(0.0, from: samples))
        #expect(rendered.gHistory.count == 1)
        let point = try #require(rendered.gHistory.first)
        #expect(abs(point.latG - 0.25) < 0.000_001)
        #expect(abs(point.lonG - (-0.30)) < 0.000_001)
    }

    @Test("Layout scale follows frame size and uses a minimum floor")
    func layoutScaleFollowsExtent() {
        let fullHD = OverlayRenderer.layoutScale(for: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        let hd = OverlayRenderer.layoutScale(for: CGRect(x: 0, y: 0, width: 1280, height: 720))
        let sdWide = OverlayRenderer.layoutScale(for: CGRect(x: 0, y: 0, width: 854, height: 480))
        let verySmall = OverlayRenderer.layoutScale(for: CGRect(x: 0, y: 0, width: 320, height: 180))

        #expect(abs(fullHD - 1.0) < 0.000_001)
        #expect(abs(hd - (2.0 / 3.0)) < 0.000_001)
        #expect(abs(sdWide - (480.0 / 1080.0)) < 0.000_001)
        #expect(abs(verySmall - 0.4) < 0.000_001)
    }
}
