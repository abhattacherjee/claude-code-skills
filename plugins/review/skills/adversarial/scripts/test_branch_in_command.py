"""review:deep never has the model type a branch name into a shell command (#366).

git allows `$(...)`, backticks and `;` in branch names, so a name typed inside double quotes
can run code. The deep skill's commands work the branch out in the shell instead. These tests
run the documented commands, with the real program swapped for printf, on a branch whose name
would create a file if the shell ran it."""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from launch_guard import fenced_lines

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


SHELL_COMMAND = re.compile(r"\b(?:git|gh)\s")
COMMANDS_FILE = HERE / "deep_shell_commands.txt"
BRANCH_PLACEHOLDER = re.compile(r"<[^<>\n]*branch[^<>\n]*>", re.I)


def snippets(markdown):
    """Every fenced line, inline code span and indented-code line in `markdown`."""
    found = [line for _, line in fenced_lines(markdown)]
    found.extend(" ".join(m.group(2).split())
                 for m in re.finditer(r"(?<!`)(`+)(?!`)(.+?)\1(?!`)", markdown, re.S)
                 if len(m.group(1)) < 3)
    # An indented code block: four or more spaces, or a tab.
    found.extend(line.strip() for line in markdown.splitlines() if re.match(r"(?: {4,}|\t)\s*\S", line))
    return found


def deep_commands(markdown):
    """The distinct git/gh snippets in `markdown`."""
    return {s for s in snippets(markdown) if SHELL_COMMAND.search(s)}


def reviewed_commands():
    lines = COMMANDS_FILE.read_text().splitlines()
    return {line for line in lines if line.strip() and not line.startswith("# ")}


def command_changes(actual, reviewed):
    """(added, removed): snippets in the docs that are not in the reviewed list, and the reverse."""
    return sorted(actual - reviewed), sorted(reviewed - actual)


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

    def test_deep_shell_commands_match_the_reviewed_list(self):
        paths = sorted(DEEP.rglob("*.md"))
        actual = set()
        for path in paths:
            actual |= deep_commands(path.read_text())
        reviewed = reviewed_commands()
        # Positive control: the walk read real files and real commands.
        self.assertGreaterEqual(len(paths), 1)
        self.assertGreaterEqual(len(actual), 1)
        self.assertGreaterEqual(len(reviewed), 1)
        added, removed = command_changes(actual, reviewed)
        self.assertEqual((added, removed), ([], []),
                         "git/gh commands in the deep docs differ from %s.\nAdded to the docs:\n  %s\n"
                         "Removed from the docs:\n  %s\nReview each added line for a typed branch name (#366)."
                         % (COMMANDS_FILE.name, "\n  ".join(added), "\n  ".join(removed)))

    def test_a_planted_command_is_reported_as_added(self):
        doc = (DEEP / "references" / "delegated-verification.md").read_text()
        base = deep_commands(doc)
        self.assertEqual(command_changes(base, base), ([], []))
        for planted in ("Run:\n\n```sh\ngit diff topic\n```\n", "Run `git diff topic` now.\n"):
            with self.subTest(planted=planted):
                added, removed = command_changes(deep_commands(doc + "\n" + planted), base)
                self.assertEqual((added, removed), (["git diff topic"], []))

    def test_deletion_checks_follow_the_saved_branch_after_switching(self):
        doc = (DEEP / "references" / "delegated-verification.md").read_text()
        commands = [cmd.replace("<RUN_DIR>", self.repo) for cmd in re.findall(r"`([^`]+)`", doc)
                    if "<RUN_DIR>/deletion-branch" in cmd]
        self.assertEqual(len(commands), 3)
        capture, remote, local = commands
        self.assertEqual(run_sh(self.repo, capture).returncode, 0)
        # A separate bare remote, so the remote check and the local check see different things.
        bare = os.path.join(self.tmp.name + "-remote.git")
        self.addCleanup(shutil.rmtree, bare, True)
        git(self.tmp.name, "init", "-q", "--bare", bare)
        git(self.repo, "remote", "add", "origin", bare)
        git(self.repo, "push", "-q", "origin", HOSTILE)
        git(self.repo, "checkout", "-q", "-b", "other")

        def check(cmd):
            res = run_sh(self.repo, cmd)
            self.assertEqual(res.returncode, 0, res.stderr)
            return res.stdout

        # On the remote and local both.
        self.assertIn(HOSTILE, check(remote))
        self.assertIn(HOSTILE, check(local))
        # Deleted locally only: the remote check still finds it, the local check does not.
        git(self.repo, "branch", "-D", HOSTILE)
        self.assertIn(HOSTILE, check(remote))
        self.assertEqual(check(local), "")
        # Deleted on the remote too: both are empty.
        git(self.repo, "push", "-q", "origin", "--delete", HOSTILE)
        self.assertEqual(check(remote), "")
        self.assertEqual(check(local), "")
        self.assertFalse(Path(self.repo, "PWNED").exists())

    def test_no_typed_branch_placeholder(self):
        # `--base <branch>` stays: the base is a name the user picks, not the PR's head branch.
        for path in (AUDIT_TRAIL, DEEP_SKILL):
            text = path.read_text()
            for typed in ("--head <branch", "<branch with"):
                self.assertNotIn(typed, text, path)
        # No git/gh snippet in any deep doc names the branch as a <...branch...> placeholder.
        for path in sorted(DEEP.rglob("*.md")):
            for cmd in deep_commands(path.read_text()):
                self.assertIsNone(BRANCH_PLACEHOLDER.search(cmd), (path, cmd))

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
