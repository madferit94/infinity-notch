#!/bin/bash
# 개발용 합성 기록만 사용한다. 시간은 빌드와 마지막 SQL 대조를 제외한 검사 프로세스 기준이다.
set -euo pipefail
mode=batch
if [[ $# == 1 && "$1" == --series ]]; then
    mode=series
elif [[ $# == 1 && "$1" == --split ]]; then
    # 문서 크기와 저장 횟수 가운데 어느 쪽이 저장을 느리게 하는지 분리한 세 원장에서 대조한다.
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
python3 -I - "$mode" <<'PY'
import os
import sys
from pathlib import Path
import sqlite3
import subprocess
series = sys.argv[1] == "series"
count, snaps = (300, 300) if series else (20001, 2)
todos = count // 10
items = count - todos
path = Path(os.environ["INOTCH_BRAIN"]) / "memory.db"
if sys.argv[1] == "split":
    for label, history, other in [("small", 1, 1), ("size", 300, 1), ("count", 1, 300)]:
        trial = path.parent / label / path.name
        with sqlite3.connect(trial.as_uri() + "?mode=ro", uri=True) as db:
            observed = db.execute("""
                SELECT p.slug, (SELECT count(*) FROM events WHERE project_id=p.project_id),
                       (SELECT count(*) FROM snapshots WHERE project_id=p.project_id AND status='verified')
                FROM projects p ORDER BY p.slug""").fetchall()
            if observed != [("mock-other", other, other), ("mock-subject", history + 50, 51)]:
                raise RuntimeError(f"{label} 측정 조건 불일치 {observed}")
            if db.execute("PRAGMA quick_check").fetchall() != [("ok",)] or db.execute("PRAGMA foreign_key_check").fetchall():
                raise RuntimeError(f"{label} 무결성 검사 실패")
    print("분리된 원장 3개, 조건별 세대 수와 기록 대조 통과")
    sys.exit(0)
with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
    def check(sql, expected):
        observed = db.execute(sql).fetchall()
        if observed != expected:
            raise RuntimeError(f"원장 대조 실패 {sql} / 기대 {expected} / 관측 {observed}")
    check("PRAGMA integrity_check", [("ok",)])
    check("PRAGMA foreign_key_check", [])
    if series:
        # 같은 초에 저장된 세대의 폴더명은 해시 순서이므로 커밋 순서를 사용한다.
        snapshots = path.parent / "snapshots"
        last, = db.execute("SELECT gen_dir FROM snapshots ORDER BY rowid DESC LIMIT 1").fetchone()
        latest = snapshots / last
        if latest.parent != snapshots or not latest.is_dir():
            raise RuntimeError("마지막 세대가 없습니다")
        def allocated(folder):
            return int(subprocess.check_output(["/usr/bin/du", "-sk", str(folder)]).split()[0])
        print("disk snapshots_kib", allocated(snapshots), "last_generation_kib", allocated(latest),
              "last_log_bytes", (latest / "log.md").stat().st_size,
              "file_bytes", sum(f.stat().st_size for f in snapshots.rglob("*") if f.is_file()))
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
if [[ "$mode" == series ]]; then python3 -I -B scripts/dev/retention-preview.py; fi
