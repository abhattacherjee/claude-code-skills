"""review:deep never has the model type a branch name into a shell command (#366).

git allows `$(...)`, backticks and `;` in branch names, so a name typed inside double quotes
can run code. The deep skill's commands work the branch out in the shell instead. These tests
run the documented commands, with the real program swapped for printf, on a branch whose name
would create a file if the shell ran it."""
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEEP = HERE.parents[1] / "deep"
AUDIT_TRAIL = DEEP / "references" / "audit-trail.md"
DEEP_SKILL = DEEP / "SKILL.md"
HOSTILE = "f/x$(touch${IFS}PWNED);y"


def git(repo, *args):
    env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    subprocess.run(
        ["git", "-c", "user.name=t", "-c", "user.email=t@t", *args],
        cwd=repo, env=env, check=True, capture_output=True,
    )


def run_sh(repo, command):
    return subprocess.run(["bash", "-c", command], cwd=repo, capture_output=True, text=True)


class BranchInCommand(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = self.tmp.name
        git(self.repo, "init", "-q")
        git(self.repo, "commit", "-q", "--allow-empty", "-m", "x")
        git(self.repo, "checkout", "-q", "-b", HOSTILE)

    def tearDown(self):
        self.tmp.cleanup()

    def local_out_command(self):
        lines = [l for l in AUDIT_TRAIL.read_text().splitlines() if 'pr-audit.py" local' in l]
        self.assertEqual(len(lines), 1, "expected one pr-audit.py local command in audit-trail.md")
        return lines[0].replace('python3 "<SCRIPTS_DIR>/pr-audit.py" local', "printf '%s\\n' local")

    def pr_list_command(self):
        m = re.search(r"`([^`]*gh pr list --head[^`]*)`", DEEP_SKILL.read_text())
        self.assertIsNotNone(m, "no gh pr list --head command in deep/SKILL.md")
        return m.group(1).replace("gh pr list --head", "printf '%s\\n'")

    def test_no_typed_branch_placeholder(self):
        # `--base <branch>` stays: the base is a name the user picks, not the PR's head branch.
        for path in (AUDIT_TRAIL, DEEP_SKILL):
            text = path.read_text()
            for typed in ("--head <branch", "<branch with"):
                self.assertNotIn(typed, text, path)

    def test_local_out_runs_no_code_from_the_branch_name(self):
        r = run_sh(self.repo, self.local_out_command())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(Path(self.repo, "PWNED").exists())
        self.assertIn("./f-x$(touch${IFS}PWNED);y.adversarial-review.md", r.stdout.splitlines())

    def test_pr_list_runs_no_code_from_the_branch_name(self):
        r = run_sh(self.repo, self.pr_list_command())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(Path(self.repo, "PWNED").exists())
        self.assertEqual(r.stdout.strip(), HOSTILE)

    def test_detached_head_is_refused(self):
        git(self.repo, "checkout", "-q", "--detach")
        r = run_sh(self.repo, self.local_out_command())
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("detached HEAD", r.stderr)
        self.assertNotIn("local", r.stdout)
        r = run_sh(self.repo, self.pr_list_command())
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout, "")


if __name__ == "__main__":
    unittest.main()
