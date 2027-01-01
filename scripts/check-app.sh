#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d "$PWD/build/gui-XXXXXX")"
app="$PWD/build/InfinityNotch.app"
open -g -n -W --stdout "$dir/launch.log" --stderr "$dir/launch-errors.log" \
    --env "INOTCH_SUPPORT=$dir/Support" --env "INOTCH_BRAIN=$dir/Brain" "$app" --args --check-launch --check-mock
echo "$dir"
cat "$dir/launch.log"
grep -qx 'checkDisplayRefresh=true' "$dir/launch.log"
grep -qx 'checkDisplayReattach=true' "$dir/launch.log"
grep -qx 'checkLaunch=true' "$dir/launch.log"
grep -q '^checkActionSize=160,' "$dir/launch.log"
grep -qx 'checkActionWindow=true' "$dir/launch.log"
test -s "$dir/snap-action-window.png"
test -s "$dir/stone-fade.png"
test -s "$dir/stone-saved.png"
if grep -Eq 'ashShaderError=|ashRenderFailed=' "$dir/launch.log"; then exit 1; fi
test -s "$dir/verified-window.png"
test -s "$dir/gauntlet-window.png"
test -s "$dir/gauntlet-preview-window.png"
grep -qx 'checkGauntletPreview=true' "$dir/launch.log"
test -s "$dir/sources-window.png"
test -s "$dir/sessions-window.png"
test -s "$dir/sources-updated-window.png"
grep -qx 'checkSelectedSourceUpdates=true' "$dir/launch.log"
grep -qx 'checkVerifiedSources=true' "$dir/launch.log"
grep -qx 'checkCollecting=true' "$dir/launch.log"
grep -qx 'checkRepeatNoop=true' "$dir/launch.log"
grep -qx 'checkMockSnap=true' "$dir/launch.log"
test "$(sqlite3 "$dir/Brain/memory.db" "SELECT count(*) FROM snapshots WHERE status='verified'")" = 2
test "$(sqlite3 "$dir/Brain/memory.db" "SELECT count(*) FROM events WHERE origin='dev_mock'")" = 6
open -g -n -W --stderr "$dir/preview-errors.log" --env "INOTCH_SUPPORT=$dir/Support" --env "INOTCH_BRAIN=$dir/Brain" "$app" --args --render-preview "$dir/preview.png"
sips -g pixelWidth -g pixelHeight "$dir/preview.png"
python3 - "$dir" <<'PY'
from pathlib import Path
import json, statistics, sys
from PIL import Image
root=Path(sys.argv[1])
def footprint(name):
    with Image.open(root/name) as frame:
        a = frame.convert("RGBA").getchannel("A")
        cut = int(frame.height*.90)
        return (sum(a.crop((0,0,frame.width,cut)).histogram()[24:]),
                sum(a.crop((0,cut,frame.width,frame.height)).histogram()[180:]))
before, _ = footprint("hand-intact.png")
during, _ = footprint("stone-fade.png")
after, caption = footprint("stone-saved.png")
assert before > 0 and 0 < during <= before and after == 0 and caption > 0, (before,during,after,caption)
print(f"장갑 영역 픽셀 {before} → {during} → {after} · 자막 {caption}")
with Image.open(root/"snap-action-window.png") as frame:
    alpha=frame.convert("RGBA").getchannel("A")
    assert all(alpha.getpixel(pt)==0 for pt in [(0,0),(frame.width-1,0),(0,frame.height-1)])
    assert alpha.getextrema()==(0,255)
with Image.open(root/"size-160-window.png") as small, Image.open(root/"size-fit-window.png") as large:
    def hand_height(im):
        mask=im.convert("RGBA").getchannel("A").crop((0,0,im.width,int(im.height*.90)))
        box=mask.getbbox()
        assert box is not None
        return box[3]-box[1]
    assert hand_height(large)/hand_height(small) > 0.65*large.width/small.width
    print(f"실제 창 캡처 {small.width}×{small.height}px → {large.width}×{large.height}px")
timings=json.loads((root/"action-cadence.json").read_text())
assert len(timings)>2 and min(timings)>=0
print(f"창 렌더 간격 {len(timings)}개 · 중앙값 {statistics.median(timings):.1f}ms · 최대 {max(timings):.1f}ms")
PY
