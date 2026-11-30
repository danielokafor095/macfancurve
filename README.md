<p align="center">
  <img src="assets/app-icon.png" width="104" alt="MacFanCurve Icon">
</p>

<h1 align="center">MacFanCurve</h1>

<p align="center">
  Open-source fan curve controller and thermal monitor for Apple Silicon Macs (macOS 15.7+).
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.7%2B-000000?logo=apple&logoColor=white" alt="macOS 15.7+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-2563EB" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/Version-1.0.1-16A34A" alt="Version 1.0.1"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-64748B" alt="MIT License"></a>
</p>

<p align="center">
  <strong>English</strong> · <a href="README_zh-CN.md">简体中文</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/curve-editor-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/curve-editor-en-light.png">
    <img alt="MacFanCurve Curve Editor" src="assets/curve-editor-en-light.png" width="800">
  </picture>
</p>

## Features

- Completely free and open source, with 3 built-in cooling presets (Silent, Balanced, and Performance) and unlimited custom fan profiles.
- Interactive temperature-to-RPM curve editor with 7 selectable thermal sources (CPU Average, GPU Average, CPU / GPU Max, Hottest Core, SSD Storage, Battery, and Chassis & Ambient), plus Fixed Speed, System Control, and Full Blast modes.
- Linked or independent per-fan speed control across single-, dual-, and multi-fan Macs, plus read-only thermal monitoring on fanless MacBook Air models.
- Native macOS menu bar app with low background usage, automatic notch-aware layout, and silent launch at login.
- Real-time temperature monitoring and 24-hour trend charts for CPU (performance and efficiency cores), GPU, SSD, battery, and chassis sensors.
- Automatic failsafe fallback to macOS fan control on quit, crash, or high temperature.
- 8 built-in languages (`English`, `简体中文`, `繁體中文`, `日本語`, `한국어`, `Deutsch`, `Français`, `Español`) with instant in-app switching.

## Screenshots

### Fixed Speed Control

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/fixed-speed-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/fixed-speed-en-light.png">
    <img alt="MacFanCurve Fixed Speed Control" src="assets/fixed-speed-en-light.png" width="800">
  </picture>
</p>

### Thermal Monitor

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/thermal-monitor-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/thermal-monitor-en-light.png">
    <img alt="MacFanCurve Thermal Monitor" src="assets/thermal-monitor-en-light.png" width="800">
  </picture>
</p>

### Menu Bar

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/menubar-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/menubar-en-light.png">
    <img alt="MacFanCurve Menu Bar" src="assets/menubar-en-light.png" width="534">
  </picture>
</p>

### General Settings

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/settings-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/settings-en-light.png">
    <img alt="MacFanCurve General Settings" src="assets/settings-en-light.png" width="800">
  </picture>
</p>

## Installation

> [!NOTE]
> - **First launch (Gatekeeper)**: Prebuilt releases are currently ad-hoc signed. If macOS Gatekeeper blocks the first launch, run `xattr -dr com.apple.quarantine /Applications/MacFanCurve.app` or allow the app in **System Settings → Privacy & Security**.
> - **Background fan helper**: Writing fan speeds on Apple Silicon requires installing a local background helper (`org.macfancurve.helper`), prompting once for administrator authorization on your first manual or curve apply; cancelling keeps read-only monitoring active.

### Homebrew

```bash
brew install --cask danielokafor095/tap/macfancurve
```

### DMG / ZIP Download

Download `MacFanCurve-1.0.1-arm64.dmg` (recommended) from Releases, open it, and drag `MacFanCurve.app` into `/Applications`; `MacFanCurve-1.0.1-arm64.zip` is also available.

### Build from Source

Requires an Apple Silicon Mac with Xcode or Command Line Tools (Swift 6.2+):

```bash
git clone https://github.com/danielokafor095/macfancurve.git
cd macfancurve
./scripts/build-app.sh
./scripts/build-dmg.sh   # optional: package dist/MacFanCurve-1.0.1-arm64.dmg
cp -R dist/MacFanCurve.app /Applications/
```

## Uninstall

### Installed via Homebrew

```bash
# Stop and remove the background helper (restoring macOS fan control) and the app
brew uninstall --cask macfancurve

# Optional: use this instead to also remove saved profiles and thermal history
brew uninstall --cask --zap macfancurve
```

### Installed via DMG / ZIP or Source

```bash
# Stop and remove the background helper (restoring macOS fan control)
sudo bash -c '/bin/launchctl bootout system/org.macfancurve.helper 2>/dev/null || true; rm -f /Library/LaunchDaemons/org.macfancurve.helper.plist /Library/PrivilegedHelperTools/org.macfancurve.helper /var/run/org.macfancurve.helper.sock /var/log/org.macfancurve.helper.log'

# Remove the app
rm -rf /Applications/MacFanCurve.app

# Optional: remove saved profiles and thermal history
rm -rf "$HOME/Library/Application Support/MacFanCurve"
```

## Acknowledgements

MacFanCurve is inspired by [Macs Fan Control](https://crystalidea.com/macs-fan-control) and [iStat Menus](https://bjango.com/mac/istatmenus/).

## License

Released under the [MIT License](LICENSE). See [CHANGELOG.md](CHANGELOG.md) for release notes.
