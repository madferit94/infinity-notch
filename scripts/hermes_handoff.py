"""One task through the installed Hermes MCP registry. Preview unless --dispatch is explicit.

Run with the trusted Hermes Python environment and -I. No Hermes chat, profile
edit, model fallback or retry. Only an explicit dispatch can use Codex tokens.
"""
import argparse
from contextlib import contextmanager
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time


READER = ("brain_brief", "brain_prepare_handoff")
LAUNCHER = ("paseo_dispatch_codex", "paseo_codex_status")
KEY = r"[a-z0-9][a-z0-9._-]{0,63}"
PROJECT = r"p_[0-9a-f]{8}"
SNAPSHOT = r"s_[0-9a-f]{16}"
SAFE_ENV = ("PATH", "SystemRoot", "WINDIR", "COMSPEC", "TEMP", "TMP", "TMPDIR", "PATHEXT", "LANG", "LC_ALL")
BUTTON_SCRIPTS = ("hermes_handoff.py", "paseo-handoff.mjs", "handoff/dispatch.mjs", "handoff/receiver.mjs")


class Stop(Exception):
    """Only constant, non-sensitive error messages go to the terminal."""


def require(ok, message="인계 응답을 검증하지 못했습니다."):
    if not ok:
        raise Stop(message)


def valid(pattern, value):
    return isinstance(value, str) and re.fullmatch(pattern, value) is not None


def notch_selection(stream):
    """Accept the app's copy action only when explicitly piped to --from-notch.

    Read bounded UTF-8 as data. Never pass pasted instructions to an agent,
    execute them, or use them to select a model, path or connection.
    """
    message = "세컨드 브레인에서 ‘Hermes 자동 인계 요청 복사’를 다시 사용하세요."
    raw = stream.read(8193)
    require(len(raw) <= 8192, message)

    def unique(items):
        require(len(dict(items)) == len(items), message)
        return dict(items)

    try:
        lines = raw.decode("utf-8").splitlines()
        require(len(lines) >= 2 and lines[0].startswith("총괄 Hermes에게 이 작업 한 건의 자동 인계를 요청합니다.") and
                "brain_prepare_handoff" in lines[0], message)
        value = json.loads(lines[1], object_pairs_hook=unique)
    except (ValueError, RecursionError):
        raise Stop(message) from None
    require(isinstance(value, dict) and set(value) == {"project", "snapshot", "task_key", "decision_keys"} and
            valid(PROJECT, value["project"]) and valid(SNAPSHOT, value["snapshot"]) and valid(KEY, value["task_key"]),
            message)
    keys = value["decision_keys"]
    require(isinstance(keys, list) and len(keys) <= 2 and all(valid(KEY, key) for key in keys) and
            len(set(keys)) == len(keys), message)
    return value


def tool_body(raw, name):
    # Hermes can wrap the server's text in a JSON result. The Swift tool
    # prefixes compact JSON with one notice. Never log either representation.
    try:
        wrapper = json.loads(raw) if isinstance(raw, str) else raw
        require(isinstance(wrapper, dict) and not wrapper.get("error") and not wrapper.get("isError"))
        result = wrapper.get("result", wrapper)
        if isinstance(result, str):
            if name in READER and result.startswith("아래는 Infinity Notch"):
                result = result.partition("\n")[2]
            result = json.loads(result)
        require(isinstance(result, dict) and not result.get("error") and not result.get("isError"))
        return result
    except (ValueError, TypeError, Stop):
        raise Stop(name + " 응답을 확인할 수 없습니다. 프로젝트 권한과 최신 사용자 표식을 확인하세요.") from None


@contextmanager
def connected(servers):
    from tools.mcp.manager import register_mcp_servers
    from tools.mcp.runtime import shutdown_mcp_servers
    from tools.registry import registry
    import mcp  # noqa: F401  Fail early when the interpreter lacks the Hermes MCP extra.

    try:
        names = register_mcp_servers(servers)
        tools = {}
        for server, config in servers.items():
            for action in config["tools"]["include"]:
                suffix = "__" + server + "__" + action
                matches = [name for name in names if name.endswith(suffix)]
                require(len(matches) == 1, "Hermes MCP 등록에 실패했습니다. " + action)
                tools[action] = matches[0]

        def call(action, arguments):
            require(action in tools)
            return tool_body(registry.dispatch(tools[action], arguments), action)

        yield call
    finally:
        shutdown_mcp_servers(timeout=12)


def choose(call, project, task, decisions, snapshot=None):
    require(valid(PROJECT, project) and valid(KEY, task) and isinstance(decisions, list) and
            len(decisions) <= 2 and all(valid(KEY, key) for key in decisions) and
            len(set(decisions)) == len(decisions), "작업 키 하나와 서로 다른 결정 키 최대 두 개를 지정하세요.")
    brief = call("brain_brief", {})
    latest = brief.get("snapshot")
    require(brief.get("state") == "verified" and brief.get("project") == project and valid(SNAPSHOT, latest),
            "프로젝트와 검증된 스냅을 확인하세요.")
    require(snapshot is None or snapshot == latest, "스냅이 바뀌었습니다. 최신 선택부터 다시 확인하세요.")
    # This also handles explicit task keys outside the three-row short list.
    # The same two decisions have one identity across the Mac, CLI and Hermes.
    decisions = sorted(decisions)
    selection = {"project": project, "snapshot": latest, "task_key": task, "decision_keys": decisions}
    packet = call("brain_prepare_handoff", dict(selection, decision_keys=list(decisions)))
    require(packet.get("selection") == selection and packet.get("project") == project and
            packet.get("state") == "verified" and packet.get("mock") is False,
            "선택이 다르거나 개발용 예시입니다. 인계를 중단합니다.")
    rows = packet.get("decisions")
    require(isinstance(rows, list) and len(rows) == len(decisions))
    evidence = set()
    for i, row in enumerate([packet.get("task"), *rows]):
        topic, kind, state = (decisions[i - 1], "decision", "current") if i else (task, "todo", "open")
        require(isinstance(row, dict) and row.get("topic") == topic and row.get("kind") == kind and
                row.get("state") == state and not row.get("pendingReason") and row.get("mock") is False,
                "직접 남긴 열린 할 일과 현재 결정만 인계할 수 있습니다.")
        ids = row.get("src")
        require(isinstance(ids, list) and 1 <= len(ids) <= 2 and
                all(valid(r"[a-zA-Z0-9._-]{1,160}", value) for value in ids), "근거 ID를 확인하지 못했습니다.")
        evidence.update(ids)
    return selection, len(evidence)


def coordinate(call, project, task, decisions, *, dispatch=False, snapshot=None):
    selection, count = choose(call, project, task, decisions, snapshot)
    result = {"mode": "preview", "selection": selection, "evidence_count": count}
    if not dispatch:
        return result

    # Never repeat a launch, even if the RPC response was lost. The same
    # verified keys are independently checked by the Node and Swift bridge.
    try:
        launch = call("paseo_dispatch_codex", selection)
        if launch in ({"state": "not_started", "reason": "codex_unavailable"},
                      {"state": "not_started", "reason": "paseo_unavailable"}):
            return {"mode": "not_started", "reason": launch["reason"]}
        ref = launch.get("reference")
        require(valid(r"[a-f0-9]{64}", ref) and launch.get("session_title") == "Notch " + ref[:12] and
                isinstance(launch.get("duplicate"), bool) and isinstance(launch.get("selection_matches"), bool))
        require(launch.get("state") in ("reserved", "uncertain", "created", "read", "acknowledged"))
    except Exception:
        raise Stop("생성 여부를 확인할 수 없습니다. 다시 보내지 말고 Paseo의 세션을 확인하세요.") from None
    result.update(mode="dispatch", reference=ref, session_title="Notch " + ref[:12],
                  duplicate=launch["duplicate"], selection_matches=launch["selection_matches"])
    if not launch["selection_matches"]:
        result["state"] = "previous_selection"
        return result
    result["state"] = launch["state"]
    if result["state"] in ("reserved", "uncertain"):
        return result

    try:
        for attempt in range(2):
            data = call("paseo_codex_status", {"reference": ref, "wait_seconds": 20 if not attempt else 0,
                                               "include_agent_state": True})
            require(data.get("reference") == ref and data.get("session_title") == result["session_title"])
            require(data.get("state") in ("created", "read", "acknowledged") and
                    data.get("agent_state") in ("initializing", "running", "idle", "error", "closed",
                                                "approval_required", "unknown", "unavailable"))
            result.update(state=data["state"], agent_state=data["agent_state"])
            # An approval can arrive just after ACK. Refresh only this session once.
            if attempt or data["state"] != "acknowledged" or data["agent_state"] not in ("initializing", "running"):
                break
            time.sleep(0.8)
    except Exception:
        # Preserve the locator for a launch already accepted by Paseo. No second send.
        result["agent_state"] = "unavailable"
    return result


def profile(model, port, dispatch):
    """Build a short-lived profile from the repository's project-pinned bridge."""
    node = shutil.which("node")
    bridge = Path(__file__).resolve().with_name("paseo-handoff.mjs")
    require(node and valid(r"(?:codex/)?[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}", model) and 0 < port <= 65535,
            "Node, Codex 모델 ID와 로컬 Paseo 포트를 확인하세요.")
    env = {k: os.environ[k] for k in (*SAFE_ENV, "HOME", "USERPROFILE", "INOTCH_SUPPORT", "INOTCH_BRAIN")
           if k in os.environ}
    proc = subprocess.run([node, bridge, "setup", model, str(port)], stdin=subprocess.DEVNULL,
                          capture_output=True, timeout=40, env=env)
    require(proc.returncode == 0,
            "프로젝트 루트에서 SDK 설치와 브레인 읽기·자동 인계 권한을 확인하세요.")
    servers = json.loads(proc.stdout)["mcp_servers"]
    reader, launcher = servers["infinity_notch"], servers["infinity_paseo"]
    project = launcher["env"]["INOTCH_EXPECT_PROJECT"]
    scope = reader["env"]
    require(valid(PROJECT, project) and reader["args"] == ["mcp", "--expect-project", project] and
            set(scope) == {"INOTCH_SUPPORT", "INOTCH_BRAIN"} and
            Path(reader["command"]) == Path(scope["INOTCH_SUPPORT"]) / "bin/inotch" and
            launcher["env"] == dict(scope, INOTCH_EXPECT_PROJECT=project) and
            Path(launcher["command"]).samefile(node) and
            launcher["args"] == [str(bridge), "serve", model.removeprefix("codex/"), str(port)])
    # Use only the two read tools. A preview never registers the launcher.
    def limited(server, tools):
        require(set(tools).issubset(server["tools"]["include"]))
        return {k: server[k] for k in ("command", "args", "env")} | {
            "cwd": str(Path.cwd().resolve()), "tools": {"include": list(tools)}}
    config = {"infinity_notch": limited(reader, READER)}
    if dispatch:
        config["infinity_paseo"] = limited(launcher, LAUNCHER)
        if os.environ.get("INOTCH_PASEO_PASSWORD"):
            config["infinity_paseo"]["env"]["INOTCH_PASEO_PASSWORD"] = os.environ["INOTCH_PASEO_PASSWORD"]
    return project, config


def checked_site(site):
    """An explicit folder of Hermes packages. Never a search path taken from the environment."""
    require(site.is_absolute() and site.name == "site-packages" and site.is_dir() and
            (site / "mcp/__init__.py").is_file(), "Hermes 패키지 폴더(site-packages)를 확인하세요.")
    return site


def hermes_site(root):
    """Where this Hermes keeps its packages when the interpreter itself has none.

    A venv interpreter already imports them and needs nothing. Newer installs keep
    one shared interpreter and a separate environment folder that only the Hermes
    launcher knows, so ask that launcher's own bootstrap once, before isolation.
    """
    if importlib.util.find_spec("mcp") is not None:
        return None
    probe = ("import os, sys; sys.path.insert(0, sys.argv[1]); sys._hermes_pin_default_home = True; "
             "import hermes_bootstrap, mcp; "
             "print(os.path.dirname(os.path.dirname(os.path.abspath(mcp.__file__))))")
    # The launcher needs the real home to find its environment, but never the Paseo
    # password or any other secret of this shell.
    env = {key: os.environ[key] for key in (*SAFE_ENV, "HOME", "USERPROFILE") if key in os.environ}
    try:
        done = subprocess.run([sys.executable, "-I", "-B", "-c", probe, str(root)], stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, encoding="utf-8", timeout=60, cwd=root, env=env)
        found = Path(done.stdout.strip().splitlines()[-1]) if done.returncode == 0 else None
    except (OSError, IndexError, subprocess.SubprocessError):
        found = None
    require(found is not None, "Hermes 패키지 위치를 찾지 못했습니다. --site로 site-packages 폴더를 지정하세요.")
    return checked_site(found)


def button_link(project, config, root, model, port, site=None):
    """Record the explicitly selected local installation, never a command or a secret."""
    require(valid(PROJECT, project) and set(config) == {"infinity_notch"}, "읽기 전용 연결이 필요합니다.")
    reader = config["infinity_notch"]
    require(reader["args"] == ["mcp", "--expect-project", project])
    env = reader["env"]
    node = shutil.which("node")
    require(node and Path(node).is_absolute() and Path(sys.executable).is_absolute(),
            "Node와 Hermes Python의 절대 경로를 확인하세요.")
    scripts = Path(__file__).resolve().parent
    hashes = {}
    for item in BUTTON_SCRIPTS:
        path = scripts / item
        require(path.is_file() and path.resolve() == path and path.stat().st_size <= 1_048_576,
                "인계 스크립트의 경로를 확인하세요.")
        hashes[item] = hashlib.sha256(path.read_bytes()).hexdigest()
    # Keep the Python venv entrypoint intact. Resolving that symlink would
    # launch the system interpreter, which cannot import the Hermes packages.
    link = {"version": 1, "project": project, "root": str(Path.cwd().resolve()),
            "support": env["INOTCH_SUPPORT"], "brain": env["INOTCH_BRAIN"],
            "python": sys.executable, "node": str(Path(node).resolve()), "hermesRoot": str(root),
            "scripts": str(scripts), "hashes": hashes, "model": model.removeprefix("codex/"), "port": port}
    if site is not None:
        link["site"] = str(site)
    return link


def save_button_link(link):
    """Only the app's private support directory may contain a project binding."""
    support = Path(link["support"])
    require(support.is_absolute() and support.is_dir() and not support.is_symlink() and
            valid(PROJECT, link["project"]), "앱의 Support 경로를 확인하세요.")
    folder = support / "hermes-buttons-v1"
    folder.mkdir(mode=0o700, exist_ok=True)
    info = folder.lstat()
    require(stat.S_ISDIR(info.st_mode) and not folder.is_symlink() and
            (os.name == "nt" or (info.st_uid == os.getuid() and not info.st_mode & 0o077)),
            "버튼 설정 폴더의 소유자와 권한을 확인하세요.")
    target = folder / (link["project"] + ".json")
    require(not target.is_symlink() and (not target.exists() or target.is_file()),
            "버튼 설정 파일을 확인하세요.")
    data = json.dumps(link, ensure_ascii=False, sort_keys=True).encode()
    require(len(data) <= 32768, "버튼 설정이 너무 큽니다.")
    tmp = None
    try:
        with tempfile.NamedTemporaryFile(dir=folder, prefix=".pair-", delete=False) as out:
            tmp = Path(out.name)
            out.write(data)
        os.replace(tmp, target)
    finally:
        if tmp is not None:
            tmp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("hermes_root", type=Path, help="trusted Hermes Agent source directory")
    parser.add_argument("--model", required=True, help="exact local Paseo Codex model ID")
    parser.add_argument("--port", type=int, default=6767)
    parser.add_argument("--site", type=Path,
                        help="Hermes site-packages folder, when this Python cannot import them by itself")
    choice = parser.add_mutually_exclusive_group(required=True)
    choice.add_argument("--task")
    choice.add_argument("--from-notch", action="store_true", help="read the copied Hermes request from stdin")
    choice.add_argument("--connect-app", action="store_true",
                        help="pair this project's Mac button with this installation without launching Codex")
    parser.add_argument("--decision", action="append", default=[])
    parser.add_argument("--snapshot", help="stop if the latest verified snapshot has changed")
    parser.add_argument("--dispatch", action="store_true", help="allow one new Codex session, may consume tokens")
    args = parser.parse_args()
    if not sys.flags.isolated:
        parser.error("use the Hermes Python with -I")
    if args.connect_app and (args.dispatch or args.decision or args.snapshot is not None):
        parser.error("--connect-app cannot dispatch or select work")
    pasted = None
    if args.from_notch:
        require(not sys.stdin.isatty() and not args.decision and args.snapshot is None,
                "복사한 요청은 pbpaste로 전달하세요. 결정 키와 스냅을 따로 입력하지 마세요.")
        pasted = notch_selection(sys.stdin.buffer)
        args.task, args.decision, args.snapshot = pasted["task_key"], pasted["decision_keys"], pasted["snapshot"]
    root = args.hermes_root.resolve()
    require((root / "tools/mcp/manager.py").is_file(), "설치된 Hermes 소스 위치를 확인하세요.")
    project, config = profile(args.model, args.port, args.dispatch)
    require(pasted is None or pasted["project"] == project, "복사한 요청과 현재 프로젝트가 다릅니다.")
    site = checked_site(args.site) if args.site is not None else hermes_site(root)
    link = button_link(project, config, root, args.model, args.port, site) if args.connect_app else None
    # A separate home prevents Hermes from reading/writing normal profiles
    # or persisting tool content. Each MCP process receives only its own config.
    with tempfile.TemporaryDirectory(prefix="notch-coordinator-") as folder:
        home = Path(folder).resolve()
        (home / ".hermes").mkdir(mode=0o700)
        sys.path.insert(0, str(root))
        if site is not None:
            sys.path.insert(1, str(site))
        env = {key: os.environ[key] for key in SAFE_ENV if key in os.environ}
        os.environ.clear()
        os.environ.update(env)
        for key in ("HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
            os.environ[key] = str(home)
        os.environ["HERMES_HOME"] = str(home / ".hermes")
        with connected(config) as call:
            if link is None:
                result = coordinate(call, project, args.task, args.decision, dispatch=args.dispatch, snapshot=args.snapshot)
    if link is not None:
        save_button_link(link)
        print("Hermes 버튼 연결 완료 · " + project + " · " + link["model"] + " · 모델 세션을 열지 않았습니다.")
        return 0
    print(json.dumps(result, ensure_ascii=False, indent=2))
    if result["mode"] == "not_started":
        print("생성을 요청하지 않았습니다. Paseo 연결과 선택한 Codex 모델을 확인하세요.", file=sys.stderr)
        return 4
    if result["mode"] == "preview":
        print("미리보기만 확인했습니다. 새 세션을 열지 않았습니다.", file=sys.stderr)
        return 0
    print("인수와 작업 완료는 별개입니다. Paseo에서 해당 세션과 결과를 확인하세요.", file=sys.stderr)
    if result.get("agent_state") == "approval_required":
        print("사용자 승인 대기 중입니다. 해당 요청을 직접 확인하세요.", file=sys.stderr)
    if result["state"] != "acknowledged":
        print("이번 선택의 인수는 확인되지 않았습니다. 새로 전송하지 마세요.", file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Stop as error:
        print(error, file=sys.stderr)
    except Exception:
        print("Hermes MCP 연결과 설치 경로를 확인하세요. 실행을 요청했다면 Paseo에서 기존 세션부터 확인하세요.",
              file=sys.stderr)
    sys.exit(1)
