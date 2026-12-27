#!/usr/bin/env bash
set -euo pipefail

# Snipr updater:
# - Default inside a git checkout: pulls latest `main` fast-forward and rebuilds/installs atomically.
# - `--release`: downloads the latest GitHub Release archive, verifies SHA-256 and codesign,
#   and installs atomically into /Applications (or ~/Applications if non-writable).

APP_NAME="Snipr"
REPO="matiascastill0/snipr"
MODE="auto"

for arg in "$@"; do
    case "${arg}" in
        --release) MODE="release" ;;
        --source)  MODE="source" ;;
        *)
            echo "Usage: $0 [--source|--release]" >&2
            exit 1
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ "${MODE}" == "auto" ]]; then
    if [[ -d "${ROOT_DIR}/.git" ]]; then
        MODE="source"
    else
        MODE="release"
    fi
fi

if [[ "${MODE}" == "source" ]]; then
    echo "==> Updating Snipr from git (origin/main)..."
    cd "${ROOT_DIR}"
    if [[ -n "$(git status --porcelain)" ]]; then
        echo "Error: Working tree has uncommitted changes. Commit or stash them before updating." >&2
        exit 1
    fi
    git pull --ff-only origin main
    "${ROOT_DIR}/scripts/install.sh"
    echo "Note: After an ad-hoc rebuild, macOS may require toggling Screen Recording permission once."
    exit 0
fi

# Release mode: verified HTTPS download + SHA-256 check + codesign check + atomic swap.
TARGET_DIR="/Applications"
if [[ ! -w "${TARGET_DIR}" ]]; then
    if [[ -z "${HOME:-}" || "${HOME}" != /* ]]; then
        echo "Error: HOME is unset or not an absolute path." >&2
        exit 1
    fi
    TARGET_DIR="${HOME}/Applications"
    mkdir -p "${TARGET_DIR}"
fi
TARGET_APP="${TARGET_DIR}/${APP_NAME}.app"
if [[ -L "${TARGET_DIR}" || -L "${TARGET_APP}" ]]; then
    echo "Error: Refusing to install through a symbolic link (${TARGET_APP})." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d)"
STAGING_DIR="$(mktemp -d "${TARGET_DIR}/.${APP_NAME}.update.XXXXXX")"
BACKUP_APP=""
cleanup() {
    rm -rf "${TMP_DIR}" "${STAGING_DIR}"
    if [[ -n "${BACKUP_APP}" && -d "${BACKUP_APP}" ]]; then
        rm -rf "${BACKUP_APP}"
    fi
}
trap cleanup EXIT INT TERM
chmod 700 "${TMP_DIR}" "${STAGING_DIR}"

BASE_URL="https://github.com/${REPO}/releases/latest/download"
ZIP_PATH="${TMP_DIR}/Snipr-macOS.zip"
SHA_PATH="${TMP_DIR}/Snipr-macOS.zip.sha256"

echo "==> Downloading latest Snipr release..."
curl --fail --location --proto '=https' --tlsv1.2 -sS "${BASE_URL}/Snipr-macOS.zip" -o "${ZIP_PATH}"
curl --fail --location --proto '=https' --tlsv1.2 -sS "${BASE_URL}/Snipr-macOS.zip.sha256" -o "${SHA_PATH}"

echo "==> Verifying SHA-256 checksum..."
if [[ "$(wc -l < "${SHA_PATH}" | tr -d ' ')" -ne 1 ]] || ! grep -Eq '^[0-9a-f]{64}  Snipr-macOS\.zip$' "${SHA_PATH}"; then
    echo "Error: Malformed SHA-256 checksum manifest." >&2
    exit 1
fi
(cd "${TMP_DIR}" && shasum -a 256 -c Snipr-macOS.zip.sha256)

echo "==> Extracting and auditing app bundle..."
ditto -x -k "${ZIP_PATH}" "${STAGING_DIR}"
EXTRACTED_APP="${STAGING_DIR}/${APP_NAME}.app"
if [[ ! -d "${EXTRACTED_APP}" || -L "${EXTRACTED_APP}" ]]; then
    echo "Error: Invalid Snipr.app bundle in release archive." >&2
    exit 1
fi
if [[ -n "$(find "${EXTRACTED_APP}" -type l)" ]]; then
    echo "Error: Refusing bundle containing unexpected symbolic links." >&2
    exit 1
fi
if [[ -n "$(find "${EXTRACTED_APP}" -perm +6000)" ]]; then
    echo "Error: Refusing bundle containing setuid/setgid files." >&2
    exit 1
fi
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "${EXTRACTED_APP}/Contents/Info.plist")"
if [[ "${BUNDLE_ID}" != "com.matiascastill0.snipr" ]]; then
    echo "Error: Unexpected CFBundleIdentifier (${BUNDLE_ID})." >&2
    exit 1
fi
codesign --verify --deep --strict "${EXTRACTED_APP}"
CODESIGN_INFO="$(codesign -dv "${EXTRACTED_APP}" 2>&1)"
if [[ "${CODESIGN_INFO}" != *"flags="*"runtime"* ]]; then
    echo "Error: Release bundle is missing Hardened Runtime flag." >&2
    exit 1
fi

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

echo "==> Installing atomically to ${TARGET_APP}..."
if [[ -e "${TARGET_APP}" ]]; then
    BACKUP_APP="${STAGING_DIR}/${APP_NAME}.previous.app"
    mv "${TARGET_APP}" "${BACKUP_APP}"
fi

if ! mv "${EXTRACTED_APP}" "${TARGET_APP}"; then
    if [[ -n "${BACKUP_APP}" && -e "${BACKUP_APP}" ]]; then
        mv "${BACKUP_APP}" "${TARGET_APP}" || true
        BACKUP_APP=""
    fi
    exit 1
fi

echo "==> Launching ${TARGET_APP}..."
open "${TARGET_APP}"
echo "Snipr updated successfully."
