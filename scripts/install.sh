#!/bin/sh
set -eu

# Installs the CLI into /usr/local/bin (or CLI_INSTALL_DIR) and the app into ~/Applications
# (or APP_INSTALL_DIR). No sudo is required when the targets are user-writable; otherwise the
# sudo command is printed.
APP_SRC="${APP_PATH:-/tmp/tinyasr-app/build/release/TinyAsrApp.app}"
CLI_SRC="${CLI_PATH:-/tmp/tinyasr-app/build/release/tinyasr}"
APP_DEST_DIR="${APP_INSTALL_DIR:-$HOME/Applications}"
CLI_DEST_DIR="${CLI_INSTALL_DIR:-/usr/local/bin}"

if [ ! -d "${APP_SRC}" ]; then
    echo "ERROR: app bundle not found at ${APP_SRC} (run build.sh first)" >&2
    exit 1
fi

CLI_WRITABLE=0
if [ -d "${CLI_DEST_DIR}" ] && [ -w "${CLI_DEST_DIR}" ]; then
    CLI_WRITABLE=1
    if [ ! -f "${CLI_SRC}" ]; then
        echo "ERROR: CLI binary not found at ${CLI_SRC} (run build.sh first)" >&2
        exit 1
    fi
fi

STAGED_APP=""
STAGED_CLI=""
cleanup_staged() {
    [ -z "${STAGED_APP}" ] || rm -rf "${STAGED_APP}"
    [ -z "${STAGED_CLI}" ] || rm -f "${STAGED_CLI}"
}
trap cleanup_staged EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "${APP_DEST_DIR}"
STAGED_APP="${APP_DEST_DIR}/.TinyAsrApp.app.new.$$"
rm -rf "${STAGED_APP}"
ditto "${APP_SRC}" "${STAGED_APP}"

pkill -x TinyAsrApp 2>/dev/null || true
attempt=0
while pgrep -x TinyAsrApp >/dev/null 2>&1 && [ "${attempt}" -lt 30 ]; do
    sleep 0.1
    attempt=$((attempt + 1))
done

rm -rf "${APP_DEST_DIR}/TinyAsrApp.app"
mv "${STAGED_APP}" "${APP_DEST_DIR}/TinyAsrApp.app"
STAGED_APP=""
echo "installed ${APP_DEST_DIR}/TinyAsrApp.app"

if [ "${CLI_WRITABLE}" -eq 1 ]; then
    STAGED_CLI="$(mktemp "${CLI_DEST_DIR}/.tinyasr.XXXXXX")"
    cp "${CLI_SRC}" "${STAGED_CLI}"
    chmod 755 "${STAGED_CLI}"
    mv -f "${STAGED_CLI}" "${CLI_DEST_DIR}/tinyasr"
    STAGED_CLI=""
    echo "installed ${CLI_DEST_DIR}/tinyasr"
else
    echo "CLI destination ${CLI_DEST_DIR} is not writable; run:"
    echo "  sudo cp '${CLI_SRC}' '${CLI_DEST_DIR}/tinyasr'"
fi

echo
echo "Allow TinyAsrApp under System Settings → Privacy & Security → Accessibility so Right Shift"
echo "and direct text insertion work. By default text is typed into the focused field; if typing is"
echo "unavailable it falls back to the clipboard."
