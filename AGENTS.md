# PDRHighlights Agent Guide

This repository is a solo side project. Optimize for clarity, small safe changes, and quick iteration over process-heavy patterns.

## Project Layout
- `./PDRHighlights`: App code (UI, view models, export workflow). Default actor isolation is `MainActor`.
- `./Packages/PDRCore`: Local Swift 6 package with all non-UI logic. No default isolation; heavy entry points are `@concurrent` so they never run on the main thread.
- `./PDRHighlights.xcodeproj`: Xcode project (references `Packages/PDRCore` as a local package).
- `./PDRHighlightsTests`: App-level Swift Testing suites (view model, export workflow, UI helpers).

## Architecture Map
App (`PDRHighlights/`):
- `ContentView.swift`: SwiftUI shell, export sheet, skipped-files alert.
- `SidebarView.swift`: File list, include/exclude controls (tri-state + row toggles), drag/drop, context menu.
- `DetailPaneView.swift`: Preview, highlight timeline, export actions.
- `ExportProgressSheet.swift`: Export progress UI and status messaging.
- `OverlayTimingSettingsView.swift`: Telemetry/overlay timing offset settings and debug HUD toggle.
- `Models.swift`: `FileItem`, the single per-file record (status, analysis, inclusion, excluded segments, thumbnail).
- `AppViewModel.swift`: File list, analysis scheduling, inclusion, export entry points.
- `ExportWorkflow.swift`: Full/reel export orchestration; drains progress before returning so the final status always wins.
- `PreviewPlayerModel.swift` / `PreviewClipPlaybackController.swift`: Detail-pane AVPlayer and clip playback.

Core (`Packages/PDRCore/Sources/PDRCore/`):
- `TelemetryAnalyzer.swift`: One pass per file -> `FileAnalysis` (whole-file stats, overlay samples, best + maybe-interesting segments). Typed `TelemetryAnalysisError`.
- `MP4BoxParser.swift`: MP4 box and sample-table parsing.
- `AliveDriveMetadataParser.swift`: `adco/adud/adcr/adcp` metadata parsing.
- `TelemetryDecoder.swift`: Packet decoding into overlay samples and per-second feature buckets.
- `HighlightPlanner.swift`: Scoring, segment selection, and the non-overlapping best/maybe merge.
- `OverlayRenderer.swift`: HUD rendering/compositing.
- `ExportService.swift`: AVAssetReader/Writer overlay pipeline for full and reel exports.
- `ConcurrencyLimiter.swift`: FIFO, cancellation-aware limit on concurrent analyses.
- `OutputPathService.swift`, `MP4DiscoveryService.swift`, `ThumbnailService.swift`: Paths, discovery, thumbnails.

## Canonical Commands
- Build app:
  - `xcodebuild -project PDRHighlights.xcodeproj -scheme PDRHighlights -configuration Debug -sdk macosx build`
- Test app:
  - `xcodebuild -project PDRHighlights.xcodeproj -scheme PDRHighlights -configuration Debug -sdk macosx -destination 'platform=macOS' test`
- Test core (fast, no Xcode project):
  - `swift test --package-path Packages/PDRCore`
- Search code:
  - `rg -n "<pattern>" PDRHighlights Packages/PDRCore/Sources`

## Working Conventions
- Keep behavior changes explicit and localized.
- Prefer extracting small helper types over growing `AppViewModel`.
- New non-UI logic goes in `PDRCore`; keep its public surface small and its heavy work `@concurrent`.
- Per-file state lives on `FileItem`; don't add parallel `[path: value]` dictionaries to the view model.
- Background work that writes back to the view model must check it is still current (see the analysis token in `AppViewModel`).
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
- App tests run in Swift 6 mode with `MainActor` default isolation; mark suites that touch app types `@MainActor`.
- Put tests for parsing/decoding/planning/export in `Packages/PDRCore/Tests`; app tests use the stubs in `PDRHighlightsTests/TestSupport.swift`.
- Do not use `NSLock.lock()/unlock()` from async contexts in tests; prefer actor-backed stubs (`StubAnalyzer`, `StubExporter`).
- For SwiftUI crash fixes driven by selection/fallback logic, extract a small pure helper and unit test it directly.

## Output/File Safety Rules
- When exporting batches to a folder, output names must be unique within the run.
- Never rely on implicit overwrites for multi-file workflows.
- Exports always go to a user-chosen folder (SwiftUI `.fileImporter`); file names come from `OutputPathService` and never replace an existing file.

## PR Checklist (Lightweight)
- Builds successfully with `xcodebuild`, and `swift test --package-path Packages/PDRCore` passes.
- No new deprecation warnings in touched paths.
- No unused helper paths introduced.
- User-visible behavior changes are reflected in labels/messages.
