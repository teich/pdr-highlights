# PDRHighlights Agent Guide

This repository is a solo side project. Optimize for clarity, small safe changes, and quick iteration over process-heavy patterns.

## Project Layout
- `/Users/oren/src/PDRHighlights/PDRHighlights`: App code.
- `/Users/oren/src/PDRHighlights/PDRHighlights.xcodeproj`: Xcode project.
- `/Users/oren/src/PDRHighlights/PDRHighlightsTests`: Swift Testing test suites.

## Architecture Map
- `ContentView.swift`: SwiftUI shell and UI wiring.
- `SidebarView.swift`: File list, include/exclude controls (tri-state + row toggles), and drag/drop area.
- `DetailPaneView.swift`: Main detail panel and export actions.
- `ExportProgressSheet.swift`: Export progress UI and status messaging.
- `OverlayTimingSettingsView.swift`: Telemetry/overlay timing offset settings and debug HUD toggle.
- `AppViewModel.swift`: Main UI-facing orchestration, selection state, and export flows.
- `TelemetryExtraction.swift`: End-to-end telemetry extraction orchestration.
- `MP4BoxParser.swift`: MP4 box and table parsing.
- `AliveDriveMetadataParser.swift`: `adco/adud/adcr/adcp` metadata parsing.
- `TelemetryDecoder.swift`: Observation decoding and telemetry sample generation.
- `HighlightPlanner.swift`: Highlight scoring and segment selection.
- `MP4DiscoveryService.swift`: MP4 discovery + input dedupe.
- `OutputPathService.swift`: Collision-safe output path selection.
- `ThumbnailService.swift`: Thumbnail generation.
- `ExportService.swift`: Multi-file export orchestration and video writing integration.
- `OverlayRenderer.swift`: HUD rendering/compositing pipeline.

## Canonical Commands
- Build:
  - `xcodebuild -project /Users/oren/src/PDRHighlights/PDRHighlights.xcodeproj -scheme PDRHighlights -configuration Debug -sdk macosx build`
- Test:
  - `xcodebuild -project /Users/oren/src/PDRHighlights/PDRHighlights.xcodeproj -scheme PDRHighlights -configuration Debug -sdk macosx -destination 'platform=macOS' test`
- Quick file listing:
  - `rg --files /Users/oren/src/PDRHighlights/PDRHighlights`
- Search code:
  - `rg -n "<pattern>" /Users/oren/src/PDRHighlights/PDRHighlights`

## Working Conventions
- Keep behavior changes explicit and localized.
- Prefer extracting small helper types over growing `AppViewModel`.
- Avoid silent destructive behavior (especially output file overwrites).
- Keep UI strings and behavior aligned with actual product behavior.
- Keep async tasks cancellation-safe and main-thread UI updates in `MainActor`.
- Keep include/exclude selection behavior consistent across sidebar controls and menu commands.
- Keep overlay timing adjustment behavior/settings labels aligned with actual export behavior.
- In `maybeInteresting` mode, merged segment lists should be non-overlapping to avoid repeated clips in exports.
- In `.full` mode, export path should apply telemetry overlay rendering (not plain passthrough copy).

## Testing Conventions
- Prefer Swift Testing (`import Testing`) for new tests.
- For bug reports, add a failing regression test first when feasible, then implement the fix.
- Favor deterministic unit tests around pure merge/planning/export-selection logic over large media fixtures.

## Output/File Safety Rules
- When exporting batches to a folder, output names must be unique within the run.
- Never rely on implicit overwrites for multi-file workflows.
- Single-file explicit save locations can still be replace-on-export.

## PR Checklist (Lightweight)
- Builds successfully with `xcodebuild`.
- No new deprecation warnings in touched paths.
- No unused helper paths introduced.
- User-visible behavior changes are reflected in labels/messages.
