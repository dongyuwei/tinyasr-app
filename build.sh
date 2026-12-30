#!/bin/bash
set -euo pipefail

# Builds the menu bar app and the tinyasr CLI in Release and stages both under
# /tmp/tinyasr-app/build/release. Chinese + English models are bundled into the app.
sh scripts/get-tinyasr.sh
bash scripts/fetch-asr-models.sh all

xcodebuild -version

DERIVED_DATA_DIR=/tmp/tinyasr-app/derived-data
RELEASE_OUTPUT_DIR=/tmp/tinyasr-app/build/release
rm -rf /tmp/tinyasr-app

# A dedicated DerivedData keeps the build reproducible; CONFIGURATION_BUILD_DIR is never overridden.
CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"

xcodebuild -project tinyasr-app.xcodeproj -scheme TinyAsrApp -configuration Release \
    -derivedDataPath "${DERIVED_DATA_DIR}" CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY}"

xcodebuild -project tinyasr-app.xcodeproj -scheme tinyasr -configuration Release \
    -derivedDataPath "${DERIVED_DATA_DIR}" CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY}"

mkdir -p "${RELEASE_OUTPUT_DIR}"
cp -R "${DERIVED_DATA_DIR}/Build/Products/Release/TinyAsrApp.app" "${RELEASE_OUTPUT_DIR}/"
cp "${DERIVED_DATA_DIR}/Build/Products/Release/tinyasr" "${RELEASE_OUTPUT_DIR}/"

echo
echo "app: ${RELEASE_OUTPUT_DIR}/TinyAsrApp.app"
echo "cli: ${RELEASE_OUTPUT_DIR}/tinyasr"
