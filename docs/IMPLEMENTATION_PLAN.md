# CaddyVideoOverlay Implementation Plan

Version: 0.1  
Status: Locked for MVP execution  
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

## Execution Constraints
1. Keep scope strictly within PRD MVP.
2. Preserve stable interfaces defined in `ARCHITECTURE.md`.
3. Maintain deterministic behavior as a first-class objective.
4. Use local-only processing and Apple Silicon acceleration paths.

## Chunked Delivery Plan (0 through 6)
### Chunk 0: Documentation Baseline
Scope:
1. Create and lock `PRD.md`, `ARCHITECTURE.md`, `IMPLEMENTATION_PLAN.md`, `TEST_PLAN.md`.
2. Ensure all docs cross-reference one another.
3. Confirm no unresolved MVP product/architecture questions remain.

Exit Criteria:
1. All four docs exist and are internally consistent.
2. Team agrees implementation can start without additional design decisions.

### Chunk 1: App Shell and Queue Skeleton
Scope:
1. Replace starter UI with:
   - import controls (file/folder)
   - mode selector
   - output folder selector
   - queue list with status/progress
2. Implement core job state model and queue lifecycle transitions.
3. Wire placeholder pipeline stages with dry-run execution.

Exit Criteria:
1. User can enqueue and run dry-run jobs in both modes.
2. Queue state transitions work per-file and support cancellation.
3. UI shows per-file status without crashes.

### Chunk 2: Telemetry Extraction Core
Scope:
1. Implement telemetry extraction pipeline for supported AliveDrive MP4 inputs.
2. Validate required telemetry channels and timing anchors.
3. Emit structured diagnostics on unsupported/corrupt inputs.

Exit Criteria:
1. Extractor returns normalized `TelemetrySession` for canonical fixtures.
2. Missing/invalid telemetry path returns classified errors.
3. Extraction outputs are stable and usable by downstream planners.

### Chunk 3: Full Mode End-to-End
Scope:
1. Implement drive activity detection and non-driving trim window generation.
2. Support auto trim toggle behavior.
3. Implement full mode render pipeline with overlay and default HEVC export.

Exit Criteria:
1. One output per input is generated in full mode.
2. Auto trim on/off behavior is correct and testable.
3. Output has overlay + audio continuity and valid playback.

### Chunk 4: Highlights Mode End-to-End
Scope:
1. Implement deterministic highlights selection service.
2. Build segment planning with budget enforcement and stable tie-breaks.
3. Render highlights outputs per file with overlay.

Exit Criteria:
1. One highlights output per input file is generated.
2. Repeated runs on same input/settings yield deterministic segment boundaries.
3. Outputs respect target duration budget and sequencing rules.

### Chunk 5: Batch Hardening and UX Polish
Scope:
1. Improve per-file error clarity and diagnostics visibility.
2. Add retry for failed items and robust cancel behavior.
3. Improve queue usability and completion affordances.

Exit Criteria:
1. Batch processing remains stable across mixed good/bad inputs.
2. Failed items can be retried without relaunch.
3. Users can quickly identify success outputs and failure reasons.

### Chunk 6: Quality Gate and Release Prep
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
6. Queue handles single and batch flows with per-file status/errors.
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
1. Risk: queue deadlocks or cancellation races under load.
2. Mitigation: actor-backed coordinator and stress tests with mixed batches.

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
