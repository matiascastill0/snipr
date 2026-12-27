#!/usr/bin/env bash
set -euo pipefail

# Fail-closed binary and bundle security verification gate for Snipr.app.
# Runs in CI and release workflows to prove zero networking, Hardened Runtime,
# bundle integrity, and clean Mach-O linkage on every build.

BUNDLE_PATH="${1:-dist/Snipr.app}"
BINARY_PATH="${BUNDLE_PATH}/Contents/MacOS/Snipr"
PLIST_PATH="${BUNDLE_PATH}/Contents/Info.plist"

if [[ ! -d "${BUNDLE_PATH}" || ! -f "${BINARY_PATH}" || ! -f "${PLIST_PATH}" ]]; then
    echo "Error: Expected bundled Snipr.app at ${BUNDLE_PATH}" >&2
    exit 1
fi

echo "==> [Security Gate] Checking bundle structure & permissions..."
if [[ -n "$(find "${BUNDLE_PATH}" -type l)" ]]; then
    echo "FAIL: Unexpected symbolic links found inside ${BUNDLE_PATH}" >&2
    find "${BUNDLE_PATH}" -type l >&2
    exit 1
fi

if [[ -n "$(find "${BUNDLE_PATH}" -perm +6000)" ]]; then
    echo "FAIL: Setuid/setgid binaries found inside ${BUNDLE_PATH}" >&2
    exit 1
fi

BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "${PLIST_PATH}")"
if [[ "${BUNDLE_ID}" != "com.matiascastill0.snipr" ]]; then
    echo "FAIL: Unexpected CFBundleIdentifier: ${BUNDLE_ID}" >&2
    exit 1
fi

echo "==> [Security Gate] Verifying code signature & Hardened Runtime..."
codesign --verify --deep --strict "${BUNDLE_PATH}"
CODESIGN_INFO="$(codesign -dv "${BUNDLE_PATH}" 2>&1)"
if [[ "${CODESIGN_INFO}" != *"flags="*"runtime"* ]]; then
    echo "FAIL: Hardened Runtime flag missing from ${BUNDLE_PATH}" >&2
    exit 1
fi

echo "==> [Security Gate] Verifying zero linked networking frameworks..."
LINKED_LIBS="$(otool -L "${BINARY_PATH}")"
if printf '%s\n' "${LINKED_LIBS}" | grep -Eqi "(CFNetwork|Network\.framework|WebKit|libcurl|libssl|libcrypto)"; then
    echo "FAIL: Forbidden networking library linked into Snipr binary:" >&2
    echo "${LINKED_LIBS}" >&2
    exit 1
fi

echo "==> [Security Gate] Verifying zero URLSession / socket client symbols..."
UNDEFINED_SYMS="$(nm -u "${BINARY_PATH}")"
if printf '%s\n' "${UNDEFINED_SYMS}" | grep -Eq "(NSURLSession|nw_connection|CFHTTPMessage|CFReadStreamCreateForHTTPRequest)"; then
    echo "FAIL: Forbidden networking symbols referenced in Snipr binary." >&2
    exit 1
fi

echo "==> [Security Gate] Verifying zero unexpected sensitive permissions in Info.plist..."
for forbidden_key in NSCameraUsageDescription NSMicrophoneUsageDescription NSLocationUsageDescription NSContactsUsageDescription NSAppleEventsUsageDescription; do
    if plutil -extract "${forbidden_key}" raw "${PLIST_PATH}" >/dev/null 2>&1; then
        echo "FAIL: Unexpected privacy usage key present in Info.plist: ${forbidden_key}" >&2
        exit 1
    fi
done

echo "PASS: Snipr.app passed all binary, linkage, Hardened Runtime, and plist security checks."
