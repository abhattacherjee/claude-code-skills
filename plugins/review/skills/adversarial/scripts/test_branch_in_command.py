"""review:deep never has the model type a branch name into a shell command (#366).

git allows `$(...)`, backticks and `;` in branch names, so a name typed inside double quotes
can run code. The deep skill's commands work the branch out in the shell instead. These tests
run the documented commands, with the real program swapped for printf, on a branch whose name
would create a file if the shell ran it."""
import os
import re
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


# Inspect shell snippets, excluding standalone option descriptions and path templates.
# For branch-taking commands require the documented quoted shell expansion.
def unsafe_commands(markdown):
    snippets = [line for _, line in fenced_lines(markdown)]
    snippets.extend(m.group(2) for m in re.finditer(r"(?<!`)(`+)(?!`)(.+?)\1(?!`)", markdown, re.S)
                    if len(m.group(1)) < 3)
    for cmd in snippets:
        # These two snippets describe a flag and a filename, respectively.
        if cmd == "--base <branch>" or cmd == "./<branch with / as ->.adversarial-review.md":
            continue
        if re.search(r"<[^<>\n]*branch[^<>\n]*>", cmd, re.I):
            yield cmd
            continue
        if re.search(r"(?:^|[;\s\"'=])(?:refs/heads/|feature/|feat/|fix/|release/|hotfix/)[\w.-]", cmd):
            yield cmd
            continue
        if re.search(r"(?:^|[;&\s])(?:b|branch)=[\"']?[\w/-]+(?:[\"']?[;\s]|$)", cmd):
            yield cmd
            continue
        for match in re.finditer(r"(?:--head(?![\w-])(?:=|\s+)|git\s+branch\s+(?:--list|-d|-D)\s+(?:--\s+)?|"
                                 r"git\s+ls-remote\s+(?:-\S+\s+)*\S+\s+|git\s+push\s+(?:-\S+\s+)*\S+\s+|"
                                 r"git\s+rev-parse\s+(?=[^-])|git\s+branch\s+(?=[^-])|git\s+(?:checkout|switch|merge|rebase)\s+(?:-\S+\s+)*)"
                                 r"([^\s;&|)]+)", cmd):
            if not re.fullmatch(r'"(?:refs/heads/)?\$(?:[a-zA-Z_]\w*|\{[a-zA-Z_]\w*\})"|HEAD', match[1]):
                yield cmd
                break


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

    def test_all_deep_markdown_commands_use_shell_derived_branch_names(self):
        paths = sorted(DEEP.rglob("*.md"))
        self.assertIn(DEEP / "references" / "delegated-verification.md", paths)
        for path in paths:
            with self.subTest(path=path):
                self.assertEqual(list(unsafe_commands(path.read_text())), [])

    def test_guard_catches_planted_commands_in_spans_and_fences(self):
        for cmd in ('gh pr list --head "<head-branch>"', 'git branch --list feature/x',
                    'git ls-remote --heads origin main', 'git diff feature/typed', 'git rev-parse topic',
                    'git push origin typed', 'b=topic; git branch --list "$b"', 'cat "<branch>"'):
            for md in ("`%s`" % cmd, "~~~sh\n%s\n~~~" % cmd):
                self.assertIn(cmd, list(unsafe_commands(md)))

    def test_deletion_checks_follow_the_saved_branch_after_switching(self):
        doc = (DEEP / "references" / "delegated-verification.md").read_text()
        commands = [cmd.replace("<RUN_DIR>", self.repo) for cmd in re.findall(r"`([^`]+)`", doc)
                    if "<RUN_DIR>/deletion-branch" in cmd]
        self.assertEqual(len(commands), 3)
        capture, remote, local = commands
        self.assertEqual(run_sh(self.repo, capture).returncode, 0)
        git(self.repo, "remote", "add", "origin", self.repo)
        git(self.repo, "checkout", "-q", "-b", "other")
        for cmd in (remote, local):
            res = run_sh(self.repo, cmd)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn(HOSTILE, res.stdout)
        git(self.repo, "branch", "-D", HOSTILE)
        for cmd in (remote, local):
            res = run_sh(self.repo, cmd)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(res.stdout, "")
        self.assertFalse(Path(self.repo, "PWNED").exists())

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
