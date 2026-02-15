# CaddyVideoOverlay Product Requirements Document (PRD)

Version: 0.1  
Status: Draft for implementation kickoff  
Last Updated: 2026-02-15

## Summary
CaddyVideoOverlay is a macOS desktop app that takes one MP4 file or a folder of MP4 files containing AliveDrive telemetry data and exports telemetry-overlay videos in one of two modes:
- `Full` mode for full-drive outputs with automatic non-driving trims.
- `Highlights` mode for condensed, high-interest outputs.

This document defines the locked MVP scope and product behavior.  
Implementation details are defined in:
- [Architecture](./ARCHITECTURE.md)
- [Implementation Plan](./IMPLEMENTATION_PLAN.md)
- [Test Plan](./TEST_PLAN.md)

Input references only (not implementation constraints):
- [Native macOS Port Blueprint](./MACOS_APP_PORTING_BLUEPRINT.md)
- [AliveDrive Format](./ALIVEDRIVE_FORMAT.md)

## Product Goal
Provide fast, deterministic, local-first generation of telemetry-overlay driving videos on modern Mac hardware, with simple controls and reliable batch processing.

## Target Users
- Drivers and motorsport enthusiasts who record track/day-drive sessions with telemetry-enabled cameras.
- Users who need repeatable outputs from one file or many files without complex editing workflows.

## User Jobs
1. Import one file quickly and export an overlayed full or highlights output.
2. Import a folder of files and run a queue with per-file progress and failure visibility.
3. Use simple presets and defaults without manually tuning scoring formulas.
4. Re-run the same job and get the same result deterministically.

## Platform and Product Scope
- Platform: macOS desktop app only.
- Hardware/OS baseline: Apple Silicon and macOS 26+.
- Compatibility priority: latest macOS and hardware capabilities over backward compatibility.
- Processing model: fully local/on-device.

## MVP Modes
### Full Mode
- Produces one output file per input file.
- Preserves the full driving session timeline while trimming non-driving/paddock time.
- Automatic non-driving trim is enabled by default and user-toggleable.

### Highlights Mode
- Produces one highlights output file per input file for MVP.
- Uses a deterministic rules-based selection engine.
- Designed to aggressively focus on highest-interest moments.

## Inputs
- Supported input container: `.mp4`.
- Input selection:
  - Single file.
  - Folder of files for batch processing.
- Telemetry requirement:
  - File must contain a valid AliveDrive telemetry track (`adrv` + `adco` sample entry).
  - Files without usable telemetry are treated as unsupported inputs with actionable errors.

## Outputs
- Default codec/profile: source-matched HEVC when possible.
- Output location: user-selected output directory.
- Naming conventions:
  - Full mode: `<input_stem>.full.overlay.mp4`
  - Highlights mode: `<input_stem>.highlights.mp4`
- One output per input file in MVP for both modes.

## UX Scope (MVP)
- Single-window workflow.
- Drag-and-drop file/folder intake for `.mp4`.
- Mode selector (`Full`, `Highlights`).
- `Process` action for export flow.
- Copyable in-app highlights segment preview.
- Progress/status feedback and clear failure messages.

## In Scope (MVP)
- Telemetry extraction from supported AliveDrive-in-MP4 inputs.
- Required-channel alias resolution and feature timeline generation.
- Full mode rendering pipeline with auto trim toggle.
- Highlights mode deterministic segment selection and rendering.
- Telemetry-to-media time mapping abstraction.
- Overlay rendering with preset telemetry fields.

## Out of Scope (MVP)
- iPhone/iPad apps.
- Intel Mac support.
- Multi-file combined highlights reel output.
- Expert-level manual tuning UI of all scoring internals.
- ML-driven highlight ranking.
- Cloud/off-device processing.

## Non-Functional Requirements
- Determinism: identical input + settings must produce consistent outputs.
- Reliability: batch failures isolate to affected files.
- Performance: optimized for Apple Silicon acceleration paths.
- Observability: structured diagnostics for job failures.

## Locked MVP Decisions (Documented Verbatim)
1. Full mode outputs one file per input with auto non-driving trim enabled by default and toggleable.
2. Highlights mode MVP is per-file output only.
3. Controls are preset-only in MVP.
4. Default export is source-matched HEVC.
5. Priority is deterministic reproducible results.
6. Highlight engine is new deterministic rules-based logic.
7. Local-only processing.

## Success Criteria
1. Users can process one file or many files end-to-end in either mode.
2. Queue behavior is transparent with per-file status and failures.
3. Outputs are deterministic and use default source-matched HEVC exports.
4. MVP scope is fully covered by implementation and test plans without unresolved product decisions.

## Related Documents
- Architecture details: [ARCHITECTURE.md](./ARCHITECTURE.md)
- Chunked execution roadmap: [IMPLEMENTATION_PLAN.md](./IMPLEMENTATION_PLAN.md)
- Validation and acceptance testing: [TEST_PLAN.md](./TEST_PLAN.md)

## Checkpoint (2026-02-15)
- Telemetry extraction path is implemented directly from MP4 box/sample parsing (no FFmpeg subprocess).
- Implemented and verified on real input:
  - `moov/trak/mdia/hdlr == adrv`
  - `stsd` contains `adco`
  - `adud`, `adcr`, `adcp` parsing
  - sample/chunk mapping via `stsz/stsc/stco|co64`
  - packet header decoding (`timestamp`, `flags`, `payload_len`)
- Required channel aliases resolve successfully for:
  - speed, throttle, brake, engineSpeed, latAccel, lonAccel
- Deterministic highlights planner is implemented and exported output is produced.
- Highlights output has telemetry HUD overlay using native AVFoundation composition.
- Overlay data path is 10 Hz (decisecond samples) with interpolation for per-frame rendering.
- Single-file export progress is shown live in UI.
