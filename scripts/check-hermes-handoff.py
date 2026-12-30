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
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import hermes_handoff as coordinator
    sys.path[0] = str(source)
    if site:
        sys.path.insert(1, str(site))
        if os.name == "nt":
            # A --target install does not process the wheel's pywin32.pth.
            sys.path.extend([str(site / "win32"), str(site / "win32/lib")])
            import pywin32_bootstrap  # noqa: F401

    # Use the production coordinator with two isolated stdio MCP servers.
    script = Path(__file__).resolve().parent / "handoff" / "loopback.mjs"
    node = shutil.which("node")
    assert node
    profile = json.loads(subprocess.check_output([node, script, "settings", sdk], text=True, encoding="utf-8"))
    config = profile["server"]
    assert Path(config["command"]).samefile(node) and script.samefile(config["args"][0])
    assert config["tools"]["include"] == ["paseo_dispatch_codex", "paseo_codex_status"]
    reader = profile["reader"]
    assert Path(reader["command"]).samefile(node) and script.samefile(reader["args"][0])
    assert reader["tools"]["include"] == list(coordinator.READER)
    with coordinator.connected({"infinity_notch": reader, "infinity_paseo": config}) as call:
        print("Hermes MCP registered two reader and two coordinator tools", flush=True)
        preview = coordinator.coordinate(call, profile["project"], "meter", ["store"])
        assert preview["mode"] == "preview" and preview["evidence_count"] == 2
        assert "PRIVATE" not in json.dumps(preview)
        assert not (root.parent / "Support" / "paseo-handoffs-v1").exists()
        print("Hermes read the brief and verified the selection before launch", flush=True)
        status = coordinator.coordinate(call, profile["project"], "meter", ["store"], dispatch=True,
                                        snapshot=preview["selection"]["snapshot"])
        assert not status["duplicate"] and status["selection_matches"]
        assert "PRIVATE" not in json.dumps(status)
        print("Paseo created a new Codex session", flush=True)
        ref = {"reference": status["reference"], "wait_seconds": 0, "include_agent_state": True}
        state = status["state"]
        support = root.parent / "Support"
        if (support / "slow-ack").is_file():
            assert state in ("read", "created"), "Expected an initial receipt before ACK"
            later = call("paseo_codex_status", {"reference": ref["reference"], "wait_seconds": 25})
            assert later["reference"] == ref["reference"] and later["session_title"] == status["session_title"]
            state = later["state"]
            assert state == "acknowledged"
            print("Late ACK recovered on the same local receipt without another dispatch.", flush=True)
        if state != "acknowledged":
            steps = (root.parent / "Support" / "steps").read_text(encoding="utf-8")
            raise AssertionError("No receipt, last state " + state + "\n" + steps)
        again = call("paseo_dispatch_codex", preview["selection"])
        assert again["duplicate"] and again["reference"] == status["reference"]
        print("Codex verified evidence and acknowledged. Repeat launch deduplicated.", flush=True)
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="trusted Hermes source checkout")
    parser.add_argument("--site", type=Path, help="optional isolated Hermes Python dependencies")
    parser.add_argument("--sdk", type=Path, default=Path("build/paseo-loopback"))
    parser.add_argument("--late", action="store_true", help="delay MCP startup until the first Codex request")
    parser.add_argument("--slow-ack", action="store_true", help="delay ACK beyond the initial 20-second status wait")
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
        if args.slow_ack:
            (top / "Support" / "slow-ack").touch(exist_ok=False)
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
        subprocess.run(command, check=True, cwd=root, env=env, timeout=165 if args.slow_ack else 120)
        # The daemon also verifies the ordered local responses and exactly one visible agent.
        assert (top / "Support" / "passed").is_file(), "Local Paseo verification or shutdown failed"
        assert (top / "Support" / "meter-authenticated").is_file()
        print("Authenticated meter refresh and watch succeeded for the same single worker.")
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
