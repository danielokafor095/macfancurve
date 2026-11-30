#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ROOT_DIR}/dist"
APP_NAME="MacFanCurve"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
BUNDLE_ID="org.macfancurve.app"
HELPER_LABEL="org.macfancurve.helper"
MIN_MACOS="15.7"
MIN_SDK_MAJOR="26"
SDK_VER="$(xcrun --show-sdk-version)"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

version_le() {
    local lhs="$1"
    local rhs="$2"
    local l_major="${lhs%%.*}"
    local l_rest="${lhs#*.}"
    local l_minor="${l_rest%%.*}"
    local r_major="${rhs%%.*}"
    local r_rest="${rhs#*.}"
    local r_minor="${r_rest%%.*}"
    [[ "${l_rest}" == "${lhs}" ]] && l_minor="0"
    [[ "${r_rest}" == "${rhs}" ]] && r_minor="0"
    if (( l_major < r_major )); then
        return 0
    elif (( l_major > r_major )); then
        return 1
    else
        (( l_minor <= r_minor ))
    fi
}

verify_macho_compatibility() {
    local bin_path="$1"
    local label="$2"

    local archs
    archs="$(lipo -archs "${bin_path}")"
    if [[ "${archs}" != "arm64" ]]; then
        echo "Error: ${label} architecture must be strictly 'arm64', got '${archs}'" >&2
        exit 1
    fi

    local build_info
    build_info="$(otool -l "${bin_path}" | awk '
        /cmd LC_BUILD_VERSION/ { in_block = 1; next }
        in_block && /cmd / { in_block = 0 }
        in_block && /minos / { minos = $2 }
        in_block && /sdk / { sdk = $2 }
        END { printf "%s %s\n", minos, sdk }
    ')"

    local minos="${build_info%% *}"
    local sdk="${build_info#* }"

    if [[ -z "${minos}" || -z "${sdk}" ]]; then
        echo "Error: Failed to parse LC_BUILD_VERSION (minos/sdk) for ${label}" >&2
        exit 1
    fi

    if ! version_le "${minos}" "${MIN_MACOS}"; then
        echo "Error: ${label} minos (${minos}) exceeds macOS ${MIN_MACOS} target!" >&2
        exit 1
    fi

    local sdk_major="${sdk%%.*}"
    if (( sdk_major < MIN_SDK_MAJOR )); then
        echo "Error: ${label} sdk (${sdk}) must be >= ${MIN_SDK_MAJOR}.0 to retain macOS 26 Liquid Glass opt-in!" >&2
        exit 1
    fi

    echo "    OK [${label}]: arch=${archs}, minos=${minos}, sdk=${sdk}"
}

echo "==> Building MacFanCurveApp and MacFanCurveHelper (release, arm64, minos=${MIN_MACOS}, sdk=${SDK_VER})..."
cd "${ROOT_DIR}"
SWIFT_BUILD_FLAGS=(
    -c release
    --arch arm64
    -Xlinker -platform_version
    -Xlinker macos
    -Xlinker "${MIN_MACOS}"
    -Xlinker "${SDK_VER}"
)
swift build "${SWIFT_BUILD_FLAGS[@]}"

BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
APP_BIN="${BIN_DIR}/MacFanCurveApp"
HELPER_BIN="${BIN_DIR}/MacFanCurveHelper"

if [[ ! -x "${APP_BIN}" || ! -x "${HELPER_BIN}" ]]; then
    echo "Error: Expected release binaries not found in ${BIN_DIR}" >&2
    exit 1
fi

# Generate AppIcon.icns automatically if missing
if [[ ! -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    echo "==> Generating Resources/AppIcon.icns..."
    TMP_ICONSET="$(mktemp -d)/AppIcon.iconset"
    swift "${ROOT_DIR}/scripts/generate-icon.swift" "${TMP_ICONSET}"
    iconutil -c icns "${TMP_ICONSET}" -o "${ROOT_DIR}/Resources/AppIcon.icns"
    rm -rf "$(dirname "${TMP_ICONSET}")"
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p \
    "${APP_BUNDLE}/Contents/MacOS" \
    "${APP_BUNDLE}/Contents/Resources" \
    "${APP_BUNDLE}/Contents/Library/HelperTools"

cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
cp "${APP_BIN}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${HELPER_BIN}" "${APP_BUNDLE}/Contents/Library/HelperTools/${HELPER_LABEL}"

LPROJ_BUNDLES=(
    "en.lproj"
    "zh-Hans.lproj"
    "zh-Hant.lproj"
    "ja.lproj"
    "ko.lproj"
    "de.lproj"
    "fr.lproj"
    "es.lproj"
)
for lproj in "${LPROJ_BUNDLES[@]}"; do
    SRC_LPROJ="${ROOT_DIR}/Sources/MacFanCurveCore/Resources/${lproj}"
    if [[ ! -d "${SRC_LPROJ}" ]]; then
        echo "Error: Missing localization directory at ${SRC_LPROJ}" >&2
        exit 1
    fi
    cp -R "${SRC_LPROJ}" "${APP_BUNDLE}/Contents/Resources/"
    STRINGS_FILE="${APP_BUNDLE}/Contents/Resources/${lproj}/Localizable.strings"
    if [[ ! -s "${STRINGS_FILE}" ]]; then
        echo "Error: Missing or empty localization bundle at ${STRINGS_FILE}" >&2
        exit 1
    fi
    plutil -lint "${STRINGS_FILE}" >/dev/null
done

chmod 755 \
    "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}" \
    "${APP_BUNDLE}/Contents/Library/HelperTools/${HELPER_LABEL}"

echo "==> Verifying Apple Silicon arm64 & macOS ${MIN_MACOS}–26.x Mach-O compatibility..."
verify_macho_compatibility "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}" "${APP_NAME}"
verify_macho_compatibility "${APP_BUNDLE}/Contents/Library/HelperTools/${HELPER_LABEL}" "${HELPER_LABEL}"

if [[ "${CODESIGN_IDENTITY}" == "-" ]]; then
    echo "==> Ad-hoc signing helper and app bundle with explicit identifiers..."
    codesign --force --sign - --identifier "${HELPER_LABEL}" \
        "${APP_BUNDLE}/Contents/Library/HelperTools/${HELPER_LABEL}"
    codesign --force --sign - --identifier "${BUNDLE_ID}" \
        "${APP_BUNDLE}"
else
    echo "==> Signing helper and app bundle with Developer ID identity..."
    codesign --force --sign "${CODESIGN_IDENTITY}" --options runtime --timestamp \
        --identifier "${HELPER_LABEL}" \
        "${APP_BUNDLE}/Contents/Library/HelperTools/${HELPER_LABEL}"
    codesign --force --sign "${CODESIGN_IDENTITY}" --options runtime --timestamp \
        --identifier "${BUNDLE_ID}" \
        "${APP_BUNDLE}"
fi

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
codesign --verify --strict --verbose=2 "${APP_BUNDLE}/Contents/Library/HelperTools/${HELPER_LABEL}"

echo "==> Build complete:"
du -sh "${APP_BUNDLE}"
codesign -dv "${APP_BUNDLE}" 2>&1 | grep -E "Identifier=|Signature=|Format=|Authority=" || true
echo "App bundle ready at: ${APP_BUNDLE}"
