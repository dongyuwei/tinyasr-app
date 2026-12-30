#!/bin/sh
set -eu

# Headless XCTest suite: never touches the microphone, the real clipboard or the network.
# Fetches the pinned tinyasr static library plus the zh/en/lid models into gitignored tinyasr/.
sh scripts/get-tinyasr.sh
bash scripts/fetch-asr-models.sh zh en lid

DERIVED_DATA_DIR="$(mktemp -d "/tmp/tinyasr-app-tests-${UID:-$(id -u)}.XXXXXX")"
trap 'rm -rf "${DERIVED_DATA_DIR}"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

xcodebuild test -project tinyasr-app.xcodeproj -scheme TinyAsrAppTests \
    -derivedDataPath "${DERIVED_DATA_DIR}" \
    CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
