"""The terminal journey end to end, against the bundled app running in an isolated folder under build/.

Development examples (MOCK) only: records go in through the bundled receiver exactly as a hook would send them, then
`inotch snap`, `status`, `ontology` and the MCP server are used the way a person or an agent would use them.
No real agent, settings file or session is touched.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unicodedata


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="terminal-", dir=build))
    support, brain, project, other = root / "Support", root / "Brain", root / "MOCK-terminal", root / "MOCK-not-allowed"
    for folder in (support, project, other):
        folder.mkdir()
    support.chmod(0o700)
    app = Path(os.environ.get("INOTCH_APP", build / "InfinityNotch.app"))
    inotch = app / "Contents/MacOS/inotch"
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain), "PATH": "/usr/bin:/bin"}
    real = os.path.realpath(project)
    policy = support / "policy.json"
    policy.write_text(json.dumps({"policyVersion": 1, "paused": False, "sessionsAllow": [], "sessionsDeny": [],
                                  "projects": [{"root": real, "mode": "all_sessions", "textMode": "scanned",
                                                "terminalReadAllowed": True}]}))
    policy.chmod(0o600)
    print(root, flush=True)

    def tool(*args, cwd=project, stdin=None):
        return subprocess.run([inotch, *args], env=env, cwd=cwd, text=True, capture_output=True, input=stdin, timeout=60)

    def hook(name, **fields):
        payload = {"session_id": "MOCK-terminal", "cwd": real, "hook_event_name": name, **fields}
        sent = tool("ingest-mock", "--agent", "claude", stdin=json.dumps(payload, ensure_ascii=False))
        assert sent.returncode == 0 and sent.stdout == "", sent

    # Before the app runs: a request nobody answers ends with exit code 2 and says why.
    alone = tool("snap", "--wait", "1")
    assert alone.returncode == 2 and "응답을 받지 못했습니다" in alone.stderr, alone

    running = subprocess.Popen(["/usr/bin/open", "-n", "-g", "-W", "--stdout", root / "app.log", "--stderr", root / "errors.log",
                                "--env", "INOTCH_SUPPORT=" + str(support), "--env", "INOTCH_BRAIN=" + str(brain),
                                app, "--args", "--check-serve"])
    try:
        for _ in range(200):
            if (brain / "memory.db").exists():
                break
            time.sleep(0.05)
        assert (brain / "memory.db").exists(), "the app did not start"

        hook("SessionStart", source="startup")
        hook("UserPromptSubmit", prompt="[결정 store] 개발용 예시(MOCK) JSON 파일에 저장 이유: 의존성 없음\n[할일 sort] 정렬 옵션 추가\n할 일 관리 도구를 만들어 줘")
        hook("PostToolUse", tool_name="Write", tool_input={"file_path": real + "/todo.py"}, tool_response={"type": "create"})
        hook("PostToolUse", tool_name="Bash", tool_input={"command": "python3 -m unittest -q"},
             tool_response={"stdout": "", "stderr": "", "interrupted": False, "isImage": False})
        hook("PostToolUseFailure", tool_name="Bash", tool_input={"command": "python3 todo.py nosuch"}, error="Exit code 2\nusage: todo.py")
        hook("Stop", last_assistant_message="개발용 예시(MOCK) 완료\n[완료 sort]")

        # The snap is asked for right after the last hook: nothing of the session may be left behind.
        saved = tool("snap", "--wait", "30")
        assert saved.returncode == 0 and saved.stdout.startswith("위키 저장 완료 · 기록 6건") and "snapshot s_" in saved.stdout, saved
        page = (brain / "wiki/projects/mock-terminal.md").read_text()
        assert "### `store`" in page and "JSON 파일에 저장 · 이유: 의존성 없음" in page, page
        assert "[~] (완료 주장·미검증) `sort`" in page                      # the agent said done, the user has not
        assert "python3 -m unittest -q → exit 0" in page and "python3 todo.py nosuch → exit 2" in page
        assert "`" + unicodedata.normalize("NFC", real.replace(os.path.expanduser("~"), "~")) + "/todo.py` · Claude Code 1세션" in unicodedata.normalize("NFC", page)
        assert "## 세션별 작업" in page and "요청 1 · 도구 3 · 실패 1 · 바꾼 파일 1 (`todo.py`)" in page and "첫 요청: 할 일 관리 도구를 만들어 줘" in page
        assert (brain / "ontology/schema.yaml").exists() and (brain / "ontology/rules.yaml").exists()

        again = tool("snap", "--wait", "30")
        assert again.returncode == 0 and again.stdout.strip() == "새로운 내용 없음", again
        refused = tool("snap", "--project", str(other), "--wait", "5")
        assert refused.returncode == 1 and "허용한 프로젝트 폴더가 아닙니다" in refused.stderr, refused

        status = tool("status")
        assert status.returncode == 0 and "결정 1 · 남은 작업 0 (완료 주장 1) · 세션 1 · 저장 안 한 기록 없음" in status.stdout, status
        assert "검증된 스냅 1개" in status.stdout and "mock-terminal.md" in status.stdout

        ontology = tool("ontology", "check")
        assert ontology.returncode == 0 and "규칙 위반 · 0건" in ontology.stdout and "확인을 기다리는 항목 · 1개" in ontology.stdout, ontology
        assert tool("ontology", cwd=other).returncode == 1                # no read permission outside the project

        # An agent's view through the MCP server: what is related to the file.
        lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                                                                               "clientInfo": {"name": "check", "version": "0"}}},
                 {"jsonrpc": "2.0", "method": "notifications/initialized"},
                 {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "brain_related", "arguments": {"about": "todo.py"}}},
                 {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "brain_activity", "arguments": {}}}]
        served = tool("mcp", stdin="".join(json.dumps(line) + "\n" for line in lines))
        replies = {r["id"]: r for r in map(json.loads, served.stdout.splitlines())}
        assert served.returncode == 0 and set(replies) == {1, 2, 3}, served

        def body(reply):
            assert reply["result"]["isError"] is False, reply
            return json.loads(reply["result"]["content"][0]["text"].split("\n", 1)[1])

        match = body(replies[2])["matches"][0]
        assert match["type"] == "artifact" and match["label"] == "todo.py", match
        made = [r for r in match["relations"] if r["relation"] == "produces"]
        assert len(made) == 1 and made[0]["direction"] == "from" and made[0]["status"] == "recorded" and made[0]["evidence"], made
        activity = body(replies[3])
        assert activity["sessions"][0]["requests"] == 1 and activity["sessions"][0]["failures"] == 1, activity
        assert activity["sessions"][0]["first_request"] == "할 일 관리 도구를 만들어 줘" and activity["files"][0]["path"] == "todo.py"
    finally:
        (root / "stop").write_text("")
        try:
            running.wait(timeout=15)
        except subprocess.TimeoutExpired:
            running.kill()
    print("개발용 예시(MOCK) · 앱 없이 스냅 요청(종료 코드 2) → 수신기로 기록 6건 → inotch snap(마지막 기록까지 한 번에) → "
          "위키(결정·완료 주장·종료 코드·바꾼 파일·세션별 작업)와 온톨로지 파일 → 다시 스냅(새 내용 없음) → 허용 안 된 폴더 거절 → "
          "status · ontology check(위반 0) · MCP brain_related/brain_activity")


if __name__ == "__main__":
    main()
