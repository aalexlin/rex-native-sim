#!/bin/sh
# Without a command, print the resolved developer directory (also used by the native CLI).
set -eu

developer_dir() {
    candidate=${1%/}
    [ -n "$candidate" ] || return 1
    case "$candidate" in *.app) candidate="$candidate/Contents/Developer";; esac
    [ -x "$candidate/usr/bin/simctl" ] && [ -x "$candidate/usr/bin/xcodebuild" ] &&
        (CDPATH= cd "$candidate" && pwd -P)
}

resolve() {
    if [ -n "${DEVELOPER_DIR:-}" ]; then
        developer_dir "$DEVELOPER_DIR" && return
        echo "Invalid DEVELOPER_DIR: $DEVELOPER_DIR. Set DEVELOPER_DIR to a full Xcode.app/Contents/Developer containing simctl." >&2
        return 1
    fi
    developer_dir "${REX_NATIVE_SIM_XCODE_HINT:-}" && return
    developer_dir "$(xcode-select -p 2>/dev/null || true)" && return
    for app in /Applications/Xcode.app /Applications/Xcode*.app "${HOME:-/nonexistent}"/Applications/Xcode*.app; do
        developer_dir "$app" && return
    done
    # Spotlight also finds renamed bundles and installations on other volumes.
    indexed=$(/usr/bin/mdfind 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"' 2>/dev/null |
        while IFS= read -r app; do developer_dir "$app" && break; done) || true
    if [ -n "$indexed" ]; then printf '%s\n' "$indexed"; return; fi
    echo "No full Xcode installation with simctl found. Install Xcode or set DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer and rerun the installer." >&2
    return 1
}

resolved=$(resolve)
if [ "$#" -eq 0 ]; then printf '%s\n' "$resolved"; exit; fi
export DEVELOPER_DIR="$resolved"
exec "$@"
