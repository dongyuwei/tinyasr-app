#!/bin/sh
set -eu

# Installs the CLI into /usr/local/bin (or CLI_INSTALL_DIR) and the app into ~/Applications
# (or APP_INSTALL_DIR). No sudo is required when the targets are user-writable; otherwise the
# sudo command is printed.
APP_SRC="${APP_PATH:-/tmp/tinyasr-app/build/release/TinyAsrApp.app}"
CLI_SRC="${CLI_PATH:-/tmp/tinyasr-app/build/release/tinyasr}"
APP_DEST_DIR="${APP_INSTALL_DIR:-$HOME/Applications}"
CLI_DEST_DIR="${CLI_INSTALL_DIR:-/usr/local/bin}"

pkill -x TinyAsrApp 2>/dev/null || true
mkdir -p "${APP_DEST_DIR}"
rm -rf "${APP_DEST_DIR}/TinyAsrApp.app"
ditto "${APP_SRC}" "${APP_DEST_DIR}/TinyAsrApp.app"
echo "installed ${APP_DEST_DIR}/TinyAsrApp.app"

if [ -d "${CLI_DEST_DIR}" ] && [ -w "${CLI_DEST_DIR}" ]; then
    cp "${CLI_SRC}" "${CLI_DEST_DIR}/tinyasr"
    echo "installed ${CLI_DEST_DIR}/tinyasr"
else
    echo "CLI destination ${CLI_DEST_DIR} is not writable; run:"
    echo "  sudo cp '${CLI_SRC}' '${CLI_DEST_DIR}/tinyasr'"
fi

echo
echo "Allow TinyAsrApp under System Settings → Privacy & Security → Accessibility so Right Shift"
echo "and direct text insertion work. By default text is typed into the focused field; if typing is"
echo "unavailable it falls back to the clipboard."
