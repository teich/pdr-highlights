# CaddyVideoOverlay Checkpoint

Last Updated: 2026-02-15

## Current Working State
1. App UX is single-window and extraction-first.
2. `Process` runs native telemetry extraction and planning previews only (no render output yet).
3. Native extraction is implemented from MP4 file internals (no FFmpeg subprocess).

## Implemented Pipeline
1. Find telemetry track:
   - Parse MP4 boxes.
   - Locate `moov/trak/mdia/hdlr == adrv`.
   - Locate `stsd` entry `adco`.
2. Parse metadata:
   - `adud` unit dictionary
   - `adcr` rate definitions and channel raw types
   - `adcp` channel tags + calibration metadata
3. Read sample payload stream:
   - Parse `stsz`, `stsc`, `stco/co64`
   - Map sample/chunk offsets into packet bytes
4. Decode first channel values:
   - Raw type decoding (1..10)
   - Numeric calibration apply/clamp
   - Bitfield mask handling (numeric preview)
5. Resolve required channels via aliases:
   - speed, throttle, brake, engineSpeed, latAccel, lonAccel
6. Build per-second feature buckets:
   - speed_mps, throttle, brake, rpm, lat_g, lon_g, sample count

## UI Surfaces
1. Resolved Required Channels (copyable)
2. Feature Timeline Preview (copyable)

## Verified Result Snapshot
- Required channels resolved on real fixture.
- Feature timeline produced plausible values (rpm/control/g activity).

## Next Steps
1. Full-mode trim window generation from feature buckets.
2. Highlights segment planner from same feature buckets.
3. AVFoundation render integration for full/highlights outputs.

## Key Files
- `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/TelemetryExtraction.swift`
- `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/AppViewModel.swift`
- `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay/ContentView.swift`
- `/Users/oren/src/CaddyVideoOverlay/docs/IMPLEMENTATION_PLAN.md`
