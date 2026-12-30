#!/bin/bash
set -euo pipefail

# Builds the menu bar app and the tinyasr CLI in Release and stages both under
# /tmp/tinyasr-app/build/release. Chinese + English models are bundled into the app.
LOCK_DIR="/tmp/tinyasr-app-release.lock"
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
    echo "ERROR: another release build is running (lock ${LOCK_DIR})" >&2
    exit 1
fi
echo "$$" > "${LOCK_DIR}/pid"

DERIVED_DATA_DIR="$(mktemp -d "/tmp/tinyasr-app-derived-${UID}.XXXXXX")"
RELEASE_ROOT="/tmp/tinyasr-app/build"
RELEASE_OUTPUT_DIR="${RELEASE_ROOT}/release"
STAGING_DIR=""
OLD_RELEASE=""

cleanup() {
    rm -rf "${DERIVED_DATA_DIR}" "${LOCK_DIR}"
    [ -z "${STAGING_DIR}" ] || rm -rf "${STAGING_DIR}"
    [ -z "${OLD_RELEASE}" ] || rm -rf "${OLD_RELEASE}"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sh scripts/get-tinyasr.sh
bash scripts/fetch-asr-models.sh all

xcodebuild -version

# A dedicated DerivedData keeps the build reproducible; CONFIGURATION_BUILD_DIR is never overridden.
CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"

xcodebuild -project tinyasr-app.xcodeproj -scheme TinyAsrApp -configuration Release \
    -derivedDataPath "${DERIVED_DATA_DIR}" CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY}"

xcodebuild -project tinyasr-app.xcodeproj -scheme tinyasr -configuration Release \
    -derivedDataPath "${DERIVED_DATA_DIR}" CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY}"

mkdir -p "${RELEASE_ROOT}"
STAGING_DIR="$(mktemp -d "${RELEASE_ROOT}/.release.staging.XXXXXX")"
cp -R "${DERIVED_DATA_DIR}/Build/Products/Release/TinyAsrApp.app" "${STAGING_DIR}/"
cp "${DERIVED_DATA_DIR}/Build/Products/Release/tinyasr" "${STAGING_DIR}/"

OLD_RELEASE="${RELEASE_ROOT}/.release.old.$$"
rm -rf "${OLD_RELEASE}"
if [ -d "${RELEASE_OUTPUT_DIR}" ]; then
    mv "${RELEASE_OUTPUT_DIR}" "${OLD_RELEASE}"
fi
if ! mv "${STAGING_DIR}" "${RELEASE_OUTPUT_DIR}"; then
    STAGING_DIR=""
    if [ -d "${OLD_RELEASE}" ]; then
        mv "${OLD_RELEASE}" "${RELEASE_OUTPUT_DIR}"
    fi
    echo "ERROR: failed to publish ${RELEASE_OUTPUT_DIR}" >&2
    exit 1
fi
STAGING_DIR=""
rm -rf "${OLD_RELEASE}"
OLD_RELEASE=""

echo
echo "app: ${RELEASE_OUTPUT_DIR}/TinyAsrApp.app"
echo "cli: ${RELEASE_OUTPUT_DIR}/tinyasr"
