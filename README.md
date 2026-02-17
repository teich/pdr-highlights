# Caddy Video Overlay

A macOS app that reads embedded telemetry from motorsport video recordings (AliveDrive/Cosworth MP4 files) and exports videos with a real-time HUD overlay showing speed, RPM, throttle, brake, G-forces, and steering.

## Features

- **Telemetry extraction** — Parses AliveDrive metadata embedded in MP4 containers
- **HUD overlay** — Renders speed, RPM, throttle/brake bars, G-force dial, and steering indicator
- **Highlights reel** — Automatically detects interesting moments (hard braking, high G, WOT) and stitches them into a single video
- **Full overlay export** — Exports complete videos with telemetry overlay composited in
- **Batch processing** — Drop multiple files, select which to include, export all at once

## Requirements

- macOS 15+
- Xcode 26.2+

## Project Structure

```
CaddyVideoOverlay/
├── App/            App entry point
├── Views/          SwiftUI views (sidebar, detail pane, export sheet)
├── ViewModels/     AppViewModel coordinator
├── Models/         Data types and enums
├── Services/       Telemetry extraction, export, thumbnails, file discovery
├── Parsing/        MP4 box parser, AliveDrive metadata decoder
└── Rendering/      HUD overlay renderer (CoreImage/CGContext)
```
