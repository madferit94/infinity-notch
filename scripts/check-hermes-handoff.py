"""Opt-in integration test. Run with the Hermes Python interpreter in isolated mode (-I).
Isolated profile, temporary daemon and local model responses. See HERMES-PASEO.md for dependencies.
"""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


@contextmanager
def isolated_folder():
    base = Path(tempfile.gettempdir()).resolve()
    top = Path(tempfile.mkdtemp(prefix="notch-handoff-", dir=base)).resolve()
    try:
        yield top
    finally:
        if top.parent != base or not top.name.startswith("notch-handoff-") or top.resolve() != top:
            raise RuntimeError("Test folder changed")
        # The hashed receipt can exceed the legacy Windows 260-character limit.
        path = str(top)
        if os.name == "nt" and not path.startswith("\\\\"):
            path = "\\\\?\\" + path
        for attempt in range(6):
            try:
                shutil.rmtree(path)
                break
            except OSError as error:
                if attempt == 5 or getattr(error, "winerror", None) not in (5, 32, 145):
                    raise
                time.sleep(0.2)


def exercise(source, site, sdk):
    root = Path.cwd().resolve()
    home = root.parent / "EmptyHome"
    assert root.parent.parent == Path(tempfile.gettempdir()).resolve()
    assert root.parent.name.startswith("notch-handoff-") and root.name == "MOCK's Project"
    assert Path(os.environ["HERMES_HOME"]).resolve() == home / ".hermes"
    sys.path.insert(0, str(source))
    if site:
        sys.path.insert(1, str(site))
        if os.name == "nt":
            # A --target install does not process the wheel's pywin32.pth.
            sys.path.extend([str(site / "win32"), str(site / "win32/lib")])
            import pywin32_bootstrap  # noqa: F401

    # Use the actual Hermes registry and tool handlers, without an LLM choosing the calls.
    from tools.mcp.manager import register_mcp_servers
    from tools.mcp.runtime import shutdown_mcp_servers
    from tools.registry import registry
    import mcp  # noqa: F401  Fail early if the interpreter lacks the Hermes MCP extra.

    script = Path(__file__).resolve().parent / "handoff" / "loopback.mjs"
    node = shutil.which("node")
    assert node
    profile = json.loads(subprocess.check_output([node, script, "settings", sdk], text=True, encoding="utf-8"))
    config = profile["server"]
    assert Path(config["command"]).samefile(node) and script.samefile(config["args"][0])
    assert config["tools"]["include"] == ["paseo_dispatch_codex", "paseo_codex_status"]
    try:
        names = register_mcp_servers({"infinity_paseo": config})
        tools = {}
        for action in config["tools"]["include"]:
            matches = [n for n in names if n.endswith("__" + action)]
            assert len(matches) == 1, "Hermes did not register " + action
            tools[action] = matches[0]
        print("Hermes MCP registered both coordinator tools", flush=True)

        def call(name, args):
            value = registry.dispatch(tools[name], args)
            if isinstance(value, str):
                value = json.loads(value)
            assert isinstance(value, dict) and "error" not in value, "Hermes tool call failed"
            result = value.get("result", value)
            return json.loads(result) if isinstance(result, str) else result

        launch = call("paseo_dispatch_codex", profile["selection"])
        assert not launch["duplicate"] and launch["selection_matches"]
        assert launch["state"] in {"created", "read", "acknowledged"}, launch["state"]
        print("Paseo created a new Codex session", flush=True)
        ref = {"reference": launch["reference"], "wait_seconds": 25, "include_agent_state": True}
        status = call("paseo_codex_status", ref)
        state = status["state"]
        if state != "acknowledged":
            steps = (root.parent / "Support" / "steps").read_text(encoding="utf-8")
            raise AssertionError("No receipt, last state " + state + "\n" + steps)
        again = call("paseo_dispatch_codex", profile["selection"])
        assert again["duplicate"] and again["reference"] == launch["reference"]
        print("Codex verified evidence and acknowledged. Repeat launch deduplicated.", flush=True)
        support = root.parent / "Support"
        expect_approval = (support / "approval").is_file()
        if (support / "work").is_file():
            # The approval can arrive just after ACK. Inspect this worker only,
            # never grant a request or change the approval policy for a test.
            for _ in range(12):
                if status["agent_state"] == "approval_required":
                    if not expect_approval:
                        raise AssertionError("File task needs Paseo approval. No grant sent. "
                                             "Use --expect-approval to test that boundary.")
                    break
                if (root / "HANDOFF-OK.md").exists():
                    break
                time.sleep(0.5)
                status = call("paseo_codex_status", ref)
        if expect_approval:
            assert status["agent_state"] == "approval_required", status["agent_state"]
            assert status["state"] == "acknowledged"
            print("Hermes detected the pending approval. No grant sent.", flush=True)
        (support / "finished").touch(exist_ok=False)
        for _ in range(150):
            if (support / "passed").is_file():
                break
            time.sleep(0.1)
        else:
            steps = (support / "steps").read_text(encoding="utf-8")
            raise AssertionError("Daemon did not finish\n" + steps)
    finally:
        shutdown_mcp_servers(timeout=12)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="trusted Hermes source checkout")
    parser.add_argument("--site", type=Path, help="optional isolated Hermes Python dependencies")
    parser.add_argument("--sdk", type=Path, default=Path("build/paseo-loopback"))
    parser.add_argument("--late", action="store_true", help="delay MCP startup until the first Codex request")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--work", action="store_true", help="require one OK file in the empty fixture after ACK")
    action.add_argument("--expect-approval", action="store_true", help="require approval pending and no file after ACK")
    parser.add_argument("--child", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if not sys.flags.isolated or not __debug__:
        parser.error("use python -I without -O")
    if args.child:
        return exercise(args.source, args.site, args.sdk)
    paths = [args.source.resolve(), "--sdk", args.sdk.resolve()]
    if args.site:
        paths += ["--site", args.site.resolve()]
    if not (args.source / "tools/mcp/manager.py").is_file() or not shutil.which("node") or not shutil.which("codex"):
        parser.error("Hermes source, Node and Codex CLI required")
    with isolated_folder() as top:
        root, home = top / "MOCK's Project", top / "EmptyHome"
        for directory in (root, home, top / "Support", top / "Brain", home / ".hermes"):
            directory.mkdir(mode=0o700)
        if args.late:
            (top / "Support" / "late").touch(exist_ok=False)
        if args.work or args.expect_approval:
            (top / "Support" / "work").touch(exist_ok=False)
        if args.expect_approval:
            (top / "Support" / "approval").touch(exist_ok=False)
        env = {k: os.environ[k] for k in ("PATH", "SystemRoot", "WINDIR", "COMSPEC", "TEMP", "TMP", "TMPDIR", "PATHEXT")
               if k in os.environ}
        env.update({k: str(home) for k in ("HOME", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "XDG_CONFIG_HOME",
                                           "XDG_DATA_HOME", "XDG_CACHE_HOME")})
        env["HERMES_HOME"] = str(home / ".hermes")
        command = [sys.executable, "-I", "-B", "-X", "utf8", Path(__file__).resolve(), *paths, "--child"]
        subprocess.run(command, check=True, cwd=root, env=env, timeout=120)
        # The daemon also verifies the ordered local responses and exactly one visible agent.
        assert (top / "Support" / "passed").is_file(), "Local Paseo verification or shutdown failed"
        if args.work:
            out = root / "HANDOFF-OK.md"
            assert list(root.iterdir()) == [out] and not out.is_symlink()
            assert out.read_text(encoding="utf-8") == "OK\n"
            print("Codex created only HANDOFF-OK.md after ACK. Verified one OK line.")
        elif args.expect_approval:
            assert not list(root.iterdir()), "The workspace must stay empty before approval"
            print("Verified the workspace is still empty at approval.")
    print("PASS · isolated Hermes → authenticated local Paseo → Codex CLI → evidence receipt")


if __name__ == "__main__":
    main()
