#!/usr/bin/env bash
set -euo pipefail

# Packages the Release app and CLI staged by build.sh into distributable zips plus SHA256SUMS.
# Usage: bash scripts/package-release.sh [OUTPUT_DIR]   (default /tmp/tinyasr-app/release-artifacts)
APP_PATH="${APP_PATH:-/tmp/tinyasr-app/build/release/TinyAsrApp.app}"
CLI_PATH="${CLI_PATH:-/tmp/tinyasr-app/build/release/tinyasr}"
OUT_DIR="${1:-${RELEASE_ARTIFACT_DIR:-/tmp/tinyasr-app/release-artifacts}}"

if [ ! -d "${APP_PATH}" ]; then
    echo "ERROR: app bundle not found at ${APP_PATH} — run bash build.sh first" >&2
    exit 1
fi
if [ ! -f "${CLI_PATH}" ]; then
    echo "ERROR: CLI binary not found at ${CLI_PATH} — run bash build.sh first" >&2
    exit 1
fi

rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"

ditto -c -k --norsrc --keepParent "${APP_PATH}" "${OUT_DIR}/TinyAsrApp-macOS.zip"
ditto -c -k --norsrc "${CLI_PATH}" "${OUT_DIR}/tinyasr-cli-macOS.zip"

(
    cd "${OUT_DIR}"
    shasum -a 256 TinyAsrApp-macOS.zip tinyasr-cli-macOS.zip > SHA256SUMS.txt
)

echo "Release assets written to ${OUT_DIR}"
ls -la "${OUT_DIR}"
