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


# A global option that sits between `git` and its subcommand (`git -C <dir> diff ...`).
# A -C or -c value may be quoted whole (`-C "a path with spaces"`).
GIT_GLOBAL = re.compile(
    r"""\bgit((?:\s+(?:-[Cc]\s+(?:"[^"]*"|'[^']*'|\S+)|--[\w-]+(?:=\S+)?))+)\s+""")
# Subcommands whose plain arguments can name a branch.
BRANCH_ARG_COMMANDS = re.compile(
    r"\b(?:git\s+(?:diff|log|show|fetch|pull|merge-base|rev-list|cherry-pick|reset|blame|worktree\s+add)"
    r"|gh\s+pr\s+checkout)(?![\w-])")
# An argument word: quoted strings, <placeholders> and plain text, up to a shell operator.
ARG_WORD = re.compile(r"""(?:"[^"]*"|'[^']*'|<[^<>\s]*>|[^\s;&|<>"')])+""")
# What a safe argument is made of. Take these out; a safe argument leaves nothing behind.
SAFE_PARTS = re.compile(
    r"""["'+]|\$\{?[a-zA-Z_]\w*\}?|<[^<>\s]*>|/dev/null|@\{u\}|FETCH_HEAD|\bHEAD\b|\borigin\b"""
    r"""|refs/(?:heads|remotes)/|[~^]\d*|\.\.\.?|[:/]|^\d+$""")


# Options whose `=value` is a path prefix, not a ref.
PREFIX_OPTIONS = ("--src-prefix", "--dst-prefix")


def arguments(text):
    """The words of `text` up to the first shell operator (`;`, `&`, `|`, `<` or `>`)."""
    words, pos = [], 0
    while True:
        pos += len(text[pos:]) - len(text[pos:].lstrip())
        m = ARG_WORD.match(text, pos)
        if not m:
            return words
        words.append(m.group(0))
        pos = m.end()


def typed_ref_in_arguments(cmd):
    """True when a diff/log/show/fetch/worktree-add/gh-pr-checkout argument could be a typed
    branch name. Flags, HEAD, shell variables, <placeholders>, origin and ranges built from
    them are fine; everything after `--` is a path."""
    cmd = GIT_GLOBAL.sub("git ", cmd)
    for match in BRANCH_ARG_COMMANDS.finditer(cmd):
        for word in arguments(cmd[match.end():]):
            if word == "--":
                break
            if word.startswith("-"):
                # `--opt=value`: the value can name a branch (`--branches=topic`). The two
                # prefix options take a path prefix such as `a/`, never a ref.
                name, _, value = word.partition("=")
                if value and name not in PREFIX_OPTIONS and SAFE_PARTS.sub("", value):
                    return True
                continue
            if SAFE_PARTS.sub("", word):
                return True
    return False


# Inspect shell snippets, excluding standalone option descriptions and path templates.
# For branch-taking commands require the documented quoted shell expansion.
def snippets(markdown):
    """Every fenced line, inline code span and indented-code line in `markdown`."""
    found = [line for _, line in fenced_lines(markdown)]
    found.extend(" ".join(m.group(2).split())
                 for m in re.finditer(r"(?<!`)(`+)(?!`)(.+?)\1(?!`)", markdown, re.S)
                 if len(m.group(1)) < 3)
    # An indented code block: four or more spaces, or a tab.
    found.extend(line.strip() for line in markdown.splitlines() if re.match(r"(?: {4,}|\t)\s*\S", line))
    return found


def unsafe_commands(markdown):
    for cmd in snippets(markdown):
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
        if typed_ref_in_arguments(cmd):
            yield cmd
            continue
        for match in re.finditer(r"(?:--head(?![\w-])(?:=|\s+)|git\s+branch\s+(?:--list|-d|-D)\s+(?:--\s+)?|"
                                 r"git\s+ls-remote\s+(?:-\S+\s+)*\S+\s+|git\s+push\s+(?:-\S+\s+)*\S+\s+|"
                                 r"git\s+rev-parse\s+(?=[^-])|git\s+branch\s+(?=[^-])|git\s+(?:checkout|switch|merge|rebase)\s+(?:-\S+\s+)*)"
                                 r"([^\s;&|)]+)", GIT_GLOBAL.sub("git ", cmd)):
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
        # Positive control: the walk read real commands, so an empty result means "clean".
        commands = [c for path in paths for c in snippets(path.read_text()) if re.search(r"\b(?:git|gh)\s", c)]
        self.assertGreaterEqual(len(paths), 1)
        self.assertGreaterEqual(len(commands), 1)
        for path in paths:
            with self.subTest(path=path):
                self.assertEqual(list(unsafe_commands(path.read_text())), [])

    def test_guard_catches_planted_commands_in_spans_and_fences(self):
        for cmd in ('gh pr list --head "<head-branch>"', 'git branch --list feature/x',
                    'git ls-remote --heads origin main', 'git diff feature/typed', 'git rev-parse topic',
                    'git push origin typed', 'b=topic; git branch --list "$b"', 'cat "<branch>"',
                    'git diff topic', 'git log topic', 'git show topic', 'git fetch origin topic',
                    'git worktree add ../x topic', 'gh pr checkout topic',
                    'git -C ../x diff topic', 'git -c k=v log topic', 'git -C ../x branch --list topic',
                    'git diff HEAD topic', 'git log -n 3 topic -- <path>',
                    'git -C "../my repo" diff topic', "git -C '../my repo' log topic",
                    'git log --branches=topic', 'git log --remotes=x', 'git log --glob=refs/heads/x'):
            for md in ("`%s`" % cmd, "~~~sh\n%s\n~~~" % cmd, "Run:\n\n    %s\n" % cmd,
                       "Run:\n\n     %s\n" % cmd, "Run:\n\n\t%s\n" % cmd):
                self.assertIn(cmd, list(unsafe_commands(md)), md)

    def test_guard_allows_the_safe_forms(self):
        for cmd in ('git diff <base>...HEAD', 'git diff HEAD -- <path>', 'git log --oneline "$b"',
                    'git show --stat HEAD', 'git fetch origin "+refs/heads/$BASE:refs/remotes/origin/$BASE"',
                    'git diff origin/<base>', 'git -C "<path>" diff <REVIEWED_SHA>..<FIX_SHA>',
                    'git -c color.ui=never diff <BASE_REF>...<FIX_SHA> > "<RUN_DIR>/x.diff"',
                    'git worktree add "<path>" "$b"', 'gh pr checkout "<PR>"',
                    'git diff --no-index /dev/null <path> >> <DIFF>', 'git log HEAD~2..HEAD'):
            for md in ("`%s`" % cmd, "~~~sh\n%s\n~~~" % cmd, "Run:\n\n    %s\n" % cmd):
                self.assertEqual(list(unsafe_commands(md)), [], md)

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
