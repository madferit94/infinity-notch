#!/bin/bash
# 개발용 합성 기록만 사용한다. 시간은 빌드와 마지막 SQL 대조를 제외한 검사 프로세스 기준이다.
set -euo pipefail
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
(cd "$run_dir" && /usr/bin/time -l ./scale)
python3 -I - <<'PY'
import os
from pathlib import Path
import sqlite3
path = Path(os.environ["INOTCH_BRAIN"]) / "memory.db"
with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
    def check(sql, expected):
        observed = db.execute(sql).fetchall()
        if observed != expected:
            raise RuntimeError(f"원장 대조 실패 {sql} / 기대 {expected} / 관측 {observed}")
    check("PRAGMA integrity_check", [("ok",)])
    check("SELECT count(*), count(DISTINCT delivery_id), sum(origin='dev_mock') FROM events",
          [(20001, 20001, 20001)])
    check("SELECT count(*) FROM sessions GROUP BY agent_type", [(25,)] * 4)
    check("SELECT status,count(*) FROM snapshots GROUP BY status", [("verified", 2)])
    check("SELECT status,kind,count(*) FROM decision_versions GROUP BY status,kind", [("open", "todo", 2000)])
    check("SELECT count(*) FROM knowledge_items", [(18001,)])
    check("""SELECT count(*),count(DISTINCT s.item_id),count(DISTINCT s.delivery_id)
             FROM item_sources s JOIN knowledge_items k USING(item_id)
             JOIN events e USING(delivery_id) WHERE k.project_id=e.project_id""", [(18001, 18001, 18001)])
    check("SELECT count(*) FROM item_sources", [(18001,)])
    check("""SELECT count(*) FROM sessions s JOIN
          (SELECT session_key,max(seq) hi FROM events GROUP BY session_key) e USING(session_key)
          WHERE s.last_snapped_seq=e.hi""", [(100,)])
print("합성 세션 100개, 요청 20,001건, 검증 스냅 2개, 작업·출처·저장 범위 대조 통과")
PY
