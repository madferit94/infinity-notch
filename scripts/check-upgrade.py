"""이전 개발 번들에서 만든 합성 원장과 미처리 요청을 새 빌드로 두 번 연다."""
import argparse
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous", type=Path, required=True, help="build/ 아래 이전 개발용 .app 복사본")
    args = parser.parse_args()
    build = Path(__file__).resolve().parents[1] / "build"
    old, new = args.previous.resolve(), (build / "InfinityNotch.app").resolve()
    if old == new or not __debug__:
        parser.error("구분되는 두 개발 번들과 검증이 활성화된 Python이 필요합니다.")
    for app in (old, new):
        if not app.is_relative_to(build) or app.suffix != ".app":
            parser.error("build/ 아래의 격리 개발 번들만 사용할 수 있습니다.")
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        if info.get("INotchDevelopmentBundle") is not True or info.get("CFBundleIdentifier") != "local.infinitynotch.app":
            parser.error("개발 번들 표시를 확인하세요.")
        subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)

    root = Path(tempfile.mkdtemp(prefix="upgrade-", dir=build))
    print(root, flush=True)
    support, brain, project = root / "Support", root / "Brain", root / "MOCK-upgrade"
    support.mkdir(mode=0o700)
    project.mkdir()
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain),
           "INOTCH_TRASH": str(root / "Trash"), "PATH": "/usr/bin:/bin"}
    policy = support / "policy.json"
    policy.write_text(json.dumps({"policyVersion": 1, "paused": False, "sessionsAllow": [], "sessionsDeny": [],
                                  "projects": [{"root": str(project), "mode": "all_sessions", "textMode": "scanned",
                                                "terminalReadAllowed": True}]}))
    policy.chmod(0o600)
    original = policy.read_bytes()

    def tool(app, *args, payload=None, expected=0):
        result = subprocess.run([app / "Contents/MacOS/inotch", *args], input=payload, env=env,
                                cwd=project, capture_output=True, text=True, timeout=45)
        assert result.returncode == expected, (args, result.stderr)
        return result.stdout.strip()

    def send(text):
        tool(old, "ingest-mock", "--agent", "claude", payload=json.dumps({
            "session_id": "MOCK-upgrade", "hook_event_name": "UserPromptSubmit", "cwd": str(project), "prompt": text}))

    @contextmanager
    def running(app, label):
        stop = root / "stop"
        stop.unlink(missing_ok=True)
        command = ["/usr/bin/open", "-n", "-g", "-W", "--stdout", root / (label + ".log"),
                   "--stderr", root / (label + ".err")]
        for key, value in env.items():
            command.extend(["--env", key + "=" + value])
        proc = subprocess.Popen([*command, app, "--args", "--check-serve"])
        try:
            yield
        finally:
            stop.touch()
            assert proc.wait(timeout=20) == 0

    def check(expected):
        with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
            assert db.execute("PRAGMA quick_check").fetchall() == [("ok",)]
            assert not db.execute("PRAGMA foreign_key_check").fetchall()
            assert db.execute("SELECT last_snapped_seq FROM sessions").fetchall() == [(expected,)]
            assert db.execute("SELECT COUNT(*), COUNT(DISTINCT delivery_id) FROM events").fetchone() == (expected, expected)
            assert db.execute("SELECT COUNT(*) FROM snapshots").fetchone() == (expected,)
            rows = db.execute("SELECT snap_id,gen_dir,manifest_sha FROM snapshots WHERE status='verified' ORDER BY rowid").fetchall()
            assert len(rows) == expected
            assert db.execute("SELECT from_seq,to_seq FROM snapshot_ranges ORDER BY to_seq").fetchall() == [
                (i, i+1) for i in range(expected)]
            events = db.execute("SELECT delivery_id,event_json,payload_hash FROM events ORDER BY seq").fetchall()
        for _, generation, sha in rows:
            manifest, = brain.rglob(generation + "/manifest.json")
            assert hashlib.sha256(manifest.read_bytes()).hexdigest() == sha
            for entry in json.loads(manifest.read_bytes())["files"]:
                assert hashlib.sha256((manifest.parent / entry["gen"]).read_bytes()).hexdigest() == entry["sha"]
        assert policy.read_bytes() == original
        return list(zip(rows, events))

    page = brain / "wiki/projects/mock-upgrade.md"
    send("[결정 storage] MOCK SQLite 사용 이유: 오프라인\n[할일 backup] MOCK 백업 검사")
    with running(old, "previous"):
        assert "위키 저장 완료" in tool(old, "snap", "--wait", "30")
    first = check(1)
    assert "MOCK SQLite 사용" in page.read_text() and "MOCK 백업 검사" in page.read_text()
    # 이전 앱이 원장에 커밋한 직후 프로젝트 문서를 공개하기 전에 중단된 상태를 합성한다.
    # 이 스크립트가 만든 임시 폴더의 공개본만 옮기고, 불변 세대 파일은 건드리지 않는다.
    prior = root / "previous-publication.md"
    page.rename(prior)
    with sqlite3.connect(brain / "memory.db") as db:
        assert db.execute("UPDATE snapshots SET status='committed', verified_at=NULL").rowcount == 1
        assert db.execute("""UPDATE publications SET pending_snap=published_snap, pending_sha=published_sha,
                            published_snap=NULL, published_sha=NULL, state='pending'
                            WHERE path='wiki/projects/mock-upgrade.md'""").rowcount == 1
    denied = json.loads(original)
    denied["sessionsDeny"] = ["claude:MOCK-upgrade"]
    policy.write_text(json.dumps(denied))
    with running(new, "revoked"):
        reply = tool(new, "snap", "--wait", "30", expected=1)
    assert not page.exists(), "제외한 세션의 보류 문서가 재시작 중 공개됨"
    assert "권한" in reply
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        assert db.execute("SELECT status FROM snapshots").fetchone()[0] in ("committed", "needs_attention")
    policy.write_bytes(original)
    with running(new, "permitted"):
        tool(new, "snap", "--wait", "30")
    assert page.read_bytes() == prior.read_bytes() and check(1) == first
    print("재시작·터미널 재시도에서 제외한 본문 공개 0건, 권한 복원 시 동일 세대 복구")

    # 앱이 종료된 사이 구버전 도구가 기록한 요청까지 새 버전에서 딱 한 번 처리한다.
    send("[완료 backup]\n[할일 next] MOCK 재시작 검사")
    with running(new, "upgrade"):
        assert "위키 저장 완료" in tool(new, "snap", "--wait", "30")
    second = check(2)
    assert second[:1] == first
    content = page.read_text()
    assert "MOCK SQLite 사용" in content and "[x]" in content and "MOCK 재시작 검사" in content
    with running(new, "restart"):
        assert tool(new, "snap", "--wait", "30") == "새로운 내용 없음"
    assert check(2) == second and page.read_text() == content
    print("개발용 예시(MOCK) · 구버전 스냅과 원문 보존, 대기 기록 1건 저장, 재시작 후 중복 0건, 정책·파일 해시·원장 대조 통과")

    def text_mode(mode):
        nonlocal original
        settings = json.loads(original)
        settings["projects"][0]["textMode"] = mode
        policy.write_text(json.dumps(settings))
        original = policy.read_bytes()

    # 저장된 원본은 그대로 둔다. 본문을 끄고 스냅을 추가해도 과거 요청을 새 문서에 다시 싣지 않는다.
    text_mode("metadata_only")
    send("MOCK-metadata-only")
    with running(new, "metadata"):
        assert "위키 저장 완료" in tool(new, "snap", "--wait", "30")
    third = check(3)
    assert third[:2] == second
    generation = brain / "snapshots" / third[-1][0][1]
    assert generation.is_dir()
    for f in [page, brain / "handoffs/mock-upgrade/latest.md", *generation.rglob("*")]:
        if f.is_file():
            assert all(marker not in f.read_bytes() for marker in
                       [b"MOCK SQLite", "MOCK 백업".encode(), "MOCK 재시작".encode(), b"MOCK-metadata-only"]), f.name

    # 이전 모드에서 대기 중이던 본문을 임의로 고쳐 원본과 다른 출처를 만들면 안 된다.
    text_mode("scanned")
    marker = "MOCK-must-wait"
    send("[결정 gated] " + marker + " 이유: 전환 경계 확인")

    def copies_in(folder):
        return sum(marker.encode() in f.read_bytes() for f in folder.rglob("*") if f.is_file())

    assert copies_in(support / "spool") == 1
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        assert db.execute("SELECT count(*) FROM events").fetchone() == (3,)
    print("전환 전 대기 파일 1건, 원장 신규 0건")
    text_mode("metadata_only")
    with running(new, "deferred"):
        reply = tool(new, "snap", "--wait", "30", expected=1)
        assert marker not in reply and "보류" in reply and "기록 지우기" in reply
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        assert db.execute("SELECT COUNT(*) FROM snapshots").fetchone() == (3,)
        assert db.execute("SELECT last_snapped_seq FROM sessions").fetchall() == [(3,)]
        ledger, = db.execute("SELECT count(*) FROM events WHERE instr(event_json, ?) > 0", (marker,)).fetchone()
        project_id, = db.execute("SELECT project_id FROM projects").fetchone()

    # 보존 위치와 공개 범위를 분리해 확인한다. 권한 복원 뒤 출처는 한 번만 저장되어야 한다.
    pending = copies_in(support / "spool")
    print("전환 후 대기 파일", pending, "원장 본문", ledger)
    assert (pending, ledger) == (0, 1)
    for folder in ("wiki", "handoffs", "snapshots", "raw", ".inotch"):
        assert copies_in(brain / folder) == 0, folder
    search = tool(new, "context", "search", "--expect-project", project_id, "--text", marker)
    assert marker not in search and json.loads(search)["entries"] == []
    frames = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "check", "version": "0"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
    ]
    for i, name in enumerate(("brain_search", "brain_brief", "brain_activity"), 2):
        frames.append({"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": {}}})
    served = tool(new, "mcp", payload="".join(json.dumps(frame) + "\n" for frame in frames))
    replies = {row["id"]: row for row in map(json.loads, served.splitlines())}
    assert set(replies) == {1, 2, 3, 4} and marker not in served
    assert all(replies[i]["result"]["isError"] is False for i in (2, 3, 4))
    print("위키·인계·세대 파일, 터미널 검색, 브레인 MCP 검색·요약·활동에 대기 원문 0건")
    text_mode("scanned")
    with running(new, "restored"):
        assert "위키 저장 완료" in tool(new, "snap", "--wait", "30")
    published = check(4)
    assert published[:3] == third
    # 음성 대조만으로는 빈 검색기가 통과한다. 같은 표식이 복원 후에는 실제로 검색되어야 한다.
    restored = tool(new, "context", "search", "--expect-project", project_id, "--text", marker)
    assert len(json.loads(restored)["entries"]) == 1 and marker in restored
    restored_mcp = tool(new, "mcp", payload="".join(json.dumps(frame) + "\n" for frame in frames))
    search_reply, = [row for row in map(json.loads, restored_mcp.splitlines()) if row["id"] == 2]
    assert search_reply["result"]["isError"] is False and marker in search_reply["result"]["content"][0]["text"]
    with running(new, "restored-again"):
        assert tool(new, "snap", "--wait", "30") == "새로운 내용 없음"
    assert check(4) == published and copies_in(brain / "raw") == 1
    print("권한 복원 후 같은 결정이 터미널·MCP에서 검색되고 재시작 뒤 추가 저장 0건")
    assert "MOCK SQLite" in page.read_text() and "MOCK-must-wait" in page.read_text()
    print("메타데이터 전환 후 새 문서의 과거 본문 0건, 미저장 본문 보류, 다시 허용한 뒤 한 번만 저장")


    # 마지막 공개 직전의 중단을 합성한다. 구버전은 새 세대 로그를 어떻게 해석하는가?
    log = brain / "wiki/log.md"
    full = log.read_bytes()
    latest, directory, _ = published[-1][0]
    line = (brain / "snapshots" / directory / "log.md").read_bytes()
    assert full.count(b"] snap |") == 4 and line.count(b"] snap |") == 1
    log.rename(root / "before-downgrade.md")
    with sqlite3.connect(brain / "memory.db") as db:
        assert db.execute("UPDATE snapshots SET status='committed', verified_at=NULL WHERE snap_id=?", (latest,)).rowcount == 1
        assert db.execute("""UPDATE publications SET pending_snap=?,pending_sha=?,published_snap=NULL,
            published_sha=NULL,state='pending' WHERE path='wiki/log.md'""",
            (latest, hashlib.sha256(line).hexdigest())).rowcount == 1
    with running(old, "downgrade"):
        tool(old, "snap", "--wait", "30")
    assert check(4) == published
    print("역방향 복구 후 공개 로그",log.read_bytes().count(b"] snap |"),"원장 4", flush=True)
    # 구버전은 바꿀 수 없다. 최신 앱으로 돌아왔을 때 원장과 같은 전체 로그인지 확인한다.
    assert log.read_bytes() in (line, full)
    if log.read_bytes() == line:
        policy.write_text(json.dumps(denied))
        with running(new, "return-denied"):
            tool(new, "snap", "--wait", "30")
        assert log.read_bytes() == line
        policy.write_bytes(original)
        edited = line + b"MOCK-user-edit\n"
        log.write_bytes(edited)
        with running(new, "return-edited"):
            tool(new, "snap", "--wait", "30")
        assert log.read_bytes() == edited
        log.write_bytes(line)
    for label in ("return-current", "return-again"):
        with running(new, label):
            assert tool(new, "snap", "--wait", "30") == "새로운 내용 없음"
        assert log.read_bytes() == full and check(4) == published
        with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
            assert db.execute("SELECT state,published_sha FROM publications WHERE path='wiki/log.md'").fetchone() == (
                "done", hashlib.sha256(full).hexdigest())
    print("최신 앱 복귀 후 공개 로그 4건, 재시작 중복 0건, 원장 일치")


if __name__ == "__main__":
    main()
