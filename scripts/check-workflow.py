"""Local two-process integration check. All inputs and output are development examples (MOCK)."""
import json
import sqlite3
import subprocess
import tempfile
import time
from pathlib import Path


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="workflow-", dir=build))
    support, brain = root / "Support", root / "Brain"
    project = support / "MOCK_project"
    project.mkdir(parents=True)
    app = build / "InfinityNotch.app"
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
    launch = ["/usr/bin/open", "-n", "-g", "-W", "--env", "INOTCH_SUPPORT=" + str(support),
              "--env", "INOTCH_BRAIN=" + str(brain)]
    with subprocess.Popen(launch + ["--stdout", root / "live.log", "--stderr", root / "live-errors.log",
                                    app, "--args", "--check-workflow"]) as live:
        for _ in range(300):
            if (support / "policy.json").exists():
                break
            if live.poll() is not None:
                raise RuntimeError("app exited before policy setup")
            time.sleep(.05)
        else:
            raise TimeoutError("policy setup")
        for agent, text in [("codex", "[결정 db] SQLite 이유: 로컬 조회"), ("claude", "출처 확인 계획\n[결정 db] DuckDB 이유: 집계 쿼리\n[할일 docs] 조회 예시 작성")]:
            data = json.dumps({"session_id": "MOCK_" + agent, "cwd": str(project),
                               "hook_event_name": "UserPromptSubmit", "prompt": text})
            result = subprocess.run([app / "Contents/MacOS/inotch", "ingest-mock", "--agent", agent], input=data,
                                    env=env, text=True, capture_output=True, check=True)
            assert not result.stdout and not result.stderr
        assert live.wait(timeout=45) == 0
    assert "liveMockWorkflow=true" in (root / "live.log").read_text()
    subprocess.run(launch + ["--stdout", root / "reopen.log", "--stderr", root / "reopen-errors.log",
                             app, "--args", "--check-reopen"], check=True, timeout=30)
    reopened = (root / "reopen.log").read_text().splitlines()
    assert "reopenedMockHandoff=true" in reopened and "reopenedMockSourceLine=1" in reopened
    assert all("handoffButtonBlocked=" + case in reopened for case in ["exclude","metadata","readOff"])
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        snaps = list(db.execute("SELECT status,gen_dir FROM snapshots ORDER BY rowid"))
        provenance = dict(db.execute("SELECT json_extract(event_json,'$.agentType'), delivery_id FROM events WHERE origin='dev_mock'"))
        ids = set(provenance.values())
    assert len(snaps) == 2 and all(status == "verified" for status, _ in snaps)
    handoff = (brain / "snapshots" / snaps[-1][1] / "handoff.md").read_text()
    assert all(label in handoff for label in ["MOCK", "SQLite", "출처 확인 계획", *ids]) and len(ids) == 2
    first_handoff = (brain / "snapshots" / snaps[0][1] / "handoff.md").read_text()
    assert "DuckDB" not in first_handoff and "조회 예시 작성" not in first_handoff
    checks = [("**현재**", "DuckDB", "집계 쿼리", provenance["claude"]),
              ("이전(대체됨)", "SQLite", "로컬 조회", provenance["codex"]),
              ("[ ]", "docs", "조회 예시 작성", provenance["claude"])]
    for tokens in checks:
        assert sum(all(token in line for token in tokens) for line in handoff.splitlines()) == 1, tokens
    raw = {json.loads(line)["deliveryId"] for path in (brain / "raw").rglob("*.jsonl") for line in path.read_text().splitlines()}
    assert ids == raw
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        pid, snapshot = db.execute("SELECT project_id,snap_id FROM snapshots ORDER BY rowid DESC LIMIT 1").fetchone()
    args = [app/"Contents/MacOS/inotch", "context", "handoff", "--expect-project", pid, "--at", snapshot]
    copied = (root/"clipboard-command.txt").read_text()
    assert "--add-dir" not in copied and "/snapshots/" not in copied and "SQLite" not in copied
    # Offline receiver only. The empty executable search path prevents resolving a real provider.
    stand_in = "claude() { builtin print -r -- 'MOCK receiver'; /bin/cat; }\n"
    policy_file = support / "policy.json"
    original = policy_file.read_bytes()
    try:
        for case in ["allowed", "excluded", "metadata", "readOff"]:
            policy = json.loads(original)
            if case == "excluded":
                policy["sessionsDeny"] = ["codex:MOCK_codex"]
            elif case == "metadata":
                policy["projects"][0]["textMode"] = "metadata_only"
            elif case == "readOff":
                policy["projects"][0]["terminalReadAllowed"] = False
            policy_file.write_text(json.dumps(policy))
            read = subprocess.run(args, cwd=project, env=env, capture_output=True, text=True, timeout=30)
            received = subprocess.run(["/bin/zsh", "-fc", stand_in + copied], cwd=project,
                                      env=env | {"PATH": str(root/"no-programs")}, capture_output=True, text=True, timeout=30)
            if case == "allowed":
                assert read.returncode == 0 and read.stdout == handoff
                assert received.returncode == 0 and received.stdout.rstrip("\n") == "MOCK receiver\n" + handoff.rstrip("\n")
            else:
                assert read.returncode != 0 and json.loads(read.stdout) == {"error": "denied"}
                assert received.returncode != 0 and not received.stdout and "읽기 권한" in received.stderr
    finally:
        policy_file.write_bytes(original)
    print(f"{root}: MOCK 세션 2개, verified 스냅 2개, 인계·raw 출처 2개, 앱 재실행·전용 클립보드 일치")
    print("첫 스냅과 재실행 후 둘째 인계에서 현재 결정·이유·이전 결정과 이유·열린 할 일을 출처별로 확인")
    print("인계 복사 버튼·번들 CLI에서 세션 제외, 메타데이터 전용, 터미널 읽기 철회 차단")
    print("복사한 명령의 격리 셸 검사 · 허용 시 검증 문서만 MOCK 수신, 철회 시 수신 함수 호출 0건")


if __name__ == "__main__":
    main()
