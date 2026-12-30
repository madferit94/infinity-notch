"""The terminal journey end to end, against the bundled app running in an isolated folder under build/.

Development examples (MOCK) only: records go in through the bundled receiver exactly as a hook would send them, then
`inotch snap`, `status`, `ontology`, the MCP server and `inotch erase` are used the way a person or an agent would
use them. No real agent, settings file or session is touched, and erased files go to a folder under build/, not to
the Trash.
"""
import json
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import subprocess
import tempfile
import time
import unicodedata


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="terminal-", dir=build))
    support, brain, project, other = root / "MOCK's Support", root / "Brain", root / "MOCK-terminal", root / "MOCK-not-allowed"
    keep, trash = root / "MOCK-keep", root / "Trash"
    for folder in (support, project, other, keep):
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

    def hook(name, cwd=real, session="MOCK-terminal", **fields):
        payload = {"session_id": session, "cwd": cwd, "hook_event_name": name, **fields}
        sent = tool("ingest-mock", "--agent", "claude", stdin=json.dumps(payload, ensure_ascii=False))
        assert sent.returncode == 0 and sent.stdout == "", sent

    # Before the app runs: a request nobody answers ends with exit code 2 and says why.
    alone = tool("snap", "--wait", "1")
    assert alone.returncode == 2 and "응답을 받지 못했습니다" in alone.stderr, alone

    running = subprocess.Popen(["/usr/bin/open", "-n", "-g", "-W", "--stdout", root / "app.log", "--stderr", root / "errors.log",
                                "--env", "INOTCH_SUPPORT=" + str(support), "--env", "INOTCH_BRAIN=" + str(brain),
                                "--env", "INOTCH_TRASH=" + str(trash), app, "--args", "--check-serve"])
    try:
        for _ in range(200):
            if (brain / "memory.db").exists():
                break
            time.sleep(0.05)
        assert (brain / "memory.db").exists(), "the app did not start"

        # The meter receives a percentage only. It neither creates a session nor adds a wiki record.
        for _ in range(200):
            if (support / "context-v1.fifo").is_fifo():
                break
            time.sleep(0.05)
        assert (support / "context-v1.fifo").is_fifo()
        before = policy.read_bytes()
        settings = json.loads(tool("meter", "setup").stdout)
        command = shlex.split(settings["statusLine"]["command"])
        assert command == ["/usr/bin/env", "INOTCH_SUPPORT=" + str(support), str(support / "bin/inotch"), "meter", "claude"]
        hermes = json.loads(tool("mcp", "hermes").stdout)["mcp_servers"]["infinity_notch"]
        assert hermes["args"][:2] == ["mcp", "--expect-project"]
        assert hermes["command"] == str(support / "bin/inotch")
        assert hermes["env"] == {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
        assert set(hermes["tools"]["include"]) == {"brain_status", "brain_brief", "brain_prepare_handoff", "brain_source", "brain_related"}
        # Parse the preview, never invoke Codex during a MOCK test.
        flags = shlex.split(tool("mcp", "codex-session").stdout)
        assert flags[0] == "codex" and flags[1::2] == ["-c"] * 5 and len(flags) == 11
        prefix = "mcp_servers.inotch_" + hermes["args"][2] + "."
        fields = {key: json.loads(value) for key, value in (arg.split("=", 1) for arg in flags[2::2])}
        assert fields == {prefix + "command": hermes["command"], prefix + "args": hermes["args"],
                          prefix + "env.INOTCH_SUPPORT": str(support), prefix + "env.INOTCH_BRAIN": str(brain),
                          prefix + "enabled_tools": hermes["tools"]["include"]}
        assert tool("mcp", "codex-session", cwd=other).returncode != 0
        assert tool("meter", "setup", cwd=other).returncode != 0 and tool("mcp", "hermes", cwd=other).returncode != 0
        assert before == policy.read_bytes() and not (project / ".claude").exists()
        sample = {"cwd": real, "session_id": "MOCK-meter", "context_window": {"used_percentage": 91},
                  "prompt": "DO-NOT-COPY-MOCK"}
        sent = subprocess.run(command, env={"PATH": env["PATH"]}, cwd=project, text=True, capture_output=True,
                              input=json.dumps(sample), timeout=5)
        assert sent.returncode == 0 and sent.stdout.strip() == "Claude Code · 컨텍스트 91%", sent
        denied = tool("meter", "claude", stdin=json.dumps({**sample, "cwd": str(other)}))
        assert denied.stdout.strip() == "Claude Code · 컨텍스트 Unknown", denied
        assert "90% 이상만" in tool("project", "auto-snap", "high", real).stdout
        assert tool("project", "auto-snap", "off", real).returncode == 0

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
                 {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "brain_activity", "arguments": {}}},
                 {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "brain_brief", "arguments": {}}}]
        served = tool("mcp", stdin="".join(json.dumps(line) + "\n" for line in lines))
        replies = {r["id"]: r for r in map(json.loads, served.stdout.splitlines())}
        assert served.returncode == 0 and set(replies) == {1, 2, 3, 4}, served

        def body(reply):
            assert reply["result"]["isError"] is False, reply
            return json.loads(reply["result"]["content"][0]["text"].split("\n", 1)[1])

        match = body(replies[2])["matches"][0]
        brief = body(replies[4])
        assert brief["snapshot"] and brief["decisions"][0]["src"] and brief["decisions"][0]["mock"]
        assert brief["review"][0]["state"] == "done_claimed" and not brief["tasks"]
        assert "DO-NOT-COPY-MOCK" not in served.stdout and "MOCK-meter" not in served.stdout
        assert match["type"] == "artifact" and match["label"] == "todo.py", match
        made = [r for r in match["relations"] if r["relation"] == "produces"]
        assert len(made) == 1 and made[0]["direction"] == "from" and made[0]["status"] == "recorded" and made[0]["evidence"], made
        activity = body(replies[3])
        assert activity["sessions"][0]["requests"] == 1 and activity["sessions"][0]["failures"] == 1, activity
        assert activity["sessions"][0]["first_request"] == "할 일 관리 도구를 만들어 줘" and activity["files"][0]["path"] == "todo.py"

        # --- Erasing one project's records (USER_BRIEF §18). A second project must come through untouched.
        real_keep = os.path.realpath(keep)
        assert tool("project", "add", str(keep)).returncode == 0
        hook("UserPromptSubmit", cwd=real_keep, session="MOCK-keep", prompt="[결정 lang] 개발용 예시(MOCK) 파이썬으로 쓴다 이유: 익숙함")
        kept = tool("snap", "--project", str(keep), "--wait", "30")
        assert kept.returncode == 0 and kept.stdout.startswith("위키 저장 완료 · 기록 1건"), kept
        keep_page = (brain / "wiki/projects/mock-keep.md").read_bytes()

        def count(sql):
            with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
                return db.execute(sql).fetchone()[0]

        preview = tool("erase", str(project))
        assert preview.returncode == 0 and "기록을 지울 프로젝트" in preview.stdout and "미리보기" in preview.stdout, preview
        # The same counts as `status` above: the one task was claimed done, so none is left open.
        assert "스냅 1개 · 기록 6건 · 세션 1개 · 결정 1개 · 남은 작업 0개" in preview.stdout, preview
        assert "휴지통으로 옮깁니다" in preview.stdout and "연결(허용·훅)은 그대로" in preview.stdout
        # The other project was saved while this one existed, so its generation's copy of the index names it.
        assert "다른 프로젝트의 지난 스냅 1개" in preview.stdout, preview
        assert (brain / "wiki/projects/mock-terminal.md").exists() and count("SELECT count(*) FROM events") == 7

        erased = tool("erase", str(project), "--yes")
        assert erased.returncode == 0 and "기록을 지웠습니다 · 스냅 1개 · 기록 6건" in erased.stdout, erased
        # The folder is named "InfinityNotch-지운기록-<이름>-<시각>"; the file system reports Hangul decomposed, so
        # match around it rather than compare spellings.
        gathered = list(trash.glob("InfinityNotch-*-mock-terminal-*"))
        assert len(gathered) == 1 and (gathered[0] / "wiki/projects/mock-terminal.md").read_text() == page
        assert (gathered[0] / "wiki/projects/mock-terminal.notes.md").exists() and list((gathered[0] / "snapshots").iterdir())
        assert not (brain / "wiki/projects/mock-terminal.md").exists() and not (brain / "handoffs/mock-terminal").exists()
        assert not (brain / "raw/claude/MOCK-terminal").exists() and not (brain / ".inotch/erased").exists()
        assert len(list((brain / "snapshots").iterdir())) == 1                    # only the other project's generation
        index, log = (brain / "wiki/index.md").read_text(), (brain / "wiki/log.md").read_text()
        assert "mock-terminal" not in index and "mock-keep" in index, index
        assert "mock-terminal" not in log and "erase | 프로젝트 1개의 기록을 지움 | 스냅 1개 · 기록 6건" in log, log
        assert count("SELECT count(*) FROM events") == 1 and count("SELECT count(*) FROM sessions") == 1
        assert count("SELECT count(*) FROM snapshots") == 1 and count("SELECT count(*) FROM projects") == 1
        assert count("SELECT count(*) FROM erasures WHERE state='done' AND staging IS NULL AND paths_json IS NULL") == 1
        assert (brain / "wiki/projects/mock-keep.md").read_bytes() == keep_page

        after = tool("status")
        assert after.returncode == 0 and "아직 스냅한 적이 없습니다 · 수신한 세션도 없습니다" in after.stdout, after
        assert "결정 1 · 남은 작업 0 · 세션 1" in after.stdout and "검증된 스냅 1개" in after.stdout, after   # the other project
        nothing = tool("erase", str(project))
        assert nothing.returncode == 1 and "저장된 기록이 없습니다" in nothing.stdout, nothing
        assert tool("erase", str(other), "--yes").returncode == 1                 # never registered, nothing held

        # Still connected: the next record starts the project again, clean.
        hook("UserPromptSubmit", prompt="[결정 store] 개발용 예시(MOCK) SQLite에 저장 이유: 조회")
        fresh = tool("snap", "--wait", "30")
        assert fresh.returncode == 0 and fresh.stdout.startswith("위키 저장 완료 · 기록 1건"), fresh
        again_page = (brain / "wiki/projects/mock-terminal.md").read_text()
        assert "SQLite에 저장" in again_page and "JSON 파일에 저장" not in again_page and "todo.py" not in again_page, again_page
        assert "mock-terminal" in (brain / "wiki/index.md").read_text()
        assert "erase | 프로젝트 1개의 기록을 지움" in (brain / "wiki/log.md").read_text()

        # --- A save that has not reached the wiki is not answered with "nothing new".
        # The person edits the published page, so the next snap is saved but held: the app does not write over an edit.
        page_file = brain / "wiki/projects/mock-terminal.md"
        page_file.write_text(again_page + "\n직접 고친 줄(개발용 예시)\n")
        hook("UserPromptSubmit", prompt="[할일 docs] 개발용 예시(MOCK) 문서 쓰기")
        held = tool("snap", "--wait", "30")
        assert held.returncode == 1 and "공개 보류" in held.stdout and "mock-terminal.md" in held.stdout, held
        assert "문서 쓰기" not in page_file.read_text() and "직접 고친 줄" in page_file.read_text()
        # Asked again with nothing new. This used to print "새로운 내용 없음" and exit 0.
        still = tool("snap", "--wait", "30")
        assert still.returncode == 1 and "공개 보류" in still.stdout and "새로운 내용 없음" not in still.stdout, still
        assert "저장 안 한 기록 없음" in tool("status").stdout          # the records are in the ledger; only the page waits
        # The page is put back as the app wrote it: the held save goes out, and the answer says that it did.
        page_file.write_text(again_page)
        released = tool("snap", "--wait", "30")
        assert released.returncode == 0 and "보류됐던 스냅을 위키에 공개했습니다" in released.stdout, released
        assert "문서 쓰기" in page_file.read_text()
        quiet = tool("snap", "--wait", "30")
        assert quiet.returncode == 0 and quiet.stdout.strip() == "새로운 내용 없음", quiet

        # Each request starts a fresh stdio process. Test the generated coordinator
        # configuration and a recipient with a separate, folder-scoped registration.
        def mcp(name, arguments=None, coordinator=False):
            call = {"jsonrpc": "2.0", "id": 9, "method": "tools/call",
                    "params": {"name": name, "arguments": arguments or {}}}
            payload = "".join(json.dumps(line) + "\n" for line in lines[:2] + [call])
            if coordinator:
                result = subprocess.run([hermes["command"], *hermes["args"]], cwd=project,
                                        env={**hermes["env"], "PATH": env["PATH"]},
                                        text=True, capture_output=True, input=payload, timeout=15)
            else:
                result = tool("mcp", stdin=payload)
            assert result.returncode == 0, result
            return next(r for r in map(json.loads, result.stdout.splitlines()) if r["id"] == 9)

        current = body(mcp("brain_brief", coordinator=True))
        assert current["tasks"][0]["topic"] == "docs" and current["project"] == hermes["args"][2]
        args = {"project": current["project"], "snapshot": current["snapshot"], "task_key": "docs", "decision_keys": ["store"]}
        packet = body(mcp("brain_prepare_handoff", args, coordinator=True))
        assert packet["selection"] == args and packet["mock"] and packet["task"]["topic"] == "docs"
        assert body(mcp("brain_prepare_handoff", packet["selection"])) == packet
        # Reading the brain is not authorization to spend tokens. Exercise the exact
        # stdin/stdout contract used by the optional launcher, with no agent running.
        def gate(command, error=None, cwd=project, value=None):
            result = tool("mcp", command, cwd=cwd, stdin=value)
            assert result.returncode == (1 if error else 0), result.returncode
            data = json.loads(result.stdout)
            if error:
                assert data == {"error": error}, data.keys()
            return data

        gate("dispatch-scope", "denied")
        saved = policy.read_bytes()
        permit = json.loads(saved)
        next(p for p in permit["projects"] if p["root"] == real)["paseoHandoffAllowed"] = True
        node = shutil.which("node")
        bridge = build.parent / "scripts" / "paseo-handoff.mjs"
        modules = build / "paseo-handoff" / "node_modules"
        with_bridge = (node and all((modules / name / "package.json").is_file()
                                    for name in ("@getpaseo/client", "@modelcontextprotocol/sdk")))

        def profile(cwd=project):
            # setup validates the installed helper. It cannot contact a daemon.
            return subprocess.run([node, bridge, "setup", "codex/mock-model", "6767"], env=env,
                                  cwd=cwd, capture_output=True, text=True, timeout=25)

        policy.write_text(json.dumps(permit))
        try:
            assert gate("dispatch-scope") == {"root": real, "project": current["project"]}
            gate("dispatch-scope", "denied", cwd=other)
            gate("dispatch-check", "invalid_arguments", value="[]")
            gate("dispatch-check", "invalid_arguments", value=" " * 4097)
            gate("dispatch-check", "mock_not_allowed", value=json.dumps(packet["selection"]))
            if with_bridge:
                result = profile()
                assert result.returncode == 0, result.stderr
                servers = json.loads(result.stdout)["mcp_servers"]
                assert set(servers) == {"infinity_notch", "infinity_paseo"}
                assert servers["infinity_notch"] == hermes
                coordinator = servers["infinity_paseo"]
                assert Path(coordinator["command"]).samefile(node)
                assert coordinator["args"] == [str(bridge), "serve", "mock-model", "6767"]
                assert coordinator["env"] == {**hermes["env"], "INOTCH_EXPECT_PROJECT": current["project"]}
                assert coordinator["tools"]["include"] == ["paseo_dispatch_codex", "paseo_codex_status"]
                assert profile(other).returncode != 0
        finally:
            policy.write_bytes(saved)
        gate("dispatch-check", "denied", value=json.dumps(packet["selection"]))
        if with_bridge:
            revoked = profile()
            assert revoked.returncode != 0 and not revoked.stdout and "denied" in revoked.stderr
            print("MOCK · 실제 앱 수신기로 Hermes 설정 생성과 철회 검사 통과")
        print("MOCK · 프로젝트별 별도 권한, 예시 거부, 인계 권한 회수 통과")
        source = body(mcp("brain_source", {"snapshot": args["snapshot"], "id": packet["task"]["src"][0]}))
        assert "문서 쓰기" in source["entries"][0]["citations"][0]["storedText"]
        hook("UserPromptSubmit", prompt="[완료 docs] 확인함")
        assert tool("snap", "--wait", "30").returncode == 0
        stale = mcp("brain_prepare_handoff", packet["selection"])["result"]
        assert stale["isError"] and stale["content"][0]["text"].startswith("stale_snapshot")
        assert not body(mcp("brain_brief"))["tasks"]
        print("MOCK · 세션 설정 출력 → 총괄의 작업 선택 → 새 클라이언트 재검증 → 완료 후 재전달 거부 통과")
    finally:
        (root / "stop").write_text("")
        try:
            running.wait(timeout=15)
        except subprocess.TimeoutExpired:
            running.kill()
    print("개발용 예시(MOCK) · 앱 없이 스냅 요청(종료 코드 2) → 수신기로 기록 6건 → inotch snap(마지막 기록까지 한 번에) → "
          "위키(결정·완료 주장·종료 코드·바꾼 파일·세션별 작업)와 온톨로지 파일 → 다시 스냅(새 내용 없음) → 허용 안 된 폴더 거절 → "
          "status · ontology check(위반 0) · MCP brain_related/brain_activity → "
          "기록 지우기: 미리보기(아무것도 안 바뀜) → --yes(원장·파일·색인·로그, 다른 프로젝트는 그대로, 파일은 격리 폴더로) → "
          "지운 뒤 status · 다시 지우기는 거절 · 새 기록으로 깨끗이 다시 시작 → "
          "직접 고친 문서 때문에 보류된 스냅: 다시 스냅해도 \"새로운 내용 없음\"이 아니라 보류라고 답함 → 문서를 되돌리면 공개")


if __name__ == "__main__":
    main()
