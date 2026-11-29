"""Check finished hotfix and release decisions against the bare origin after cleanup."""
from test_cleanup_branches_safety import _setup, _run, _git, _origin_tip, _merged_pr, _token, pytestmark


def _confirmed_run(tmp_path, repo, **env):
    # Even when the hotfix/release is kept, give the audit a real action to confirm.
    _git("push", "-q", "origin", "main:temp-confirm", cwd=repo)
    done, calls = _run(tmp_path, repo, **env)
    assert _token(done) and _origin_tip(tmp_path, "temp-confirm") is None, done.stdout + done.stderr
    return done, calls


def _looked_up(calls, branch):
    # The gh stub ignores --head, so check the lookup named the right branch. Both the dry
    # run and the confirmed --delete run audit it, so expect exactly two lookups, and none for
    # any other branch (each test creates only one hotfix/release head).
    prefix = "pr list --state all --head "
    heads = [c for c in calls if c.startswith(prefix)]
    seen = [c for c in heads if c.startswith(prefix + branch + " ")]
    assert len(seen) == 2, calls
    assert heads == seen, calls


def test_hotfix_from_main_with_no_merged_pr_is_kept(tmp_path):
    repo = _setup(tmp_path)
    tip = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:hotfix/x", cwd=repo)
    done, calls = _confirmed_run(tmp_path, repo)
    assert done.returncode == 0, done.stderr
    _looked_up(calls, "hotfix/x")
    assert "KEPT (on main, no merged PR at this tip): hotfix/x" in done.stdout
    assert _origin_tip(tmp_path, "hotfix/x") == tip


def test_release_on_main_with_a_merged_pr_at_its_tip_is_deleted(tmp_path):
    repo = _setup(tmp_path)
    tip = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:release/r", cwd=repo)
    done, calls = _confirmed_run(tmp_path, repo, ALL_JSON=_merged_pr(tip))
    assert done.returncode == 0, done.stderr
    _looked_up(calls, "release/r")
    assert "STALE (merged to main): release/r" in done.stdout
    assert _origin_tip(tmp_path, "release/r") is None


def test_reused_hotfix_name_with_an_older_merged_pr_is_kept(tmp_path):
    repo = _setup(tmp_path)
    merged_tip = _git("rev-parse", "main", cwd=repo)
    _git("commit", "-q", "--allow-empty", "-m", "advance main", cwd=repo)
    tip = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main", "main:hotfix/x", cwd=repo)
    done, calls = _confirmed_run(tmp_path, repo, ALL_JSON=_merged_pr(merged_tip))
    assert done.returncode == 0, done.stderr
    _looked_up(calls, "hotfix/x")
    assert "KEPT (on main, no merged PR at this tip): hotfix/x" in done.stdout
    assert _origin_tip(tmp_path, "hotfix/x") == tip


def test_merged_fork_pr_at_the_hotfix_tip_is_kept(tmp_path):
    repo = _setup(tmp_path)
    tip = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:hotfix/x", cwd=repo)
    done, calls = _confirmed_run(tmp_path, repo, ALL_JSON=_merged_pr(tip, cross=True))
    assert done.returncode == 0, done.stderr
    _looked_up(calls, "hotfix/x")
    assert "KEPT (on main, no merged PR at this tip): hotfix/x" in done.stdout
    assert _origin_tip(tmp_path, "hotfix/x") == tip


def test_hotfix_with_failed_merged_pr_lookup_is_unknown(tmp_path):
    repo = _setup(tmp_path)
    tip = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:hotfix/x", cwd=repo)
    done, calls = _confirmed_run(tmp_path, repo, ALL_RC="1")
    assert done.returncode == 3, done.stdout + done.stderr
    _looked_up(calls, "hotfix/x")
    assert "UNKNOWN (merged PR lookup failed; left alone): hotfix/x" in done.stdout
    assert _origin_tip(tmp_path, "hotfix/x") == tip


def test_release_with_work_outside_main_is_not_listed(tmp_path):
    repo = _setup(tmp_path)
    _git("checkout", "-qb", "release/r", cwd=repo)
    _git("commit", "-q", "--allow-empty", "-m", "release work", cwd=repo)
    tip = _git("rev-parse", "HEAD", cwd=repo)
    _git("push", "-q", "origin", "release/r", cwd=repo)
    _git("checkout", "-q", "main", cwd=repo)
    done, calls = _confirmed_run(tmp_path, repo, ALL_JSON=_merged_pr(tip))
    assert done.returncode == 0, done.stderr
    assert "release/r" not in done.stdout + done.stderr
    assert not any("--head release/r " in call for call in calls)
    assert _origin_tip(tmp_path, "release/r") == tip
