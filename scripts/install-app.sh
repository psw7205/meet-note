#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./scripts/install-app.sh [--no-open]

Build Note.app in Release mode and install or replace it in /Applications.
Set NOTE_INSTALL_DIR to install into another directory.
EOF
}

OPEN_APP=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-open)
            OPEN_APP=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

RAW_INSTALL_DIR="${NOTE_INSTALL_DIR:-/Applications}"
if [[ ! -d "$RAW_INSTALL_DIR" ]]; then
    echo "error: install directory does not exist: $RAW_INSTALL_DIR" >&2
    exit 1
fi
INSTALL_DIR="$(cd "$RAW_INSTALL_DIR" && pwd)"
INSTALL_DIR="${INSTALL_DIR%/}"

TARGET_APP="$INSTALL_DIR/Note.app"
SOURCE_APP="$REPO_ROOT/build/Note.app"
EXEC_PATH="$TARGET_APP/Contents/MacOS/Note"
BUNDLE_ID="com.note.meetingnotes"
QUIT_TIMEOUT_SECONDS=10

if [[ ! -w "$INSTALL_DIR" ]]; then
    echo "error: no write permission for $INSTALL_DIR; copy build/Note.app via Finder instead" >&2
    exit 1
fi
if [[ -e "$TARGET_APP" && ! -w "$TARGET_APP" ]]; then
    echo "error: cannot replace existing $TARGET_APP (insufficient permission)" >&2
    exit 1
fi

./scripts/bundle-app.sh

is_target_running() {
    ps -axo comm= | awk -v target="$EXEC_PATH" '$0 == target { found = 1 } END { exit !found }'
}

if is_target_running; then
    echo "Quitting running Note ($TARGET_APP)..."
    if ! osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1; then
        if is_target_running; then
            echo "error: failed to request graceful quit; quit Note from the menu bar and retry" >&2
            exit 1
        fi
    fi

    deadline=$((SECONDS + QUIT_TIMEOUT_SECONDS))
    while is_target_running; do
        if (( SECONDS >= deadline )); then
            echo "error: Note did not exit within ${QUIT_TIMEOUT_SECONDS}s; quit it manually and retry" >&2
            exit 1
        fi
        sleep 0.2
    done
fi

STAGING_APP="$INSTALL_DIR/.Note.app.staging.$$"
BACKUP_APP="$INSTALL_DIR/.Note.app.backup.$$"

cleanup() {
    rm -rf "$STAGING_APP"
}
trap cleanup EXIT

ditto "$SOURCE_APP" "$STAGING_APP"
touch "$STAGING_APP"
codesign --verify --deep --strict "$STAGING_APP"

if [[ -e "$TARGET_APP" ]]; then
    mv "$TARGET_APP" "$BACKUP_APP"
fi

if ! mv "$STAGING_APP" "$TARGET_APP"; then
    if [[ -e "$BACKUP_APP" ]]; then
        mv "$BACKUP_APP" "$TARGET_APP" || true
    fi
    echo "error: failed to replace $TARGET_APP" >&2
    exit 1
fi

rm -rf "$BACKUP_APP"
echo "Installed: $TARGET_APP"

if [[ "$OPEN_APP" -eq 1 ]]; then
    open "$TARGET_APP"
fi
