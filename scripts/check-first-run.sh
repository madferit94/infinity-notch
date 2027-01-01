#!/bin/bash
# 프로젝트가 하나도 없는 첫 실행의 설정 화면에 수집 안내가 모두 나오는지 본다. build/ 아래 빈 격리 폴더만 쓴다.
# 화면 사본은 앱이 자기 창을 찍어 남긴다(first-run-notice.png). 화면이 잠겨 있으면 미실행(종료 코드 3)이다.
set -euo pipefail
cd "$(dirname "$0")/.."
if scripts/dev/screen-hidden.sh; then echo "화면이 잠겨 있거나 꺼져 있습니다." >&2; exit 3; fi
d="$(mktemp -d "$PWD/build/first-run-XXXXXX")"
mkdir -m 700 "$d/Support" "$d/Brain"
/usr/bin/open -g -n -W --stdout "$d/app.log" --stderr "$d/errors.log" \
    --env "INOTCH_SUPPORT=$d/Support" --env "INOTCH_BRAIN=$d/Brain" build/InfinityNotch.app --args --check-first-run
cat "$d/app.log"
if ! grep -q '^firstRunNotice=7$' "$d/app.log" || ! grep -q '^firstRunLayout=true$' "$d/app.log" ||
   [ ! -s "$d/first-run-notice.png" ]; then cat "$d/errors.log" >&2; exit 1; fi
echo "$d"
