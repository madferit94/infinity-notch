#!/bin/bash
# Auto snap end to end in an isolated folder under build/ with development examples (MOCK): off by default,
# saves by itself after a turn stops, waits while the user goes on, stops when the setting is turned off.
set -euo pipefail
cd "$(dirname "$0")/.."
d="$(mktemp -d "$PWD/build/auto-snap-XXXXXX")"
/usr/bin/open -n -g -W --stdout "$d/app.log" --stderr "$d/errors.log" \
    --env "INOTCH_SUPPORT=$d/Support" --env "INOTCH_BRAIN=$d/Brain" build/InfinityNotch.app --args --check-auto-snap || true
cat "$d/app.log"
if ! grep -q '^autoSnap=true' "$d/app.log"; then cat "$d/errors.log" >&2; exit 1; fi
grep -q '^contextGate=true unknown=skip 89=skip 90=oneAfterStop' "$d/app.log"
