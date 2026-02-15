# CaddyVideoOverlay Architecture Specification

Version: 0.2  
Status: Locked for MVP implementation  
Last Updated: 2026-02-15

## Summary
This document defines the MVP system architecture for CaddyVideoOverlay.  
It translates product scope into concrete module boundaries, public interfaces, data flow, and engineering constraints.

Primary product definition:
- [PRD.md](./PRD.md)

Execution and validation:
- [IMPLEMENTATION_PLAN.md](./IMPLEMENTATION_PLAN.md)
- [TEST_PLAN.md](./TEST_PLAN.md)

Input references only (not implementation constraints):
- [MACOS_APP_PORTING_BLUEPRINT.md](./MACOS_APP_PORTING_BLUEPRINT.md)
- [ALIVEDRIVE_FORMAT.md](./ALIVEDRIVE_FORMAT.md)

## Architectural Principles
1. Deterministic outputs over heuristic drift.
2. Local-only processing with no network dependency.
3. Explicit module boundaries with protocol-first interfaces.
4. Batch-safe orchestration with per-file fault isolation.
5. Hardware-accelerated media paths on Apple Silicon.

## System Modules
1. Ingestion Module
- Accepts file/folder selections.
- Validates `.mp4` input and queue eligibility.
- Produces normalized `JobRequest` objects.

2. Telemetry Extraction Module
- Parses AliveDrive telemetry metadata and samples from input assets.
- Produces normalized `TelemetrySession` with required channels and time anchors.
- Emits classified errors for missing/invalid telemetry tracks.

3. Drive Activity Detection Module
- Converts telemetry into drive-activity windows.
- Used by full-mode trimming to drop non-driving periods.

4. Highlight Selection Module
- Deterministic rules-based scoring engine.
- Produces ordered segment ranges within configured duration budget.

5. Time Mapping Module
- Provides telemetry-time to media-time conversion service.
- Guarantees monotonic mapping suitable for segment planning and overlay.

6. Rendering Module
- Builds composition and overlays telemetry text.
- Exports source-matched HEVC by default.
- Returns output URL and render diagnostics.

7. Queue Orchestration Module
- Schedules jobs and tracks lifecycle transitions.
- Supports cancellation and per-job fault isolation.
- Feeds progress and state updates to UI.

## Public Interfaces and Types
The following interfaces are MVP-stable contracts.

```swift
enum ProcessingMode: String, Codable {
    case full
    case highlights
}

struct JobRequest: Sendable {
    let inputURL: URL
    let mode: ProcessingMode
    let overlayPresetID: String
    let autoTrimNonDriving: Bool
    let outputDirectoryURL: URL
}

enum JobStatus: String, Codable {
    case queued
    case running
    case success
    case failed
    case cancelled
}

struct JobResult: Sendable {
    let status: JobStatus
    let outputURL: URL?
    let elapsedSeconds: Double
    let diagnostics: [DiagnosticEntry]
}
```

```swift
protocol TelemetryExtractionService: Sendable {
    func extract(from inputURL: URL) async throws -> TelemetrySession
}

protocol DriveActivityService: Sendable {
    func computeDriveWindows(from telemetry: TelemetrySession) throws -> [TimeRange]
}

protocol HighlightSelectionService: Sendable {
    func selectSegments(from telemetry: TelemetrySession,
                        budgetSeconds: Double) throws -> [TimeRange]
}

protocol TimeMappingService: Sendable {
    func telemetryToMedia(_ telemetrySeconds: Double) throws -> Double
}

protocol RenderService: Sendable {
    func render(job: JobRequest,
                telemetry: TelemetrySession,
                segments: [TimeRange]?) async throws -> JobResult
}

protocol QueueCoordinator: Sendable {
    func enqueue(_ requests: [JobRequest]) async
    func cancel(jobID: UUID) async
}
```

Supporting types:
- `TelemetrySession`: normalized per-file telemetry stream and metadata needed by both modes.
- `TimeRange`: canonical start/end seconds in media timeline.
- `DiagnosticEntry`: structured severity + message + context payload.

## Determinism Policy
1. All scoring and selection logic is rules-based and parameterized by explicit constants.
2. Segment ordering and tie-break behavior must be deterministic.
3. Floating-point thresholding must define stable rounding behavior at boundaries.
4. Any random source is prohibited in MVP highlight and trim logic.
5. Re-run of same input/settings must produce matching segment boundaries to frame tolerance.

## Failure/Error Model
Errors are classified and surfaced as user-actionable categories.

```swift
enum ProcessingError: Error {
    case unsupportedInput(reason: String)           // Not MP4, missing adrv/adco, corrupt asset
    case telemetryMissing(reason: String)           // Required channels or timing anchors missing
    case telemetryDecodeFailed(reason: String)      // Parse/decode failure
    case planningFailed(reason: String)             // Activity or highlight segment planning failure
    case renderFailed(reason: String)               // Export/composition failure
    case cancelled
}
```

Error handling rules:
1. Each failed file remains isolated; queue continues for other files.
2. UI shows high-level category and key detail.
3. Internal diagnostics include lower-level cause chain for debugging.

## Data Flow
### Full Mode
1. Ingest input -> build `JobRequest`.
2. Extract telemetry -> build `TelemetrySession`.
3. Compute drive windows.
4. If `autoTrimNonDriving == true`, convert drive windows to render segments.
5. Render overlayed output using full-mode segment strategy.
6. Emit `JobResult` and update queue state.

### Highlights Mode
1. Ingest input -> build `JobRequest`.
2. Extract telemetry -> build `TelemetrySession`.
3. Select highlight segments deterministically within budget.
4. Render overlayed highlight output.
5. Emit `JobResult` and update queue state.

## macOS Stack Decisions
1. UI: SwiftUI.
2. Concurrency: Swift structured concurrency (`async/await`, actors where needed).
3. Media read/compose/export: AVFoundation.
4. Encoding: hardware-accelerated HEVC via VideoToolbox-backed AVFoundation export path.
5. Performance helpers: Accelerate where useful for feature aggregation.

## Current Snapshot (2026-02-15)
Implemented now:
1. Native MP4 telemetry extraction core (direct file parsing).
2. `adco` metadata parsing (`adud`, `adcr`, `adcp`) with calibration metadata capture.
3. Packet header extraction and payload sampling from mapped sample/chunk offsets.
4. Required-channel alias resolver for the six planning-critical channels.
5. Deterministic highlight scoring and per-file segment selection.
6. AVFoundation highlights export path with telemetry overlay burn-in.
7. 10 Hz overlay telemetry timeline with per-frame interpolation.
8. Single-window SwiftUI UX with live per-file export progress.
9. Telemetry extraction internals refactored into modular files:
   - `MP4BoxParser.swift`
   - `AliveDriveMetadataParser.swift`
   - `TelemetryDecoder.swift`
   - `HighlightPlanner.swift`
   - `TelemetryExtraction.swift` (orchestration)

Not implemented yet:
1. Full-mode non-driving trim segmentation and toggle behavior.
2. Full-mode telemetry overlay path.
3. Final hardening/performance validation pass for release readiness.

## Non-Goals for Architecture MVP
1. Cross-platform abstractions for iOS/iPadOS.
2. Plugin systems for custom overlays.
3. Model-based ranking infrastructure.

## Locked MVP Decisions (Documented Verbatim)
1. Full mode outputs one file per input with auto non-driving trim enabled by default and toggleable.
2. Highlights mode MVP is per-file output only.
3. Controls are preset-only in MVP.
4. Default export is source-matched HEVC.
5. Priority is deterministic reproducible results.
6. Highlight engine is new deterministic rules-based logic.
7. Local-only processing.

## Traceability
- Product requirements source: [PRD.md](./PRD.md)
- Build sequencing source: [IMPLEMENTATION_PLAN.md](./IMPLEMENTATION_PLAN.md)
- Validation source: [TEST_PLAN.md](./TEST_PLAN.md)
