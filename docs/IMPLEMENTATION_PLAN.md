# CaddyVideoOverlay Implementation Plan

Version: 0.3  
Status: Active execution (checkpointed)  
Last Updated: 2026-02-15

## Summary
This plan sequences MVP work into small, implementation-ready chunks.  
It is designed so each chunk produces a testable increment and does not require product re-decisions.

Requirements source:
- [PRD.md](./PRD.md)

Architecture source:
- [ARCHITECTURE.md](./ARCHITECTURE.md)

Validation source:
- [TEST_PLAN.md](./TEST_PLAN.md)
- [CHECKPOINT.md](./CHECKPOINT.md)

## Execution Constraints
1. Keep scope strictly within PRD MVP.
2. Preserve stable interfaces defined in `ARCHITECTURE.md`.
3. Maintain deterministic behavior as a first-class objective.
4. Use local-only processing and Apple Silicon acceleration paths.

## Progress Checkpoint (2026-02-15)
### Completed
1. Chunk 0: Documentation baseline created and cross-referenced.
2. Chunk 1 (re-scoped UX):
   - Single-window drag/drop UI.
   - Mode selector and process action.
   - In-app progress/status and highlights segment preview.
3. Chunk 2 (core extraction milestone):
   - MP4 structure traversal to telemetry track.
   - `adco` metadata parsing (`adud`, `adcr`, `adcp`).
   - Sample/chunk mapping from `stsz/stsc/stco|co64`.
   - Packet header and payload preview decoding.
   - Required-channel alias resolution.
   - Feature buckets and deterministic planning inputs.
4. Chunk 4 (highlights planner):
   - Deterministic rules-based highlight scoring/selection.
   - Segment budgeting and stable ordering.
5. Chunk 5 (partial render integration):
   - Real highlights export path (stitched segments).
   - 10 Hz telemetry overlay burn-in on highlights output.
   - Live per-file export progress.
6. Telemetry refactor:
   - Extraction code split into parser/decoder/planner modules.

### Verified On Real Input
1. Highlights export produced valid output video.
2. Overlay visible and updating on highlights output.
3. Segment planning and exported content align with previewed highlight ranges.

### Deferred/Removed
1. Debug extraction panels removed from UI to keep MVP workflow focused.
2. Full-mode trim and full-mode overlay deferred until after highlights path stabilization.

## Chunked Delivery Plan (0 through 6)
### Chunk 0: Documentation Baseline
Scope:
1. Create and lock `PRD.md`, `ARCHITECTURE.md`, `IMPLEMENTATION_PLAN.md`, `TEST_PLAN.md`.
2. Ensure all docs cross-reference one another.
3. Confirm no unresolved MVP product/architecture questions remain.

Exit Criteria:
1. All four docs exist and are internally consistent.
2. Team agrees implementation can start without additional design decisions.

### Chunk 1: App Shell (Completed)
Scope:
1. Replace starter UI with single-window drag/drop flow.
2. Add mode selector and process action.
3. Add status/progress and copyable in-app diagnostics.

Exit Criteria:
1. User can drop files and run extraction without crashes.
2. UI exposes deterministic, copyable extraction/planning feedback.

### Chunk 2: Telemetry Extraction Core (Completed)
Scope:
1. Implement telemetry extraction pipeline for supported AliveDrive MP4 inputs.
2. Validate required telemetry channels and timing anchors.
3. Emit structured diagnostics on unsupported/corrupt inputs.
4. Produce per-second feature bucket preview for planning.

Exit Criteria:
1. Extractor returns normalized `TelemetrySession` for canonical fixtures.
2. Missing/invalid telemetry path returns classified errors.
3. Extraction outputs are stable and usable by downstream planners.
4. Required channels resolve through canonical + legacy aliases.

### Chunk 3: Full Mode Planning and Trims (Pending)
Scope:
1. Implement drive activity detection and non-driving trim window generation from feature buckets.
2. Add trim-window preview and thresholds for tuning.
3. Support auto trim toggle behavior in planned output model.

Exit Criteria:
1. Trim windows are generated deterministically from extracted features.
2. Auto trim on/off behavior is correct and testable at planning layer.
3. Planning output is stable and ready for render integration.

### Chunk 4: Highlights Planner (Completed)
Scope:
1. Implement deterministic highlights selection service.
2. Build segment planning with budget enforcement and stable tie-breaks.
3. Surface planner preview for validation.

Exit Criteria:
1. Planner emits deterministic highlight segments per input.
2. Repeated runs on same input/settings yield deterministic segment boundaries.
3. Outputs respect target duration budget and sequencing rules.

### Chunk 5: Render Integration (In Progress)
Scope:
1. Integrate AVFoundation rendering for full + highlights planned segments.
2. Add telemetry overlay composition.
3. Enforce source-matched HEVC defaults.

Exit Criteria:
1. Rendered outputs are produced for full and highlights modes.
2. Overlay values align with extracted telemetry timeline.
3. Outputs play back with expected audio/video continuity.

Current status:
1. Highlights rendering and overlay are complete.
2. Full mode currently exports full-length output without trim/overlay.

### Chunk 6: Hardening and Release Prep
Scope:
1. Execute full `TEST_PLAN.md` matrix.
2. Measure performance/memory on Apple Silicon target hardware.
3. Prepare release candidate build with known-issues log.

Exit Criteria:
1. All acceptance checklist items in `TEST_PLAN.md` pass.
2. No blocking stability or determinism issues remain open.
3. MVP release candidate approved for initial use.

## Definition of Done (MVP)
1. Both modes are production-usable within defined scope.
2. Full mode outputs one file per input with auto-trim toggle.
3. Highlights mode outputs per-file deterministic highlights.
4. Preset-only controls are functional and clear.
5. Default export is source-matched HEVC.
6. Single-window processing flow is stable and clear.
7. Test plan acceptance checklist passes.
8. No unresolved MVP decisions remain.

## Risks and Mitigations by Phase
### Chunk 1 Risks
1. Risk: UI architecture tightly couples to processing internals.
2. Mitigation: enforce protocol boundaries and view-model isolation.

### Chunk 2 Risks
1. Risk: telemetry variants cause decode ambiguity.
2. Mitigation: fail fast with classified diagnostics and fixture-based validation.

### Chunk 3 Risks
1. Risk: false-positive/false-negative non-driving trims.
2. Mitigation: lock deterministic thresholds and validate with targeted fixtures.

### Chunk 4 Risks
1. Risk: unstable boundary behavior from floating-point conditions.
2. Mitigation: define explicit rounding/tie rules and regression-test segment boundaries.

### Chunk 5 Risks
1. Risk: overlay/timing drift after planner-to-render integration.
2. Mitigation: add timeline spot-check tests before enabling export by default.
3. Risk: render API changes in newest macOS SDKs.
4. Mitigation: use modern async AVFoundation APIs and keep compatibility checks in one module.

### Chunk 6 Risks
1. Risk: quality gate reveals late regressions.
2. Mitigation: run deterministic regressions continuously from Chunk 3 onward.

## Locked MVP Decisions (Documented Verbatim)
1. Full mode outputs one file per input with auto non-driving trim enabled by default and toggleable.
2. Highlights mode MVP is per-file output only.
3. Controls are preset-only in MVP.
4. Default export is source-matched HEVC.
5. Priority is deterministic reproducible results.
6. Highlight engine is new deterministic rules-based logic.
7. Local-only processing.

## Traceability
- Requirements: [PRD.md](./PRD.md)
- Architecture constraints: [ARCHITECTURE.md](./ARCHITECTURE.md)
- Acceptance and verification: [TEST_PLAN.md](./TEST_PLAN.md)
