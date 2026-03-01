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

## Releasing DMG to Cloudflare R2

1. Copy `.env.example` to `.env` and fill in `R2_BUCKET` and `R2_PUBLIC_BASE_URL`.
2. Build, sign, notarize, and publish (default):
   - `./scripts/build-dmg.sh`
   - `./scripts/build-dmg.sh --publish`
3. Ensure Cloudflare auth is available to Wrangler (`wrangler login` or API token env vars). The script uses global `wrangler` when present, otherwise `npx wrangler`.
4. Set `CLOUDFLARE_ACCOUNT_ID` in `.env` to avoid uploading to the wrong Cloudflare account context.
5. To re-upload an existing DMG without rebuilding/notarizing:
   - `./scripts/build-dmg.sh --upload --dmg-path ./build/PDRHighlights-<version>.dmg`
   - If omitted, `--dmg-path` defaults to `./build/PDRHighlights-<marketingVersion>.dmg`.
6. To build/sign/notarize without uploading:
   - `./scripts/build-dmg.sh --build-only`

Publish mode uploads both immutable and stable download objects:

- `releases/PDRHighlights-<marketingVersion>-<buildNumber>.dmg`
- `releases/PDRHighlights-latest.dmg`
- `releases/PDRHighlights-<marketingVersion>-<buildNumber>.sha256`
- `releases/PDRHighlights-latest.sha256`

Point the marketing site download button at the stable URL:

- `<R2_PUBLIC_BASE_URL>/releases/PDRHighlights-latest.dmg`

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
