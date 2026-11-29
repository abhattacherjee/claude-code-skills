"""Tests for pr_trust.py (author trust gate and base-ref instruction files).

Each test builds a temp git repo and a stub `gh` placed first on PATH.
Set PR_TRUST_SCRIPT to point the tests at another copy of the script.
"""
import contextlib
import io
import json
import os
import runpy
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("PR_TRUST_SCRIPT") or os.path.join(HERE, "pr_trust.py")

STUB_GH = r'''#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
joined = " ".join(args)
fail = os.environ.get("STUB_FAIL")
if fail and fail in joined:
    sys.stderr.write("stub failure\n")
    sys.exit(1)
if args[:2] == ["pr", "view"]:
    if "author" in args:
        sys.stdout.write(os.environ.get("STUB_PR_LOGIN", "") + "\n")
    elif args[3:] == ["--json", "commits"]:
        out = os.environ.get("STUB_COMMITS_" + args[2], "")
        if os.environ.get("CLICOLOR_FORCE") or os.environ.get("GH_FORCE_TTY"):
            out = "\x1b[1;37m" + out + "\x1b[m"
        sys.stdout.write(out)
    elif args[3:] == ["--json", "headRefOid,baseRefName,url", "--jq", "[.headRefOid, .baseRefName, .url] | @tsv"]:
        print(os.environ.get("STUB_HEAD", ""), os.environ.get("STUB_BASE", "main"),
              os.environ.get("STUB_URL", "https://github.com/octo/demo/pull/7"), sep="\t")
    else:
        sys.exit(1)
elif args[:2] == ["api", "user"]:
    sys.stdout.write(os.environ.get("STUB_ME", "") + "\n")
elif args == ["api", "repos/octo/demo/pulls/7"]:
    sys.stdout.write(os.environ["STUB_PR_JSON"])
elif args == ["api", "repos/octo/demo/pulls/7/commits?per_page=100"]:
    sys.stdout.write(os.environ["STUB_COMMIT_LIST"])
elif args and args[0] == "api" and "/pulls" in joined:
    if args[-2:] != ["--jq", ".[] | [.number, .user.login] | @tsv"]:
        sys.exit(1)
    log = os.environ.get("STUB_ARGLOG")
    if log:
        with open(log, "a") as f:
            f.write(joined + "\n")
    sys.stdout.write(os.environ.get("STUB_PULLS", ""))
else:
    sys.exit(1)
'''


def commits_json(*rows):
    commits = []
    for oid, logins in rows:
        authors = [{"email": "me@x", "id": "MDQ6", "login": login, "name": "A"}
                   for login in logins]
        commits.append({"oid": oid, "authors": authors, "messageHeadline": "A change",
                        "authoredDate": "2025-01-01T00:00:00Z",
                        "committedDate": "2025-01-01T00:00:00Z", "messageBody": ""})
    return json.dumps({"commits": commits})


def run(cmd, cwd, env=None, check=True):
    e = dict(os.environ)
    e.update(env or {})
    p = subprocess.run(cmd, cwd=cwd, env=e, stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, universal_newlines=True)
    if check and p.returncode != 0:
        raise AssertionError("%r failed: %s" % (cmd, p.stderr))
    return p


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.repo = os.path.join(self.tmp, "repo")
        os.makedirs(self.repo)
        self.bin = os.path.join(self.tmp, "bin")
        os.makedirs(self.bin)
        gh = os.path.join(self.bin, "gh")
        with open(gh, "w") as f:
            f.write(STUB_GH)
        os.chmod(gh, os.stat(gh).st_mode | stat.S_IXUSR)
        self.home = os.path.join(self.tmp, "home")
        os.makedirs(self.home)
        self.genv = {
            "HOME": self.home,
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        self.git("init", "-q")
        self.git("config", "user.name", "Me")
        self.git("config", "user.email", "me@example.com")
        self.write("README.md", "readme\n")
        self.commit("first")

    def git(self, *args, **kw):
        return run(["git"] + list(args), self.repo, self.genv)

    def write(self, rel, text):
        p = os.path.join(self.repo, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)

    def commit(self, msg, *conf):
        self.git("add", "-A")
        args = []
        for c in conf:
            args += ["-c", c]
        self.git(*(args + ["commit", "-q", "-m", msg]))

    def head(self):
        return self.git("rev-parse", "HEAD").stdout.strip()

    def tool(self, *args, cwd=None, **env):
        e = dict(self.genv)
        e["PATH"] = self.bin + os.pathsep + os.environ.get("PATH", "")
        for k, v in env.items():
            e[k] = v
        return run([sys.executable, SCRIPT] + list(args), cwd or self.repo, e,
                   check=False)

    def assertResult(self, p, code, line):
        self.assertEqual(p.returncode, code, p.stdout + p.stderr)
        self.assertIn(line, p.stdout.splitlines(), p.stdout + p.stderr)

    def assertOther(self, p, reason):
        self.assertResult(p, 3, "TRUST=other")
        self.assertIn("REASON=" + reason, p.stdout.splitlines())
        self.assertNotIn("TRUST=self", p.stdout.splitlines())

    def assertGitAuthorCases(self, run_with_authors):
        for authors in (["alice", "claude"], ["alice", "mallory"], ["alice", None]):
            with self.subTest(authors=authors):
                self.assertResult(run_with_authors(authors), 0, "TRUST=self")
        for authors in (["mallory", "alice"], ["mallory"], [], [None, "alice"],
                        ["", "alice"], ["alice\ralice"]):
            with self.subTest(authors=authors):
                self.assertOther(run_with_authors(authors), "foreign-commit-author")


class PostTrustTests(Base):
    def setUp(self):
        super().setUp()
        self.pull = {"user": {"login": "Alice"}, "head": {"repo": {"full_name": "Octo/demo"}},
                     "base": {"repo": {"full_name": "octo/Demo"}}}
        self.commit_row = {"author": {"login": "ALICE"}, "committer": {"login": "alice"}}
        self.commits = [self.commit_row]

    def post(self, **env):
        params = dict(STUB_ME="alice", STUB_PR_JSON=json.dumps(self.pull),
                      STUB_COMMIT_LIST=json.dumps(self.commits))
        params.update(env)
        return self.tool("post", "--repo", "octo/demo", "--pr", "7", **params)

    def test_self_on_same_repo_regardless_of_checkout(self):
        self.assertResult(self.post(), 0, "TRUST=self")

    def test_web_flow_committer_is_accepted(self):
        self.commit_row["committer"]["login"] = "web-flow"
        self.assertResult(self.post(), 0, "TRUST=self")
        self.commit_row["committer"]["login"] = "Web-Flow"
        self.assertOther(self.post(), "foreign-committer")

    def test_fork_head_with_own_commit_identities(self):
        self.pull["head"]["repo"]["full_name"] = "contributor/demo"
        self.assertOther(self.post(), "fork-head")

    def test_deleted_head_repo_with_own_commit_identities(self):
        self.pull["head"]["repo"] = None
        self.assertOther(self.post(), "fork-head")

    def test_other_pr_author(self):
        self.pull["user"]["login"] = "bob"
        self.assertOther(self.post(), "author-differs")

    def test_other_commit_author(self):
        self.commits.append(dict(self.commit_row, author={"login": "bob"}))
        self.assertOther(self.post(), "foreign-commit-author")

    def test_null_commit_author(self):
        self.commit_row["author"] = None
        self.assertOther(self.post(), "foreign-commit-author")

    def test_other_committer(self):
        self.commit_row["committer"]["login"] = "bob"
        self.assertOther(self.post(), "foreign-committer")

    def test_null_committer(self):
        self.commit_row["committer"] = None
        self.assertOther(self.post(), "foreign-committer")

    def test_gh_failure(self):
        for command in ("api user", "pulls/7", "commits?per_page=100"):
            with self.subTest(command=command):
                self.assertOther(self.post(STUB_FAIL=command), "gh-failed")

    def test_full_page_cannot_prove_completeness(self):
        self.commits *= 99
        self.assertResult(self.post(), 0, "TRUST=self")
        self.commits.append(self.commit_row)
        self.assertOther(self.post(), "too-many-commits")

    def test_invalid_json_or_shape_fails_closed(self):
        for key, samples in (("STUB_PR_JSON", ("{", "[]", "{}", json.dumps(dict(self.pull, x=float("nan"))))),
                             ("STUB_COMMIT_LIST", ("{", "{}", "[]", "[null]", "[{}]",
                                                   json.dumps([dict(self.commit_row, x=float("inf"))])))):
            for sample in samples:
                with self.subTest(key=key, sample=sample):
                    self.assertOther(self.post(**{key: sample}), "gh-failed")

    def test_empty_or_multiline_login_is_other(self):
        for login in ("", " ", "alice\n", "\nalice", "alice\nTRUST=self"):
            with self.subTest(login=login):
                self.assertOther(self.post(STUB_ME=login), "gh-failed")

    def test_environment_cannot_force_self(self):
        self.pull["user"]["login"] = "bob"
        self.assertOther(self.post(PR_TRUST="self"), "author-differs")

    def test_post_requires_number_and_owner_name(self):
        for args in ([], ["--pr", "7"], ["--repo", "octo/demo"],
                     ["--pr", "+7", "--repo", "octo/demo"],
                     ["--pr", "7", "--repo", "octo/demo/extra"],
                     ["--pr", "7", "--repo", "octo/a?b"]):
            with self.subTest(args=args):
                self.assertEqual(self.tool("post", *args).returncode, 2)


class AuthorPrTests(Base):
    def setUp(self):
        super().setUp()
        self.genv["GIT_ALLOW_PROTOCOL"] = "file"
        self.git("branch", "-M", "main")
        self.write("CLAUDE.md", "upstream instructions\n")
        self.commit("upstream base")
        self.base_sha = self.head()
        self.base_ref = "refs/review/pr-7/base"
        self.upstream = os.path.join(self.tmp, "upstream.git")
        self.git("clone", "-q", "--bare", ".", self.upstream)
        # Git preserves the .git suffix of the canonical fetch URL.
        self.https_rewrite = "url.%s.insteadOf" % self.upstream.removesuffix(".git")
        self.git("config", self.https_rewrite, "https://github.com/octo/demo")
        self.git("checkout", "-qb", "feature/pr")
        self.write("change", "first\n")
        self.commit("first PR commit")
        self.first = self.head()
        self.write("change", "second\n")
        self.commit("PR head")

    def pr(self, **env):
        head = self.head()
        base = {"STUB_PR_LOGIN": "alice", "STUB_ME": "alice",
                "STUB_HEAD": head, "STUB_COMMITS_7": commits_json(
                    (self.first, ["Alice"]), (head.upper(), ["ALICE", "alice"]))}
        base.update(env)
        return self.tool("author", "--pr", "7", **base)

    def test_01_same_login_head_matches(self):
        p = self.pr()
        self.assertResult(p, 0, "TRUST=self")
        self.assertIn("PR_AUTHOR=alice", p.stdout.splitlines())
        self.assertIn("GH_USER=alice", p.stdout.splitlines())

    def test_02_different_login(self):
        p = self.pr(STUB_PR_LOGIN="mallory")
        self.assertOther(p, "author-differs")
        self.assertEqual(p.stdout.splitlines()[:5], [
            "BASE_REPO=octo/demo", "BASE_REF=" + self.base_ref, "BASE_SHA=" + self.base_sha,
            "PR_AUTHOR=mallory", "GH_USER=alice"])

    def test_03_case_only_difference(self):
        self.assertResult(self.pr(STUB_PR_LOGIN="Alice"), 0, "TRUST=self")

    def test_04_pr_login_empty(self):
        p = self.pr(STUB_PR_LOGIN="")
        self.assertOther(p, "login-empty")

    def test_05_both_empty(self):
        p = self.pr(STUB_PR_LOGIN="", STUB_ME="")
        self.assertOther(p, "login-empty")

    def test_05b_me_empty_only(self):
        p = self.pr(STUB_ME="")
        self.assertOther(p, "login-empty")

    def test_06_api_user_fails(self):
        p = self.pr(STUB_FAIL="api user")
        self.assertOther(p, "gh-failed")

    def test_06b_pr_view_fails(self):
        p = self.pr(STUB_FAIL="pr view")
        self.assertOther(p, "gh-failed")

    def test_06c_gh_missing(self):
        os.remove(os.path.join(self.bin, "gh"))
        e = dict(self.genv)
        e["PATH"] = self.bin  # no gh, no git either: cannot start
        p = run([sys.executable, SCRIPT, "author", "--pr", "7"], self.repo, e,
                check=False)
        self.assertOther(p, "gh-failed")

    def test_07_head_mismatch(self):
        p = self.pr(STUB_HEAD="0" * 40)
        self.assertOther(p, "head-mismatch")

    def test_07b_head_empty_is_not_a_match(self):
        p = self.pr(STUB_HEAD="")
        self.assertOther(p, "head-mismatch")

    def test_07c_empty_repo_no_local_head(self):
        empty = os.path.join(self.tmp, "empty")
        os.makedirs(empty)
        run(["git", "init", "-q"], empty, self.genv)
        e = dict(self.genv)
        e["PATH"] = self.bin + os.pathsep + os.environ.get("PATH", "")
        e.update({"STUB_PR_LOGIN": "alice", "STUB_ME": "alice",
                  "STUB_HEAD": ""})
        p = run([sys.executable, SCRIPT, "author", "--pr", "7"], empty, e,
                check=False)
        self.assertOther(p, "gh-failed")

    def test_07d_not_a_git_repo(self):
        plain = os.path.join(self.tmp, "plain")
        os.makedirs(plain)
        e = dict(self.genv)
        e["PATH"] = self.bin + os.pathsep + os.environ.get("PATH", "")
        e["GIT_CEILING_DIRECTORIES"] = self.tmp
        e.update({"STUB_PR_LOGIN": "alice", "STUB_ME": "alice",
                  "STUB_HEAD": ""})
        p = run([sys.executable, SCRIPT, "author", "--pr", "7"], plain, e,
                check=False)
        self.assertOther(p, "gh-failed")

    def test_07e_both_heads_empty_after_successful_lookup(self):
        git = os.path.join(self.bin, "git")
        with open(git, "w") as f:
            f.write("#!/bin/sh\nif [ \"$*\" = 'rev-parse HEAD' ]; then exit 0; fi\n"
                    "exec \"$STUB_REAL_GIT\" \"$@\"\n")
        os.chmod(git, 0o755)
        self.assertOther(self.pr(STUB_HEAD="", STUB_REAL_GIT=shutil.which("git")), "head-mismatch")

    def test_07f_only_each_commits_git_author_must_match(self):
        head_row = (self.head(), ["alice"])

        def run_with_authors(authors):
            return self.pr(STUB_COMMITS_7=commits_json((self.first, authors), head_row))

        self.assertGitAuthorCases(run_with_authors)

    def test_forced_color_env_does_not_break_trusted_pr(self):
        for var in ("CLICOLOR_FORCE", "GH_FORCE_TTY"):
            with self.subTest(var=var):
                self.assertResult(self.pr(**{var: "1"}), 0, "TRUST=self")

    def test_foreign_author_on_middle_or_last_of_three_commits(self):
        self.write("change", "third\n")
        self.commit("third PR commit")
        head = self.head()
        mid = self.git("rev-parse", "HEAD~1").stdout.strip()
        first = self.first
        for logins in (("alice", "mallory", "alice"), ("alice", "alice", "mallory"),
                       ("mallory", "alice", "alice")):
            with self.subTest(logins=logins):
                rows = commits_json((first, [logins[0]]), (mid, [logins[1]]),
                                    (head, [logins[2]]))
                self.assertOther(self.pr(STUB_COMMITS_7=rows), "foreign-commit-author")
        ok = commits_json((first, ["alice"]), (mid, ["alice"]), (head, ["alice"]))
        self.assertResult(self.pr(STUB_COMMITS_7=ok), 0, "TRUST=self")

    def test_malformed_commit_responses_are_untrusted(self):
        head = self.head()
        head_row = {"oid": head, "authors": [{"login": "alice"}]}
        for raw in ("", "not json", "[]", "{}", '{"commits": {}}',
                    '{"commits": {"x": 1}}', "[" * 100000, '{"commits": []}',
                    '{"commits": ["x"]}', json.dumps({"commits": ["x", head_row]}),
                    json.dumps({"commits": [head_row], "invalid": float("nan")}),
                    commits_json((head, [123])), commits_json((123, ["alice"])),
                    commits_json((123, ["alice"]), (head, ["alice"]))):
            with self.subTest(raw=raw):
                self.assertOther(self.pr(STUB_COMMITS_7=raw), "foreign-commit-author")
        for commit in ({"oid": head}, {"oid": head, "authors": {}},
                       {"oid": head, "authors": {"login": "alice"}},
                       {"oid": head, "authors": ["alice"]}, {"oid": head, "authors": [{}]},
                       {"authors": [{"login": "alice"}]}):
            with self.subTest(commit=commit):
                raw = json.dumps({"commits": [commit]})
                self.assertOther(self.pr(STUB_COMMITS_7=raw), "foreign-commit-author")

    def test_07g_commits_gh_failure(self):
        p = self.pr(STUB_FAIL="--json commits")
        self.assertOther(p, "foreign-commit-author")
        self.assertIn("pr_trust: gh pr view exited 1", p.stderr.splitlines())

    def test_full_commit_page_is_untrusted(self):
        for count in (100, 101):
            with self.subTest(count=count):
                rows = [("%040x" % n, ["alice"]) for n in range(count - 1)]
                rows.append((self.head(), ["alice"]))
                self.assertOther(self.pr(STUB_COMMITS_7=commits_json(*rows)), "too-many-commits")

    def test_commit_list_head_must_match_even_when_oids_match(self):
        commits = commits_json((self.head(), ["alice"]), (self.first, ["alice"]))
        self.assertOther(self.pr(STUB_COMMITS_7=commits), "head-mismatch")

    def test_reported_commit_set_must_match_git(self):
        head_row = (self.head(), ["alice"])
        for rows in ([head_row], [("0" * 40, ["alice"]), (self.first, ["alice"]), head_row]):
            with self.subTest(rows=rows):
                self.assertOther(self.pr(STUB_COMMITS_7=commits_json(*rows)), "commit-range-mismatch")

    def assertBaseFetchFailed(self, p):
        self.assertOther(p, "base-fetch-failed")
        self.assertFalse(any(line.startswith("BASE_") for line in p.stdout.splitlines()), p.stdout)

    def test_missing_upstream_branch_even_if_a_local_branch_matches(self):
        self.git("branch", "other", self.base_sha)
        self.assertBaseFetchFailed(self.pr(STUB_BASE="other"))

    def test_fork_origin_does_not_supply_the_base_or_its_instructions(self):
        fork = os.path.join(self.tmp, "fork")
        self.git("clone", "-q", ".", fork)
        # Using the fork's merge base would drop the first PR commit.
        self.git("-C", fork, "checkout", "-qB", "main", self.first)
        with open(os.path.join(fork, "CLAUDE.md"), "w") as f:
            f.write("fork instructions\n")
        self.git("-C", fork, "-c", "user.name=Fork", "-c", "user.email=fork@example.com",
                 "commit", "-qam", "fork rules")
        self.git("remote", "add", "origin", fork)
        self.git("fetch", "-q", "origin", "main:refs/remotes/origin/main")
        self.assertNotEqual(self.git("rev-parse", "refs/remotes/origin/main").stdout.strip(), self.base_sha)

        p = self.pr()
        self.assertResult(p, 0, "TRUST=self")
        self.assertEqual(p.stdout.splitlines()[:3], [
            "BASE_REPO=octo/demo", "BASE_REF=" + self.base_ref, "BASE_SHA=" + self.base_sha])
        out = os.path.join(self.tmp, "instructions")
        p = self.tool("instructions", "--base", self.base_ref, "--out", out, "--scope", "committed")
        self.assertResult(p, 0, "BASE_INSTRUCTION=CLAUDE.md")
        with open(os.path.join(out, "CLAUDE.md")) as f:
            self.assertEqual(f.read(), "upstream instructions\n")

    def test_matching_remote_is_used_as_configured(self):
        self.git("config", "--unset", self.https_rewrite)
        self.git("config", "url.%s.insteadOf" % os.path.join(self.tmp, "missing"),
                 "https://github.com/octo/demo.git")
        for url in ("git@github.com:octo/demo.git", "GitHub.com:Octo/Demo",
                    "ssh://git@GITHUB.COM:2222/OCTO/demo.git/", "ssh://github.com/octo/demo",
                    "https://GitHub.com/OCTO/demo/"):
            with self.subTest(url=url):
                self.git("config", "remote.upstream.url", url)
                self.git("config", "url.%s.insteadOf" % self.upstream, url)
                self.assertResult(self.pr(), 0, "TRUST=self")

    def test_similar_remote_name_is_not_a_match(self):
        self.git("remote", "add", "origin", "https://github.com/octo/demo-fork")
        self.assertResult(self.pr(), 0, "TRUST=self")

    def test_failed_fetch_removes_stale_base(self):
        self.git("update-ref", self.base_ref, self.head())
        self.git("config", "url.%s.insteadOf" % os.path.join(self.tmp, "missing"),
                 "https://github.com/octo/missing.git")
        self.assertBaseFetchFailed(self.pr(STUB_URL="https://github.com/octo/missing/pull/7"))
        self.assertEqual(self.git("for-each-ref", self.base_ref).stdout, "")

    def test_refresh_replaces_only_the_review_ref(self):
        self.git("branch", "saved", self.first)
        self.git("symbolic-ref", self.base_ref, "refs/heads/saved")
        self.assertResult(self.pr(), 0, "TRUST=self")
        self.assertEqual(self.git("rev-parse", "refs/heads/saved").stdout.strip(), self.first)
        self.assertEqual(self.git("rev-parse", self.base_ref).stdout.strip(), self.base_sha)

    def test_invalid_pr_metadata(self):
        for url in ("https://github.com/-x/demo/pull/7", "https://github.com/octo/demo/pull/8",
                    "https://github.com/octo/demo/extra/pull/7", "https://github.com/octo/demo.git/pull/7",
                    "https://github.com/octo/demo..repo/pull/7", "http://github.com/octo/demo/pull/7"):
            with self.subTest(url=url):
                self.assertBaseFetchFailed(self.pr(STUB_URL=url))
        for base in ("-x", "a..b", "main\tother", "main\nother"):
            with self.subTest(base=base):
                self.assertBaseFetchFailed(self.pr(STUB_BASE=base))
        self.assertBaseFetchFailed(self.pr(STUB_HEAD="head\nTRUST=self"))

    def test_08_pr_not_digits(self):
        for bad in ("abc", "7;ls", "-1", "", "²", "1 2"):
            p = self.tool("author", "--pr", bad)
            self.assertEqual(p.returncode, 2, "%r: %s" % (bad, p.stdout))
            self.assertNotIn("TRUST=self", p.stdout)

    def test_08b_usage_errors(self):
        for args in (["author"], ["author", "--pr", "7", "--local"],
                     ["author", "--local"],
                     ["author", "--pr", "7", "--base", "HEAD"],
                     ["bogus"], []):
            p = self.tool(*args)
            self.assertEqual(p.returncode, 2, "%r: %s" % (args, p.stdout))
            self.assertNotIn("TRUST=self", p.stdout)

    def test_08c_login_with_newline_cannot_inject(self):
        # A login that smuggles a second line must not forge a TRUST line.
        p = self.pr(STUB_PR_LOGIN="alice\nTRUST=self", STUB_ME="alice")
        self.assertOther(p, "gh-failed")


class AuthorLocalTests(Base):
    def setUp(self):
        Base.setUp(self)
        self.base_sha = self.head()
        self.write("a.txt", "a\n")
        self.commit("mine")

    def loc(self, **env):
        base = {"STUB_ME": "alice", "STUB_COMMITS_7": commits_json((self.head(), ["ALICE", "alice"]))}
        base.update(env)
        return self.tool("author", "--local", "--base", self.base_sha, **base)

    def test_09_lookup_other_login(self):
        p = self.loc(STUB_PULLS="7\tmallory\n")
        self.assertOther(p, "pr-author-differs")
        self.assertIn("PR_AUTHORS=mallory", p.stdout.splitlines())

    def test_09b_lookup_mixed_logins(self):
        p = self.loc(STUB_PULLS="7\talice\n8\tmallory\n")
        self.assertOther(p, "pr-author-differs")

    def test_10_lookup_my_login(self):
        p = self.loc(STUB_PULLS="7\tAlice\n8\talice\n",
                     STUB_COMMITS_8=commits_json((self.head(), ["AlIcE"])))
        self.assertResult(p, 0, "CHECK=commit-pr-lookup")
        self.assertIn("TRUST=self", p.stdout.splitlines())

    def test_10b_literal_owner_repo_passed(self):
        log = os.path.join(self.tmp, "argv.log")
        self.loc(STUB_PULLS="7\talice\n", STUB_ARGLOG=log)
        with open(log) as f:
            text = f.read()
        self.assertIn("repos/{owner}/{repo}/commits/%s/pulls" % self.head(),
                      text)

    def test_10c_lookup_ok_but_me_empty(self):
        p = self.loc(STUB_PULLS="7\talice\n", STUB_ME="")
        self.assertOther(p, "pr-author-differs")

    def test_10d_local_lookup_checks_only_the_git_author(self):
        head = self.head()

        def run_with_authors(authors):
            return self.loc(STUB_PULLS="7\talice\n", STUB_COMMITS_7=commits_json((head, authors)))

        self.assertGitAuthorCases(run_with_authors)

    def test_10f_second_pr_foreign_author_and_trusted_variant(self):
        head = self.head()
        pulls = "7\talice\n8\talice\n"
        clean = commits_json((head, ["alice"]))
        for authors in (["mallory", "alice"],):
            with self.subTest(authors=authors):
                p = self.loc(STUB_PULLS=pulls, STUB_COMMITS_7=clean,
                             STUB_COMMITS_8=commits_json((head, authors)))
                self.assertOther(p, "foreign-commit-author")
        p = self.loc(STUB_PULLS=pulls, STUB_COMMITS_7=clean,
                     STUB_COMMITS_8=commits_json((head, ["alice", "claude"])))
        self.assertResult(p, 0, "TRUST=self")

    def test_10e_commits_gh_failure(self):
        p = self.loc(STUB_PULLS="7\talice\n8\talice\n", STUB_COMMITS_8=commits_json((self.head(), ["alice"])),
                     STUB_FAIL="pr view 8 --json commits")
        self.assertOther(p, "foreign-commit-author")

    def test_local_range_must_be_covered_by_the_union_of_prs(self):
        first = self.head()
        self.write("b.txt", "b\n")
        self.commit("second")
        second = self.head()
        self.write("c.txt", "c\n")
        self.commit("third")
        head_row = (self.head(), ["alice"])
        prs = {"STUB_PULLS": "7\talice\n8\talice\n",
               "STUB_COMMITS_7": commits_json((self.base_sha, ["alice"]), (first, ["alice"]), head_row),
               "STUB_COMMITS_8": commits_json((second, ["alice"]), head_row)}
        self.assertResult(self.loc(**prs), 0, "TRUST=self")
        prs["STUB_COMMITS_8"] = commits_json(head_row)
        self.assertOther(self.loc(**prs), "commit-range-mismatch")

    def test_each_pr_list_must_end_at_local_head(self):
        p = self.loc(STUB_PULLS="7\talice\n8\talice\n", STUB_COMMITS_8=commits_json((self.base_sha, ["alice"])))
        self.assertOther(p, "head-mismatch")

    def test_99_commits_per_pr_is_allowed_but_one_capped_list_is_untrusted(self):
        head_row = (self.head(), ["alice"])
        first = [("%040x" % n, ["alice"]) for n in range(98)] + [head_row]
        second = [("%040x" % n, ["alice"]) for n in range(98, 196)] + [head_row]
        prs = {"STUB_PULLS": "7\talice\n8\talice\n",
               "STUB_COMMITS_7": commits_json(*first), "STUB_COMMITS_8": commits_json(*second)}
        self.assertResult(self.loc(**prs), 0, "TRUST=self")
        prs["STUB_COMMITS_8"] = commits_json((self.base_sha, ["alice"]), *second)
        self.assertOther(self.loc(**prs), "too-many-commits")

    def test_local_lookup_with_unavailable_range_is_untrusted(self):
        p = self.tool("author", "--local", "--base", "no-such-ref", STUB_PULLS="7\talice\n",
                      STUB_ME="alice", STUB_COMMITS_7=commits_json((self.head(), ["alice"])))
        self.assertOther(p, "commit-range-mismatch")

    def test_11_lookup_fails_emails_match(self):
        p = self.loc(STUB_FAIL="/pulls")
        self.assertResult(p, 0, "CHECK=email-heuristic")
        self.assertIn("TRUST=self", p.stdout.splitlines())

    def test_11b_email_case_insensitive(self):
        self.git("config", "user.email", "ME@Example.com")
        p = self.loc(STUB_FAIL="/pulls")
        self.assertResult(p, 0, "TRUST=self")

    def test_11c_zero_commits_is_self(self):
        p = self.tool("author", "--local", "--base", "HEAD",
                      STUB_FAIL="/pulls", STUB_ME="alice")
        self.assertResult(p, 0, "CHECK=email-heuristic")
        self.assertIn("TRUST=self", p.stdout.splitlines())

    def test_11d_api_user_fails_uses_heuristic(self):
        p = self.loc(STUB_PULLS="7\tmallory\n", STUB_FAIL="api user")
        self.assertResult(p, 0, "CHECK=email-heuristic")

    def test_12_lookup_empty_foreign_email(self):
        self.write("b.txt", "b\n")
        self.commit("theirs", "user.email=x@y.z")
        p = self.loc(STUB_PULLS="")
        self.assertOther(p, "foreign-commit-email")
        self.assertIn("CHECK=email-heuristic", p.stdout.splitlines())

    def test_12b_empty_author_email_is_foreign(self):
        # A commit with an empty author email must not be skipped.
        self.write("c.txt", "c\n")
        self.git("add", "-A")
        env = dict(self.genv)
        env.update({"GIT_AUTHOR_EMAIL": "", "GIT_COMMITTER_EMAIL": "me@example.com"})
        run(["git", "commit", "-q", "-m", "noemail"], self.repo, env)
        out = self.git("log", "--format=%ae", "-1").stdout
        self.assertEqual(out.strip(), "")
        p = self.loc(STUB_PULLS="")
        self.assertOther(p, "foreign-commit-email")

    def test_12c_foreign_among_many(self):
        self.write("b.txt", "b\n")
        self.commit("theirs", "user.email=x@y.z")
        self.write("d.txt", "d\n")
        self.commit("mine again")
        p = self.loc(STUB_FAIL="/pulls")
        self.assertOther(p, "foreign-commit-email")

    def test_13_no_user_email(self):
        self.git("config", "--unset", "user.email")
        p = self.loc(STUB_PULLS="")
        self.assertOther(p, "no-user-email")

    def test_13b_bad_base_ref(self):
        p = self.tool("author", "--local", "--base", "no-such-ref",
                      STUB_FAIL="/pulls", STUB_ME="alice")
        self.assertOther(p, "git-failed")

    def test_13c_base_ref_looks_like_option(self):
        p = self.tool("author", "--local", "--base", "--output=" + os.path.join(self.tmp, "pwn"),
                      STUB_FAIL="/pulls", STUB_ME="alice")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "pwn")))
        self.assertNotIn("TRUST=self", p.stdout)

    def test_13d_no_head_commit(self):
        empty = os.path.join(self.tmp, "empty")
        os.makedirs(empty)
        run(["git", "init", "-q"], empty, self.genv)
        e = dict(self.genv)
        e["PATH"] = self.bin + os.pathsep + os.environ.get("PATH", "")
        e["STUB_ME"] = "alice"
        e["STUB_PULLS"] = "7\talice\n"
        p = run([sys.executable, SCRIPT, "author", "--local", "--base", "HEAD"],
                empty, e, check=False)
        self.assertOther(p, "git-failed")

    def test_13e_option_like_base_with_equals(self):
        target = os.path.join(self.tmp, "x")
        p = self.tool("author", "--local", "--base=--output=" + target,
                      STUB_FAIL="/pulls", STUB_ME="alice")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertFalse(os.path.exists(target))
        self.assertIn("--base must not start with '-'", p.stderr)


class InstructionsTests(Base):
    def setUp(self):
        Base.setUp(self)
        self.write("CLAUDE.md", "base text\n")
        self.write("sub/AGENTS.md", "agents base\n")
        self.write("docs/GEMINI.md", "gemini base\n")
        self.write(".claude/rules/old.md", "old rule\n")
        self.commit("base")
        self.base_sha = self.head()
        self.write("CLAUDE.md", "head text\n")
        self.write(".claude/rules/x.md", "new rule\n")
        self.write("README.md", "changed readme\n")
        self.commit("head")
        self.out = os.path.join(self.tmp, "out")

    def ins(self, ref=None, out=None, scope="worktree", cwd=None):
        return self.tool("instructions", "--base", ref or self.base_sha,
                         "--out", out or self.out, "--scope", scope, cwd=cwd)

    def test_scope_is_required_and_must_be_known(self):
        for args in ([], ["--scope", "unknown"]):
            with self.subTest(args=args):
                p = self.tool("instructions", "--base", self.base_sha, "--out", self.out, *args)
                self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
                self.assertIn("--scope", p.stderr)
                self.assertFalse(os.path.exists(self.out))

    def prepare_scope_changes(self):
        self.git("branch", "-M", "main")
        self.git("checkout", "-qb", "feature/scope")
        self.write("docs/GEMINI.md", "committed\n")
        self.commit("committed instructions")
        self.write("CLAUDE.md", "staged\n")
        self.git("add", "CLAUDE.md")
        self.write("sub/AGENTS.md", "unstaged\n")
        self.write(".claude/rules/new.md", "untracked\n")
        self.write(".gitignore", ".claude/rules/ignored.md\n")
        self.write(".claude/rules/ignored.md", "ignored\n")

    def changed_instructions(self, scope):
        p = self.ins(ref="main", out=os.path.join(self.tmp, scope), scope=scope,
                     cwd=os.path.join(self.repo, "sub"))
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        return {line.removeprefix("CHANGED_INSTRUCTION=") for line in p.stdout.splitlines()
                if line.startswith("CHANGED_INSTRUCTION=")}

    def test_changed_instructions_by_scope(self):
        self.prepare_scope_changes()
        self.write(".claude/rules/credentials.md", "untracked\n")
        committed = {"docs/GEMINI.md"}
        worktree = committed | {"CLAUDE.md", "sub/AGENTS.md"}
        untracked = worktree | {".claude/rules/new.md", ".claude/rules/credentials.md"}
        for scope, expected in (("committed", committed), ("worktree", worktree), ("untracked", untracked)):
            with self.subTest(scope=scope):
                self.assertEqual(self.changed_instructions(scope), expected)

    def test_untracked_scope_matches_detect_mode_file_list(self):
        self.prepare_scope_changes()
        script = os.path.join(HERE, "detect-mode.sh")
        # detect-mode uses absolute /tmp templates. Keep its artifacts in this fixture.
        mktemp = shutil.which("mktemp")
        if mktemp is None:
            self.skipTest("detect-mode.sh requires mktemp")
        shim = os.path.join(self.bin, "mktemp")
        with open(shim, "w") as f:
            f.write('#!/bin/sh\nexec "$REAL_MKTEMP" "$TMPDIR/${1##*/}"\n')
        os.chmod(shim, 0o755)
        env = dict(self.genv, PATH=self.bin + os.pathsep + os.environ["PATH"],
                   TMPDIR=self.tmp, REAL_MKTEMP=mktemp)
        try:
            p = run(["bash", script, "--base", "main", "--include-untracked"], self.repo, env, check=False)
        except OSError as exc:
            self.skipTest("cannot run detect-mode.sh in the fixture: %s" % exc)
        if p.returncode in (126, 127) or (p.returncode and any(
                msg in p.stderr for msg in ("Operation not permitted", "Permission denied"))):
            self.skipTest("detect-mode.sh exited %d in the fixture: %s" % (p.returncode, p.stderr.strip()))
        self.assertEqual(p.returncode, 0, p.stderr)
        values = dict(line.split("=", 1) for line in p.stdout.splitlines())
        self.assertEqual(values["MODE"], "local")
        is_instruction = runpy.run_path(SCRIPT)["is_instruction"]
        with open(values["FILES_FILE"]) as f:
            paths = {path for path in f.read().splitlines() if is_instruction(path)}
        self.assertEqual(self.changed_instructions("untracked"), paths)

    def test_14_base_and_changed(self):
        p = self.ins()
        self.assertResult(p, 0, "BASE_INSTRUCTION=CLAUDE.md")
        lines = p.stdout.splitlines()
        self.assertIn("BASE_INSTRUCTION=sub/AGENTS.md", lines)
        self.assertIn("BASE_INSTRUCTION=docs/GEMINI.md", lines)
        self.assertIn("BASE_INSTRUCTION=.claude/rules/old.md", lines)
        self.assertIn("CHANGED_INSTRUCTION=CLAUDE.md", lines)
        self.assertIn("CHANGED_INSTRUCTION=.claude/rules/x.md", lines)
        self.assertNotIn("BASE_INSTRUCTION=.claude/rules/x.md", lines)
        with open(os.path.join(self.out, "CLAUDE.md")) as f:
            text = f.read()
        self.assertIn("base text", text)
        self.assertNotIn("head text", text)
        self.assertTrue(os.path.exists(os.path.join(self.out, "sub", "AGENTS.md")))
        self.assertFalse(os.path.exists(os.path.join(self.out, ".claude", "rules", "x.md")))

    def test_14b_instructions_from_subdirectory(self):
        p = self.tool("instructions", "--base", self.base_sha, "--out", self.out, "--scope", "worktree",
                      cwd=os.path.join(self.repo, "sub"))
        self.assertResult(p, 0, "BASE_INSTRUCTION=CLAUDE.md")
        with open(os.path.join(self.out, "CLAUDE.md")) as f:
            self.assertEqual(f.read(), "base text\n")

    def test_14c_uncommitted_instruction_changes(self):
        self.write("CLAUDE.md", "unstaged\n")
        self.write("AGENTS.md", "untracked\n")
        self.write("sub/AGENTS.md", "staged only\n")
        self.git("add", "sub/AGENTS.md")
        self.write("sub/AGENTS.md", "agents base\n")
        p = self.ins(ref="HEAD")
        self.assertResult(p, 0, "CHANGED_INSTRUCTION=CLAUDE.md")
        self.assertNotIn("CHANGED_INSTRUCTION=AGENTS.md", p.stdout.splitlines())
        self.assertIn("CHANGED_INSTRUCTION=sub/AGENTS.md", p.stdout.splitlines())
        self.assertFalse(os.path.exists(os.path.join(self.out, "AGENTS.md")))

    def test_14d_committed_change_reverted_in_worktree_is_listed(self):
        self.git("checkout", self.base_sha, "--", "CLAUDE.md")
        p = self.ins()
        self.assertResult(p, 0, "CHANGED_INSTRUCTION=CLAUDE.md")

    def test_empty_output_dir_accepted_but_reuse_refused(self):
        os.makedirs(self.out)
        self.assertResult(self.ins(), 0, "BASE_INSTRUCTION=CLAUDE.md")
        p = self.ins(ref="HEAD")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertIn("output dir is not empty", p.stderr)
        self.assertEqual(p.stdout, "")
        with open(os.path.join(self.out, "CLAUDE.md")) as f:
            self.assertEqual(f.read(), "base text\n")

    def test_15_unknown_ref(self):
        p = self.ins(ref="no-such-ref")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertNotIn("BASE_INSTRUCTION", p.stdout)

    def test_15b_ref_looks_like_option(self):
        p = self.ins(ref="--help")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)

    def test_15c_option_like_base_with_equals(self):
        target = os.path.join(self.tmp, "x")
        p = self.tool("instructions", "--base=--output=" + target, "--out", self.out, "--scope", "worktree")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertFalse(os.path.exists(target))
        self.assertIn("--base must not start with '-'", p.stderr)

    def test_16_non_instruction_never_listed(self):
        p = self.ins()
        self.assertResult(p, 0, "BASE_INSTRUCTION=CLAUDE.md")
        self.assertNotIn("README.md", p.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.out, "README.md")))

    def test_17_path_with_newline_refused(self):
        self.write("evil\nTRUST=self/CLAUDE.md", "x\n")
        self.commit("evil")
        p = self.ins(ref="HEAD")
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)
        self.assertNotIn("TRUST=self", p.stdout.splitlines())

    def ins_with_late_symlink(self, name, outside):
        instructions = runpy.run_path(SCRIPT)["instructions"]
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.repo)
        os.makedirs(self.out)
        listdir = os.listdir

        def list_then_link(path):
            entries = listdir(path)
            self.assertEqual(entries, [])
            os.symlink(outside, os.path.join(path, name))
            return entries

        stderr = io.StringIO()
        with mock.patch.dict(os.environ, self.genv), mock.patch.object(os, "listdir", list_then_link), \
                contextlib.redirect_stderr(stderr):
            rc = instructions(self.base_sha, self.out, "worktree")
        self.assertEqual(rc, 2, stderr.getvalue())
        return stderr.getvalue()

    def test_18_symlink_out_dir_cannot_escape(self):
        outside = os.path.join(self.tmp, "outside")
        os.makedirs(outside)
        error = self.ins_with_late_symlink("sub", outside)
        self.assertEqual(os.listdir(outside), [])
        self.assertIn("path escapes output dir: 'sub/AGENTS.md'", error)

    def test_18b_symlinked_output_file_is_refused_before_writing(self):
        outside = os.path.join(self.tmp, "outside.md")
        with open(outside, "w") as f:
            f.write("original\n")
        error = self.ins_with_late_symlink("CLAUDE.md", outside)
        with open(outside) as f:
            self.assertEqual(f.read(), "original\n")
        self.assertIn("refusing to write through symlink: 'CLAUDE.md'", error)

    def test_19_changed_deleted_instruction_listed(self):
        self.git("rm", "-q", "sub/AGENTS.md")
        self.commit("rm")
        p = self.ins()
        self.assertResult(p, 0, "CHANGED_INSTRUCTION=sub/AGENTS.md")

    def test_20_head_without_merge_base_fails(self):
        self.git("checkout", "-q", "--orphan", "other")
        self.git("rm", "-rfq", ".")
        self.write("z.txt", "z\n")
        self.commit("orphan")
        p = self.ins(ref=self.base_sha)
        self.assertEqual(p.returncode, 2, p.stdout + p.stderr)


if __name__ == "__main__":
    unittest.main()
