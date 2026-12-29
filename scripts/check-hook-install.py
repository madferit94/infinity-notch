"""End-to-end project hook install in a temporary folder under build/ (development example).

Installs Codex and Claude Code hooks into build/hook-e2e-*/MOCK-project with the bundled `inotch hooks`, runs the
installed command exactly as an agent would (synthetic hook JSON on stdin, PASEO_AGENT_ID in the environment),
checks the sanitized event in the isolated spool, then removes the hooks. No real agent, settings file or
session is touched; nothing is installed outside the temporary project.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unicodedata


def main():
    build = Path(__file__).resolve().parents[1] / "build"
    root = Path(tempfile.mkdtemp(prefix="hook-e2e-", dir=build))
    support, brain, project = root / "Support", root / "Brain", root / "MOCK-project"
    project.mkdir()
    support.mkdir(mode=0o700)
    app = Path(os.environ.get("INOTCH_APP", build / "InfinityNotch.app"))
    inotch = app / "Contents/MacOS/inotch"
    env = {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(brain), "PATH": "/usr/bin:/bin"}
    policy = support / "policy.json"
    policy.write_text(json.dumps({"policyVersion": 1, "paused": False, "sessionsAllow": [], "sessionsDeny": [],
                                  "projects": [{"root": str(project.resolve()), "mode": "all_sessions", "textMode": "scanned"}]}))
    policy.chmod(0o600)
    # A pre-existing user setting must survive install and removal.
    (project / ".claude").mkdir()
    (project / ".claude/settings.local.json").write_text(json.dumps({"permissions": {"allow": ["Bash(ls)"]}}))

    def cli(*args):
        return subprocess.run([inotch, "hooks", *args], env=env, text=True, capture_output=True, check=True).stdout

    print(root, flush=True)
    for agent in ["codex", "claude"]:
        out = cli("install", "--agent", agent, "--project", str(project))
        assert "설치 완료" in out, out
        assert "이미 설치됨" in cli("install", "--agent", agent, "--project", str(project))
        assert "설치됨" in cli("status", "--agent", agent, "--project", str(project))
    codex = json.loads((project / ".codex/hooks.json").read_text())
    claude = json.loads((project / ".claude/settings.local.json").read_text())
    assert claude["permissions"] == {"allow": ["Bash(ls)"]}, claude
    commands = {"codex": codex["hooks"]["SessionStart"][0]["hooks"][0]["command"],
                "claude": claude["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"]}
    payloads = {"codex": {"session_id": "MOCK-e2e-codex", "cwd": str(project), "hook_event_name": "SessionStart", "source": "startup"},
                "claude": {"session_id": "MOCK-e2e-claude", "cwd": str(project), "hook_event_name": "UserPromptSubmit",
                           "prompt": "합성 요청 sk-test-INOTCHCANARYabcdefghijklmnop"}}
    for agent, command in commands.items():
        run = subprocess.run(["/bin/sh", "-c", command], input=json.dumps(payloads[agent]), text=True, capture_output=True,
                             env=env | {"PASEO_AGENT_ID": "MOCK-paseo-" + agent})
        assert run.returncode == 0 and run.stdout == "", (agent, run)
    spooled = [json.loads(p.read_text()) for p in sorted((support / "spool").glob("*.json"))]
    assert {(e["agentType"], e["sessionId"], e["eventType"]) for e in spooled} == {
        ("codex", "MOCK-e2e-codex", "session.started"), ("claude", "MOCK-e2e-claude", "prompt.submitted")}, spooled
    assert all(e["providerKeys"].get("paseo_id") == "MOCK-paseo-" + e["agentType"] for e in spooled), spooled
    assert all(b"INOTCHCANARY" not in p.read_bytes() for p in (support / "spool").glob("*.json"))
    # Hook commands name the fixed link in the data folder, which points at the receiver that installed them.
    link = support / "bin/inotch"
    # The repository path contains Hangul: compare in one Unicode form (the CLI and Python may differ).
    nfc = lambda text: unicodedata.normalize("NFC", str(text))
    assert all(nfc(link) in nfc(command) and nfc(inotch) not in nfc(command) for command in commands.values()), commands
    assert link.is_symlink() and nfc(os.path.realpath(link)) == nfc(os.path.realpath(inotch)), os.readlink(link)
    # Fail-open: with the link gone (the app was deleted) the same command exits 0 silently and spools nothing.
    before = len(list((support / "spool").glob("*.json")))
    target = os.readlink(link)
    link.unlink()
    for agent, command in commands.items():
        gone = subprocess.run(["/bin/sh", "-c", command], input=json.dumps(payloads[agent]), text=True, capture_output=True, env=env)
        assert gone.returncode == 0 and gone.stdout == "" and gone.stderr == "", gone
    assert len(list((support / "spool").glob("*.json"))) == before
    os.symlink(target, link)
    for agent in ["codex", "claude"]:
        assert "제거 완료" in cli("remove", "--agent", agent, "--project", str(project))
    assert not (project / ".codex").exists()
    assert json.loads((project / ".claude/settings.local.json").read_text()) == {"permissions": {"allow": ["Bash(ls)"]}}
    refused = subprocess.run([inotch, "hooks", "plan", "--agent", "codex", "--project", os.path.expanduser("~")],
                             env=env, text=True, capture_output=True)
    assert refused.returncode == 1 and "홈 폴더" in refused.stderr and "projectNotAllowed" not in refused.stderr, refused

    # `inotch connect`: allow + hooks in one step, for a second project that is not in the policy yet.
    other = root / "MOCK-second"
    (other / ".claude").mkdir(parents=True)
    (other / ".claude/settings.local.json").write_text(json.dumps({"permissions": {"allow": ["Bash(ls)"]}}))

    def tool(*args):
        return subprocess.run([inotch, *args], env=env, text=True, capture_output=True)

    def listed():
        return {nfc(p["root"]): p for p in json.loads(policy.read_text())["projects"]}

    undecided = tool("connect", str(other))
    assert undecided.returncode == 64 and "--metadata-only" in undecided.stdout and "--text" in undecided.stdout, undecided
    preview = tool("connect", str(other), "--metadata-only", "--auto-snap")
    assert preview.returncode == 0 and "미리보기" in preview.stdout and "새로 허용합니다 · 메타데이터만" in preview.stdout, preview
    assert nfc(other.resolve()) not in listed() and not (other / ".codex").exists()            # a preview writes nothing
    assert json.loads((other / ".claude/settings.local.json").read_text()) == {"permissions": {"allow": ["Bash(ls)"]}}
    done = tool("connect", str(other), "--metadata-only", "--auto-snap", "--yes")
    assert done.returncode == 0 and "연결했습니다" in done.stdout and "/hooks" in done.stdout, done
    entry = listed()[nfc(other.resolve())]
    assert entry["textMode"] == "metadata_only" and entry["autoSnap"] is True and "excluded" not in entry, entry
    assert len(json.loads((other / ".codex/hooks.json").read_text())["hooks"]) == 12
    kept = json.loads((other / ".claude/settings.local.json").read_text())
    assert kept["permissions"] == {"allow": ["Bash(ls)"]} and len(kept["hooks"]) == 12
    # Asking for text on a project that is already metadata-only does not widen it from the terminal.
    again = tool("connect", str(other), "--text", "--yes")
    assert again.returncode == 0 and "넓히는 것은 터미널에서 하지 않습니다" in again.stdout and "이미 설치됨" in again.stdout, again
    assert listed()[nfc(other.resolve())]["textMode"] == "metadata_only"
    only = tool("connect", str(other), "--agents", "nosuch")
    assert only.returncode == 64, only
    # Naming an agent twice is one agent, not a second write to the same file.
    twice = tool("connect", str(other), "--agents", "claude,claude", "--yes")
    assert twice.returncode == 0 and twice.stdout.count("Claude Code 훅 ·") == 1, twice
    # A project that stores text can be narrowed to metadata only from the terminal (never the other way round).
    assert listed()[nfc(project.resolve())]["textMode"] == "scanned"
    narrow = tool("connect", str(project), "--metadata-only")
    assert narrow.returncode == 0 and "메타데이터만으로 좁힙니다" in narrow.stdout and "미리보기" in narrow.stdout, narrow
    assert listed()[nfc(project.resolve())]["textMode"] == "scanned"                               # preview only
    narrowed = tool("connect", str(project), "--metadata-only", "--yes")
    assert narrowed.returncode == 0 and listed()[nfc(project.resolve())]["textMode"] == "metadata_only", narrowed
    for agent in ["codex", "claude"]:
        assert "제거 완료" in cli("remove", "--agent", agent, "--project", str(project))
    # Without --yes on purpose: this names the real home folder. The refusal comes before the confirmation is
    # looked at, so the preview proves the same thing, and if the refusal ever broke nothing would be written.
    home = tool("connect", os.path.expanduser("~"), "--metadata-only")
    assert home.returncode == 1 and "홈 폴더" in home.stderr, home
    # `inotch disconnect`: preview, then hooks and permission are removed and the user's own settings stay.
    look = tool("disconnect", str(other))
    assert look.returncode == 0 and "미리보기" in look.stdout and nfc(other.resolve()) in listed() and (other / ".codex").exists(), look
    bye = tool("disconnect", str(other), "--yes")
    assert bye.returncode == 0 and "연결을 끊었습니다" in bye.stdout, bye
    assert nfc(other.resolve()) not in listed() and nfc(project.resolve()) in listed()
    assert not (other / ".codex").exists()
    assert json.loads((other / ".claude/settings.local.json").read_text()) == {"permissions": {"allow": ["Bash(ls)"]}}
    assert tool("disconnect", str(other), "--yes").returncode == 1                                  # nothing left to undo
    # Half-way failure: the hook file cannot be rewritten (its folder is read-only), but the permission is already
    # gone, so nothing more is collected; the message says what was applied, and a second run finishes the job.
    third = root / "MOCK-third"
    third.mkdir()
    assert tool("connect", str(third), "--metadata-only", "--agents", "claude", "--yes").returncode == 0
    settings = third / ".claude/settings.local.json"
    (third / ".claude").chmod(0o555)
    try:
        stuck = tool("disconnect", str(third), "--yes")
    finally:
        (third / ".claude").chmod(0o755)
    assert stuck.returncode == 1 and "여기까지 적용됨: 허용 제거(수집 중단)" in stuck.stderr, stuck
    assert nfc(third.resolve()) not in listed() and "INOTCH_HOOK" in settings.read_text()
    finish = tool("disconnect", str(third), "--yes")
    assert finish.returncode == 0 and "Claude Code 훅을 제거합니다" in finish.stdout, finish
    assert not settings.exists() or "INOTCH_HOOK" not in settings.read_text()
    # A settings file nobody can parse: say that it could not be checked instead of "no hooks".
    fourth = root / "MOCK-fourth"
    (fourth / ".claude").mkdir(parents=True)
    (fourth / ".claude/settings.local.json").write_text("{ not json")
    assert tool("project", "add", str(fourth), "--metadata-only").returncode == 0
    unsure = tool("disconnect", str(fourth))
    assert unsure.returncode == 0 and "읽을 수 없어" in unsure.stdout, unsure
    print("합성 훅 입력(개발용 예시) · 임시 프로젝트에 Codex·Claude 훅 설치 → 설치된 명령 실행 → 스풀 2건(PASEO_AGENT_ID 연결, "
          "비밀값 마스킹) → 고정 연결이 사라지면 조용히 종료 → 제거 후 기존 설정 그대로 · 홈 폴더 설치 거부 · "
          "connect(미리보기는 아무것도 안 씀, 적용, 범위 안 넓힘) → disconnect")


if __name__ == "__main__":
    main()
