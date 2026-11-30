#!/usr/bin/env bash
set -euo pipefail

HELPER_LABEL="org.macfancurve.helper"
PLIST_PATH="/Library/LaunchDaemons/${HELPER_LABEL}.plist"
HELPER_PATH="/Library/PrivilegedHelperTools/${HELPER_LABEL}"
SOCKET_PATH="/var/run/${HELPER_LABEL}.sock"
LOG_PATH="/var/log/${HELPER_LABEL}.log"

if [[ "${EUID}" -ne 0 ]]; then
    echo "请使用 sudo 运行此脚本以卸载 MacFanCurve 后台调速服务："
    echo "  sudo $0"
    exit 1
fi

echo "==> Stopping ${HELPER_LABEL} (automatically restores macOS Auto fan control)..."
/bin/launchctl bootout "system/${HELPER_LABEL}" >/dev/null 2>&1 || true

echo "==> Removing LaunchDaemon files..."
rm -f "${PLIST_PATH}" "${HELPER_PATH}" "${SOCKET_PATH}" "${LOG_PATH}"

echo "==> Done. MacFanCurve privileged helper has been cleanly removed."
