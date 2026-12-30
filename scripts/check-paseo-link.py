"""Paseo status link with a FAKE paseo CLI (development examples, MOCK).

The fake CLI answers exactly the two commands the app runs, in the shapes of the installed Paseo 0.20.2 CLI:
  ls -g --background --json  -> array of ls rows (provider "<provider>/<model>", "~"-abbreviated cwd, no native ids)
  permit ls --json           -> array of {id, agentId, agentShortId, name, description}
It exits 2 when its listing file is missing (daemon unreachable). Agent a is also reported by a hook that
inherits PASEO_AGENT_ID, so its placeholder row must merge into the native row.
No real Paseo daemon, agent list, hook installation or conversation is touched.
"""
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import time


def iso(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%S.") + f"{dt.microsecond // 1000:03d}Z"


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="paseo-link-", dir=build))
    support, brain = root / "Support", root / "Brain"
    (support / "Notch").mkdir(parents=True)
    app = Path(os.environ.get("INOTCH_APP", build / "InfinityNotch.app"))
    listing, permits = root / "ls.json", root / "permits.json"
    cli = root / "MOCK-paseo"
    cli.write_text(
        "#!/bin/sh\n"
        f'if [ "$*" = "ls -g --background --json" ] && [ -f "{root}/late.json" ]; then '
        f'touch "{support}/late.started"; i=0; while [ ! -f "{support}/late.release" ] && [ "$i" -lt 80 ]; do '
        f'sleep 0.05; i=$((i+1)); done; cat "{root}/late.json"; exit 0; fi\n'
        f'if [ "$*" = "ls -g --background --json" ]; then [ -f "{listing}" ] || exit 2; cat "{listing}"; exit 0; fi\n'
        f'if [ "$*" = "permit ls --json" ]; then [ ! -f "{support}/late.release" ] || touch "{support}/late.permit"; '
        f'[ -f "{permits}" ] || exit 2; cat "{permits}"; exit 0; fi\n'
        "exit 9\n")
    cli.chmod(0o700)
    home = os.path.expanduser("~")
    cwd = str(support / "Notch")
    shown_cwd = "~" + cwd[len(home):] if cwd.startswith(home + "/") else cwd

    def row(pid, provider):
        now = datetime.now(timezone.utc)
        return {"id": pid, "shortId": pid[:7], "name": "MOCK 제목(저장 금지)", "provider": provider, "thinking": "auto",
                "status": "running", "cwd": shown_cwd, "created": "just now", "createdAt": iso(now), "updatedAt": iso(now),
                "lastUserMessageAt": None, "archivedAt": None, "background": False, "labels": {}, "workspaceId": "MOCK-ws"}

    def publish(path, data):
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data))
        tmp.replace(path)

    def wait(name, process):
        for _ in range(900):
            if (support / name).exists():
                return
            assert process.poll() is None, f"app exited before {name}: {(root / 'errors.log').read_text()}"
            time.sleep(0.05)
        raise TimeoutError(name)

    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain)}
    publish(listing, [row("MOCK-paseo-a", "codex/gpt-mock"), row("MOCK-paseo-b", "codex"), row("MOCK-paseo-c", "claude/mock")])
    publish(permits, [])
    cmd = ["/usr/bin/open", "-n", "-g", "-W", "--stdout", root / "app.log", "--stderr", root / "errors.log",
           "--env", "INOTCH_SUPPORT=" + str(support), "--env", "INOTCH_BRAIN=" + str(brain),
           "--env", "INOTCH_PASEO_CLI=" + str(cli), "--env", "INOTCH_PASEO_MOCK=1",
           "--env", "INOTCH_PASEO_INTERVAL=1", "--env", "INOTCH_PASEO_STALE=3",
           app, "--args", "--check-paseo-link"]
    print(root, flush=True)
    with subprocess.Popen(cmd) as process:
        for _ in range(240):
            if (support / "policy.json").exists():
                break
            assert process.poll() is None, "app exited before policy"
            time.sleep(0.05)
        else:
            raise TimeoutError("policy")
        # Hook from inside Paseo agent a (inherits PASEO_AGENT_ID). Wiki storage is off: status only.
        subprocess.run([app / "Contents/MacOS/inotch", "ingest-mock", "--agent", "codex"], text=True, check=True,
                       env=env | {"PASEO_AGENT_ID": "MOCK-paseo-a"},
                       input=json.dumps({"session_id": "MOCK-native-a", "cwd": cwd, "hook_event_name": "UserPromptSubmit",
                                         "prompt": "MOCK-CANARY-link 저장되면 안 됨"}))
        wait("phase1.done", process)
        publish(permits, [{"id": "MOCK-req-1", "agentId": "MOCK-paseo-b", "agentShortId": "MOCK-pa",
                           "name": "Bash", "description": "MOCK-CANARY-permit 저장되면 안 됨"}])
        wait("phase2.done", process)
        publish(listing, [row("MOCK-paseo-a", "codex/gpt-mock"), row("MOCK-paseo-b", "codex")])
        wait("phase3.done", process)
        listing.unlink()
        wait("phase4.done", process)
        publish(root / "late.json", [row("MOCK-paseo-late", "codex") | {"status": "idle", "requiresAttention": True}])
        assert process.wait(timeout=60) == 0, (root / "errors.log").read_text()
    log = (root / "app.log").read_text()
    assert "paseoLinkCheckFailed=" not in (root / "errors.log").read_text(), (root / "errors.log").read_text()
    assert not (support / "late.permit").exists(), "해제한 연결에서 추가 승인 목록을 조회함"
    for marker in ["paseoLateResultIgnored=true", "paseoLinkRows=3", "paseoLinkMerged=codex:MOCK-native-a · paseoLinkChangedRows=1 · codex:paseo-MOCK-paseo-b=승인 대기",
                   "paseoLinkAbsent=claude:paseo-MOCK-paseo-c=상태 미상", "paseoLinkUnreachable=확인 불가",
                   "paseoLinkOff=Paseo 전용 줄 확인 불가 · 훅 보고 줄 유지"]:
        assert marker in log, log
    with sqlite3.connect((brain / "memory.db").as_uri() + "?mode=ro", uri=True) as db:
        assert db.execute("SELECT count(*) FROM events").fetchone() == (0,)
        status = dict(db.execute("SELECT session_key,status FROM sessions"))
        assert len(status) == 3, status
        assert status["codex:MOCK-native-a"] == "running", status
        assert status["codex:paseo-MOCK-paseo-b"] == "waiting_approval", status
        assert status["claude:paseo-MOCK-paseo-c"] == "unknown", status
        links = set(db.execute("SELECT session_key,paseo_id FROM paseo_links"))
        assert ("codex:MOCK-native-a", "MOCK-paseo-a") in links, links
    assert json.loads((support / "paseo-link.json").read_text()) == {"enabled": False}
    leaked = [str(p) for p in root.rglob("*") if p.is_file() and p not in (listing, permits, root / "late.json")
              and (b"MOCK-CANARY" in p.read_bytes() or "MOCK 제목".encode() in p.read_bytes())]
    assert not leaked, leaked
    for name in ["paseo-link-approval.png", "paseo-link-unreachable.png", "paseo-link-off.png"]:
        assert (root / name).stat().st_size > 1000
    print("개발용 예시(MOCK) · 실제 CLI 형식의 가짜 Paseo · 훅(PASEO_AGENT_ID)과 목록이 한 줄로 합쳐짐 · 승인 대기 1줄만 변경 · "
          "목록에서 사라진 1줄 상태 미상 · 연결 실패 시 확인 불가 · 연결을 끄면 Paseo 전용 줄만 확인 불가 · 연결 해제 뒤 늦은 목록 0건 · 이벤트 원장 0행 · 제목·승인 내용·본문 저장 0건")


if __name__ == "__main__":
    main()
