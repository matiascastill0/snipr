#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Snipr"
TARGET_DIR="/Applications"
TARGET_APP="${TARGET_DIR}/${APP_NAME}.app"

# Fallback to ~/Applications if /Applications is not writable
if [[ ! -w "${TARGET_DIR}" ]]; then
    TARGET_DIR="${HOME}/Applications"
    mkdir -p "${TARGET_DIR}"
    TARGET_APP="${TARGET_DIR}/${APP_NAME}.app"
fi

echo "==> Building ${APP_NAME}.app..."
"${ROOT_DIR}/scripts/bundle.sh"

echo "==> Stopping any running ${APP_NAME} instance..."
osascript -e 'tell application "Snipr" to quit' >/dev/null 2>&1 || true
sleep 0.4

echo "==> Installing to ${TARGET_APP}..."
rm -rf "${TARGET_APP}"
ditto "${ROOT_DIR}/dist/${APP_NAME}.app" "${TARGET_APP}"

echo "==> Launching ${TARGET_APP}..."
open "${TARGET_APP}"

echo ""
echo "=========================================="
echo "  ${APP_NAME} installed & running!"
echo "=========================================="
echo "  Installed at : ${TARGET_APP}"
echo "  Auto-Start   : Registered in Login Items"
echo "  Shortcut     : Cmd + Shift + 2"
echo "=========================================="
