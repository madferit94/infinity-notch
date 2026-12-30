"""Run the bundled graph against a fresh multi-session MOCK fixture and capture its actual window."""
import os
import sqlite3
import subprocess
import sys
from pathlib import Path

from PIL import Image


def main():
    # Needs a screen someone could see: outside captures, synthetic clicks and hit tests do not work on a locked
    # or sleeping display. Say so instead of reporting a failure of the product.
    if subprocess.run([Path(__file__).resolve().parent / "dev/screen-hidden.sh"]).returncode == 0:
        print("화면이 잠겨 있거나 꺼져 있어 이 검사를 돌릴 수 없습니다.", file=sys.stderr)
        raise SystemExit(3)
    project = Path(__file__).resolve().parents[1]
    build = project / "build"
    if len(sys.argv) == 2:
        root = Path(sys.argv[1]).resolve()
    else:
        run = subprocess.run([sys.executable, project / "scripts/check-sessions.py"], capture_output=True,
                             text=True, check=True, timeout=50)
        root = Path(run.stdout.splitlines()[0])
    if not root.is_relative_to(build) or not root.name.startswith("sessions-"):
        raise ValueError("build/ 안의 세션 검사 폴더가 필요합니다.")
    brain, support = root / "Brain", root / "Support"
    with sqlite3.connect((brain / "memory.db").as_uri()+"?mode=ro", uri=True) as db:
        assert db.execute("SELECT DISTINCT origin FROM events").fetchall() == [("dev_mock",)]
        receipts = {row[0] for row in db.execute("SELECT snap_id FROM snapshots WHERE status='verified'")}
    frames = root / "graph-frames"
    if frames.exists():
        raise FileExistsError("새 검사 폴더가 필요합니다.")
    cmd = ["/usr/bin/open", "-n", "-W", "--stdout", root / "graph.log", "--stderr", root / "graph-errors.log",
           "--env", "INOTCH_SUPPORT="+str(support), "--env", "INOTCH_BRAIN="+str(brain),
           Path(os.environ.get("INOTCH_APP", build/"InfinityNotch.app")), "--args", "--check-graph"]
    print(root, flush=True)
    subprocess.run(cmd, check=True, timeout=45)
    log = (root/"graph.log").read_text()
    assert "restoredSessionAfterPolicyRepair=true" in log, (log, (root/"graph-errors.log").read_text())
    assert "graphNavigation=true" in log, (log, (root/"graph-errors.log").read_text())
    assert "liveGraphRevocation=true" in log
    print(log, end="")
    with sqlite3.connect((brain / "memory.db").as_uri()+"?mode=ro", uri=True) as db:
        saved = set(db.execute("""
            SELECT s.snap_id, e.origin FROM snapshots s
            JOIN snapshot_ranges r ON r.snap_id=s.snap_id
            JOIN events e ON e.session_key=r.session_key AND e.seq>r.from_seq AND e.seq<=r.to_seq
            JOIN decision_versions v ON v.project_id=s.project_id AND v.computed_in_snap=s.snap_id
            JOIN json_each(v.sources_json) cited ON cited.value=e.delivery_id
            WHERE s.status='verified' AND e.project_id=s.project_id AND v.kind='todo'
              AND v.statement='새 결정의 출처를 검토한다'
            """))
        assert len(saved) == 1
        snap_id, origin = saved.pop()
        assert snap_id not in receipts and origin == "dev_mock"
    print("graphVerifiedSnapshot=true")
    images = sorted(frames.glob("*.png"))
    assert len(images) == 33
    times = [int(path.name.split("-")[0]) for path in images]
    durations = [max(30, b-a) for a, b in zip(times, times[1:])] + [1800]
    renders = []
    for path in images:
        with Image.open(path) as im:
            im.thumbnail((1000, 700), Image.Resampling.LANCZOS)
            renders.append(im.convert("RGB"))
    phases = () if "systemReducedMotion=true" in log else ("decision", "source", "snap")
    for phase in phases:
        states = {image.tobytes() for path, image in zip(images, renders) if path.stem.endswith("-"+phase)}
        assert len(states) >= 2, phase + " 전환에서 서로 다른 프레임이 필요합니다."
    renders[0].save(root/"brain-graph.gif", save_all=True, append_images=renders[1:],
                    duration=durations, loop=0, optimize=True)
    print(root/"brain-graph.gif")


if __name__ == "__main__":
    main()
