#!/bin/bash
# ⌘W/⌘M on the second brain and graph windows, and hiding a session row. Development examples (MOCK) in build/.
set -euo pipefail
cd "$(dirname "$0")/.."
d="$(mktemp -d "$PWD/build/window-keys-XXXXXX")"
/usr/bin/open -n -g -W --stdout "$d/app.log" --stderr "$d/errors.log" \
    --env "INOTCH_SUPPORT=$d/Support" --env "INOTCH_BRAIN=$d/Brain" build/InfinityNotch.app --args --check-window-keys
cat "$d/app.log"
grep -q '^windowKeys home=' "$d/app.log" && grep -q '^windowKeys graph=' "$d/app.log" && grep -q '^hiddenRow=true' "$d/app.log"
