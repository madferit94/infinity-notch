"""Paseo status view with development examples (MOCK) only.

One project with wiki storage OFF. Paseo snapshots: Codex x2, Claude x1 (running). A direct Codex hook for the
same session as one Paseo snapshot must not add a row. Then only Codex b moves to approval wait.
No real Paseo daemon, hook installation or existing conversation is touched.
"""
from datetime import datetime, timezone, timedelta
import json
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time

CANARY = "MOCK-BODY-CANARY-7f3a"


def iso(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%S.") + f"{dt.microsecond // 1000:03d}Z"


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="paseo-status-", dir=build))
    support, brain = root / "Support", root / "Brain"
    (support / "Notch").mkdir(parents=True)
    import os
    app = Path(os.environ.get("INOTCH_APP", build / "InfinityNotch.app"))
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
    cwd = str(support / "Notch")

    def send(agent, data):
        subprocess.run([app / "Contents/MacOS/inotch", "ingest-mock", "--agent", agent],
                       input=json.dumps(data), text=True, env=env, check=True)

    def snapshot(pid, provider, sid, at, **extra):
        agent = {"id": pid, "provider": provider, "cwd": cwd, "status": "running", "updatedAt": iso(at),
                 "persistence": {"provider": provider, "sessionId": sid}} | extra
        send("paseo", {"type": "agent_update", "payload": {"kind": "upsert", "agent": agent}})

    cmd = ["/usr/bin/open", "-n", "-g", "-W", "--stdout", root / "app.log", "--stderr", root / "errors.log",
           "--env", "INOTCH_SUPPORT=" + str(support), "--env", "INOTCH_BRAIN=" + str(brain), app,
           "--args", "--check-paseo-status"]
    print(root, flush=True)
    with subprocess.Popen(cmd) as process:
        for _ in range(240):
            if (support / "policy.json").exists():
                break
            assert process.poll() is None, "app exited before policy"
            time.sleep(0.05)
        else:
            raise TimeoutError("policy")
        policy = json.loads((support / "policy.json").read_text())
        assert policy["projects"][0]["wiki"] is False
        t0 = datetime.now(timezone.utc) - timedelta(seconds=5)
        snapshot("MOCK-paseo-a", "codex", "MOCK-codex-a", t0)
        snapshot("MOCK-paseo-b", "codex", "MOCK-codex-b", t0)
        snapshot("MOCK-paseo-c", "claude", "MOCK-claude-c", t0)
        # Same Codex session seen directly: body must not be stored, row count must stay 3.
        send("codex", {"session_id": "MOCK-codex-a", "cwd": cwd, "hook_event_name": "UserPromptSubmit",
                       "prompt": CANARY + " [결정 k] 저장되면 안 됨 이유: 위키 꺼짐"})
        for _ in range(300):
            if (support / "phase1.done").exists():
                break
            assert process.poll() is None, "app exited in phase 1"
            time.sleep(0.05)
        else:
            raise TimeoutError("phase1")
        # Out-of-order: an older snapshot for Claude must not overwrite its newer state.
        snapshot("MOCK-paseo-c", "claude", "MOCK-claude-c", t0 - timedelta(seconds=30), status="idle")
        snapshot("MOCK-paseo-b", "codex", "MOCK-codex-b", datetime.now(timezone.utc),
                 pendingPermissions=[{"id": "MOCK-permission", "kind": "tool"}])
        assert process.wait(timeout=40) == 0, (root / "errors.log").read_text()
    log = (root / "app.log").read_text()
    for marker in ["paseoStatusRows=3", "paseoStatusChangedRows=1 · codex:MOCK-codex-b=승인 대기", "paseoStatusWikiOff=true"]:
        assert marker in log, log
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        assert db.execute("SELECT count(*) FROM events").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM snapshots").fetchone() == (0,)
        assert db.execute("SELECT count(*) FROM knowledge_items").fetchone() == (0,)
        rows = dict(db.execute("SELECT session_key,status FROM sessions"))
        assert rows == {"codex:MOCK-codex-a": "running", "codex:MOCK-codex-b": "waiting_approval",
                        "claude:MOCK-claude-c": "running"}, rows
        assert db.execute("SELECT count(*) FROM paseo_links WHERE origin='dev_mock'").fetchone() == (3,)
    files = [p for p in brain.rglob("*") if p.is_file()]
    # Only the ledger and the app's empty single-writer lock may exist; no wiki, raw, snapshot or handoff files.
    assert all(p.name.startswith("memory.db") or (p.name == ".writer.lock" and p.stat().st_size == 0) for p in files), files
    leaked = [str(p) for p in root.rglob("*") if p.is_file() and CANARY.encode() in p.read_bytes()]
    assert not leaked, leaked
    for name in ["paseo-status-running.png", "paseo-status-approval.png"]:
        assert (root / name).stat().st_size > 1000
    print("개발용 예시(MOCK) · 위키 저장 꺼짐 · 세션 3줄(Codex 2, Claude 1) · Paseo+직접 수신 같은 세션 1줄 · "
          "승인 대기 1줄만 변경 · 과거 스냅샷 무시 · 이벤트 원장 0행 · 위키 파일 0개 · 본문 canary 0건")


if __name__ == "__main__":
    main()
