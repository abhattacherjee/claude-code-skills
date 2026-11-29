#!/usr/bin/env python3
"""pr_trust.py - author trust check and base-ref instruction files.

Subcommands:
  author --pr <N>                 Is PR <N> mine, and is my checkout its head?
  author --local --base <ref>     Are the commits on top of <ref> mine?
  post --pr <N> --repo OWNER/NAME Is it safe to post the full exchange on this PR?
  instructions --base <ref> --out <dir> --scope committed|worktree|untracked
                                  Write the base ref's CLAUDE.md, AGENTS.md,
                                  GEMINI.md and .claude/rules/* files to <dir>
                                  and list the ones the diff changes.

Every KEY=VALUE line goes to stdout. Human messages go to stderr.
After fetching the PR target, author --pr prints BASE_REPO=<owner>/<repo>,
BASE_REF=refs/review/pr-<N>/base and BASE_SHA=<commit> before the trust verdict.
REASON=base-fetch-failed means the PR base could not be validated or fetched.

Exit codes:
  author, post:  0 = TRUST=self, 3 = TRUST=other, 2 = usage error
  instructions:  0 = ok, 2 = any error

Security gate: anything unclear, failing or unexpected ends as TRUST=other
(exit 3). TRUST=self is printed only after every check passed.

Runs `gh` and `git` from PATH in the current directory's repo.
"""
import argparse
import json
import os
import posixpath
import re
import subprocess
import sys

TIMEOUT = 120
INSTRUCTION_NAMES = ("CLAUDE.md", "AGENTS.md", "GEMINI.md")
RULES_PREFIX = ".claude/rules/"


class CmdError(Exception):
    """A gh or git call failed, timed out or could not start."""


def gh_env():
    """Environment for gh: forced color wraps --json output in ANSI escapes."""
    return {k: v for k, v in os.environ.items()
            if k not in ("CLICOLOR_FORCE", "GH_FORCE_TTY")}


def run(argv, **kwargs):
    """Run an argument list (never a shell); return stdout text or raise."""
    return run_bytes(argv, **kwargs).decode("utf-8", "replace")


def run_bytes(argv, *, env=None, ok=(0,)):
    try:
        p = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=TIMEOUT, env=gh_env() if env is None else env)
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        raise CmdError("%s: %s" % (argv[0], exc))
    if p.returncode not in ok:
        raise CmdError("%s exited %d" % (" ".join(argv[:3]), p.returncode))
    return p.stdout


def emit(*lines):
    for line in lines:
        sys.stdout.write(line + "\n")
    sys.stdout.flush()


def other(reason):
    emit("TRUST=other", "REASON=" + reason)
    return 3


def single_line(value):
    """True when value is one printable line (safe to print as KEY=VALUE)."""
    return not re.search(r"[\x00-\x1f\x7f\x85\u2028\u2029]", value)


# ---------------------------------------------------------------- author

class Untrusted(Exception):
    """A trust check failed with a specific REASON."""


def verified_commit_oids(pr, me, head):
    try:
        raw = run(["gh", "pr", "view", pr, "--json", "commits"])
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        raise Untrusted("foreign-commit-author")

    def reject_constant(value):
        # Python's JSON decoder otherwise accepts NaN and infinities.
        raise Untrusted("foreign-commit-author")

    try:
        data = json.loads(raw, parse_constant=reject_constant)
    except (ValueError, RecursionError):
        raise Untrusted("foreign-commit-author")
    if not isinstance(data, dict):
        raise Untrusted("foreign-commit-author")
    commits = data.get("commits")
    if not isinstance(commits, list) or not commits:
        raise Untrusted("foreign-commit-author")
    # gh caps this field at 100. A full page cannot prove the list is complete.
    if len(commits) >= 100:
        raise Untrusted("too-many-commits")

    def commit_oid(commit):
        if not isinstance(commit, dict) or not isinstance(commit.get("oid"), str):
            raise Untrusted("foreign-commit-author")
        return commit["oid"].lower()

    if commit_oid(commits[-1]) != head.lower():
        raise Untrusted("head-mismatch")
    oids = set()
    for commit in commits:
        oid = commit_oid(commit)
        # GitHub lists the git author first. Co-author trailers do not count toward trust.
        authors = commit.get("authors")
        if not isinstance(authors, list) or not authors or not isinstance(authors[0], dict):
            raise Untrusted("foreign-commit-author")
        login = authors[0].get("login")
        if (not isinstance(login, str) or not login or not single_line(login)
                or login.lower() != me.lower()):
            raise Untrusted("foreign-commit-author")
        if not re.fullmatch(r"[0-9a-f]{40}(?:[0-9a-f]{24})?", oid):
            raise Untrusted("commit-range-mismatch")
        oids.add(oid)
    return oids


def local_commit_oids(base):
    try:
        commits = run(["git", "rev-list", base + "..HEAD", "--"])
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        raise Untrusted("commit-range-mismatch")
    return set(commits.lower().splitlines())


def base_fetch_url(host, owner, repo):
    # Match the configured URL before Git expands any insteadOf rewrite.
    hostname = re.escape(host)
    path = re.escape(f"{owner}/{repo}") + r"(?:\.git)?"
    user = r"(?:[a-z0-9._+-]+@)?"
    remote = re.compile(
        rf"(?:(?:https://{hostname}|ssh://{user}{hostname}(?::[0-9]+)?)/{path}/?"
        rf"|{user}{hostname}:{path})", re.IGNORECASE | re.ASCII)
    entries = run(["git", "config", "--null", "--get-regexp", r"^remote\..*\.url$"],
                  ok=(0, 1))  # 1 means there were no matching keys.
    for entry in entries.split("\0"):
        _, _, url = entry.partition("\n")
        if remote.fullmatch(url):
            return url
    return f"https://{host}/{owner}/{repo}.git"


def fetch_pr_base(pr, base, url):
    match = re.fullmatch(
        r"https://(?P<host>[A-Za-z0-9.-]+)/(?P<owner>[A-Za-z0-9][A-Za-z0-9-]*)/"
        r"(?P<repo>[A-Za-z0-9_][A-Za-z0-9._-]*)/pull/(?P<num>[0-9]+)", url)
    if not match or match["num"] != pr:
        raise Untrusted("base-fetch-failed")
    owner, repo = match["owner"], match["repo"]
    if repo.lower().endswith(".git") or ".." in repo or base.startswith("-"):
        raise Untrusted("base-fetch-failed")
    ref = f"refs/review/pr-{pr}/base"
    run(["git", "check-ref-format", "--branch", base])
    fetch_url = base_fetch_url(match["host"], owner, repo)
    run(["git", "update-ref", "--no-deref", "-d", ref], ok=(0, 1))
    # Only exit 1 confirms that the old ref no longer resolves.
    run(["git", "rev-parse", "--verify", "--quiet", ref], ok=(1,))
    run(["git", "fetch", "--no-tags", "--no-recurse-submodules", "-q", "--",
         fetch_url, f"+refs/heads/{base}:{ref}"], env=dict(os.environ, GIT_TERMINAL_PROMPT="0"))
    sha = run(["git", "rev-parse", "--verify", "--quiet", ref + "^{commit}"]).removesuffix("\n")
    if not re.fullmatch(r"[0-9a-f]{40}(?:[0-9a-f]{24})?", sha):
        raise Untrusted("base-fetch-failed")
    emit(f"BASE_REPO={owner}/{repo}", "BASE_REF=" + ref, "BASE_SHA=" + sha)
    return ref


def author_pr(pr):
    try:
        pr_login = run(["gh", "pr", "view", pr, "--json", "author",
                        "--jq", ".author.login"]).strip()
        refs = run(["gh", "pr", "view", pr, "--json", "headRefOid,baseRefName,url",
                    "--jq", "[.headRefOid, .baseRefName, .url] | @tsv"])
        me = run(["gh", "api", "user", "--jq", ".login"]).strip()
        local_head = run(["git", "rev-parse", "HEAD"]).strip()
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        return other("gh-failed")
    fields = refs.removesuffix("\n").split("\t")
    if len(fields) != 3 or not all(single_line(field) for field in fields):
        return other("base-fetch-failed")
    head, base, url = fields
    try:
        base_ref = fetch_pr_base(pr, base, url)
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        return other("base-fetch-failed")
    # A value with a newline could forge KEY=VALUE lines; refuse it unprinted.
    if not (single_line(pr_login) and single_line(me) and single_line(local_head)):
        return other("gh-failed")
    emit("PR_AUTHOR=" + pr_login, "GH_USER=" + me)
    if not pr_login or not me:
        return other("login-empty")
    if pr_login.lower() != me.lower():
        return other("author-differs")
    # Both heads must be present: "" == "" must never count as a match.
    if not head or not local_head or head.lower() != local_head.lower():
        return other("head-mismatch")
    oids = verified_commit_oids(pr, me, local_head)
    try:
        merge_base = run(["git", "merge-base", "HEAD", base_ref]).strip()
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        return other("commit-range-mismatch")
    if oids != local_commit_oids(merge_base):
        return other("commit-range-mismatch")
    emit("TRUST=self")
    return 0


def author_local(base):
    try:
        sha = run(["git", "rev-parse", "HEAD"]).strip()
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        return other("git-failed")
    if not sha or not single_line(sha):
        return other("git-failed")
    try:
        me = run(["gh", "api", "user", "--jq", ".login"]).strip()
        pulls = run(["gh", "api",
                     "repos/{owner}/{repo}/commits/%s/pulls" % sha,
                     "--jq", ".[] | [.number, .user.login] | @tsv"])
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        pulls = ""
    if pulls:
        numbers = []
        logins = []
        for row in pulls.removesuffix("\n").split("\n"):
            number, _, login = row.partition("\t")
            if not re.fullmatch(r"[0-9]+", number):
                return other("foreign-commit-author")
            numbers.append(number)
            logins.append(login)
        if not all(single_line(x) for x in logins) or not single_line(me):
            return other("pr-author-differs")
        emit("PR_AUTHORS=" + ",".join(logins))
        if not me or any(x.lower() != me.lower() for x in logins):
            return other("pr-author-differs")
        oids = set()
        for pr in numbers:
            oids.update(verified_commit_oids(pr, me, sha))
        if not local_commit_oids(base).issubset(oids):
            return other("commit-range-mismatch")
        emit("TRUST=self", "CHECK=commit-pr-lookup")
        return 0
    emit("CHECK=email-heuristic")
    try:
        log = run(["git", "log", "--format=%ae", base + "..HEAD"])
    except CmdError as exc:
        sys.stderr.write("pr_trust: %s\n" % exc)
        return other("git-failed")
    try:
        mine = run(["git", "config", "user.email"]).strip()
    except CmdError:
        return other("no-user-email")
    if not mine:
        return other("no-user-email")
    # One line per commit. An empty line is a commit with an empty author
    # email: keep it, so it counts as foreign.
    emails = log.split("\n")
    if emails and emails[-1] == "":
        emails.pop()
    for email in emails:
        if email.strip().lower() != mine.lower():
            return other("foreign-commit-email")
    emit("TRUST=self")
    return 0


# ------------------------------------------------------------------ post

def post_name(value):
    if not isinstance(value, str) or not value.strip() or not single_line(value):
        raise Untrusted("gh-failed")
    return value


def post_pr(pr, repo):
    # Posting only needs authorship. A local fix commit awaiting push would
    # fail the author subcommand's checkout/PR head comparison.
    endpoint = f"repos/{repo}/pulls/{pr}"

    def reject_constant(_):
        raise Untrusted("gh-failed")

    def api_json(path):
        return json.loads(run(["gh", "api", path]), parse_constant=reject_constant)

    try:
        me = post_name(run(["gh", "api", "user", "--jq", ".login"]).removesuffix("\n"))
        pull = api_json(endpoint)
        author = post_name(pull["user"]["login"])
        emit("PR_AUTHOR=" + author, "GH_USER=" + me)
        if author.lower() != me.lower():
            raise Untrusted("author-differs")
        # The PR author and same-repo head are the proof. Commit identities
        # derive from pusher-controlled emails and serve only as an extra filter.
        head = pull["head"]["repo"]
        if head is None:
            raise Untrusted("fork-head")
        base = pull["base"]["repo"]
        if post_name(head["full_name"]).lower() != post_name(base["full_name"]).lower():
            raise Untrusted("fork-head")
        commits = api_json(endpoint + "/commits?per_page=100")
        if not isinstance(commits, list) or not commits:
            raise Untrusted("gh-failed")
        if len(commits) >= 100:
            raise Untrusted("too-many-commits")
        for commit in commits:
            author = commit["author"]
            if author is None or post_name(author["login"]).lower() != me.lower():
                raise Untrusted("foreign-commit-author")
            committer = commit["committer"]
            if committer is None:
                raise Untrusted("foreign-committer")
            login = post_name(committer["login"])
            if login != "web-flow" and login.lower() != me.lower():
                raise Untrusted("foreign-committer")
    except (CmdError, KeyError, TypeError, ValueError, RecursionError) as exc:
        raise Untrusted("gh-failed") from exc
    emit("TRUST=self")
    return 0


# ---------------------------------------------------------- instructions

def is_instruction(path):
    return (posixpath.basename(path) in INSTRUCTION_NAMES
            or path.startswith(RULES_PREFIX))


def fail(msg):
    sys.stderr.write("pr_trust: %s\n" % msg)
    return 2


def instructions(base, out, scope):
    try:
        top = run_bytes(["git", "rev-parse", "--show-toplevel"]).removesuffix(b"\n")
    except CmdError as exc:
        return fail(str(exc))
    git = ["git", "-C", os.fsdecode(top)]
    try:
        run(git + ["rev-parse", "--verify", "--quiet", base + "^{commit}"])
    except CmdError:
        return fail("unknown ref: %s" % base)
    try:
        tree = run_bytes(git + ["ls-tree", "--full-tree", "-r", "--name-only", "-z", base])
        merge_base = run(git + ["merge-base", base, "HEAD"]).strip()
        diff_cmd = git + ["diff", "--name-only", "--no-renames", "-z"]
        diff = run_bytes(diff_cmd + [merge_base, "HEAD", "--"])
        if scope in ("worktree", "untracked"):
            diff += run_bytes(diff_cmd + ["--cached", merge_base, "--"])
            diff += run_bytes(diff_cmd + [merge_base, "--"])
        if scope == "untracked":
            diff += run_bytes(git + ["ls-files", "--others", "--exclude-standard", "-z", "--full-name"])
    except CmdError as exc:
        return fail(str(exc))
    kept = sorted(set(p for p in _paths(tree) if is_instruction(p)))
    changed = sorted(set(p for p in _paths(diff) if is_instruction(p)))
    for p in kept + changed:
        if not single_line(p):
            return fail("refusing path with control characters: %r" % p)
    for p in kept:
        if p.startswith("/") or ".." in p.split("/"):
            return fail("refusing unsafe path: %r" % p)
    try:
        os.makedirs(out, exist_ok=True)
        if os.listdir(out):
            return fail("output dir is not empty")
    except OSError as exc:
        return fail("cannot create %s: %s" % (out, exc))
    root = os.path.realpath(out)
    written = []
    for p in kept:
        try:
            data = run_bytes(git + ["show", "%s:%s" % (base, p)])
        except CmdError as exc:
            return fail(str(exc))
        target = os.path.join(root, *p.split("/"))
        parent = os.path.dirname(target)
        # Check before writing: a symlinked directory or file in <dir> must
        # not redirect the write outside it.
        try:
            os.makedirs(parent, exist_ok=True)
            if not _inside(os.path.realpath(parent), root):
                return fail("path escapes output dir: %r" % p)
            if os.path.islink(target):
                return fail("refusing to write through symlink: %r" % p)
            with open(target, "wb") as f:
                f.write(data)
            if not _inside(os.path.realpath(target), root):
                return fail("path escapes output dir: %r" % p)
        except OSError as exc:
            return fail("cannot write %r: %s" % (p, exc))
        written.append(p)
    for p in written:
        emit("BASE_INSTRUCTION=" + p)
    for p in changed:
        emit("CHANGED_INSTRUCTION=" + p)
    return 0


def _paths(raw):
    return [x.decode("utf-8", "surrogateescape")
            for x in raw.split(b"\0") if x]


def _inside(path, root):
    return path == root or path.startswith(root.rstrip(os.sep) + os.sep)


# ------------------------------------------------------------------ main

def parser():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd")
    sub.required = True
    a = sub.add_parser("author", help="author trust check")
    g = a.add_mutually_exclusive_group(required=True)
    g.add_argument("--pr", help="PR number (digits only)")
    g.add_argument("--local", action="store_true")
    a.add_argument("--base", help="base ref (required with --local)")
    p = sub.add_parser("post", help="PR posting trust check")
    p.add_argument("--pr", required=True)
    p.add_argument("--repo", required=True)
    i = sub.add_parser("instructions", help="base-ref instruction files")
    i.add_argument("--base", required=True)
    i.add_argument("--out", required=True)
    i.add_argument("--scope", required=True, choices=("committed", "worktree", "untracked"))
    return ap


def main(argv=None):
    ap = parser()
    args = ap.parse_args(argv)
    if args.cmd == "post":
        if not re.fullmatch(r"[0-9]+", args.pr):
            ap.error("--pr must be all digits")
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", args.repo):
            ap.error("--repo must be OWNER/NAME")
        return guarded(lambda: post_pr(args.pr, args.repo))
    if args.cmd == "author":
        if args.pr is not None:
            if args.base is not None:
                ap.error("--base is only for --local")
            if not re.fullmatch(r"[0-9]+", args.pr):
                ap.error("--pr must be all digits")
            return guarded(lambda: author_pr(args.pr))
        if not args.base:
            ap.error("--local requires --base")
        if args.base.startswith("-"):
            ap.error("--base must not start with '-'")
        return guarded(lambda: author_local(args.base))
    if args.base.startswith("-"):
        ap.error("--base must not start with '-'")
    try:
        return instructions(args.base, args.out, args.scope)
    except Exception as exc:  # fail closed: any surprise is an error exit
        return fail("unexpected error: %s" % exc)


def guarded(fn):
    """Any unexpected error in a trust check ends as TRUST=other, exit 3."""
    try:
        return fn()
    except Untrusted as exc:
        return other(str(exc))
    except Exception as exc:
        sys.stderr.write("pr_trust: unexpected error: %s\n" % exc)
        return other("internal-error")


if __name__ == "__main__":
    sys.exit(main())
