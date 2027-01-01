#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
run_dir="$(mktemp -d "$PWD/build/bundled-sounds-XXXXXX")"
echo "$run_dir"
app="$PWD/build/InfinityNotch.app"
for name in stone snap; do
    cmp "Sources/Sounds/$name.wav" "$app/Contents/Resources/Sounds/$name.wav"
done
/usr/bin/open -n -g -W --stdout "$run_dir/app.log" --stderr "$run_dir/errors.log" \
    --env "INOTCH_SUPPORT=$run_dir/Support" --env "INOTCH_BRAIN=$run_dir/Brain" \
    "$app" --args --audition-sounds
cat "$run_dir/app.log"
grep -q '^repeatInputRecorded=true$' "$run_dir/app.log"
grep -q '^verifiedAudioAudition=true' "$run_dir/app.log"
test ! -e "$run_dir/Support/Sounds"
