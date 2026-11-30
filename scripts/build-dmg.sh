#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
VOL_NAME="MacFanCurve"

usage() {
    echo "Usage: $0 [app_bundle_path] [output_dmg_path]"
    echo "  app_bundle_path  Path to MacFanCurve.app (default: dist/MacFanCurve.app)"
    echo "  output_dmg_path  Output .dmg path (default: dist/MacFanCurve-<version>-arm64.dmg)"
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

if (( $# > 2 )); then
    usage >&2
    exit 1
fi

APP_BUNDLE="${1:-${DIST_DIR}/MacFanCurve.app}"
APP_BUNDLE="${APP_BUNDLE%/}"
INFO_PLIST="${APP_BUNDLE}/Contents/Info.plist"

if [[ ! -d "${APP_BUNDLE}" || ! -f "${INFO_PLIST}" ]]; then
    echo "Error: App bundle not found or missing Contents/Info.plist at: ${APP_BUNDLE}" >&2
    echo "Run ./scripts/build-app.sh first." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${INFO_PLIST}" 2>/dev/null || true)"
if [[ -z "${VERSION}" ]]; then
    echo "Error: Failed to read CFBundleShortVersionString from ${INFO_PLIST}" >&2
    exit 1
fi

OUTPUT_DMG="${2:-${DIST_DIR}/MacFanCurve-${VERSION}-arm64.dmg}"
if [[ "${OUTPUT_DMG}" != *.dmg ]]; then
    OUTPUT_DMG="${OUTPUT_DMG}.dmg"
fi

APP_BASENAME="$(basename "${APP_BUNDLE}")"
mkdir -p "$(dirname "${OUTPUT_DMG}")"

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/macfancurve-dmg.XXXXXX")"
chmod 755 "${STAGING_DIR}"
cleanup() {
    rm -rf "${STAGING_DIR}"
}
trap cleanup EXIT

echo "==> Staging ${APP_BASENAME} (v${VERSION}) for DMG..."
ditto "${APP_BUNDLE}" "${STAGING_DIR}/${APP_BASENAME}"
ln -s /Applications "${STAGING_DIR}/Applications"

VOL_ICON="${ROOT_DIR}/Resources/AppIcon.icns"
if [[ ! -f "${VOL_ICON}" && -f "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" ]]; then
    VOL_ICON="${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
if [[ -f "${VOL_ICON}" ]]; then
    cp "${VOL_ICON}" "${STAGING_DIR}/.VolumeIcon.icns"
    if command -v SetFile >/dev/null 2>&1; then
        SetFile -a C "${STAGING_DIR}" >/dev/null 2>&1 || true
    fi
fi

echo "==> Creating compressed UDZO DMG at ${OUTPUT_DMG}..."
hdiutil create \
    -volname "${VOL_NAME}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${OUTPUT_DMG}"

echo "==> Verifying DMG integrity..."
hdiutil verify "${OUTPUT_DMG}"

echo "==> DMG ready:"
ls -lh "${OUTPUT_DMG}"
shasum -a 256 "${OUTPUT_DMG}"
