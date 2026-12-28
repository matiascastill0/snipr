#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Snipr"
TARGET_DIR="/Applications"

# Fallback to ~/Applications if /Applications is not writable (validate HOME is absolute).
if [[ ! -w "${TARGET_DIR}" ]]; then
    if [[ -z "${HOME:-}" || "${HOME}" != /* ]]; then
        echo "Error: HOME is unset or not an absolute path." >&2
        exit 1
    fi
    TARGET_DIR="${HOME}/Applications"
    mkdir -p "${TARGET_DIR}"
fi

TARGET_APP="${TARGET_DIR}/${APP_NAME}.app"

# Refuse to follow symlinks at target directory or bundle destination.
if [[ -L "${TARGET_DIR}" || -L "${TARGET_APP}" ]]; then
    echo "Error: Refusing to install through a symbolic link (${TARGET_APP})." >&2
    exit 1
fi

echo "==> Building ${APP_NAME}.app..."
"${ROOT_DIR}/scripts/bundle.sh"

# Stop running instance cleanly by executable path without triggering Automation dialogs.
EXEC_PATTERN="${TARGET_APP}/Contents/MacOS/${APP_NAME}"
if pgrep -f "${EXEC_PATTERN}" >/dev/null 2>&1; then
    echo "==> Stopping running ${APP_NAME} instance..."
    pkill -TERM -f "${EXEC_PATTERN}" || true
    for _ in {1..25}; do
        if ! pgrep -f "${EXEC_PATTERN}" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
fi

# Stage atomically on the same volume with restricted permissions before swapping into place.
STAGING_DIR="$(mktemp -d "${TARGET_DIR}/.${APP_NAME}.install.XXXXXX")"
BACKUP_APP=""
cleanup() {
    rm -rf "${STAGING_DIR}"
    if [[ -n "${BACKUP_APP}" && -d "${BACKUP_APP}" ]]; then
        rm -rf "${BACKUP_APP}"
    fi
}
trap cleanup EXIT INT TERM

chmod 700 "${STAGING_DIR}"
echo "==> Staging ${APP_NAME}.app..."
ditto "${ROOT_DIR}/dist/${APP_NAME}.app" "${STAGING_DIR}/${APP_NAME}.app"

echo "==> Installing atomically to ${TARGET_APP}..."
if [[ -e "${TARGET_APP}" ]]; then
    BACKUP_APP="${STAGING_DIR}/${APP_NAME}.previous.app"
    mv "${TARGET_APP}" "${BACKUP_APP}"
fi

if ! mv "${STAGING_DIR}/${APP_NAME}.app" "${TARGET_APP}"; then
    # Restore previous installation if the atomic move fails.
    if [[ -n "${BACKUP_APP}" && -e "${BACKUP_APP}" ]]; then
        mv "${BACKUP_APP}" "${TARGET_APP}" || true
        BACKUP_APP=""
    fi
    exit 1
fi

echo "==> Cleaning duplicate build copy and refreshing LaunchServices..."
rm -rf "${ROOT_DIR}/dist/${APP_NAME}.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "${LSREGISTER}" ]]; then
    "${LSREGISTER}" -f "${TARGET_APP}" >/dev/null 2>&1 || true
fi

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
