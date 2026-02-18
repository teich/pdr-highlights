# PDRHighlights

A macOS app that reads embedded telemetry from motorsport video recordings (AliveDrive/Cosworth MP4 files) and exports videos with a real-time HUD overlay showing speed, RPM, throttle, brake, G-forces, and steering.

## Features

- **Telemetry extraction** — Parses AliveDrive metadata embedded in MP4 containers
- **HUD overlay** — Renders speed, RPM, throttle/brake bars, G-force dial, and steering indicator
- **Highlights reel** — Automatically detects interesting moments (hard braking, high G, WOT) and stitches them into a single video
- **Full overlay export** — Exports complete videos with telemetry overlay composited in
- **Batch processing** — Drop multiple files, select which to include, and export in one run
- **Fast selection controls** — Sidebar tri-state include toggle plus Select All / Deselect All commands
- **Overlay timing settings** — Fine-tune telemetry lead/lag offset and optional export debug HUD

## Requirements

- macOS 15+
- Xcode 26.2+

## Project Structure

```
PDRHighlights/
├── App/            App entry point
├── Views/          SwiftUI views (sidebar, detail pane, export sheet, timing settings)
├── ViewModels/     AppViewModel orchestration and state
├── Models/         Data types and enums
├── Services/       Telemetry extraction, export pipeline, thumbnails, file discovery
├── Parsing/        MP4 box parser, AliveDrive metadata decoder
└── Rendering/      HUD overlay renderer (CoreImage/CGContext)
```
