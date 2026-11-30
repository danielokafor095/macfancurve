# Contributing to MacFanCurve

Thanks for your interest in contributing to MacFanCurve. This guide covers local development, verification, and pull request conventions.

## Prerequisites

- Apple Silicon Mac (`arm64`) running macOS 15.7 or later
- Xcode 26+ (Swift 6.2+ toolchain)

## Local Build, Test, and Verification

All read-only telemetry checks, unit tests, and app builds run without `sudo`:

```bash
# Run the full unit test suite (including live read-only SMC smoke tests on physical Macs)
swift test

# Simulate virtualized GitHub Actions CI (skips the physical-hardware smoke tests)
CI=true swift test

# Build and verify the release arm64 app bundle at dist/MacFanCurve.app
./scripts/build-app.sh

# Run the headless UI & localization verifier against the packaged app
dist/MacFanCurve.app/Contents/MacOS/MacFanCurve --verify-menu -AppleLanguages '("en")'
dist/MacFanCurve.app/Contents/MacOS/MacFanCurve --verify-menu -AppleLanguages '("zh-Hans")'

# Print read-only AppleSMC fan and temperature diagnostics for your Mac
dist/MacFanCurve.app/Contents/MacOS/MacFanCurve --debug-sensors
```

## Coding Guidelines

- **File size limit**: Keep every `.swift` file in `Sources/` and `Tests/` at `<= 500` lines. Split by responsibility rather than letting views or services grow unbounded.
- **Clean-room policy**: All code, sensor tables, UI layouts, and documentation must be original work. Do not copy code, reverse-engineered symbols, or assets from proprietary fan controllers or thermal monitors.
- **macOS compatibility & rendering**: Keep binaries strictly `arm64` targeting macOS `15.7` with SDK `>= 26`. Avoid `.contentTransition(.numericText(...))` and `SwiftUI.Canvas` in telemetry views to prevent animation jitter and rendering regressions.
- **Safety first**: Read-only monitoring and tests must never require root privileges. Any fan-write change must preserve hardware RPM clamping, emergency thermal protection, and automatic handoff back to macOS on exit or failure.

## Localization

MacFanCurve ships 8 languages under `Sources/MacFanCurveCore/Resources/`:

`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `de`, `fr`, `es`

When adding, renaming, or removing UI strings:

1. Update all 8 `<locale>.lproj/Localizable.strings` files together so key parity stays at 100%.
2. Validate syntax on every bundle with `plutil -lint Sources/MacFanCurveCore/Resources/*.lproj/Localizable.strings`.
3. Run `swift test` and `--verify-menu` under affected locales to catch missing keys or layout clipping.

## Pull Requests & Commits

Pull request titles and commits follow [Conventional Commits](https://www.conventionalcommits.org/):

```text
<type>(<optional-scope>): <description>
```

Allowed types: `feat`, `fix`, `docs`, `style`, `refactor`, `perf`, `test`, `build`, `ci`, `chore`, `revert`. Append `!` before `:` for breaking changes.

Keep pull requests focused on a single concern, include tests for behavioral changes, and ensure CI checks (`plutil -lint`, `bash -n`, `<= 500`-line check, `swift test`, `./scripts/build-app.sh`, and `--verify-menu`) pass before requesting review.
