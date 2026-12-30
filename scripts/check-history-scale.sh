#!/bin/bash
# 개발용 합성 기록만 사용한다. 시간은 빌드와 마지막 SQL 대조를 제외한 검사 프로세스 기준이다.
set -euo pipefail
mode=batch
if [[ $# == 1 && "$1" == --series ]]; then
    mode=series
elif [[ $# == 1 && "$1" == --split ]]; then
    # 문서 크기와 저장 횟수 가운데 어느 쪽이 저장을 느리게 하는지 나눠 잰다(측정만 하며 원장 대조는 하지 않는다).
    mode=split
elif [[ $# != 0 ]]; then
    echo '사용법: scripts/check-history-scale.sh [--series|--split]' >&2
    exit 64
fi
cd "$(dirname "$0")/.."
[[ ! -L build ]] || exit 1
mkdir -p build
run_dir="$(mktemp -d "$(pwd -P)/build/scale-XXXXXX")"
export INOTCH_SUPPORT="$run_dir/Support" INOTCH_BRAIN="$run_dir/Brain" TMPDIR="$run_dir"
mkdir -m 700 "$INOTCH_SUPPORT" "$INOTCH_BRAIN"
echo "$run_dir"
scripts/build.sh --product inotch
bin="$(scripts/build.sh --show-bin-path)"
/usr/bin/swiftc -module-cache-path "$PWD/build/module-cache" -I "$bin/Modules" \
  scripts/dev/history-scale.swift "$bin"/InfinityCore.build/*.swift.o -lsqlite3 -o "$run_dir/scale"
(cd "$run_dir" && /usr/bin/time -l ./scale "$mode")
# 디스크: 세대 폴더 전체와 마지막 세대 하나의 크기(킬로바이트). 저장 횟수에 따라 세대 하나가 커지는지 본다.
if [[ $mode == series ]]; then
    last="$(ls "$INOTCH_BRAIN/snapshots" | tail -1)"
    echo "disk snapshots_kb $(du -sk "$INOTCH_BRAIN/snapshots" | cut -f1) last_generation_kb $(du -sk "$INOTCH_BRAIN/snapshots/$last" | cut -f1) last_log_bytes $(stat -f %z "$INOTCH_BRAIN/snapshots/$last/log.md")"
fi
[[ $mode != split ]] || exit 0
python3 -I - "$mode" <<'PY'
import os
import sys
from pathlib import Path
import sqlite3
series = sys.argv[1] == "series"
count, snaps = (300, 300) if series else (20001, 2)
todos = count // 10
items = count - todos
path = Path(os.environ["INOTCH_BRAIN"]) / "memory.db"
with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
    def check(sql, expected):
        observed = db.execute(sql).fetchall()
        if observed != expected:
            raise RuntimeError(f"원장 대조 실패 {sql} / 기대 {expected} / 관측 {observed}")
    check("PRAGMA integrity_check", [("ok",)])
    check("PRAGMA foreign_key_check", [])
    if series:
        check("SELECT count(*), count(DISTINCT snap_id) FROM snapshot_ranges", [(snaps, snaps)])
        check("""SELECT count(*), count(DISTINCT e.delivery_id)
                 FROM snapshot_ranges r JOIN events e ON e.session_key=r.session_key
                 AND e.seq>r.from_seq AND e.seq<=r.to_seq""", [(count, count)])
    check("SELECT count(*), count(DISTINCT delivery_id), sum(origin='dev_mock') FROM events",
          [(count, count, count)])
    check("SELECT count(*) FROM sessions GROUP BY agent_type", [(25,)] * 4)
    check("SELECT status,count(*) FROM snapshots GROUP BY status", [("verified", snaps)])
    check("SELECT status,kind,count(*) FROM decision_versions GROUP BY status,kind", [("open", "todo", todos)])
    check("SELECT count(*) FROM knowledge_items", [(items,)])
    check("""SELECT count(*),count(DISTINCT s.item_id),count(DISTINCT s.delivery_id)
             FROM item_sources s JOIN knowledge_items k USING(item_id)
             JOIN events e USING(delivery_id) WHERE k.project_id=e.project_id""", [(items, items, items)])
    check("SELECT count(*) FROM item_sources", [(items,)])
    check("""SELECT count(*) FROM sessions s JOIN
          (SELECT session_key,max(seq) hi FROM events GROUP BY session_key) e USING(session_key)
          WHERE s.last_snapped_seq=e.hi""", [(100,)])
print(f"합성 세션 100개, 요청 {count:,}건, 검증 스냅 {snaps}개, 작업·출처·저장 범위 대조 통과")
PY
