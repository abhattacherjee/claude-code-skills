"""prune-branches asks gh about origin's repo, never gh's default repo (#400).

In a fork whose gh default is upstream, an upstream PR with the same branch name and tip
must not count as proof, and PR closes must go to origin's repo.
"""
import re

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
    other = tmp_path / "other.git"
    _git("init", "-q", "--bare", "-b", "main", str(other))
    _confirm_action(repo)
    _git("remote", "set-url", "--push", "origin", str(other), cwd=repo)
    env = dict(PUSH_REPO="evil/app", PUSH_URL_MATCH=str(other))
    dry, _ = _run(tmp_path, repo, dry_run=True, **env)
    assert "WARN: origin pushes to a different repo than it fetches from; --delete will refuse." \
        in dry.stdout, dry.stdout + dry.stderr
    done, calls = _run(tmp_path, repo, token=_token(dry), **env)
    assert done.returncode == 2, done.stdout + done.stderr
    assert "Refusing to delete: origin pushes to a different repo than it fetches from." \
        in done.stderr
    assert not any(c.startswith("pr close") for c in calls)
    assert _origin_tip(tmp_path, "temp-confirm") is not None


def test_every_gh_pr_and_issue_call_names_origins_repo():
    text = re.sub(r"\\\n\s*", " ", SCRIPT.read_text())
    # Comments and echoed messages name gh commands without running them.
    code = [line for line in text.splitlines()
            if not line.lstrip().startswith(("#", "echo ", 'echo "'))]
    calls = [m.group(0) for line in code for m in re.finditer(r"\bgh (?:pr|issue) \w+[^\n]*", line)]
    assert len(calls) == 6, calls
    missing = [c for c in calls if '--repo "$GH_URL"' not in c]
    assert not missing, missing
    views = [m.group(0) for line in code for m in re.finditer(r"\bgh repo view [^\n]*", line)]
    # Each repo view names a repo (origin's fetch or push URL), so gh's default never answers.
    assert len(views) == 3 and all(re.match(r'gh repo view "\$', v) for v in views), views
