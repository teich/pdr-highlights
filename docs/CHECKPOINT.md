# CaddyVideoOverlay Checkpoint

Last Updated: 2026-02-15

## Current Working State
1. App UX is single-window, drag/drop, mode-select, process/export.
2. `Process` performs real export (not validation-only):
   - `Highlights`: deterministic segment selection + stitched highlights output + telemetry HUD burn-in.
   - `Full`: full-length export path (no trim/overlay yet).
3. Telemetry extraction and planning are native (no FFmpeg subprocess).

## Implemented Pipeline
1. MP4 telemetry discovery:
   - Parse MP4 boxes.
   - Locate `moov/trak/mdia/hdlr == adrv`.
   - Verify `stsd` contains `adco`.
2. AliveDrive metadata decode:
   - `adud`, `adcr`, `adcp` parsing.
   - Calibration and raw type handling.
3. Sample/chunk mapping and packet decode:
   - `stsz`, `stsc`, `stco/co64`.
   - Packet records decoded from telemetry payload stream.
4. Planning:
   - Required channel alias resolution.
   - Deterministic scoring and highlight segment selection.
5. Overlay:
   - 10 Hz telemetry timeline generated from decoded observations.
   - Highlights HUD uses mapped source-time + interpolated decisecond samples.
6. Export:
   - Native AVFoundation composition/export.
   - Single-file progress feedback during export.

## Current UI Surfaces
1. File intake and mode selector.
2. Per-file progress/status.
3. Copyable `Highlights Segment Preview` panel.

## Refactor Status
Telemetry extraction code has been split for maintainability:
1. `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/TelemetryExtraction.swift` (orchestration)
2. `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/MP4BoxParser.swift`
3. `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/AliveDriveMetadataParser.swift`
4. `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/TelemetryDecoder.swift`
5. `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/HighlightPlanner.swift`

## Verified Result Snapshot
1. Highlights export works end-to-end on real test input.
2. Telemetry overlay is visible in highlights output and updates smoothly.
3. Live export progress is visible for single-file runs.

## Remaining MVP Gaps
1. Full mode non-driving auto trim planning and render behavior.
2. Full mode telemetry overlay path.
3. Additional fixture-based validation and determinism regression coverage.

## Next Steps
1. Implement full-mode trim window generation and apply to full export.
2. Port telemetry HUD overlay to full mode.
3. Add determinism and overlay continuity regression tests for 10 Hz timeline.
