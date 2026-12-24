#!/bin/bash
# File relations in the graph window: two agents change one file (development examples, MOCK) in an isolated folder
# under build/. The app asks for pictures by leaving <name>.request (its window number); this script takes them from
# outside with screencapture, which needs Screen Recording permission for the terminal that runs it.
set -euo pipefail
cd "$(dirname "$0")/.."
d="$(mktemp -d "$PWD/build/graph-files-XXXXXX")"
/usr/bin/open -n -W --stdout "$d/app.log" --stderr "$d/errors.log" \
    --env "INOTCH_SUPPORT=$d/Support" --env "INOTCH_BRAIN=$d/Brain" build/InfinityNotch.app --args --check-graph-files &
app=$!
while kill -0 "$app" 2>/dev/null; do
    for request in "$d"/*.request; do
        [ -e "$request" ] || continue
        /usr/sbin/screencapture -x -o -l "$(cat "$request")" "${request%.request}.png" 2>>"$d/errors.log" || true
        rm -f "$request"
    done
    sleep 0.1
done
wait "$app" || true
cat "$d/app.log"
if ! grep -q '^graphFiles=true' "$d/app.log"; then cat "$d/errors.log" >&2; exit 1; fi
if ! ls "$d"/*.png >/dev/null 2>&1; then
    # The page assertions passed; only the pictures are missing.
    if scripts/dev/screen-hidden.sh; then echo "화면이 잠겨 있거나 꺼져 있어 바깥 캡처를 찍지 못했습니다(단언은 통과)." >&2; exit 3; fi
    echo "바깥 캡처가 없습니다." >&2; exit 1
fi
echo "$d"
