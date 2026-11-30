# Changelog

All notable changes to MacFanCurve will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
