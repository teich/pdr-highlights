# CaddyVideoOverlay Test Plan

Version: 0.1  
Status: Locked for MVP validation  
Last Updated: 2026-02-15

## Summary
This document defines how MVP will be validated functionally and non-functionally.  
It maps tests directly to product requirements and architecture constraints.

Requirements source:
- [PRD.md](./PRD.md)

Architecture source:
- [ARCHITECTURE.md](./ARCHITECTURE.md)

Delivery sequence source:
- [IMPLEMENTATION_PLAN.md](./IMPLEMENTATION_PLAN.md)

## Test Strategy
1. Prioritize end-to-end behavior per mode and per-file queue reliability.
2. Enforce deterministic output checks for repeated runs.
3. Validate clear and classified error behavior for unsupported inputs.
4. Measure performance and memory stability on Apple Silicon target hardware.

## Test Environment Baseline
1. Hardware: Apple Silicon Mac.
2. OS: macOS 26+.
3. Media fixtures:
   - Valid single-file telemetry clips.
   - Mixed telemetry and non-telemetry MP4 sets.
   - Longer-duration clips for performance tests.
4. Build configuration:
   - Release-like settings for performance validation.
   - Deterministic constants/config pinned for regression runs.

## Functional Test Scenarios
### Full Mode Scenarios
1. Single-file full mode with auto trim enabled:
   - Verify one output generated.
   - Verify leading/trailing non-driving windows are trimmed.
   - Verify overlay appears and audio is continuous.
2. Single-file full mode with auto trim disabled:
   - Verify one output generated.
   - Verify timeline is not auto-trimmed.
3. Multi-file full mode batch:
   - Verify one output per input file.
   - Verify per-file status updates and isolated failures.

### Highlights Mode Scenarios
1. Single-file highlights mode:
   - Verify one highlights output generated.
   - Verify duration budget and ordering behavior.
2. Multi-file highlights mode batch (MVP per-file behavior):
   - Verify one highlights output per input file.
   - Verify no combined reel is produced in MVP.
3. Queue interaction:
   - Verify cancel operation transitions job state cleanly.
   - Verify retry of failed file does not require app restart.

## Determinism Regression Tests
1. Re-run identical job inputs/settings at least 3 times:
   - Segment boundaries match to frame-level tolerance.
   - Output duration and ordering remain stable.
2. Validate deterministic tie-break behavior:
   - Equal-score candidate segments resolve in a stable order.
3. Full mode deterministic trimming:
   - Same input/settings produce identical trim boundaries.

## Telemetry Error Tests
1. Missing telemetry track (`adrv`/`adco` absent):
   - Expect `unsupportedInput` classification.
   - Error message indicates telemetry track not found.
2. Corrupt telemetry metadata:
   - Expect `telemetryDecodeFailed`.
   - Queue continues processing remaining files.
3. Required channels missing:
   - Expect `telemetryMissing`.
   - Error details include missing channel tags/context.
4. Invalid file type:
   - Expect `unsupportedInput` with clear file-type reason.

## Timing and Overlay Continuity Tests
1. Time mapping monotonicity:
   - No backward jumps in telemetry-to-media mapping.
2. Segment boundary integrity:
   - Cuts align with expected media timeline points.
3. Overlay cadence:
   - Text updates remain stable and readable.
4. Audio continuity:
   - No major audio discontinuities at segment joins.
5. Spot checks:
   - Overlay values at selected timestamps match telemetry source values.

## Performance and Memory Stability Tests (Apple Silicon)
1. Throughput test:
   - Process representative batch of short + long clips.
   - Track elapsed time per file and total batch time.
2. Memory stability test:
   - Monitor peak memory and sustained memory growth.
   - No unbounded growth across multi-file batches.
3. Cancellation/retry under load:
   - Repeated cancel/retry actions do not leak resources or deadlock queue.

## Acceptance Checklist Mapped to PRD
| Requirement ID | Requirement | Validation |
|---|---|---|
| PRD-01 | Full mode outputs one file per input with auto-trim toggle | Full mode scenarios 1-3 |
| PRD-02 | Highlights mode MVP is per-file output only | Highlights scenarios 1-2 |
| PRD-03 | Preset-only controls | UI/behavior verification in full + highlights runs |
| PRD-04 | Default export is source-matched HEVC | Export metadata validation on produced files |
| PRD-05 | Deterministic reproducible results | Determinism regression suite |
| PRD-06 | New deterministic rules-based highlight engine | Segment behavior + deterministic checks |
| PRD-07 | Local-only processing | No network dependency in processing paths |
| PRD-08 | Queue with per-file status and errors | Queue interaction + batch scenarios |
| PRD-09 | Apple Silicon, macOS 26+ baseline | Environment baseline verification |

## Exit Criteria for MVP Validation
1. All acceptance checklist rows pass.
2. No unresolved blocker defects remain in core processing paths.
3. Determinism regressions are stable across repeated runs.
4. Performance/memory tests show acceptable stability for intended batch workflows.

## Locked MVP Decisions (Documented Verbatim)
1. Full mode outputs one file per input with auto non-driving trim enabled by default and toggleable.
2. Highlights mode MVP is per-file output only.
3. Controls are preset-only in MVP.
4. Default export is source-matched HEVC.
5. Priority is deterministic reproducible results.
6. Highlight engine is new deterministic rules-based logic.
7. Local-only processing.
