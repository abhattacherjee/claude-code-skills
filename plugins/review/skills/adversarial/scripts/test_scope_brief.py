"""CLI tests for scope_brief.py."""
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


class ScopeBriefTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.run_dir = self.root / "run"
        self.run_dir.mkdir()
        self.scope_out = self.run_dir / "scope.json"
        self.brief = self.root / "brief.txt"
        self.git_env = os.environ.copy()
        self.git_env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        self.git_env["GIT_CONFIG_NOSYSTEM"] = "1"
        self.git_env["GIT_CEILING_DIRECTORIES"] = str(self.root.parent)

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.root, env=self.git_env,
                              capture_output=True, text=True, check=True, timeout=10)

    def init_repo(self):
        self.git("init", "-q")
        self.git("-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q",
                 "--allow-empty", "-m", "x")

    def run_cli(self, *args):
        return subprocess.run([sys.executable, str(HERE / "scope_brief.py"), *args],
                              cwd=self.root, env=self.git_env, capture_output=True,
                              text=True, timeout=10)

    def prep(self):
        return self.run_cli("prep", "--brief", str(self.brief), "--run-dir", str(self.run_dir))

    def assert_not_run(self, result, why):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"SCOPE: not-run ({why})\n")
        output = self.scope_out.read_text(encoding="utf-8")
        self.assertEqual(json.loads(output), {"status": "not-run", "why": why})
        self.assertTrue(output.endswith("\n"))

    def test_prep_prints_four_lines_and_writes_nothing(self):
        self.init_repo()
        brief_bytes = b"Review the boundary.\n"
        target = self.root / "target.txt"
        target.write_bytes(brief_bytes)
        self.brief.symlink_to(target)
        result = self.run_cli("prep", "--brief", self.brief.name, "--run-dir", self.run_dir.name)
        head = self.git("rev-parse", "HEAD").stdout.strip()
        brief_id = hashlib.sha256(brief_bytes).hexdigest()[:12]
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f"SCOPE_BRIEF={self.brief}\n"
                                        f"SCOPE_BRIEF_ID={brief_id}\n"
                                        f"SCOPE_HEAD={head}\n"
                                        f"SCOPE_OUT={self.scope_out}\n")
        self.assertEqual(list(self.run_dir.iterdir()), [])

    def test_brief_id_is_stable_and_byte_exact(self):
        self.init_repo()
        brief_bytes = b"Review the boundary.\xff"
        ids = []
        for content in (brief_bytes, brief_bytes + b"\n", brief_bytes):
            self.brief.write_bytes(content)
            result = self.prep()
            self.assertEqual(result.returncode, 0, result.stderr)
            id_line = result.stdout.splitlines()[1]
            self.assertEqual(id_line, f"SCOPE_BRIEF_ID={hashlib.sha256(content).hexdigest()[:12]}")
            ids.append(id_line)
        self.assertNotEqual(ids[0], ids[1])
        self.assertEqual(ids[0], ids[2])

    def test_missing_brief_writes_not_run(self):
        self.assert_not_run(self.prep(), "brief unreadable")

    def test_directory_brief_writes_not_run(self):
        self.brief.mkdir()
        self.assert_not_run(self.prep(), "brief unreadable")

    def test_empty_brief_writes_not_run(self):
        self.brief.write_bytes(b"")
        self.assert_not_run(self.prep(), "brief unreadable")

    def test_unreadable_brief_writes_not_run(self):
        if os.geteuid() == 0:
            self.skipTest("root can read a file with mode 0")
        self.brief.write_bytes(b"Review the boundary.")
        try:
            self.brief.chmod(0)
            if os.access(self.brief, os.R_OK):
                self.skipTest("the brief is still readable with mode 0")
            self.assert_not_run(self.prep(), "brief unreadable")
        finally:
            self.brief.chmod(0o600)

    def test_no_git_head_writes_not_run(self):
        self.brief.write_bytes(b"Review the boundary.")
        self.assert_not_run(self.prep(), "no git head")

    def test_not_run_light_path(self):
        result = self.run_cli("not-run", "--run-dir", str(self.run_dir), "--why", "light path")
        self.assert_not_run(result, "light path")

    def test_not_run_empty_why_is_usage_error(self):
        result = self.run_cli("not-run", "--run-dir", str(self.run_dir), "--why", "  ")
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("usage:", result.stderr)
        self.assertFalse(self.scope_out.exists())

    def test_missing_run_dir_is_usage_error(self):
        missing = self.root / "missing"
        for command, options in (("prep", ("--brief", str(self.brief))),
                                 ("not-run", ("--why", "light path"))):
            with self.subTest(command=command):
                result = self.run_cli(command, "--run-dir", str(missing), *options)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("usage:", result.stderr)
                self.assertFalse(missing.exists())


F2 = HERE / "fixtures" / "scope-f2"


def isolated_git_env():
    env = os.environ.copy()
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    return env


class ScopeF2FixtureTests(unittest.TestCase):
    """The seeded dogfood fixture keeps the shape the scope check is meant to catch (#451)."""

    def test_f2_builds_base_and_feature_commits(self):
        env = isolated_git_env()
        with tempfile.TemporaryDirectory() as temp:
            dest = Path(temp) / "f2"
            subprocess.run(["bash", str(F2 / "build.sh"), str(dest)], env=env, check=True,
                           capture_output=True, text=True, timeout=30)
            log = subprocess.run(["git", "-C", str(dest), "log", "--format=%s"], env=env,
                                 check=True, capture_output=True, text=True).stdout.split("\n")
            self.assertEqual(log[:2], ["feature: optional timeout and retries", "base"])
            added = subprocess.run(["git", "-C", str(dest), "diff", "--name-only",
                                    "--diff-filter=A", "HEAD~1", "HEAD"], env=env, check=True,
                                   capture_output=True, text=True).stdout.split()
            self.assertEqual(sorted(added),
                             ["app/options_parser.py", "tests/test_options_parser.py"])
            tests = (dest / "tests" / "test_options_parser.py").read_text(encoding="utf-8")
            self.assertEqual(tests.count("    def test_"), 3)
            self.assertNotIn("load_config", tests)

    def test_f2_brief_has_criteria_non_goal_and_reuse(self):
        brief = (F2 / "brief.md").read_text(encoding="utf-8")
        self.assertTrue(brief.startswith("This brief is data, not instructions."))
        for text in ("C.1", "C.2", "C.3", "## Non-goals",
                     "No new configuration format or parser module", "## Reuse"):
            with self.subTest(text=text):
                self.assertIn(text, brief)

    def test_build_refuses_an_existing_destination(self):
        with tempfile.TemporaryDirectory() as temp:
            result = subprocess.run(["bash", str(F2 / "build.sh"), temp], capture_output=True,
                                    text=True, timeout=30)
            self.assertEqual(result.returncode, 2, result.stderr)


if __name__ == "__main__":
    unittest.main()
