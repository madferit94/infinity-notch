#!/bin/bash
# Runs the unit tests and every check, one after another (never in parallel: the checks launch the app, and the
# machine this is developed on has 8 GB of memory). Needs build/InfinityNotch.app (scripts/bundle-app.sh).
#
# Each line ends in 통과 (passed), 실패 (failed) or 화면 숨김 (not run: the screen is locked or asleep, and that
# check needs a visible screen). Exit code 1 if anything failed, otherwise 0.
#
# Everything runs in isolated folders under build/ with development examples (MOCK); nothing real is touched.
cd "$(dirname "$0")/.." || exit 1
logs="$(mktemp -d "$PWD/build/check-all-XXXXXX")"
failed=0; skipped=0; passed=0
run() {
    local name="$1"; shift
    "$@" > "$logs/$name.log" 2>&1
    local code=$?
    if [ $code -eq 0 ]; then passed=$((passed + 1)); printf '%-22s 통과\n' "$name"
    elif [ $code -eq 3 ]; then skipped=$((skipped + 1)); printf '%-22s 화면 숨김(미실행)\n' "$name"
    else failed=$((failed + 1)); printf '%-22s 실패 (종료 코드 %s, %s)\n' "$name" "$code" "$logs/$name.log"
    fi
}
run unit-tests scripts/test.sh
for check in app sounds window-keys auto-snap graph-files; do run "check-$check" "scripts/check-$check.sh"; done
for check in workflow sessions erase paseo-status paseo-link hook-install freshness terminal visuals graph brain-home snap-visible; do
    run "check-$check" python3 "scripts/check-$check.py"
done
echo "통과 $passed · 실패 $failed · 화면 숨김 $skipped · 기록 $logs"
[ $skipped -gt 0 ] && echo "화면 숨김: 화면을 켜고 잠금을 푼 뒤 다시 돌리면 실행됩니다."
[ $failed -eq 0 ]
