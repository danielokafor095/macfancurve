# Changelog

All notable changes to MacFanCurve will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.3] - 2026-12-05

### Fixed

- **Fan Curve Node Dragging on macOS 15.7**: Fixed an issue where per-node `.position()` layout containers in `ThermalCurveCanvasView` caused the last node to intercept pointer hits across the canvas on macOS 15.7.x. Replaced per-node `.position()` gestures with a single canvas-level `DragGesture`, deterministic nearest-node hit-testing (`hitTestPointIndex` with active-node tie-breaking), continuous-hover handle highlighting, and `.offset`-positioned `28×28` handles, backed by headless drag, geometry, hit-test, and undo/redo regression checks in `--verify-menu`.

## [1.0.2] - 2026-12-03

### Changed

- **Unified Destructive Footer Push Button**: Updated custom profile deletion to use a right-aligned destructive `MacSettingsFooterPushButton` matching the native macOS System Settings push-button style (neutral `26pt` chrome with red label at rest, restrained red tint and border on hover/press), positioned above the safe-range footer.
- **Centered Detail Footers**: Centered footer labels across custom profiles, built-in presets, and the Thermal Monitor view to eliminate horizontal layout shift when switching detail views, alongside refreshed bilingual Light/Dark README previews.

### Fixed

- **Test & CI Reliability**: Replaced wall-clock sleeps in helper watchdog, adaptive polling, and headless UI verifier checks with deterministic synchronization gates and bounded polling (`waitUntil`), and deduplicated redundant CI `--verify-menu` runs.

## [1.0.1] - 2026-11-30

### Changed

- **App Icon Redesign**: Replaced the app icon with a cleaner CNC-machined metallic large-blade fan featuring an embedded blue optical bezel ring, micro-tick dial, and zero glow bleed across all macOS icon sizes (`16px`–`1024px`).
- **Bilingual Documentation & Previews**: Refined English and Simplified Chinese READMEs with clearer feature highlights (including all 7 selectable thermal curve sources), consolidated first-launch Gatekeeper & helper notes (`xattr -dr com.apple.quarantine`), streamlined local uninstall blocks, and 8 new Light/Dark bilingual previews for Fixed Speed Control and the Menu Bar.

### Added

- **Snapshot Rendering**: Added `SnapshotMenuBarRenderer` and bilingual Light/Dark fixed-speed specs to `--render-snapshots` for deterministic 2× Retina menu bar and fixed-speed UI captures.
- **Release Gatekeeping**: Added `spctl --assess` verification gates for notarized `.app` and `.dmg` artifacts in `.github/workflows/release.yml`.

## [1.0.0] - 2026-11-30

Initial open-source release of MacFanCurve for Apple Silicon Macs (macOS 15.7+).

### Added

- **Cooling Profiles & Fan Curves**:
  - Built-in **System Control** and **Full Blast** modes alongside editable **Silent**, **Balanced**, and **Performance** starter profiles.
  - Unlimited custom profiles with an interactive temperature-to-RPM curve editor, optional low-temperature handoff back to System Control, inline value editing, and undo/redo.
  - Fixed-speed fan mode with linked or independent multi-fan control.
- **Thermal Monitor & 24-Hour History**:
  - Real-time temperature readouts for CPU (with Performance/Efficiency core groups), GPU, SSD, battery, chassis, and SoC sensors on all Apple Silicon Macs, including fanless models.
  - Interactive 24-hour rolling temperature trend charts with hover readouts.
- **Menu Bar & Localization**:
  - Native macOS menu bar app with adaptive display modes (`Icon Only`, `Fan Speed`, `Core Temperature`, `Speed & Temp`) and automatic notch-space fallback.
  - Optional Launch at Login with silent menu-bar startup and Light/Dark appearance support.
  - Live switching across 8 languages: English, 简体中文, 繁體中文, 日本語, 한국어, Deutsch, Français, and Español.
- **Safety & Privileges**:
  - Read-only monitoring by default with no administrator password required; installs `org.macfancurve.helper` on demand when applying fan speed changes.
  - Hardware RPM range clamping, emergency high-temperature Full Blast protection, competing controller conflict detection, and automatic restoration of macOS fan control on quit, sleep, or crash.
- **Build & Uninstall**:
  - Local arm64 app bundle build script (`./scripts/build-app.sh`) and privileged helper uninstaller (`./scripts/uninstall-helper.sh`).
