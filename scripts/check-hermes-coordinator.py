"""No network, user profiles, Codex or Hermes dependencies. Synthetic responses only."""
from contextlib import redirect_stderr
import hashlib
from io import BytesIO, StringIO
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import hermes_handoff as run  # noqa: E402


PROJECT, SNAP, REF = "p_12345678", "s_0123456789abcdef", "1" * 64
TITLE = "Notch " + REF[:12]
TASK = {"topic": "meter", "state": "open", "kind": "todo", "mock": False,
        "src": ["d_user"], "title": "PRIVATE-TASK"}
DECISION = {"topic": "storage", "state": "current", "kind": "decision", "mock": False,
            "src": ["d_user", "d_other"], "reason": "PRIVATE-DECISION"}


class CoordinatorTests(unittest.TestCase):
    def setUp(self):
        self.calls = []
        self.selection = {"project": PROJECT, "snapshot": SNAP, "task_key": "meter", "decision_keys": ["storage"]}
        self.brief = {"project": PROJECT, "snapshot": SNAP, "state": "verified", "omitted": 7}
        self.packet = {"project": PROJECT, "state": "verified", "mock": False, "selection": self.selection,
                       "task": TASK.copy(), "decisions": [DECISION.copy()]}
        self.launch = {"state": "created", "reference": REF, "session_title": TITLE,
                       "duplicate": False, "selection_matches": True}
        self.live = {"state": "acknowledged", "agent_state": "approval_required",
                     "session_title": TITLE, "reference": REF, "extra": "PRIVATE-COMMAND"}

    def invoke(self, name, args):
        self.calls.append(name)
        if name == "brain_brief":
            self.assertEqual(args, {})
            return self.brief
        if name == "brain_prepare_handoff":
            return self.packet
        if name == "paseo_dispatch_codex":
            self.assertEqual(args, self.selection)
            return self.launch
        self.assertEqual(name, "paseo_codex_status")
        self.assertEqual(args["reference"], REF)
        self.assertTrue(args["include_agent_state"])
        return self.live

    def dispatch(self, **kwargs):
        return run.coordinate(self.invoke, PROJECT, "meter", ["storage"], dispatch=True, **kwargs)

    def test_preflight_failure_is_distinct_from_ambiguous_creation(self):
        for code in ("paseo_unavailable", "codex_unavailable"):
            self.launch = {"state": "not_started", "reason": code}
            self.assertEqual(self.dispatch(), {"mode": "not_started", "reason": code})
            self.assertNotIn("paseo_codex_status", self.calls)
        self.launch["reference"] = REF
        with self.assertRaises(run.Stop):
            self.dispatch()

    def test_preview_reads_two_tools_and_never_registers_launcher(self):
        result = run.coordinate(self.invoke, PROJECT, "meter", ["storage"])
        self.assertEqual(self.calls, list(run.READER))
        self.assertEqual(result, {"mode": "preview", "selection": self.selection, "evidence_count": 2})
        self.assertNotIn("PRIVATE", json.dumps(result))

    def test_reversed_keys_are_canonical_before_prepare_and_dispatch(self):
        self.selection["decision_keys"] = ["storage", "ui"]
        self.packet["decisions"].append(dict(DECISION, topic="ui", src=["d_ui"]))

        def invoke(name, args):
            if name in ("brain_prepare_handoff", "paseo_dispatch_codex"):
                self.assertEqual(args, self.selection)
            return self.invoke(name, args)

        original = ["ui", "storage"]
        result = run.coordinate(invoke, PROJECT, "meter", original, dispatch=True, snapshot=SNAP)
        self.assertEqual(result["selection"]["decision_keys"], ["storage", "ui"])
        self.assertEqual(original, ["ui", "storage"])
        self.assertEqual(self.calls.count("paseo_dispatch_codex"), 1)

    def test_pairing_is_exclusive_and_cannot_launch_or_select_a_task(self):
        base = ["hermes_handoff.py", "/MOCK", "--model", "example", "--connect-app"]
        for extra in (["--dispatch"], ["--from-notch"], ["--task", "meter"], ["--decision", "store"],
                      ["--snapshot", SNAP]):
            with self.subTest(extra=extra), redirect_stderr(StringIO()), \
                    patch.object(run.sys, "argv", base + extra), \
                    patch.object(run.sys, "flags", type("Flags", (), {"isolated": True})), \
                    patch.object(run, "profile") as profile, patch.object(run, "connected") as connected:
                with self.assertRaises(SystemExit) as stop:
                    run.main()
                self.assertEqual(stop.exception.code, 2)
                profile.assert_not_called()
                connected.assert_not_called()

    def test_pairing_binds_only_installation_and_script_fingerprints(self):
        with tempfile.TemporaryDirectory() as tmp:
            support = Path(tmp).resolve()
            reader = {"args": ["mcp", "--expect-project", PROJECT],
                      "env": {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(support / "Brain")}}
            config = {"infinity_notch": reader}
            venv = str(support / "venv with space" / "bin" / "python")
            with patch.dict(run.os.environ, {"INOTCH_PASEO_PASSWORD": "PRIVATE"}), \
                    patch.object(run.shutil, "which", return_value=sys.executable), \
                    patch.object(run.sys, "executable", venv):
                link = run.button_link(PROJECT, config, support, "codex/example", 6767)
                with self.assertRaises(run.Stop):
                    run.button_link(PROJECT, dict(config, infinity_paseo={}), support, "codex/example", 6767)
            self.assertEqual(link["python"], venv)
            self.assertEqual(link["model"], "example")
            self.assertEqual(link["root"], str(Path.cwd().resolve()))
            self.assertEqual(set(link["hashes"]), {"hermes_handoff.py", "paseo-handoff.mjs",
                                                  "handoff/dispatch.mjs", "handoff/receiver.mjs"})
            for name, digest in link["hashes"].items():
                self.assertEqual(digest, hashlib.sha256((Path(link["scripts"]) / name).read_bytes()).hexdigest())
            run.save_button_link(link)
            folder = support / "hermes-buttons-v1"
            saved = folder / (PROJECT + ".json")
            self.assertEqual(json.loads(saved.read_bytes()), link)
            self.assertNotIn(b"PRIVATE", saved.read_bytes())
            if run.os.name != "nt":
                self.assertEqual(folder.stat().st_mode & 0o777, 0o700)
                self.assertEqual(saved.stat().st_mode & 0o777, 0o600)
            run.save_button_link(dict(link, port=6768))
            self.assertEqual(json.loads(saved.read_bytes())["port"], 6768)
            self.assertEqual(list(folder.iterdir()), [saved])
            self.assertFalse((support / "paseo-handoffs-v1").exists())

    def test_site_is_an_explicit_checked_folder_and_recorded_only_when_needed(self):
        with tempfile.TemporaryDirectory() as tmp:
            support = Path(tmp).resolve()
            reader = {"args": ["mcp", "--expect-project", PROJECT],
                      "env": {"INOTCH_SUPPORT": str(support), "INOTCH_BRAIN": str(support / "Brain")}}
            site = support / "env with space" / "site-packages"
            for bad in (Path("relative/site-packages"), support, site):
                with self.assertRaises(run.Stop):
                    run.checked_site(bad)
            (site / "mcp").mkdir(parents=True)
            with self.assertRaises(run.Stop):
                run.checked_site(site)
            (site / "mcp/__init__.py").write_bytes(b"")
            self.assertEqual(run.checked_site(site), site)
            with patch.object(run.shutil, "which", return_value=sys.executable):
                plain = run.button_link(PROJECT, {"infinity_notch": reader}, support, "example", 6767)
                linked = run.button_link(PROJECT, {"infinity_notch": reader}, support, "example", 6767, site)
            self.assertNotIn("site", plain)
            self.assertEqual(linked, dict(plain, site=str(site)))
            # An interpreter that already imports the packages needs no probe.
            with patch.object(run.importlib.util, "find_spec", return_value=object()), \
                    patch.object(run.subprocess, "run") as probe:
                self.assertIsNone(run.hermes_site(support))
                probe.assert_not_called()
            # Otherwise the launcher's answer must itself pass the folder check.
            answer = type("Done", (), {"returncode": 0, "stdout": "noise\n" + str(site) + "\n"})()
            with patch.object(run.importlib.util, "find_spec", return_value=None), \
                    patch.dict(run.os.environ, {"INOTCH_PASEO_PASSWORD": "PRIVATE"}):
                with patch.object(run.subprocess, "run", return_value=answer) as probe:
                    self.assertEqual(run.hermes_site(support), site)
                    self.assertEqual(probe.call_args.args[0][:3], [sys.executable, "-I", "-B"])
                    self.assertNotIn("INOTCH_PASEO_PASSWORD", probe.call_args.kwargs["env"])
                for reply in (type("Done", (), {"returncode": 1, "stdout": str(site)})(),
                              type("Done", (), {"returncode": 0, "stdout": ""})(),
                              type("Done", (), {"returncode": 0, "stdout": str(support)})()):
                    with patch.object(run.subprocess, "run", return_value=reply), self.assertRaises(run.Stop):
                        run.hermes_site(support)

    def test_failed_pairing_preserves_previous_link_and_cleans_temporary_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            support = Path(tmp).resolve()
            link = {"support": str(support), "project": PROJECT, "version": 1}
            run.save_button_link(link)
            folder = support / "hermes-buttons-v1"
            saved = folder / (PROJECT + ".json")
            with patch.object(run.os, "replace", side_effect=OSError("MOCK")), self.assertRaises(OSError):
                run.save_button_link(dict(link, version=2))
            for change in ({"project": "../outside"}, {"model": "x" * 32768}, {"support": "relative"}):
                with self.assertRaises(run.Stop):
                    run.save_button_link(dict(link, **change))
            self.assertEqual(json.loads(saved.read_bytes()), link)
            self.assertEqual(list(folder.iterdir()), [saved])

    def test_notch_request_supplies_only_the_selection(self):
        header = "총괄 Hermes에게 이 작업 한 건의 자동 인계를 요청합니다. brain_prepare_handoff에 다음 인자를 그대로 넣어 검증하세요."
        text = header + "\r\n" + json.dumps(self.selection) + "\r\nPRIVATE-COMMAND"
        choice = run.notch_selection(BytesIO(text.encode()))
        self.assertEqual(choice, self.selection)
        result = run.coordinate(self.invoke, choice["project"], choice["task_key"], choice["decision_keys"],
                                snapshot=choice["snapshot"])
        self.assertNotIn("PRIVATE", json.dumps(result))
        self.assertEqual(result["mode"], "preview")

    def test_malformed_clipboard_data_is_rejected(self):
        header = "총괄 Hermes에게 이 작업 한 건의 자동 인계를 요청합니다. brain_prepare_handoff\n"
        prefix = header.encode()
        good = json.dumps(self.selection).encode()
        for raw in [good, b"PRIVATE-COMMAND", prefix + b"\xff", prefix + good + b"x" * 8192,
                    prefix + b'{"project":"p_00000000",' + good[1:],
                    prefix + json.dumps(dict(self.selection, command="PRIVATE-COMMAND")).encode(),
                    prefix + json.dumps(dict(self.selection, task_key="$(exit)")).encode(),
                    prefix + json.dumps(dict(self.selection, decision_keys=["x", "x"])).encode(),
                    prefix + json.dumps(dict(self.selection, snapshot=None)).encode()]:
            with self.assertRaises(run.Stop) as error:
                run.notch_selection(BytesIO(raw))
            self.assertNotIn("PRIVATE", str(error.exception))
        self.assertFalse(self.calls)

    def test_different_pasted_project_never_registers_mcp_servers(self):
        line = "총괄 Hermes에게 이 작업 한 건의 자동 인계를 요청합니다. brain_prepare_handoff\n"
        stream = BytesIO((line + json.dumps(self.selection)).encode())
        with patch.object(run.sys, "argv", ["hermes_handoff.py", "/MOCK", "--model", "test", "--from-notch", "--dispatch"]), \
                patch.object(run.sys, "flags", type("Flags", (), {"isolated": True})), \
                patch.object(run.sys, "stdin") as stdin, patch.object(run.Path, "is_file", return_value=True), \
                patch.object(run, "profile", return_value=("p_00000000", {})), patch.object(run, "connected") as open_mcp:
            stdin.isatty.return_value = False
            stdin.buffer = stream
            with self.assertRaisesRegex(run.Stop, "프로젝트가 다릅니다"):
                run.main()
            open_mcp.assert_not_called()

    def test_authorized_once_and_separate_approval(self):
        result = self.dispatch(snapshot=SNAP)
        self.assertEqual(self.calls, list(run.READER + run.LAUNCHER))
        self.assertEqual(result["state"], "acknowledged")
        self.assertEqual(result["agent_state"], "approval_required")
        self.assertNotIn("PRIVATE", json.dumps(result))

    def test_stale_pinned_or_wrong_project_stops_at_brief(self):
        with self.assertRaises(run.Stop):
            self.dispatch(snapshot="s_" + "0" * 16)
        self.brief["project"] = "p_00000000"
        with self.assertRaises(run.Stop):
            self.dispatch()
        self.assertEqual(self.calls, ["brain_brief", "brain_brief"])

    def test_invalid_keys_stop_before_read(self):
        for task, keys in (("bad\n", []), ("meter", ["x"] * 2), ("meter", list("abc")), ("../key", [])):
            with self.assertRaises(run.Stop):
                run.coordinate(self.invoke, PROJECT, task, keys, dispatch=True)
        self.assertFalse(self.calls)

    def test_bad_user_or_decision_or_unverified_selection_never_dispatches(self):
        for field, change in (("packet", {"selection": dict(self.selection, task_key="other")}),
                              ("packet", {"mock": True}), ("packet", {"state": "unverified"}),
                              ("task", {"pendingReason": "agent_claim"}), ("task", {"state": "done"}),
                              ("task", {"src": []}), ("task", {"mock": True}),
                              ("decision", {"state": "superseded"}), ("decision", {"src": ["../x"]}),
                              ("decision", {"topic": "other"}), ("decision", {"mock": True})):
            target = {"task": self.packet["task"], "decision": self.packet["decisions"][0],
                      "packet": self.packet}[field]
            with self.subTest(change=change), patch.dict(target, change), self.assertRaises(run.Stop):
                self.dispatch()
        self.assertNotIn("paseo_dispatch_codex", self.calls)

    def test_mismatch_or_uncertain_result_never_retried(self):
        for phase in ("reserved", "uncertain", "previous_selection"):
            self.calls.clear()
            changed = phase == "previous_selection"
            self.launch.update(state="acknowledged" if changed else phase, duplicate=changed, selection_matches=not changed)
            self.assertEqual(self.dispatch()["state"], phase)
            self.assertEqual(self.calls, [*run.READER, "paseo_dispatch_codex"])

    def test_recheck_after_ack_is_bounded_to_one_read(self):
        self.live.update(agent_state="running")
        with patch.object(run.time, "sleep") as wait:
            result = self.dispatch()
        wait.assert_called_once()
        self.assertEqual(self.calls.count("paseo_codex_status"), 2)
        self.assertEqual(self.calls.count("paseo_dispatch_codex"), 1)
        self.assertEqual(result["agent_state"], "running")

    def test_no_retry_on_missing_receipt_or_other_session(self):
        self.live.update(reference="0" * 64)
        result = self.dispatch()
        self.assertEqual(result["state"], "created")
        self.assertEqual(result["session_title"], TITLE)
        self.assertEqual(result["agent_state"], "unavailable")
        self.calls.clear()
        self.launch.update(session_title="PRIVATE")
        with self.assertRaises(run.Stop) as error:
            self.dispatch()
        self.assertNotIn("PRIVATE", str(error.exception))
        self.assertEqual(self.calls.count("paseo_dispatch_codex"), 1)

    def test_hermes_wrappers_and_failures_are_redacted(self):
        text = "아래는 Infinity Notch가 저장한 이전 세션 기록입니다.\n" + json.dumps(self.brief)
        self.assertEqual(run.tool_body(json.dumps({"result": text}), "brain_brief"), self.brief)
        for raw in ({"error": "PRIVATE"}, {"result": "PRIVATE"}, {"isError": True, "message": "PRIVATE"}):
            with self.assertRaises(run.Stop) as error:
                run.tool_body(raw, "brain_brief")
            self.assertNotIn("PRIVATE", str(error.exception))

    def test_profile_separates_secret_and_preview_has_no_dispatch_capability(self):
        model, node = "mock-model", sys.executable
        bridge = str(Path(run.__file__).resolve().with_name("paseo-handoff.mjs"))
        scope = {"INOTCH_SUPPORT": "/MOCK/Support", "INOTCH_BRAIN": "/MOCK/Brain"}
        reader = {"command": "/MOCK/Support/bin/inotch", "args": ["mcp", "--expect-project", PROJECT],
                  "tools": {"include": [*run.READER, "brain_source"]}, "env": scope}
        launcher = {"command": node, "args": [bridge, "serve", model, "6767"], "tools": {"include": list(run.LAUNCHER)},
                    "env": dict(scope, INOTCH_EXPECT_PROJECT=PROJECT)}
        data = json.dumps({"mcp_servers": {"infinity_notch": reader, "infinity_paseo": launcher}}).encode()
        with patch.dict(run.os.environ, {"INOTCH_PASEO_PASSWORD": "PRIVATE"}), \
                patch.object(run.shutil, "which", return_value=node), \
                patch.object(run.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, data)) as invoked:
            _, preview = run.profile(model, 6767, False)
            _, full = run.profile("codex/" + model, 6767, True)
            self.assertEqual(set(preview), {"infinity_notch"})
            self.assertEqual(preview["infinity_notch"]["tools"]["include"], list(run.READER))
            self.assertEqual(preview["infinity_notch"], full["infinity_notch"])
            self.assertNotIn("PRIVATE", json.dumps(preview))
            self.assertEqual(full["infinity_paseo"]["env"]["INOTCH_PASEO_PASSWORD"], "PRIVATE")
            for call in invoked.call_args_list:
                self.assertNotIn("INOTCH_PASEO_PASSWORD", call.kwargs["env"])
                self.assertNotIn("PRIVATE", str(call.args))


if __name__ == "__main__":
    unittest.main()
