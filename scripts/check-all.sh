#!/bin/bash
# Runs the unit tests and every check, one after another (never in parallel: the checks launch the app and use the
# one screen). It first builds build/InfinityNotch.app from the current sources: before 2026-12-30 it used whatever
# bundle was lying there, so every check could pass against an app older than the code.
#
# Each line ends in 통과 (passed), 실패 (failed) or 화면 숨김 (not run: the screen is locked or asleep, and that
# check needs a visible screen). Exit code 1 if anything failed, 3 if nothing failed but a check did not run,
# otherwise 0.
#
# Everything runs in isolated folders under build/ with development examples (MOCK); nothing real is touched.
cd "$(dirname "$0")/.." || exit 1
if [[ -L build ]]; then echo "검사 폴더 build는 심볼릭 링크일 수 없습니다." >&2; exit 1; fi
mkdir -p build || exit 1
logs="$(mktemp -d "$PWD/build/check-all-XXXXXX")" || exit 1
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
run build-app scripts/bundle-app.sh
if [ $failed -ne 0 ]; then echo "앱을 만들지 못해 검사를 돌리지 않았습니다 · 기록 $logs"; exit 1; fi
run unit-tests scripts/test.sh
run check-context-lab python3 scripts/check-context-lab.py
run check-coordinator python3 -I -B scripts/check-hermes-coordinator.py
if command -v node >/dev/null 2>&1 && node -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)'; then
    run check-handoff node scripts/paseo-handoff.test.mjs
    run check-receipt-bridge node scripts/check-receipt-bridge.mjs
else
    echo "선택 기능 · Node 22 이상이 없어 Hermes 인계 모듈 검사는 생략합니다."
fi
for check in app first-run sounds window-keys auto-snap graph-files; do run "check-$check" "scripts/check-$check.sh"; done
for check in workflow sessions erase paseo-status paseo-link hook-install freshness terminal visuals graph brain-home snap-visible; do
    run "check-$check" python3 "scripts/check-$check.py"
done
echo "통과 $passed · 실패 $failed · 화면 숨김 $skipped · 기록 $logs"
[ $skipped -gt 0 ] && echo "화면 숨김: 화면을 켜고 잠금을 푼 뒤 다시 돌리면 실행됩니다."
[ $failed -eq 0 ] || exit 1
[ $skipped -eq 0 ] || exit 3
