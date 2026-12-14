"""Measure the bundled helper and app using only a fresh development example (MOCK)."""
import datetime
import json
import math
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    app = build / "InfinityNotch.app"
    helper = app / "Contents/MacOS/inotch"
    root = Path(tempfile.mkdtemp(prefix="bench-", dir=build))
    support, brain = root / "Support", root / "Brain"
    support.mkdir(mode=0o700)
    policy = support / "policy.json"
    policy.write_text(json.dumps({
        "policyVersion": 1, "paused": False, "sessionsAllow": [], "sessionsDeny": [],
        "projects": [{"root": str(root), "mode": "all_sessions", "textMode": "scanned"}]
    }))
    policy.chmod(0o600)
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
    times = []
    for idx in range(1000):
        payload = json.dumps({"session_id": "MOCK_benchmark", "cwd": str(root),
                              "hook_event_name": "UserPromptSubmit", "prompt": f"개발용 예시(MOCK) {idx}"}).encode()
        start = time.perf_counter()
        result = subprocess.run([helper, "ingest-mock", "--agent", "codex"], env=env, input=payload,
                                capture_output=True, check=True, timeout=5)
        times.append((time.perf_counter() - start) * 1000)
        if result.stdout or result.stderr:
            raise RuntimeError("unexpected helper output")
    assert len(list((support / "spool").glob("*.json"))) == len(times)
    log = root / "measure.log"
    subprocess.run(["/usr/bin/open", "-g", "-n", "-W", "--stdout", log, "--stderr", root / "error.log",
                    "--env", "INOTCH_SUPPORT=" + str(support), "--env", "INOTCH_BRAIN=" + str(brain),
                    app, "--args", "--measure-mock"], check=True, timeout=300)
    metrics = dict(line.split("=") for line in log.read_text().splitlines())
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        events, mocks = db.execute("SELECT count(*),sum(origin='dev_mock') FROM events").fetchone()
        [(created, verified, status)] = db.execute("SELECT created_at,verified_at,status FROM snapshots")
    assert (events, mocks, status) == (1000, 1000, "verified")
    parse = lambda s: datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    result = {"origin": "개발용 예시(MOCK)", "n": len(times),
              "helper_p95_ms": sorted(times)[math.ceil(len(times) * .95) - 1], "helper_max_ms": max(times),
              "snapshot_created_to_verified_ms": (parse(verified) - parse(created)).total_seconds() * 1000,
              "action_tail_seconds": float(metrics["action_tail_seconds"]),
              "action_tail_cpu_percent_one_core": float(metrics["action_tail_cpu_percent_one_core"]),
              "idle_seconds": float(metrics["idle_seconds"]), "idle_cpu_percent_one_core": float(metrics["idle_cpu_percent_one_core"]),
              "resident_mib": float(metrics["resident_bytes"]) / 2**20}
    (root / "results.json").write_text(json.dumps(result, ensure_ascii=False, indent=2))
    print(root / "results.json")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
