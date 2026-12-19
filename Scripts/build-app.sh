#!/bin/bash
# Assemble the native SwiftPM executable and its offline resources as a macOS app.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 ]]; then echo "Usage: $0 [--install|--package]" >&2; exit 2; fi
installed="$HOME/Applications/LightAgent.app"
case "${1:-}" in
    "") destination="$PWD/dist" ;;
    --package) destination="$PWD/dist" ;;
    --install)
        if [[ -f "$installed/Contents/Info.plist" ]]; then
            format=$(plutil -extract LightAgentUpdateFormat raw "$installed/Contents/Info.plist" 2>/dev/null || true)
            case "$format" in
                1) exec ./Scripts/update.sh ;;
                "") ;; # First migration from a build without an updater.
                *) echo "Unknown update format; keeping the installed app." >&2; exit 1 ;;
            esac
        fi
        destination="$HOME/Applications" ;;
    *) echo "Usage: $0 [--install|--package]" >&2; exit 2 ;;
esac

target="$destination/LightAgent.app"
if [[ -e "$target" || -L "$target" ]]; then
    identifier=$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist" 2>/dev/null || true)
    if [[ -L "$target" || "$identifier" != "local.lightagent.mac" ]]; then
        echo "Refusing to replace an unrelated bundle: $target" >&2
        exit 1
    fi
    if [[ "$target" == "$installed" ]] && pgrep -x -u "$UID" LightAgent >/dev/null; then
        echo "Please quit LightAgent before replacing the app." >&2
        exit 1
    fi
fi

swift build -c release --product LightAgent
bin=$(swift build -c release --show-bin-path)
mkdir -p "$destination"
stage=$(mktemp -d "$destination/.lightagent.XXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/LightAgent.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Packaging/Info.plist "$contents/Info.plist"
cp LICENSE "$contents/Resources/LICENSE.txt"
cp "$bin/LightAgent" "$contents/MacOS/LightAgent"
xcrun strip -S -x "$contents/MacOS/LightAgent"
ditto "$bin/LightAgent_LightAgent.bundle/Web" "$contents/Resources/Web"
icon="$bin/LightAgent_LightAgent.bundle/LightAgent.icon"
cp "$icon/Assets/LightAgentMark.svg" "$contents/Resources/"
xcrun actool "$icon" \
    --compile "$contents/Resources" --app-icon LightAgent \
    --platform macosx --target-device mac --minimum-deployment-target 26.0 \
    --output-partial-info-plist "$stage/icon.plist" \
    --output-format human-readable-text --warnings --errors
/usr/libexec/PlistBuddy -c "Merge '$stage/icon.plist'" "$contents/Info.plist"
plutil -lint "$contents/Info.plist"
test -f "$contents/Resources/Web/index.html"
test -f "$contents/Resources/Web/vendor/fonts/KaTeX_Main-Regular.woff2"
test -f "$contents/Resources/Web/vendor/fonts/OFL.txt"
test -f "$contents/Resources/Web/vendor/markdown-it-dependencies.txt"
if [[ "${1:-}" == --package || "${1:-}" == --install ]]; then
    source Scripts/signing.sh
    sign_app
else
    codesign --force --sign "${CODE_SIGN_IDENTITY:--}" --options runtime --timestamp=none "$bundle"
fi
codesign --verify --strict --verbose=2 "$bundle"
if [[ "${1:-}" == --package ]]; then package_update; fi

if [[ -e "$target" ]]; then mv "$target" "$stage/old.app"; fi
if ! mv "$bundle" "$target"; then
    if [[ -e "$stage/old.app" ]]; then mv "$stage/old.app" "$target"; fi
    exit 1
fi
echo "Built: $target"
