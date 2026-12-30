"""Portable checks of the lab launcher using fake app files and process calls."""
import json
import os
from pathlib import Path
import plistlib
import runpy
import shlex
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch


lab = runpy.run_path(str(Path(__file__).with_name("context-lab.py")))


class LabTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="MOCK lab's space-")
        self.addCleanup(temp.cleanup)
        self.repo = Path(temp.name).resolve()
        app = self.repo / "build/InfinityNotch.app/Contents"
        (app / "MacOS").mkdir(parents=True)
        for binary in ["InfinityNotch", "inotch"]:
            (app / "MacOS" / binary).touch()
        self.info = app / "Info.plist"
        self.info.write_bytes(plistlib.dumps({"INotchDevelopmentBundle": True, "CFBundleExecutable": "InfinityNotch"}))
        self.commands = []
        self.wrong_helper = False

    def run_mock(self, args, **kwargs):
        self.commands.append(args)
        self.assertTrue(kwargs["check"])
        self.assertNotIn("REAL", str(kwargs["env"]))
        self.assertNotIn("REAL", str(args))
        if args[1:] == ["meter", "setup"]:
            support = kwargs["env"]["INOTCH_SUPPORT"]
            helper = "/another/helper" if self.wrong_helper else str(Path(support) / "bin/inotch")
            command = shlex.join(["/usr/bin/env", "INOTCH_SUPPORT=" + support, helper, "meter", "claude"])
            return SimpleNamespace(stdout=json.dumps({"statusLine": {"type": "command", "command": command}}))
        return SimpleNamespace(stdout="")

    def start(self, ready=lambda root, helper: True):
        with patch.dict(os.environ, {"INOTCH_SUPPORT": "REAL", "INOTCH_BRAIN": "REAL", "INOTCH_APP": "REAL"}):
            return lab["prepare"](self.repo, run=self.run_mock, started=ready)

    def test_private_and_repeatable(self):
        script = self.start()
        root = script.parent
        self.assertEqual(root.parent, self.repo / "build")
        self.assertNotEqual(root, self.start().parent)
        lines = script.read_text(encoding="utf-8").splitlines()
        self.assertEqual(lines[-1], 'cd -- "$PROJECT"')
        values = dict(shlex.split(line)[1].split("=", 1) for line in lines[:-1])
        self.assertEqual(values["PROJECT"], str(root / "Project"))
        self.assertEqual(values["INOTCH_BIN"], str(root / "Support/bin/inotch"))
        self.assertEqual(self.commands[3][1:], ["connect", str(root / "Project"), "--text", "--agents", "claude", "--yes"])
        self.assertEqual(self.commands[2][0], "/usr/bin/open")
        for key in ["INOTCH_SUPPORT", "INOTCH_BRAIN", "INOTCH_TRASH"]:
            self.assertIn(key + "=" + values[key], self.commands[2])
            self.assertEqual(Path(values[key]).parent, root)
        self.assertEqual(len(self.commands), 10)
        self.assertNotIn("claude --settings", script.read_text(encoding="utf-8"))

    def test_installed_app_is_refused_before_any_command(self):
        self.info.write_bytes(plistlib.dumps({"CFBundleExecutable": "InfinityNotch"}))
        with self.assertRaises(ValueError):
            self.start()
        self.assertFalse(self.commands)

    def test_existing_claude_config_is_never_modified(self):
        def unexpected(root, helper):
            self.local = root / "Project/.claude/settings.local.json"
            self.local.parent.mkdir()
            self.local.write_text("original")
            return True
        with self.assertRaises(ValueError):
            self.start(unexpected)
        self.assertEqual(self.local.read_text(), "original")
        self.assertFalse(any("connect" in cmd for cmd in self.commands))

    def test_wrong_status_helper_is_refused(self):
        self.wrong_helper = True
        with self.assertRaises(ValueError):
            self.start()
        self.assertFalse(list((self.repo / "build").glob("*/enter.sh")))

    def test_no_app_means_no_hook_changes(self):
        with patch("time.sleep"), self.assertRaises(ValueError):
            self.start(lambda root, helper: False)
        self.assertFalse(any("connect" in cmd for cmd in self.commands))


if __name__ == "__main__":
    unittest.main()
