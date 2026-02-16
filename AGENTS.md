# CaddyVideoOverlay Agent Guide

This repository is a solo side project. Optimize for clarity, small safe changes, and quick iteration over process-heavy patterns.

## Project Layout
- `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay`: App code.
- `/Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay.xcodeproj`: Xcode project.

## Architecture Map
- `ContentView.swift`: SwiftUI shell and UI wiring.
- `AppViewModel.swift`: Main UI-facing orchestration.
- `TelemetryExtraction.swift`: End-to-end telemetry extraction orchestration.
- `MP4BoxParser.swift`: MP4 box and table parsing.
- `AliveDriveMetadataParser.swift`: `adco/adud/adcr/adcp` metadata parsing.
- `TelemetryDecoder.swift`: Observation decoding and telemetry sample generation.
- `HighlightPlanner.swift`: Highlight scoring and segment selection.
- `MP4DiscoveryService.swift`: MP4 discovery + input dedupe.
- `OutputPathService.swift`: Collision-safe output path selection.
- `ThumbnailService.swift`: Thumbnail generation.

## Canonical Commands
- Build:
  - `xcodebuild -project /Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay.xcodeproj -scheme CaddyVideoOverlay -configuration Debug -sdk macosx build`
- Quick file listing:
  - `rg --files /Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay`
- Search code:
  - `rg -n "<pattern>" /Users/oren/src/CaddyVideoOverlay/CaddyVideoOverlay`

## Working Conventions
- Keep behavior changes explicit and localized.
- Prefer extracting small helper types over growing `AppViewModel`.
- Avoid silent destructive behavior (especially output file overwrites).
- Keep UI strings and behavior aligned with actual product behavior.
- Keep async tasks cancellation-safe and main-thread UI updates in `MainActor`.

## Output/File Safety Rules
- When exporting batches to a folder, output names must be unique within the run.
- Never rely on implicit overwrites for multi-file workflows.
- Single-file explicit save locations can still be replace-on-export.

## PR Checklist (Lightweight)
- Builds successfully with `xcodebuild`.
- No new deprecation warnings in touched paths.
- No unused helper paths introduced.
- User-visible behavior changes are reflected in labels/messages.
