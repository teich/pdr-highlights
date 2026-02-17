# CaddyVideoOverlay — Design Review & Apple Design Award Roadmap

_Reviewed 2026-02-16_

## P0 — Architectural Issues (Fix First)

### 1. AppViewModel is a 1,588-line god object
`AppViewModel.swift` mixes UI state, file management, task queuing, export orchestration, HUD rendering (CoreImage/CGContext), timeline mapping, and NSSavePanel presentation.

**Fix:** Extract into focused types:
- `OverlayRenderer` — all the `renderOverlayImage`, `renderGForceDial`, `attributedImage`, `gForceColor` static methods (~400 lines)
- `ExportService` — `runFullExports`, `runHighlightsReelExport`, `exportHighlightsVideo`, `exportHighlightsReel`, `export(_:to:as:)`, `buildHighlightOverlayComposition` (~400 lines)
- `FileQueueManager` — quick scan queuing, highlight preview queuing, thumbnail request management (~200 lines)
- Keep `AppViewModel` as a thin coordinator

### 2. No @Observable / Observation framework
Using `ObservableObject` + `@Published` causes full-view re-renders on any property change. SwiftUI's `@Observable` macro (macOS 14+) gives fine-grained observation.

### 3. ContentView is a single monolithic file
All UI lives in one ContentView. Extract each section into its own View struct with a focused slice of state.

---

## P1 — Apple Design Award Gaps (High Impact)

### 4. No animations or transitions
Files appear/disappear instantly, status badges snap, no spring animations, no matched geometry, no content transitions.

### 5. No custom visual identity
Entirely stock SwiftUI controls. Nothing visually says "motorsport."

### 6. No Accessibility support
No `.accessibilityLabel`, no VoiceOver, no Dynamic Type, no reduced motion.

### 7. No keyboard navigation beyond Enter
Only `.defaultAction` on Export. Needs Cmd+O, Cmd+Delete, Cmd+A, arrow keys, Space, Cmd+E.

### 8. No Settings / Preferences window
No way to configure max RPM (hardcoded 7000), units (MPH only), overlay position, output quality.

---

## P2 — Best Practice Violations

### 9. Hardcoded magic numbers in overlay renderer
Raw literals: 26, 170, 120, 0.75, 7000.0, 2.2369362921. Should be named constants.

### 10. Blocking main thread with NSSavePanel.runModal()

### 11. Model types defined inside AppViewModel.swift
DroppedFileItem, QuickScanStatus, ExportError, etc. crammed into a 1,588-line file.

### 12. No unit tests

### 13. Commented-out code (summarySection)

### 14. Duplicate DateComponentsFormatter instances

---

## P3 — Polish for Award Contention

### 15. No onboarding or empty state delight
### 16. No menu bar integration
### 17. No drag feedback or drop animation
### 18. No error state UI for failed scans
### 19. Export modal is bare
### 20. No undo support
### 21. No localization infrastructure
### 22. No window title or toolbar
### 23. No Transferable / share support

---

## Implementation Status

- [x] P0-1: Extract OverlayRenderer from AppViewModel (433 lines)
- [x] P0-1: Extract ExportService from AppViewModel (255 lines)
- [x] P0-1: Extract model types to Models.swift (74 lines)
- [x] P0-2: Migrate to @Observable with @ObservationIgnored for internal state
- [x] P0-2: Rename Observation → TelemetryObservation (shadowed Observation framework)
- [x] P0-3: Extract SidebarView from ContentView (196 lines)
- [x] P0-3: Extract DetailPaneView from ContentView (143 lines)
- [x] P0-3: Extract ExportProgressSheet from ContentView (46 lines)

- [x] P1-4: Add spring animations on list mutations (add/remove/clear files)
- [x] P1-4: Add easeInOut animation on scan status changes
- [x] P1-4: Add transition on highlight filter picker appearance
- [x] P1-4: Add scale+opacity transition on status badges
- [x] P1-6: Add VoiceOver labels on sidebar checkbox buttons
- [x] P1-6: Add VoiceOver labels on status badges
- [x] P1-6: Add VoiceOver labels on highlight timeline bars
- [x] P1-6: Add accessibility hint on export button
- [x] P1-6: Add accessibility value on export progress bar
- [x] P1-7: Add ⌘O keyboard shortcut (Add Files)
- [x] P1-7: Add ⌘A / ⌘⇧A keyboard shortcuts (Select All / Deselect All)
- [x] P1-7: Add ⌘⌫ keyboard shortcut (Remove Selected)
- [x] P1-16: Add File menu with Add Files command
- [x] P1-16: Add Edit menu with Select All, Deselect All, Remove Selected

### Results
- AppViewModel: 1,588 → 727 lines (54% reduction)
- ContentView: 557 → 168 lines (70% reduction)
- No new files larger than 435 lines
