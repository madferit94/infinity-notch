"""A silent hook-observed session is shown as unconfirmed (development example, MOCK).

One synthetic Codex hook event makes the row "작업 중"; with the limit shortened to 6 s (INOTCH_STALE_RUNNING) the
row must turn to "확인 불가" without any new event, and a later event must make it live again.
No real agent, hook installation or session is touched.
"""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="freshness-", dir=build))
    support, brain = root / "Support", root / "Brain"
    (support / "Notch").mkdir(parents=True)
    app = Path(os.environ.get("INOTCH_APP", build / "InfinityNotch.app"))
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
    cwd = str(support / "Notch")

    def send(event, **extra):
        subprocess.run([app / "Contents/MacOS/inotch", "ingest-mock", "--agent", "codex"], text=True, env=env, check=True,
                       input=json.dumps({"session_id": "MOCK-quiet", "cwd": cwd, "hook_event_name": event} | extra))

    cmd = ["/usr/bin/open", "-n", "-g", "-W", "--stdout", root / "app.log", "--stderr", root / "errors.log",
           "--env", "INOTCH_SUPPORT=" + str(support), "--env", "INOTCH_BRAIN=" + str(brain),
           "--env", "INOTCH_STALE_RUNNING=6", app, "--args", "--check-freshness"]
    print(root, flush=True)
    with subprocess.Popen(cmd) as process:
        for name in ["policy.json", "quiet.done"]:
            for _ in range(900):
                if (support / name).exists():
                    break
                assert process.poll() is None, f"app exited before {name}: {(root / 'errors.log').read_text()}"
                time.sleep(0.05)
            else:
                raise TimeoutError(name)
            if name == "policy.json":
                send("UserPromptSubmit", prompt="MOCK 요청")
            else:
                send("PreToolUse", tool_name="Bash")
        assert process.wait(timeout=45) == 0, (root / "errors.log").read_text()
    errors = (root / "errors.log").read_text()
    assert "freshnessCheckFailed=" not in errors, errors
    log = (root / "app.log").read_text()
    for marker in ["freshnessLive=작업 중", "freshnessQuiet=확인 불가", "freshnessAgain=도구 실행", "policyChangedWithoutEvent=true privateTextHidden=true staleSnapBlocked=true"]:
        assert marker in log, log
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        assert db.execute("SELECT status,last_snapped_seq FROM sessions").fetchall() == [("running", 0)]
        assert db.execute("SELECT count(*) FROM snapshots").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM events WHERE origin='dev_mock'").fetchone() == (1,)
    assert (root / "policy-status-only.png").stat().st_size > 1000
    assert (root / "freshness-quiet.png").stat().st_size > 1000
    print("개발용 예시(MOCK) · 소식 없는 세션: 작업 중 → 6초 뒤 확인 불가(저장된 상태는 그대로) → 새 이벤트로 다시 확인됨")
    print("위키 저장 해제 직후 스냅 0건, 기존 본문 숨김, 세션 제외 시 새 이벤트 없이 화면 갱신")


if __name__ == "__main__":
    main()
