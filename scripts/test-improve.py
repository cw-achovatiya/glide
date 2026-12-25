#!/usr/bin/python3
"""Tests improve.py's install and undo steps in a temporary folder. Nothing is built and Glide is not touched.

  python3 scripts/test-improve.py
"""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import improve

NAME = "Sources/Glide/Desktop.swift"


class ImproveTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name).resolve()
        self.project, home = root / "project", root / "home"
        self.file = self.project / NAME
        self.file.parent.mkdir(parents=True)
        self.file.write_text("old\n")
        (home / "improve").mkdir(parents=True)
        for name, value in {
            "PROJECT": self.project, "HOME": home, "STATE": home / "improve", "HISTORY": home / "improve/history.json",
            "BACKUPS": home / "improve/backups", "MUST_KEEP": {}, "say": lambda message: None,
        }.items():
            self.patch(name, value)

    def patch(self, name, value):
        patcher = mock.patch.object(improve, name, value)
        patcher.start()
        self.addCleanup(patcher.stop)

    def fix(self, starts):
        """One self-made patch that passes every check; `starts` says whether Glide comes back up with it."""
        def claude(prompt, system, cwd=None, **_):
            if system == improve.FIXER:
                (cwd / NAME).write_text("new\n")
                return "Fixed it."
            return '{"approve": true}'

        self.patch("claude", claude)
        self.patch("rebuild", lambda: starts)
        with mock.patch.object(improve.subprocess, "run", return_value=mock.Mock(returncode=0)):
            entry = improve.patch_code("a bug", install=True)
        improve.record(entry)
        return entry

    def test_undo_puts_back_the_code_from_before_an_installed_fix(self):
        self.assertEqual(self.fix(starts=True)["code"], "fixed")
        self.assertEqual(self.file.read_text(), "new\n")
        improve.undo()
        self.assertEqual(self.file.read_text(), "old\n")

    def test_undo_leaves_code_edited_after_the_fix(self):
        self.fix(starts=True)
        self.file.write_text("new\nand mine\n")
        improve.undo()
        self.assertEqual(self.file.read_text(), "new\nand mine\n")
        self.assertEqual(improve.load(improve.HISTORY, [])[-1]["code"], "not undone")

    def test_a_fix_that_did_not_start_leaves_nothing_to_undo(self):
        self.assertEqual(self.fix(starts=False)["code"], "not installed")
        self.assertEqual(self.file.read_text(), "old\n")
        self.assertEqual(list(improve.BACKUPS.iterdir()), [])
        self.file.write_text("mine\n")
        improve.undo()
        self.assertEqual(self.file.read_text(), "mine\n")

    def test_undo_ignores_a_backup_no_installed_fix_names(self):
        stale = improve.BACKUPS / "20260101-000000" / NAME
        stale.parent.mkdir(parents=True)
        stale.write_text("ancient\n")
        improve.undo()
        self.assertEqual(self.file.read_text(), "old\n")

    def test_a_timeout_does_not_show_the_command_line(self):
        self.patch("claude", mock.Mock(side_effect=subprocess.TimeoutExpired(["/bin/claude", "--system-prompt=secret"], 900)))
        self.assertEqual(improve.patch_code("a bug", install=True)["summary"], "The review took too long and was stopped")

    def test_an_old_process_still_running_is_not_a_start(self):
        self.patch("time", mock.Mock())
        built = mock.Mock(returncode=0)
        for before, after, expected in [("1", "1", False), ("1", "2", True), ("", "2", True), ("1", "", False)]:
            with mock.patch.object(improve.subprocess, "run", side_effect=[mock.Mock(stdout=before), built, mock.Mock(stdout=after)]) as run:
                self.assertEqual(improve.rebuild(), expected, (before, after))
                self.assertIn("-a", run.call_args.args[0])


if __name__ == "__main__":
    unittest.main()
