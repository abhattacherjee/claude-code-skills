"""prune-branches asks gh about origin's repo, never gh's default repo (#400).

In a fork whose gh default is upstream, an upstream PR with the same branch name and tip
must not count as proof, and PR closes must go to origin's repo.
"""
import json
import os
import re
import shutil
import subprocess
import time

import pytest

from test_cleanup_branches_safety import (SCRIPT, _git, _merged_pr, _origin_tip, _run, _setup,
                                          _token, _unmerged_temp, pytestmark)

ORIGIN_URL = "https://github.com/octo/app"
FORK = dict(UPSTREAM="upstream/app", GH_REPO="upstream/app")


def _confirm_action(repo):
    # A merged temp branch on main, so a run with only kept branches still has a plan to confirm.
    _git("push", "-q", "origin", "main:temp-confirm", cwd=repo)


def test_upstream_merged_pr_does_not_delete_unmerged_temp_branch(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    _confirm_action(repo)
    done, calls = _run(tmp_path, repo, UP_ALL_JSON=_merged_pr(tip), **FORK)
    assert "KEPT (unmerged work, no open PR): temp-x" in done.stdout, done.stdout + done.stderr
    assert _origin_tip(tmp_path, "temp-x") == tip
    assert _origin_tip(tmp_path, "temp-confirm") is None, done.stdout + done.stderr
    assert any(c.startswith("pr list --state all --head temp-x ") and f"--repo {ORIGIN_URL}" in c
               for c in calls), calls


def test_upstream_merged_pr_does_not_delete_hotfix_on_main(tmp_path):
    repo = _setup(tmp_path)
    main = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:hotfix/h", cwd=repo)
    _confirm_action(repo)
    done, _ = _run(tmp_path, repo, UP_ALL_JSON=_merged_pr(main), **FORK)
    assert "KEPT (on main, no merged PR at this tip): hotfix/h" in done.stdout, done.stdout
    assert _origin_tip(tmp_path, "hotfix/h") == main


def test_origin_merged_pr_still_deletes_hotfix_on_main(tmp_path):
    repo = _setup(tmp_path)
    main = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:hotfix/h", cwd=repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(main), **FORK)
    assert "STALE (merged to main): hotfix/h" in done.stdout, done.stdout + done.stderr
    assert _origin_tip(tmp_path, "hotfix/h") is None


def test_open_pr_in_origin_keeps_temp_branch_active(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-y", cwd=repo)
    done, _ = _run(tmp_path, repo, dry_run=True, OPEN_JSON='[{"number":3}]', **FORK)
    assert "ACTIVE (has open PR): temp-y" in done.stdout, done.stdout + done.stderr
    assert "remote temp-y" not in done.stdout


def test_plan_names_origins_repo(tmp_path):
    repo = _setup(tmp_path)
    _confirm_action(repo)
    done, _ = _run(tmp_path, repo, dry_run=True, **FORK)
    assert "Repo: octo/app" in done.stdout and "repo octo/app" in done.stdout, done.stdout
    assert "upstream/app" not in done.stdout


def test_pr_close_goes_to_origins_repo(tmp_path):
    repo = _setup(tmp_path)
    prs = ("12|dependabot/npm_and_yarn/lodash-4.17.21|old\n"
           "13|dependabot/npm_and_yarn/lodash-4.17.22|new")
    done, calls = _run(tmp_path, repo, PRS=prs, **FORK)
    closes = [c for c in calls if c.startswith("pr close 12 ")]
    assert len(closes) == 1 and closes[0].endswith(f"--repo {ORIGIN_URL}"), calls
    lists = [c for c in calls if c.startswith(("pr list", "issue list"))]
    assert lists and all(f"--repo {ORIGIN_URL}" in c for c in lists), lists


def test_origin_gh_cannot_resolve_stops_before_any_change(tmp_path):
    repo = _setup(tmp_path)
    _confirm_action(repo)
    done, calls = _run(tmp_path, repo, dry_run=True, VIEW_RC="1")
    assert done.returncode == 1, done.stdout + done.stderr
    assert "origin is not a GitHub repo gh can read" in done.stderr
    origin_path = str(tmp_path / "origin.git")
    assert origin_path not in done.stdout and origin_path not in done.stderr
    assert not any(c.startswith(("pr ", "issue ")) for c in calls), calls
    assert _token(done) is None
    assert _origin_tip(tmp_path, "temp-confirm") is not None


def test_push_url_for_another_repo_refuses_delete(tmp_path):
    repo = _setup(tmp_path)
    other = "git@github.com:evil/app.git"
    _confirm_action(repo)
    _git("remote", "set-url", "--push", "origin", other, cwd=repo)
    env = dict(PUSH_REPO="evil/app", PUSH_URL_MATCH=other)
    dry, _ = _run(tmp_path, repo, dry_run=True, **env)
    assert "WARN: origin pushes to a different repo than it fetches from; --delete will refuse." \
        in dry.stdout, dry.stdout + dry.stderr
    done, calls = _run(tmp_path, repo, token=_token(dry), **env)
    assert done.returncode == 2, done.stdout + done.stderr
    assert "Refusing to delete: origin pushes to a different repo than it fetches from." \
        in done.stderr
    assert not any(c.startswith("pr close") for c in calls)
    assert _origin_tip(tmp_path, "temp-confirm") is not None


# A push URL that gh resolves to origin's own repo (the control for the refusals below).
SAME_REPO_PUSH = "ssh://git@github.com/octo/app.git"


def _push_url_run(tmp_path, **env):
    repo = _setup(tmp_path)
    _confirm_action(repo)
    _git("remote", "set-url", "--push", "origin", SAME_REPO_PUSH, cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True, **env)
    done, calls = _run(tmp_path, repo, token=_token(dry), **env)
    return dry, done, calls


def test_a_push_url_gh_resolves_to_the_same_repo_still_deletes(tmp_path):
    # The stub sees the URL with its user@ removed.
    dry, done, _ = _push_url_run(tmp_path, KNOWN_URLS="ssh://github.com/octo/app.git")
    assert "will refuse" not in dry.stdout, dry.stdout + dry.stderr
    assert done.returncode == 0, done.stdout + done.stderr
    assert _origin_tip(tmp_path, "temp-confirm") is None


def test_a_push_url_on_another_host_with_the_same_owner_and_name_refuses_delete(tmp_path):
    # Same owner/name, another host: another repo. gh's url tells them apart, nameWithOwner does not.
    dry, done, _ = _push_url_run(tmp_path, PUSH_URL_MATCH="ssh://github.com/octo/app.git",
                                 PUSH_REPO="octo/app", PUSH_HOST="ghe.example.invalid")
    assert "WARN: origin pushes to a different repo than it fetches from; --delete will refuse." \
        in dry.stdout, dry.stdout + dry.stderr
    assert done.returncode == 2, done.stdout + done.stderr
    assert "Refusing to delete: origin pushes to a different repo than it fetches from." \
        in done.stderr
    assert _origin_tip(tmp_path, "temp-confirm") is not None


def test_a_push_url_gh_cannot_read_refuses_delete(tmp_path):
    # The stub answers "not found" (exit 1) for a URL it does not know.
    dry, done, _ = _push_url_run(tmp_path)
    assert "WARN: origin pushes to a different repo than it fetches from; --delete will refuse." \
        in dry.stdout, dry.stdout + dry.stderr
    assert done.returncode == 2, done.stdout + done.stderr
    assert _origin_tip(tmp_path, "temp-confirm") is not None


def _argv_calls(tmp_path):
    """Every gh call as its argument list (argument boundaries kept), in order."""
    log = tmp_path / "gh.log.argv"
    if not log.exists():
        return []
    return [call.split("\x1f")[:-1] for call in log.read_text().split("\x1e")[:-1]]


def _repo_args(call):
    return [call[i + 1] if i + 1 < len(call) else None for i, a in enumerate(call) if a == "--repo"]


def test_an_origin_on_another_host_puts_that_host_in_every_pr_and_issue_call(tmp_path):
    repo = _setup(tmp_path)
    ghe = "https://ghe.example.invalid/octo/app"
    _git("remote", "set-url", "origin", ghe + ".git", cwd=repo)
    prs = ("12|dependabot/npm_and_yarn/lodash-4.17.21|old\n"
           "13|dependabot/npm_and_yarn/lodash-4.17.22|new")
    # git must not try to fetch from the invented host.
    done, _ = _run(tmp_path, repo, dry_run=True, PRS=prs, ORIGIN_HOST="ghe.example.invalid",
                   GIT_ALLOW_PROTOCOL="ssh")
    assert "SUPERSEDED: PR #12" in done.stdout, done.stdout + done.stderr
    calls = [c for c in _argv_calls(tmp_path) if c[0] in ("pr", "issue")]
    assert calls, "no pr or issue call was logged"
    assert all(_repo_args(c) == [ghe] for c in calls), calls
    views = [c[2] for c in _argv_calls(tmp_path) if c[:2] == ["repo", "view"]]
    assert views and all(v == ghe + ".git" for v in views), views


def test_a_credential_in_origin_s_fetch_url_never_reaches_gh_or_the_output(tmp_path):
    repo = _setup(tmp_path)
    planted = "PLANTEDVALUE"
    # Built from parts: the source holds no user:password@ literal.
    _git("remote", "set-url", "origin", "https://" + "bob:" + planted + "@github.com/octo/app.git",
         cwd=repo)
    # The gh lookups run before the fetch. git must not try the network for this URL.
    done, calls = _run(tmp_path, repo, dry_run=True, GIT_ALLOW_PROTOCOL="ssh")
    assert done.returncode == 0, done.stdout + done.stderr
    argv = (tmp_path / "gh.log.argv").read_text()
    for seen in (*calls, argv, done.stdout, done.stderr):
        assert planted not in seen and "bob" not in seen, seen
    views = [c[2] for c in _argv_calls(tmp_path) if c[:2] == ["repo", "view"]]
    assert views and set(views) == {"https://github.com/octo/app.git"}, views


def test_an_scp_push_url_reaches_gh_unchanged(tmp_path):
    # git ends the host of `[user@]host:path` at the FIRST colon: this is host `bob`, path
    # `<planted>@github.com:octo/app.git`. scp syntax has no password field, so nothing is stripped.
    repo = _setup(tmp_path)
    _confirm_action(repo)
    planted = "PLANTEDVALUE"
    push = "bob:" + planted + "@github.com:octo/app.git"
    _git("remote", "set-url", "--push", "origin", push, cwd=repo)
    # A closeable superseded pair, so the refusal has a close to hold back.
    prs = ("12|dependabot/npm_and_yarn/lodash-4.17.21|old\n"
           "13|dependabot/npm_and_yarn/lodash-4.17.22|new")
    known = dict(KNOWN_URLS="bob@github.com:octo/app.git", PRS=prs)
    dry, dry_calls = _run(tmp_path, repo, dry_run=True, **known)
    assert "WARN: origin pushes to a different repo than it fetches from; --delete will refuse." \
        in dry.stdout, dry.stdout + dry.stderr
    assert "SUPERSEDED: PR #12" in dry.stdout, dry.stdout + dry.stderr
    assert _token(dry) is not None, dry.stdout + dry.stderr
    assert not any(c.startswith("pr close") for c in dry_calls)
    views = [c[2] for c in _argv_calls(tmp_path) if c[:2] == ["repo", "view"]]
    assert push in views, views
    assert "bob@github.com:octo/app.git" not in views, views
    done, calls = _run(tmp_path, repo, token=_token(dry), **known)
    assert done.returncode == 2, done.stdout + done.stderr
    assert not any(c.startswith("pr close") for c in calls)
    assert _origin_tip(tmp_path, "temp-confirm") is not None


def _fetch_origin(repo, env):
    start = time.monotonic()
    done = subprocess.run(["git", "fetch", "origin"], cwd=repo, capture_output=True, text=True,
                          timeout=15, env=env)
    return done, time.monotonic() - start


def test_a_global_https_rewrite_of_the_scp_origin_fails_fast_and_never_reaches_github(tmp_path):
    # A user machine's global url.<https>.insteadOf rule for git@github.com: must not turn a test
    # fetch into an https call. Two independent guards, and each branch is tested without the other.
    repo = _setup(tmp_path)
    rule = tmp_path / "user-gitconfig"
    rule.write_text('[url "https://github.com/"]\n\tinsteadOf = git@github.com:\n')
    env = dict(os.environ, GIT_CONFIG_GLOBAL=str(rule))
    # Guard 1: the allowlist (conftest.py allows only file and ssh).
    done, took = _fetch_origin(repo, env)
    assert took < 5, took
    assert done.returncode != 0, done.stdout + done.stderr
    assert "transport 'https' not allowed" in done.stderr, done.stderr
    # Guard 2: with the allowlist gone, the dead proxy still stops the https attempt offline.
    env.pop("GIT_ALLOW_PROTOCOL")
    done, took = _fetch_origin(repo, env)
    assert took < 5, took
    assert done.returncode != 0, done.stdout + done.stderr
    assert "not allowed" not in done.stderr, done.stderr  # it got as far as the proxy


def test_the_fixture_isolates_git_from_user_and_system_config(tmp_path):
    repo = _setup(tmp_path)
    cfg = os.environ["GIT_CONFIG_GLOBAL"]
    assert cfg.startswith(str(tmp_path)), cfg
    assert os.environ["GIT_CONFIG_NOSYSTEM"] == "1"
    assert os.environ["GIT_ALLOW_PROTOCOL"] == "file:ssh"
    assert os.environ["GIT_TERMINAL_PROMPT"] == "0"
    assert os.environ["https_proxy"] == "http://127.0.0.1:9"
    listed = subprocess.run(["git", "config", "--global", "--list"], cwd=repo,
                            capture_output=True, text=True, check=True)
    assert listed.stdout == "", listed.stdout  # the fixture wrote an empty file
    origins = subprocess.run(["git", "config", "--list", "--show-origin"], cwd=repo,
                             capture_output=True, text=True, check=True).stdout.splitlines()
    assert any("remote.origin.url=" in line for line in origins), origins  # not an empty listing
    assert all(line.startswith("file:.git/config") for line in origins), origins
    for name in ("GIT_CONFIG_COUNT", "GIT_CONFIG_PARAMETERS", "NO_PROXY", "no_proxy"):
        assert name not in os.environ, name


def _flag(call, name):
    return call[call.index(name) + 1] if name in call else None


def test_every_pr_and_issue_call_carries_origins_url_as_its_own_argument(tmp_path):
    repo = _setup(tmp_path)
    main = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:hotfix/h", cwd=repo)  # Category 2
    _unmerged_temp(repo)  # Category 3: temp-x has an open-PR lookup, then a merged-PR lookup
    prs = ("12|dependabot/npm_and_yarn/lodash-4.17.21|old\n"
           "13|dependabot/npm_and_yarn/lodash-4.17.22|new\n"
           "14|dependabot/npm_and_yarn/other-1.0.0|Bump other")
    issue = {"number": 5, "title": "t", "body": "Tracks PR #14", "state": "OPEN",
             "author": {"login": "octo", "is_bot": False}}
    done, _ = _run(tmp_path, repo, PRS=prs, PR_ISSUES=json.dumps([issue]), ALL_JSON=_merged_pr(main),
                   **FORK)
    assert done.returncode == 0, done.stdout + done.stderr
    assert "STALE (merged to main): hotfix/h" in done.stdout
    assert "Closed PR #12 (superseded by #13)" in done.stdout
    assert "Closed PR #14 (tracked via issues)" in done.stdout
    calls = [c for c in _argv_calls(tmp_path) if c[0] in ("pr", "issue")]
    # Every kind of call site was reached ...
    assert {_flag(c, "--head") for c in calls if _flag(c, "--state") == "all"} >= {
        "hotfix/h", "release/merged", "temp-x"}, calls
    assert any(c[:2] == ["pr", "list"] and _flag(c, "--state") == "open"
               and _flag(c, "--head") == "temp-x" for c in calls), calls
    assert any(_flag(c, "--author") == "app/dependabot" for c in calls), calls
    assert any(c[:2] == ["issue", "list"] for c in calls), calls
    assert {c[2] for c in calls if c[:2] == ["pr", "close"]} == {"12", "14"}, calls
    # ... and each one named origin's url right after --repo, as its own argument.
    assert all(_repo_args(c) == [ORIGIN_URL] for c in calls), calls


def _gh_pr_issue_calls(text):
    """Each `gh pr ...` / `gh issue ...` call in script text, with any trailing comment removed."""
    text = re.sub(r"\\\n\s*", " ", text)
    # Comments and echoed messages name gh commands without running them.
    code = [line for line in text.splitlines()
            if not line.lstrip().startswith(("#", "echo ", 'echo "'))]
    return [_strip_comment(m.group(0)) for line in code
            for m in re.finditer(r"\bgh\s+(?:pr|issue)\s+\w+[^\n]*", line)]


def _strip_comment(text):
    """Cut a trailing `# ...` comment: a `#` after whitespace, outside quotes."""
    quote = None
    for i, ch in enumerate(text):
        if quote:
            quote = None if ch == quote else quote
        elif ch in "\"'":
            quote = ch
        elif ch == "#" and (i == 0 or text[i - 1].isspace()):
            return text[:i]
    return text


def test_the_static_scan_reads_spacing_and_comments_the_way_the_shell_does():
    ok = ['gh pr list --repo "$GH_URL"',
          'gh  pr  list --state all --repo "$GH_URL" # a note',
          'gh\tissue list --search "PR #$n" --repo "$GH_URL" 2>/dev/null)']
    found = _gh_pr_issue_calls("\n".join(ok))
    assert len(found) == 3 and all('--repo "$GH_URL"' in c for c in found), found
    # A --repo that only appears in a trailing comment does not count.
    bad = _gh_pr_issue_calls('gh pr list --head x # --repo "$GH_URL"')
    assert len(bad) == 1 and '--repo "$GH_URL"' not in bad[0], bad
    # Any spacing between gh and pr still counts as a call.
    assert len(_gh_pr_issue_calls("gh   pr close 1")) == 1
    assert len(_gh_pr_issue_calls("gh\tpr close 1")) == 1


def test_every_gh_pr_and_issue_call_names_origins_repo():
    text = SCRIPT.read_text()
    calls = _gh_pr_issue_calls(text)
    assert len(calls) >= 6, calls  # positive control: the scan found the call sites
    missing = [c for c in calls if '--repo "$GH_URL"' not in c]
    assert not missing, missing
    code = [line for line in re.sub(r"\\\n\s*", " ", text).splitlines()
            if not line.lstrip().startswith(("#", "echo ", 'echo "'))]
    views = [m.group(0) for line in code for m in re.finditer(r"\bgh\s+repo\s+view\s[^\n]*", line)]
    # Each repo view names a repo (origin's fetch or push URL), so gh's default never answers.
    assert len(views) == 3 and all(re.match(r'gh\s+repo\s+view\s+"\$', v) for v in views), views


SKILL_MD = SCRIPT.parent.parent / "SKILL.md"


def _recipe():
    """The fenced bash block of SKILL.md that holds the manual recipe (it sets repo_url=)."""
    blocks = re.findall(r"```bash\n(.*?)\n```", SKILL_MD.read_text(), re.S)
    found = [b for b in blocks if "repo_url=" in b]
    assert len(found) == 1, found
    return found[0]


def _run_recipe(tmp_path, origin=None):
    """Run the SKILL.md recipe in a repo (with `origin` as its URL, or no origin) with a stub gh.

    git's fetch is a no-op, so the recipe reaches its origin lookup even with no origin to fetch.
    """
    repo = tmp_path / "repo"
    _git("init", "-q", "-b", "main", str(repo))
    if origin:
        _git("remote", "add", "origin", origin, cwd=repo)
    bindir = tmp_path / "bin"
    bindir.mkdir()
    real_git = shutil.which("git")
    (bindir / "git").write_text(f'#!/bin/sh\n[ "$1" = fetch ] && exit 0\nexec {real_git} "$@"\n')
    (bindir / "git").chmod(0o755)
    log = tmp_path / "gh.log"
    (bindir / "gh").write_text(
        '#!/bin/sh\necho "$*" >> "$GH_LOG"\n'
        'case "$*" in "repo view"*) echo https://github.com/octo/app; exit 0 ;; esac\n'
        "exit 0\n")
    (bindir / "gh").chmod(0o755)
    env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", GH_LOG=str(log))
    done = subprocess.run(["bash", "-c", _recipe()], capture_output=True, text=True, env=env,
                          cwd=repo, timeout=60)
    return done, (log.read_text().splitlines() if log.exists() else [])


def test_the_manual_recipe_stops_when_origin_cannot_be_read(tmp_path):
    done, calls = _run_recipe(tmp_path)
    assert done.returncode == 1, done.stdout + done.stderr
    assert "UNKNOWN (origin lookup failed)" in done.stdout
    assert calls == [], calls


@pytest.mark.parametrize("origin", ["../origin.git", "octo/app", "file:///tmp/x.git"])
def test_the_manual_recipe_never_gives_gh_a_local_path(tmp_path, origin):
    done, calls = _run_recipe(tmp_path, origin)
    assert done.returncode == 1, done.stdout + done.stderr
    assert "not a remote URL" in done.stdout
    assert calls == [], calls


def test_the_manual_recipe_still_reaches_gh_for_a_remote_origin(tmp_path):
    # Control: the refusals above are not a recipe that always stops.
    done, calls = _run_recipe(tmp_path, "git@github.com:octo/app.git")
    assert done.returncode == 0, done.stdout + done.stderr
    assert calls == ["repo view git@github.com:octo/app.git --json url -q .url"], calls


def test_the_manual_recipe_passes_an_scp_origin_to_gh_unchanged(tmp_path):
    # git ends the host of `[user@]host:path` at the FIRST colon: host `bob`, path
    # `<planted>@github.com:octo/app.git`. The recipe strips nothing from scp syntax, same as
    # strip_userinfo in cleanup-branches.sh. Built from parts: no secret literal in the source.
    origin = "bob:" + "PLANTEDVALUE" + "@github.com:octo/app.git"
    done, calls = _run_recipe(tmp_path, origin)
    assert done.returncode == 0, done.stdout + done.stderr
    assert calls == [f"repo view {origin} --json url -q .url"], calls


def test_the_manual_recipe_still_strips_the_credential_of_a_scheme_url(tmp_path):
    origin = "https://" + "bob:" + "PLANTEDVALUE" + "@github.com/octo/app.git"
    done, calls = _run_recipe(tmp_path, origin)
    assert done.returncode == 0, done.stdout + done.stderr
    assert calls == ["repo view https://github.com/octo/app.git --json url -q .url"], calls
