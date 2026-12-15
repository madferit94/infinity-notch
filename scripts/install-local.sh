#!/bin/bash
# Local (this Mac only) production-mode bundle.
# - Copies the dev bundle built by scripts/bundle-app.sh to build/local/InfinityNotch.app
# - Removes INotchDevelopmentBundle so data goes to the default locations:
#     ~/Library/Application Support/InfinityNotch  (policy, spool, logs)
#     ~/InfinityBrain                              (wiki, memory.db)
# - Ad-hoc signs for this Mac. Not notarized; not for distribution.
# Installs no hooks and changes no agent settings. Collection stays blocked until a project is allowed in the app.
set -euo pipefail
cd "$(dirname "$0")/.."
src="$PWD/build/InfinityNotch.app"
dst="$PWD/build/local/InfinityNotch.app"
[[ -d "$src" ]] || { echo "먼저 scripts/bundle-app.sh 를 실행하세요." >&2; exit 1; }
if pgrep -f "$dst/Contents/MacOS/InfinityNotch" >/dev/null; then
    echo "실행 중인 로컬 앱을 먼저 종료하세요: $dst" >&2; exit 1
fi
rm -rf "$dst"
mkdir -p "$(dirname "$dst")"
ditto "$src" "$dst"
plutil -remove INotchDevelopmentBundle "$dst/Contents/Info.plist"
# A distinct identifier: with the same one, macOS may launch the development bundle when this copy is opened.
plutil -replace CFBundleIdentifier -string local.infinitynotch.app.personal "$dst/Contents/Info.plist"
plutil -replace CFBundleName -string "Infinity Notch" "$dst/Contents/Info.plist"
plutil -lint "$dst/Contents/Info.plist"
codesign --force --sign - "$dst/Contents/MacOS/inotch"
codesign --force --sign - "$dst"
codesign --verify --strict --deep "$dst"
echo "$dst"
