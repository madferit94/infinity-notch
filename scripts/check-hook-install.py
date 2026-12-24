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
    # Fail-open: the same command with the helper moved away exits 0 silently.
    moved = subprocess.run(["/bin/sh", "-c", commands["codex"].replace(str(inotch), str(inotch) + "-moved")],
                           input="{}", text=True, capture_output=True, env=env)
    assert moved.returncode == 0 and moved.stdout == "" and moved.stderr == "", moved
    for agent in ["codex", "claude"]:
        assert "제거 완료" in cli("remove", "--agent", agent, "--project", str(project))
    assert not (project / ".codex").exists()
    assert json.loads((project / ".claude/settings.local.json").read_text()) == {"permissions": {"allow": ["Bash(ls)"]}}
    refused = subprocess.run([inotch, "hooks", "plan", "--agent", "codex", "--project", os.path.expanduser("~")],
                             env=env, text=True, capture_output=True)
    assert refused.returncode == 1 and "홈 폴더" in refused.stderr and "projectNotAllowed" not in refused.stderr, refused
    print("합성 훅 입력(개발용 예시) · 임시 프로젝트에 Codex·Claude 훅 설치 → 설치된 명령 실행 → 스풀 2건(PASEO_AGENT_ID 연결, "
          "비밀값 마스킹) → 앱 이동 시 조용히 종료 → 제거 후 기존 설정 그대로 · 홈 폴더 설치 거부")


if __name__ == "__main__":
    main()
