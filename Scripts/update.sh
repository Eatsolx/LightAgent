#!/bin/bash
# Use the installed verifier, including for local rebuilds of the same version.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$HOME/Applications/LightAgent.app"
exe="$app/Contents/MacOS/LightAgent"
if [[ -L "$app" || ! -x "$exe" ]] ||
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)" != local.lightagent.mac ]] ||
    [[ "$(plutil -extract LightAgentUpdateFormat raw "$app/Contents/Info.plist" 2>/dev/null || true)" != 1 ]]; then
    echo "Install the first update-capable build with ./Scripts/build-app.sh --install" >&2
    exit 1
fi
if [[ $# -ne 0 ]]; then echo "Usage: $0" >&2; exit 2; fi
codesign --verify --strict "$app"
./Scripts/build-app.sh --package
zip="$PWD/dist/LightAgent-macOS-$(uname -m).zip"
"$exe" --verify-update "$zip"
if pgrep -x -u "$UID" LightAgent >/dev/null; then
    osascript -e 'tell application id "local.lightagent.mac" to quit'
    for ((i=0; i<100; i++)); do
        if ! pgrep -x -u "$UID" LightAgent >/dev/null; then break; fi
        sleep 0.1
    done
    if pgrep -x -u "$UID" LightAgent >/dev/null; then
        echo "Please quit LightAgent before updating." >&2
        exit 1
    fi
fi
trap 'open "$app"' EXIT
"$exe" --install-update "$zip"
codesign --verify --strict --verbose=2 "$app"
