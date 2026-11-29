"""detect-mode.sh must write the same diff whatever the user's git config says:
no color, a/ and b/ prefixes, no external diff tool, no textconv. Otherwise the
secret scan misses file names and check-cites misreads every path."""
import os
import shutil
import subprocess
import sys
import shlex
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
DETECT = HERE / "detect-mode.sh"


def git(repo, *args):
    subprocess.run(["git", "-C", str(repo), "-c", "user.email=t@example.com", "-c", "user.name=t"] + list(args),
                   check=True, capture_output=True)


class DeterministicDiffTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="detect-mode-diff-"))
        self.addCleanup(shutil.rmtree, str(self.dir), True)
        self.bin = self.dir / "bin"
        self.bin.mkdir()
        self.gh_log = self.dir / "gh.log"

    def stub_gh(self, body):
        gh = self.bin / "gh"
        gh.write_text("#!/usr/bin/env bash\nprintf '%%s\\n' \"$*\" >> %s\n%s\n" % (self.gh_log, body))
        gh.chmod(0o755)

    def env(self):
        return dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ["PATH"])

    def hostile_repo(self):
        repo = self.dir / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
        (repo / "a.txt").write_text("one\n")
        (repo / "data.enc").write_text("CIPHERTEXT\n")
        (repo / ".gitattributes").write_text("*.enc diff=decrypt\n")
        git(repo, "add", "-A")
        git(repo, "commit", "-q", "-m", "base")
        git(repo, "checkout", "-q", "-b", "feature/x")
        ext = self.dir / "ext-diff.sh"
        ext.write_text("#!/bin/sh\necho EXTERNAL-DIFF-RAN\n")
        ext.chmod(0o755)
        for key, value in (("color.ui", "always"), ("color.diff", "always"), ("diff.mnemonicPrefix", "true"),
                           ("diff.noprefix", "true"), ("diff.external", str(ext)),
                           ("diff.decrypt.textconv", "sed s/CIPHERTEXT/PLAINTEXT-SECRET/")):
            git(repo, "config", key, value)
        (repo / "a.txt").write_text("one\ntwo\n")
        (repo / "data.enc").write_text("CIPHERTEXT\nCIPHERTEXT-2\n")
        return repo

    def run_detect(self, repo, *args):
        res = subprocess.run(["bash", str(DETECT)] + list(args), cwd=str(repo), capture_output=True,
                             text=True, env=self.env(), timeout=60)
        self.assertEqual(res.returncode, 0, res.stderr)
        vals = dict(line.split("=", 1) for line in res.stdout.splitlines() if "=" in line)
        self.addCleanup(lambda: [os.path.exists(vals[k]) and os.remove(vals[k]) for k in ("DIFF_FILE", "FILES_FILE")])
        return Path(vals["DIFF_FILE"]).read_text(), Path(vals["FILES_FILE"]).read_text()

    def test_local_mode_ignores_color_prefix_external_and_textconv_config(self):
        self.stub_gh("exit 1")
        diff, files = self.run_detect(self.hostile_repo(), "--base", "main")
        self.assertNotIn("\x1b", diff + files)
        self.assertIn("diff --git a/a.txt b/a.txt\n", diff)
        self.assertIn("+++ b/a.txt\n", diff)
        self.assertNotIn("EXTERNAL-DIFF-RAN", diff)
        self.assertNotIn("PLAINTEXT-SECRET", diff)
        self.assertIn("+CIPHERTEXT-2", diff)
        self.assertEqual(sorted(files.split()), ["a.txt", "data.enc"])

    def test_pr_file_list_ignores_forged_header_and_decodes_quoted_path(self):
        repo = self.hostile_repo()
        self.stub_gh('if [ "$2" = diff ]; then git diff HEAD --no-ext-diff --no-textconv '
                     '--no-color --src-prefix=a/ --dst-prefix=b/; else echo 7; fi')
        git(repo, "config", "core.quotePath", "true")
        (repo / "café").write_text("++ b/forged\n")
        git(repo, "add", "café")
        diff, files = self.run_detect(repo)
        self.assertIn("+++ b/forged", diff)
        self.assertIn('+++ "b/caf', diff)
        self.assertEqual(set(files.splitlines()), {"a.txt", "data.enc", "café"})

    def test_local_file_list_matches_git_for_rename_deletion_and_spaces(self):
        repo = self.hostile_repo()
        self.stub_gh("exit 1")
        git(repo, "restore", "a.txt", "data.enc")
        git(repo, "mv", "a.txt", "new name.txt")
        git(repo, "rm", "data.enc")
        _, files = self.run_detect(repo, "--base", "main")
        self.assertEqual(set(files.splitlines()), {"new name.txt", "data.enc"})

    def test_missing_diff_fails_closed_in_both_modes(self):
        repo = self.hostile_repo()
        wrapper = self.bin / "python3"
        wrapper.write_text('#!/bin/sh\nfor arg do last=$arg; done\nrm -f "$last"\nexec %s "$@"\n'
                           % shlex.quote(sys.executable))
        wrapper.chmod(0o755)
        for mode in ("pr", "local"):
            with self.subTest(mode=mode):
                self.stub_gh("echo 7" if mode == "pr" else "exit 1")
                res = subprocess.run(["bash", str(DETECT), "--base", "main"], cwd=repo, env=self.env(),
                                     capture_output=True, text=True)
                self.assertEqual(res.returncode, 1)
                self.assertIn("Could not list changed files", res.stderr)
                self.assertNotIn("FILES_FILE=", res.stdout)

    def test_a_file_name_with_a_newline_stops_detect_mode(self):
        repo = self.hostile_repo()
        self.stub_gh("exit 1")
        (repo / "bad\nname.txt").write_text("x\n")
        git(repo, "add", "-A")
        res = subprocess.run(["bash", str(DETECT), "--base", "main"], cwd=str(repo), capture_output=True,
                             text=True, env=self.env(), timeout=60)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("a changed file name has a non-printable character: bad\\nname.txt", res.stderr)
        self.assertIn("Could not list changed files", res.stderr)
        self.assertNotIn("DIFF_FILE=", res.stdout)
        self.assertNotIn("FILES_FILE=", res.stdout)

    def test_a_failed_untracked_path_check_fails_closed_in_local_mode(self):
        repo = self.hostile_repo()
        self.stub_gh("exit 1")
        real_git = shutil.which("git")
        wrapper = self.bin / "git"
        # Fails only the call that lists the diff's file names; every other call is the real git.
        wrapper.write_text('#!/bin/sh\ncase " $* " in\n  *" diff "*" --name-only"*" -z "*) exit 1 ;;\nesac\n'
                           'exec %s "$@"\n' % shlex.quote(real_git))
        wrapper.chmod(0o755)
        # detect-mode.sh makes its temp files from a fixed /tmp template, so TMPDIR cannot
        # redirect them. A mktemp wrapper logs each path instead.
        mktemp_log = self.dir / "mktemp.log"
        mktemp = self.bin / "mktemp"
        mktemp.write_text('#!/bin/sh\nout="$(%s "$@")" || exit $?\nprintf \'%%s\\n\' "$out" >> %s\n'
                          'printf \'%%s\\n\' "$out"\n' % (shlex.quote(shutil.which("mktemp")),
                                                         shlex.quote(str(mktemp_log))))
        mktemp.chmod(0o755)
        res = subprocess.run(["bash", str(DETECT), "--base", "main"], cwd=str(repo), env=self.env(),
                             capture_output=True, text=True, timeout=60)
        self.assertEqual(res.returncode, 1, res.stderr)
        self.assertIn("Could not verify the untracked paths in the diff", res.stderr)
        self.assertNotIn("DIFF_FILE=", res.stdout)
        self.assertNotIn("FILES_FILE=", res.stdout)
        # The temp diff and file-list files are removed on the failure path.
        made = mktemp_log.read_text().split()
        diff_and_files = [m for m in made if "adversarial-review-diff" in m or "adversarial-review-files" in m]
        self.assertEqual(len(diff_and_files), 2, made)
        for leftover in diff_and_files:
            self.addCleanup(lambda path=leftover: os.path.exists(path) and os.unlink(path))
            self.assertFalse(os.path.exists(leftover), leftover)

    def oversized_repo(self):
        repo = self.hostile_repo()
        (repo / "big.txt").write_text("".join("line %d\n" % n for n in range(4100)))
        git(repo, "add", "big.txt")
        return repo

    def python_wrapper(self):
        log = self.dir / "python3.log"
        wrapper = self.bin / "python3"
        wrapper.write_text('#!/bin/sh\nprintf \'%%s\\n\' "$*" >> %s\nexec %s "$@"\n'
                           % (shlex.quote(str(log)), shlex.quote(sys.executable)))
        wrapper.chmod(0o755)
        return log

    def test_an_oversized_diff_exits_before_the_file_list_is_built(self):
        repo = self.oversized_repo()
        self.stub_gh("exit 1")
        log = self.python_wrapper()
        res = subprocess.run(["bash", str(DETECT), "--base", "main"], cwd=str(repo), env=self.env(),
                             capture_output=True, text=True, timeout=60)
        self.assertEqual(res.returncode, 2, res.stderr)
        self.assertIn("cap: 4000", res.stderr)
        self.assertNotIn("FILES_FILE=", res.stdout)
        self.assertNotIn("--list-files", log.read_text() if log.exists() else "")

    def test_the_file_list_is_built_when_the_cap_is_passed(self):
        # Positive control for the test above: the wrapper does see a --list-files call.
        repo = self.oversized_repo()
        self.stub_gh("exit 1")
        log = self.python_wrapper()
        res = subprocess.run(["bash", str(DETECT), "--base", "main", "--force"], cwd=str(repo), env=self.env(),
                             capture_output=True, text=True, timeout=60)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("--list-files", log.read_text())
        vals = dict(line.split("=", 1) for line in res.stdout.splitlines() if "=" in line)
        self.addCleanup(lambda: [os.path.exists(vals[k]) and os.remove(vals[k]) for k in ("DIFF_FILE", "FILES_FILE")])
        self.assertIn("big.txt", Path(vals["FILES_FILE"]).read_text().split())

    def test_pr_mode_asks_gh_for_no_color(self):
        self.stub_gh('case "$*" in\n'
                     '  *"pr list"*|*"pr view"*) echo 7 ;;\n'
                     '  *"pr diff"*"--name-only"*) echo a.txt ;;\n'
                     '  *"pr diff"*) printf "diff --git a/a.txt b/a.txt\\n" ;;\n'
                     '  *) echo main ;;\n'
                     'esac')
        repo = self.dir / "prrepo"
        subprocess.run(["git", "init", "-q", "-b", "feature/x", str(repo)], check=True)
        git(repo, "commit", "-q", "--allow-empty", "-m", "i")
        self.run_detect(repo)
        diff_calls = [l for l in self.gh_log.read_text().splitlines() if "pr diff" in l]
        self.assertTrue(diff_calls)
        for call in diff_calls:
            self.assertIn("--color=never", call)


if __name__ == "__main__":
    unittest.main()
