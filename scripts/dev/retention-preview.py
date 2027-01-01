"""부하 검사 전용. 정리 후보인 세대에서 문서 사본의 크기만 센다. 원장과 파일을 변경하지 않는다."""
import os
import sqlite3
from pathlib import Path

# 같은 초에 저장했어도 실제 커밋 순서를 따른다. 최신 100개 밖의 각 날짜에서 마지막 한 개를 유지한다.
CANDIDATES = """
WITH ranked AS (
  SELECT rowid AS n, project_id, gen_dir, date(created_at,'+9 hours') AS day,
         row_number() OVER (PARTITION BY project_id ORDER BY rowid DESC) AS recent
  FROM snapshots WHERE status='verified'
), older AS (
  SELECT gen_dir, row_number() OVER (PARTITION BY project_id,day ORDER BY n DESC) AS daily
  FROM ranked WHERE recent>100 AND day IS NOT NULL
)
SELECT gen_dir FROM older WHERE daily>1
"""


def test_boundaries():
    with sqlite3.connect(":memory:") as db:
        db.execute("CREATE TABLE snapshots(project_id,gen_dir,created_at,status)")
        for name in ["a", "b"]:
            for i in range(105):
                stamp = "2027-01-01T14:59:59Z" if i < 2 else "2027-01-01T15:00:00Z"
                db.execute("INSERT INTO snapshots VALUES(?,?,?,?)",
                           (name, name + str(i), stamp, "verified" if i < 104 else "needs_attention"))
        assert sorted(row[0] for row in db.execute(CANDIDATES)) == ["a0", "a2", "b0", "b2"]


def main():
    test_boundaries()
    brain = Path(os.environ["INOTCH_BRAIN"]).resolve(strict=True)
    build = Path(__file__).resolve().parents[2] / "build"
    if brain.parent.parent != build or not brain.parent.name.startswith("scale-") or brain.name != "Brain":
        raise ValueError("격리된 부하 검사에서만 실행합니다")
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        if db.execute("SELECT count(*) FROM events WHERE origin!='dev_mock'").fetchone() != (0,):
            raise ValueError("합성 입력만 사용합니다")
        candidates = [row[0] for row in db.execute(CANDIDATES)]
        count, = db.execute("SELECT count(*) FROM snapshots").fetchone()
        size = 0
        for folder in candidates:
            path = (brain / "snapshots" / folder).resolve(strict=True)
            if path.parent != brain / "snapshots":
                raise ValueError("세대 경로 오류")
            for name in ["project.md", "handoff.md", "index.md", "log.md"]:
                size += (path / name).lstat().st_size
        print(f"보존 모의 계산 · 유지 {count-len(candidates)} · 후보 {len(candidates)} · 문서 4종 {size:,}바이트 · 삭제 0")


if __name__ == "__main__":
    main()
