"""Exercise confirmed cleanup against real Git refs and a stubbed GitHub CLI."""
import json
import os
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

from gbtest import ORIGIN_SCP

SCRIPT = (Path(__file__).resolve().parent.parent / "skills" / "prune-branches" / "scripts"
          / "cleanup-branches.sh")

pytestmark = pytest.mark.skipif(shutil.which("jq") is None or shutil.which("git") is None,
                                reason="needs jq and git")

_STUB = r'''#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
# The same call with its argument boundaries kept: each argument ends with \037, each call with \036.
{ for a in "$@"; do printf '%s\037' "$a"; done; printf '\036'; } >> "$GH_LOG.argv"
jqf=""; fields=""; prev=""; repo_flag=""
for a in "$@"; do
  [ "$prev" = "--jq" ] && jqf="$a"; [ "$prev" = "-q" ] && jqf="$a"
  [ "$prev" = "--json" ] && fields="$a"; [ "$prev" = "--repo" ] && repo_flag="$a"; prev="$a"
done
out() { if [ -n "$jqf" ]; then printf '%s' "$1" | jq -r "$jqf"; else printf '%s\n' "$1"; fi; }
origin_name="${REPO_NAME:-octo/app}"
origin_url="https://${ORIGIN_HOST:-github.com}/$origin_name"
is_origin() {
  case "$1" in
    "git@github.com:octo/app.git"|"$origin_url"|"$origin_url.git") return 0 ;;
  esac
  return 1
}
# Like gh: a pr or issue call with no --repo uses the default repo (GH_REPO, or UPSTREAM set as the
# default), and --repo for another repo reads that repo. Only origin's url gets the usual answers;
# anything else gets the UP_* ones.
if [ -n "$repo_flag" ]; then
  is_origin "$repo_flag" || upstream_call=1
elif [ -n "${GH_REPO:-}" ] || [ -n "${UPSTREAM:-}" ]; then
  upstream_call=1
fi
if [ -n "${upstream_call:-}" ]; then
  ALL_JSON="${UP_ALL_JSON:-[]}"; OPEN_JSON="${UP_OPEN_JSON:-[]}"
  PRS="${UP_PRS:-}"; PR_ISSUES="${UP_PR_ISSUES:-[]}"
fi
case "$1 $2" in
  "repo view")
    case "$*" in *"--json url"*) [ "${URL_RC:-0}" != 0 ] && exit "$URL_RC" ;; esac
    name="$origin_name"; host="${ORIGIN_HOST:-github.com}"
    case "${3:-}" in
      --*|"")
        # gh repo view with no argument ignores GH_REPO and reads the default repo.
        [ -n "${UPSTREAM:-}" ] && name="$UPSTREAM" ;;
      *)
        [ "${VIEW_RC:-0}" != 0 ] && { echo "bad repo: $3" >&2; exit "$VIEW_RC"; }
        if is_origin "$3"; then :
        elif [ -n "${PUSH_URL_MATCH:-}" ] && [ "$3" = "$PUSH_URL_MATCH" ]; then
          name="${PUSH_REPO:-$origin_name}"; host="${PUSH_HOST:-github.com}"
        elif case " ${KNOWN_URLS:-} " in *" $3 "*) true ;; *) false ;; esac; then
          host="${PUSH_HOST:-github.com}"
        else
          echo "not found: $3" >&2; exit 1
        fi ;;
    esac
    out "{\"nameWithOwner\":\"$name\",\"url\":\"https://$host/$name\"}"; exit 0 ;;
  "pr list")
    case "$*" in
      *app/dependabot*) printf '%s\n' "${PRS:-}"; exit 0 ;;
      *"--state open"*) [ "${OPEN_RC:-0}" != 0 ] && exit "$OPEN_RC"; out "${OPEN_JSON:-[]}"; exit $? ;;
      *"--state all"*)
        [ -n "${ALL_HOOK:-}" ] && eval "$ALL_HOOK"
        [ "${ALL_RC:-0}" != 0 ] && exit "$ALL_RC"
        # gh exposes only requested fields to its --jq filter.
        jq -r --arg fields "$fields" \
          '($fields | split(",")) as $keys | map(with_entries(select(.key as $k | $keys | index($k)))) | '"$jqf" \
          <<< "${ALL_JSON:-[]}"
        exit $? ;;
    esac
    out '[]'; exit 0 ;;
  "issue list") out "${PR_ISSUES:-[]}"; exit 0 ;;
  "pr close")
    # One line per flag (a close comment spans lines, so the call log cannot be split by word).
    for a in "$@"; do case "$a" in -*) echo "$a" >> "$GH_LOG.flags" ;; esac; done
    exit "${CLOSE_RC:-0}" ;;
esac
exit 1
'''


def _git(*a, cwd=None):
    return subprocess.run(["git", "-c", "user.email=t@e", "-c", "user.name=t", *a], cwd=cwd,
                          check=True, capture_output=True, text=True).stdout.strip()


# origin is gbtest.ORIGIN_SCP, a GitHub scp URL. conftest.py's fake ssh serves it from tmp_path/origin.git.
ORIGIN_HTTPS = "https://github.com/octo/app"


def _setup(tmp_path):
    origin = tmp_path / "origin.git"
    _git("init", "-q", "--bare", "-b", "main", str(origin))
    repo = tmp_path / "repo"
    _git("clone", "-q", str(origin), str(repo))
    _git("remote", "set-url", "origin", ORIGIN_SCP, cwd=repo)
    _git("checkout", "-q", "-b", "main", cwd=repo)
    _git("commit", "-q", "--allow-empty", "-m", "init", cwd=repo)
    _git("push", "-q", "origin", "main", cwd=repo)
    return repo


def _token(run):
    return next((line.removeprefix("Plan token: ") for line in run.stdout.splitlines()
                 if line.startswith("Plan token: ")), None)


_AUTO = object()


def _run(tmp_path, repo, *, dry_run=False, token=_AUTO, equals=False, **env_extra):
    bindir = tmp_path / "bin"
    bindir.mkdir(exist_ok=True)
    (bindir / "gh").write_text(_STUB)
    (bindir / "gh").chmod(0o755)
    log = tmp_path / "gh.log"
    env = dict(os.environ, PATH=f"{bindir}:{os.environ['PATH']}", GH_LOG=str(log),
               XDG_CONFIG_HOME=str(tmp_path / "xdg-config"), **env_extra)

    def invoke(args):
        return subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True,
                              env=env, cwd=repo, timeout=60)

    def confirm(value):
        return [f"--confirm={value}"] if equals else ["--confirm", value]

    done = invoke(confirm(token) if dry_run and isinstance(token, str) else [])
    dry_token = _token(done)
    if not dry_run and (dry_token is not None or token is not _AUTO):
        if token is _AUTO:
            token = dry_token
        done = invoke(["--delete", *(confirm(token) if token is not None else [])])
    elif not dry_run:
        assert "Nothing to clean up!" in done.stdout, done.stdout + done.stderr
    calls = log.read_text().splitlines() if log.exists() else []
    return done, calls


def _gone_branch(tmp_path, repo):
    """A local branch 'feat' with one commit whose remote branch was deleted."""
    _git("checkout", "-q", "-b", "feat", cwd=repo)
    _git("commit", "-q", "--allow-empty", "-m", "work", cwd=repo)
    _git("push", "-q", "-u", "origin", "feat", cwd=repo)
    _git("checkout", "-q", "main", cwd=repo)
    _git("push", "-q", "origin", "--delete", "feat", cwd=repo)
    _git("fetch", "-q", "--prune", cwd=repo)
    return _git("rev-parse", "feat", cwd=repo)


def _hidden_block(repo):
    """The raw resolved push URLs the token covers besides the printed plan (same layout as the script)."""
    done = subprocess.run(["git", "remote", "get-url", "--push", "--all", "origin"], cwd=repo,
                          capture_output=True, text=True, check=True)
    return f"gh-url\nhttps://github.com/octo/app\npush-urls\n{done.stdout.rstrip(chr(10))}\n"


def _flags(tmp_path):
    log = tmp_path / "gh.log.flags"
    return log.read_text().split() if log.exists() else []


def _no_delete_flag(flags):
    """No pr close argument may ask gh to delete the branch (-d, -d=true, --delete-branch[=...])."""
    return not any(f.startswith("-d") or f.startswith("--delete-branch") for f in flags)


def _branches(repo):
    return _git("branch", "--format=%(refname:short)", cwd=repo).split()


def _origin_tip(tmp_path, branch):
    ref = _git("ls-remote", str(tmp_path / "origin.git"), f"refs/heads/{branch}")
    return ref.split()[0] if ref else None


def _unmerged_temp(repo, branch="temp-x"):
    """Include a merged release so keep/unknown cases run a confirmed cleanup."""
    _git("checkout", "-qb", branch, cwd=repo)
    _git("commit", "-q", "--allow-empty", "-m", "unmerged work", cwd=repo)
    tip = _git("rev-parse", "HEAD", cwd=repo)
    _git("push", "-q", "origin", branch, "main:release/merged", cwd=repo)
    _git("checkout", "-q", "main", cwd=repo)
    return tip


def _merged_pr(tip, cross=False):
    return json.dumps([{"state": "MERGED", "headRefOid": tip, "isCrossRepository": cross}])


def _merged_release_env(repo, other_prs="[]"):
    """Give the release its merged PR while preserving the other head's PR history."""
    return dict(ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)), OTHER_PRS=other_prs,
                ALL_HOOK='[[ "$*" == *"--head release/"* ]] || ALL_JSON=$OTHER_PRS')


_FAIL_TEMP_LOOKUP = 'case "$*" in *"--head temp-"*) exit 1;; esac'


def _wrap_git(tmp_path, body):
    real_git = shlex.quote(shutil.which("git"))
    wrapper = tmp_path / "bin" / "git"
    wrapper.parent.mkdir(exist_ok=True)
    wrapper.write_text(f'#!/bin/sh\nREAL_GIT={real_git}\n{body}\nexec {real_git} "$@"\n')
    wrapper.chmod(0o755)


def test_unknown_argument_exits_with_usage_error():
    done = subprocess.run(["bash", str(SCRIPT), "--delet"], capture_output=True, text=True,
                          timeout=60)
    assert done.returncode == 2
    assert "Unknown argument: --delet" in done.stderr
    assert "Usage: cleanup-branches.sh" in done.stderr
    assert not done.stdout


@pytest.mark.parametrize("flag", ["--help", "-h"])
def test_help_exits_successfully(flag):
    done = subprocess.run(["bash", str(SCRIPT), flag], capture_output=True, text=True,
                          timeout=60)
    assert done.returncode == 0
    assert "Usage: cleanup-branches.sh" in done.stdout
    assert not done.stderr


def test_failed_open_pr_lookup_does_not_queue_a_temp_branch_for_deletion(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    done, _ = _run(tmp_path, repo, OPEN_RC="1")
    assert done.returncode == 3
    assert _origin_tip(tmp_path, "temp-x") == _git("rev-parse", "main", cwd=repo)
    assert "ORPHAN" not in done.stdout
    assert "temp-x" in done.stderr


def test_orphan_temp_branch_is_still_deleted_when_the_lookup_says_zero(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    done, _ = _run(tmp_path, repo)
    assert done.returncode == 0, done.stderr
    assert _origin_tip(tmp_path, "temp-x") is None


def test_squash_merged_branch_with_extra_local_commits_is_kept(tmp_path):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    merged_head = "0" * 40  # the PR merged an older head than the local tip
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(merged_head))
    assert "feat" in _branches(repo), done.stdout + done.stderr
    assert "Deleted local" not in done.stdout
    assert tip


def test_squash_merged_branch_is_deleted_when_the_tip_is_the_merged_head(tmp_path):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(tip))
    assert "feat" not in _branches(repo), done.stdout + done.stderr


def test_squash_merged_branch_is_kept_when_the_pr_lookup_fails(tmp_path):
    repo = _setup(tmp_path)
    _gone_branch(tmp_path, repo)
    done, _ = _run(tmp_path, repo, ALL_RC="1")
    assert "feat" in _branches(repo), done.stdout + done.stderr


def test_root_dependabot_versions_group_by_name_and_supersede(tmp_path):
    repo = _setup(tmp_path)
    prs = ("12|dependabot/npm_and_yarn/lodash-4.17.21|Bump lodash\n"
           "13|dependabot/npm_and_yarn/lodash-4.17.22|Bump lodash")
    done, calls = _run(tmp_path, repo, PRS=prs)
    closes = [c for c in calls if c.startswith("pr close")]
    assert len(closes) == 1 and closes[0].startswith("pr close 12"), done.stdout + done.stderr


def test_exact_pr_url_is_found_after_a_longer_url_with_the_same_prefix(tmp_path):
    repo = _setup(tmp_path)
    issue = {"number": 79, "title": "t", "state": "OPEN",
             "body": "see https://github.com/octo/app/pull/123 and https://github.com/octo/app/pull/12",
             "author": {"login": "octo", "is_bot": False}}
    done, calls = _run(tmp_path, repo,
                       PRS="12|dependabot/npm_and_yarn/lodash-4.17.21|Bump lodash",
                       PR_ISSUES=json.dumps([issue]))
    assert [c for c in calls if c.startswith("pr close 12")], done.stdout + done.stderr


def test_delete_without_token_changes_nothing(tmp_path):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    done, calls = _run(tmp_path, repo, token=None, ALL_JSON=_merged_pr(tip),
                       PRS="1|dependabot/npm_and_yarn/pkg-1.0.0|old\n2|dependabot/npm_and_yarn/pkg-2.0.0|new")
    assert done.returncode == 4, done.stdout + done.stderr
    assert ("Refusing to delete: --delete needs --confirm <token> from a dry run of this same plan. "
            "No branch, PR or issue was changed.") in done.stderr
    assert _token(done)
    assert _origin_tip(tmp_path, "temp-x") == _git("rev-parse", "main", cwd=repo)
    assert _git("rev-parse", "feat", cwd=repo) == tip
    assert not any(c.startswith("pr close") for c in calls)


def test_stale_token_changes_nothing(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    token = _token(dry)
    assert token
    _git("push", "-q", "origin", "main:temp-y", cwd=repo)
    done, _ = _run(tmp_path, repo, token=token)
    assert done.returncode == 4
    assert ("Refusing to delete: the plan changed since the dry run (token mismatch). "
            "No branch, PR or issue was changed.") in done.stderr
    for branch in ("temp-x", "temp-y"):
        assert _origin_tip(tmp_path, branch) == _git("rev-parse", "main", cwd=repo)


def test_audit_plans_from_fresh_remote_state_and_unconfirmed_run_changes_origin_nothing(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-gone", cwd=repo)
    origin = tmp_path / "origin.git"
    _git("update-ref", "-d", "refs/heads/temp-gone", cwd=origin)
    _git("update-ref", "refs/heads/temp-new", "main", cwd=origin)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    assert _token(dry)
    assert "remote temp-new " in dry.stdout and "remote temp-gone " not in dry.stdout
    done, _ = _run(tmp_path, repo, token=None)
    assert done.returncode == 4
    assert _origin_tip(tmp_path, "temp-new") == _git("rev-parse", "main", cwd=repo)


@pytest.mark.parametrize("args", [["--confirm"], ["--confirm="], ["--confirm", "--help"]])
def test_confirm_without_value_is_a_usage_error(args):
    done = subprocess.run(["bash", str(SCRIPT), *args], capture_output=True, text=True, timeout=60)
    assert done.returncode == 2
    assert "Usage: cleanup-branches.sh" in done.stderr


def test_temp_branch_with_no_pr_and_unmerged_commits_is_kept(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    done, _ = _run(tmp_path, repo, **_merged_release_env(repo))
    assert done.returncode == 0
    assert "KEPT (unmerged work, no open PR): temp-x" in done.stdout
    assert _origin_tip(tmp_path, "temp-x") == tip


def test_local_replacement_commit_cannot_prove_remote_ancestry(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    _git("replace", "--graft", "main", tip, cwd=repo)
    done, _ = _run(tmp_path, repo, **_merged_release_env(repo))
    assert done.returncode == 0
    assert "KEPT (unmerged work, no open PR): temp-x" in done.stdout
    assert _origin_tip(tmp_path, "temp-x") == tip


def test_local_branch_cannot_stand_in_for_a_missing_remote_base(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    _git("branch", "refs/remotes/origin/develop", tip, cwd=repo)
    done, _ = _run(tmp_path, repo, **_merged_release_env(repo))
    assert _origin_tip(tmp_path, "temp-x") == tip, done.stdout
    assert "KEPT (unmerged work, no open PR): temp-x" in done.stdout


def _refuses_local_origin(tmp_path, repo, cwd=None):
    done, calls = _run(tmp_path, cwd or repo, dry_run=True)
    assert done.returncode == 1, done.stdout + done.stderr
    assert "origin is not a GitHub repo gh can read" in done.stderr
    assert calls == [], calls
    assert not _token(done)
    assert _origin_tip(tmp_path, "temp-x") == _git("rev-parse", "main", cwd=repo)


def test_relative_origin_url_from_a_subdirectory_is_refused_before_any_gh_call(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    _git("remote", "set-url", "origin", "../origin.git", cwd=repo)
    nested = repo / "nested"
    nested.mkdir()
    _refuses_local_origin(tmp_path, repo, nested)


def test_a_relative_origin_that_reads_as_a_github_slug_is_refused_before_any_gh_call(tmp_path):
    # git reads `octo/app` as the local repo below; `gh repo view octo/app` would read a GitHub slug.
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    # A real repo at <repo>/octo/app, so git can use the relative origin as a path.
    _git("clone", "-q", "--bare", str(tmp_path / "origin.git"), str(repo / "octo" / "app"))
    _git("remote", "set-url", "origin", "octo/app", cwd=repo)
    assert _git("ls-remote", "origin", "refs/heads/temp-x", cwd=repo)
    _refuses_local_origin(tmp_path, repo)


@pytest.mark.parametrize("kind", ["absolute", "file-url", "FILE-URL"])
def test_a_local_or_file_origin_is_refused_before_any_gh_call(tmp_path, kind):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    bare = tmp_path / "origin.git"
    url = {"absolute": str(bare), "file-url": f"file://{bare}", "FILE-URL": f"FILE://{bare}"}[kind]
    _git("remote", "set-url", "origin", url, cwd=repo)
    _refuses_local_origin(tmp_path, repo)


def test_a_local_path_push_url_makes_delete_exit_2_without_asking_gh(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    _git("remote", "set-url", "--push", "origin", str(tmp_path / "origin.git"), cwd=repo)
    dry, calls = _run(tmp_path, repo, dry_run=True)
    assert "WARN: origin pushes to a different repo than it fetches from; --delete will refuse." \
        in dry.stdout, dry.stdout + dry.stderr
    assert not any(c.startswith("repo view") and "origin.git" in c for c in calls), calls
    done, _ = _run(tmp_path, repo, token=_token(dry))
    assert done.returncode == 2, done.stdout + done.stderr
    assert _origin_tip(tmp_path, "temp-x") == _git("rev-parse", "main", cwd=repo)


def test_audit_uses_the_calling_worktrees_origin(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    _git("config", "extensions.worktreeConfig", "true", cwd=repo)
    _git("config", "--unset", "remote.origin.url", cwd=repo)
    _git("config", "--worktree", "remote.origin.url", ORIGIN_SCP, cwd=repo)
    run, _ = _run(tmp_path, repo, **_merged_release_env(repo))
    assert run.returncode == 0, run.stdout + run.stderr
    assert "KEPT (unmerged work, no open PR): temp-x" in run.stdout
    assert _origin_tip(tmp_path, "temp-x") == tip


def test_audit_uses_the_origin_selected_by_a_conditional_include(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    _git("config", "--unset", "remote.origin.url", cwd=repo)
    config = tmp_path / "origin.config"
    _git("config", "--file", str(config), "remote.origin.url", ORIGIN_SCP, cwd=repo)
    _git("config", f"includeIf.gitdir:{repo}/.git.path", str(config), cwd=repo)
    done, _ = _run(tmp_path, repo)
    assert done.returncode == 0, done.stdout + done.stderr
    assert _origin_tip(tmp_path, "temp-x") is None


def test_newly_gone_upstream_does_not_authorize_deleting_unmerged_local_work(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo, "feat")
    _git("branch", "--set-upstream-to=origin/feat", "feat", cwd=repo)
    _git("update-ref", "-d", "refs/heads/feat", cwd=tmp_path / "origin.git")
    done, _ = _run(tmp_path, repo, **_merged_release_env(repo))
    assert done.returncode == 5, done.stdout + done.stderr
    assert f"local feat {tip}" in done.stdout
    assert _git("rev-parse", "feat", cwd=repo) == tip


def test_temp_branch_merged_head_differs_from_tip_is_kept(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)))
    assert done.returncode == 0
    assert "KEPT (unmerged work, no open PR): temp-x" in done.stdout
    assert _origin_tip(tmp_path, "temp-x") == tip


def test_temp_branch_equal_to_merged_head_is_deleted(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo, "feature/temp-x")
    done, calls = _run(tmp_path, repo, **_merged_release_env(repo, _merged_pr(tip)))
    assert done.returncode == 0, done.stderr
    assert any(c.startswith("pr list --state open --head feature/temp-x ") for c in calls), calls
    assert any(c.startswith("pr list --state all --head feature/temp-x ") for c in calls), calls
    assert "ORPHAN (merged, no open PR): feature/temp-x" in done.stdout
    assert _origin_tip(tmp_path, "feature/temp-x") is None


_NOT_A_SAME_REPO_MERGE = [
    pytest.param("MERGED", True, id="fork"),
    pytest.param("MERGED", None, id="missing-field"),
    pytest.param("CLOSED", False, id="closed-same-repo"),
    pytest.param("OPEN", False, id="open-same-repo"),
]


def _pr_with(state, cross, tip):
    pr = {"state": state, "headRefOid": tip}
    if cross is not None:
        pr["isCrossRepository"] = cross
    return json.dumps([pr])


@pytest.mark.parametrize("state,cross", _NOT_A_SAME_REPO_MERGE)
def test_fork_pr_with_same_head_does_not_allow_delete(tmp_path, state, cross):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    done, _ = _run(tmp_path, repo, **_merged_release_env(repo, _pr_with(state, cross, tip)))
    assert done.returncode == 0
    assert "KEPT (unmerged work, no open PR): temp-x" in done.stdout
    assert _origin_tip(tmp_path, "temp-x") == tip


@pytest.mark.parametrize("state,cross", _NOT_A_SAME_REPO_MERGE)
def test_squash_merged_local_branch_is_kept_for_a_pr_that_is_not_a_same_repo_merge(
        tmp_path, state, cross):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_pr_with(state, cross, tip))
    assert done.returncode == 5, done.stdout + done.stderr
    assert _git("rev-parse", "feat", cwd=repo) == tip


def test_temp_branch_kept_when_merged_lookup_fails(tmp_path):
    repo = _setup(tmp_path)
    tip = _unmerged_temp(repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)),
                   ALL_HOOK=_FAIL_TEMP_LOOKUP)
    assert done.returncode == 3
    assert "UNKNOWN (" in done.stdout and "; left alone): temp-x" in done.stdout
    assert _origin_tip(tmp_path, "temp-x") == tip
    assert _origin_tip(tmp_path, "release/merged") is None


def test_temp_branch_on_main_is_deleted(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    done, _ = _run(tmp_path, repo, ALL_RC="1")
    assert done.returncode == 0
    assert "Deleted remote: temp-x" in done.stdout
    assert _origin_tip(tmp_path, "temp-x") is None
    empty, _ = _run(tmp_path, repo, token=_token(done))
    assert empty.returncode == 0
    assert "Nothing to clean up!" in empty.stdout and _token(empty) is None


def test_temp_branch_merged_to_develop_is_deleted(tmp_path):
    repo = _setup(tmp_path)
    _unmerged_temp(repo)
    _git("push", "-q", "origin", "temp-x:develop", cwd=repo)
    done, _ = _run(tmp_path, repo, **_merged_release_env(repo))
    assert done.returncode == 0
    assert _origin_tip(tmp_path, "temp-x") is None


def test_an_open_fork_pr_keeps_a_merged_temp_branch_active(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    done, _ = _run(tmp_path, repo, OPEN_JSON='[{"number":12,"isCrossRepository":true}]')
    assert done.returncode == 0
    assert "ACTIVE (has open PR): temp-x" in done.stdout
    category = done.stdout.split("--- Category 3:", 1)[1].split("--- Category 4:", 1)[0]
    assert "(none found)" not in category
    assert _origin_tip(tmp_path, "temp-x") == _git("rev-parse", "main", cwd=repo)


def test_moved_branch_is_kept_by_the_lease(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    token = _token(dry)
    assert token
    other = tmp_path / "other"
    _git("clone", "-q", "-b", "temp-x", str(tmp_path / "origin.git"), str(other))
    _git("commit", "-q", "--allow-empty", "-m", "new work", cwd=other)
    _git("push", "-q", "origin", "temp-x", cwd=other)
    moved = _git("rev-parse", "HEAD", cwd=other)
    # Bring the new commit into this repo without moving the tracking ref.
    _git("fetch", "-q", str(other), "HEAD:refs/moved/temp-x", cwd=repo)
    # Just before the script's push, the tracking ref is moved to the new tip. A bare
    # --force-with-lease would trust that ref and succeed. Only the explicit lease holds.
    _wrap_git(tmp_path, '[ "$3" = fetch ] && exit 0\n'
                        f'[ "$1" = push ] && "$REAL_GIT" update-ref refs/remotes/origin/temp-x {moved}')
    done, _ = _run(tmp_path, repo, token=token)
    assert _origin_tip(tmp_path, "temp-x") == moved, done.stdout + done.stderr
    assert done.returncode == 5
    assert "moved since the audit" in done.stdout + done.stderr


def test_superseded_dependabot_close_does_not_delete_branch(tmp_path):
    repo = _setup(tmp_path)
    prs = ("12|dependabot/npm_and_yarn/lodash-4.17.21|old\n"
           "13|dependabot/npm_and_yarn/lodash-4.17.22|new")
    done, calls = _run(tmp_path, repo, PRS=prs)
    assert done.returncode == 0
    closes = [c for c in calls if c.startswith("pr close 12 ")]
    assert len(closes) == 1 and _no_delete_flag(closes[0].split())
    flags = _flags(tmp_path)
    assert flags and _no_delete_flag(flags), flags


def test_token_hashes_the_exact_sorted_action_lines(tmp_path):
    repo = _setup(tmp_path)
    local = _gone_branch(tmp_path, repo)
    main = _git("rev-parse", "main", cwd=repo)
    _git("push", "-q", "origin", "main:temp-x|y", "main:release/r", cwd=repo)
    env = dict(PRS="8|dependabot/npm_and_yarn/x-1.0.0|old\n10|dependabot/npm_and_yarn/x-1.0.1|new",
               **_merged_release_env(repo, _merged_pr(local)),
               PR_ISSUES=json.dumps([{"number": 5, "title": "PR #10", "author": {"login": "octo"}}]))
    git_log = tmp_path / "git.log"
    env["GIT_CALL_LOG"] = str(git_log)
    _wrap_git(tmp_path, 'echo "$*" >> "$GIT_CALL_LOG"')
    lines = (f"repo octo/app\npush {ORIGIN_SCP}\nclose 10 tracked\nclose 8 superseded-by 10\nlocal feat {local}\n"
             f"remote release/r {main}\nremote temp-x|y {main}\n")
    token = subprocess.check_output(["git", "hash-object", "--stdin"],
                                    input=lines + _hidden_block(repo), text=True, cwd=repo).strip()
    expected = f"=== Plan ===\n{lines}Plan token: {token}\n"
    dry, calls = _run(tmp_path, repo, dry_run=True, token="ignored", equals=True, **env)
    assert expected in dry.stdout
    audit_calls = git_log.read_text().splitlines()
    for branch in ("temp-x|y", "release/r"):
        assert audit_calls.count(f"rev-parse --verify -q refs/remotes/origin/{branch}") == 1
    assert not any(c.startswith("pr close") for c in calls)
    assert _origin_tip(tmp_path, "temp-x|y") == main
    done, _ = _run(tmp_path, repo, equals=True, token=_token(dry), **env)
    assert done.returncode == 0
    assert expected in done.stdout
    assert _origin_tip(tmp_path, "temp-x|y") is None
    assert _origin_tip(tmp_path, "release/r") is None


@pytest.mark.parametrize("branch", ["temp-x", "hotfix/x"])
@pytest.mark.parametrize("failure", ["tip", "ancestry", "fetch"])
def test_git_lookup_errors_are_unknown(tmp_path, branch, failure):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", f"main:{branch}", cwd=repo)
    tip = _git("rev-parse", "main", cwd=repo)
    fail = {"tip": f'[ "$*" = "rev-parse --verify -q refs/remotes/origin/{branch}" ]',
            "ancestry": '[ "$1" = merge-base ]', "fetch": '[ "$3" = fetch ]'}
    _wrap_git(tmp_path, f"{fail[failure]} && exit 128")
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(tip))
    assert done.returncode == 3, done.stdout + done.stderr
    assert "UNKNOWN (" in done.stdout and f"; left alone): {branch}" in done.stdout
    assert _origin_tip(tmp_path, branch) == tip


@pytest.mark.parametrize("ls_remote_fails", [False, True])
def test_refused_delete_continues_and_takes_precedence_over_unknown(tmp_path, ls_remote_fails):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:release/refused", "main:release/z", "main:temp-unknown", cwd=repo)
    hook = tmp_path / "origin.git" / "hooks" / "update"
    hook.write_text('#!/bin/sh\n[ "$1" != refs/heads/release/refused ]\n')
    hook.chmod(0o755)
    if ls_remote_fails:
        _wrap_git(tmp_path, '[ "$1" = ls-remote ] && exit 128')
    main = _git("rev-parse", "main", cwd=repo)
    done, _ = _run(tmp_path, repo, OPEN_RC="1", ALL_JSON=_merged_pr(main))
    assert done.returncode == 5
    assert "SKIPPED remote (push refused): release/refused" in done.stdout + done.stderr
    assert _origin_tip(tmp_path, "release/refused") == main
    assert _origin_tip(tmp_path, "temp-unknown") == main
    assert _origin_tip(tmp_path, "release/z") is None


def test_branch_already_gone_is_not_a_push_error(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    assert _token(dry)
    _git("update-ref", "-d", "refs/heads/temp-x", cwd=tmp_path / "origin.git")
    _wrap_git(tmp_path, '[ "$3" = fetch ] && exit 0')
    done, _ = _run(tmp_path, repo, token=_token(dry))
    assert done.returncode == 0
    assert "Already gone: temp-x" in done.stdout
    assert _origin_tip(tmp_path, "temp-x") is None


_TWO_PRS = ("1|dependabot/npm_and_yarn/pkg-1.0.0|old\n2|dependabot/npm_and_yarn/pkg-2.0.0|new")


def test_the_token_is_bound_to_the_repo(tmp_path):
    repo = _setup(tmp_path)
    app, _ = _run(tmp_path, repo, dry_run=True, PRS=_TWO_PRS)
    other, _ = _run(tmp_path, repo, dry_run=True, PRS=_TWO_PRS, REPO_NAME="octo/other")
    assert _token(app) and _token(other) and _token(app) != _token(other)
    push = f"push {ORIGIN_SCP}\n"
    assert f"=== Plan ===\nrepo octo/app\n{push}close 1 superseded-by 2\n" in app.stdout
    assert f"=== Plan ===\nrepo octo/other\n{push}close 1 superseded-by 2\n" in other.stdout
    done, calls = _run(tmp_path, repo, token=_token(app), PRS=_TWO_PRS, REPO_NAME="octo/other")
    assert done.returncode == 4, done.stdout + done.stderr
    assert not any(c.startswith("pr close") for c in calls)


def _sort_order(locale):
    names = "remote temp-B\nremote temp-a\n"
    return subprocess.run(["sort"], input=names, text=True, capture_output=True,
                          env=dict(os.environ, LC_ALL=locale)).stdout


def test_the_plan_lists_branches_in_c_order_whatever_the_locale(tmp_path):
    if _sort_order("en_US.UTF-8") == _sort_order("C"):
        pytest.skip("this host's sort orders temp-B and temp-a the same under en_US.UTF-8 as under C "
                    "(the en_US.UTF-8 locale is missing or sorts like C), so the test cannot tell them apart")
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-B", "main:temp-a", cwd=repo)
    main = _git("rev-parse", "main", cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True, LC_ALL="en_US.UTF-8")
    plan = f"repo octo/app\npush {ORIGIN_SCP}\nremote temp-B {main}\nremote temp-a {main}\n"
    assert f"=== Plan ===\n{plan}" in dry.stdout
    expected = subprocess.check_output(["git", "hash-object", "--stdin"],
                                       input=plan + _hidden_block(repo), text=True, cwd=repo).strip()
    assert _token(dry) == expected


def test_hotfix_branch_is_unknown_when_origin_main_is_missing(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:hotfix/x", cwd=repo)
    tip = _git("rev-parse", "main", cwd=repo)
    _git("update-ref", "-d", "refs/heads/main", cwd=tmp_path / "origin.git")
    done, _ = _run(tmp_path, repo)
    assert done.returncode == 3, done.stdout + done.stderr
    assert "UNKNOWN (origin/main lookup failed; left alone): hotfix/x" in done.stdout
    assert _origin_tip(tmp_path, "hotfix/x") == tip


def test_dry_run_with_a_failed_lookup_exits_3_and_still_prints_the_plan_and_token(tmp_path):
    repo = _setup(tmp_path)
    _unmerged_temp(repo)
    done, _ = _run(tmp_path, repo, dry_run=True, ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)),
                   ALL_HOOK=_FAIL_TEMP_LOOKUP)
    assert done.returncode == 3, done.stdout + done.stderr
    assert "=== Plan ===\nrepo octo/app\n" in done.stdout
    assert "\nremote release/merged " in done.stdout
    assert _token(done)
    assert "remote temp-x" not in done.stdout


def test_the_tracked_pr_close_does_not_delete_the_branch_or_promise_that_github_does(tmp_path):
    repo = _setup(tmp_path)
    issue = {"number": 5, "title": "t", "body": "Tracks PR #12", "state": "OPEN",
             "author": {"login": "octo", "is_bot": False}}
    done, calls = _run(tmp_path, repo, PRS="12|dependabot/npm_and_yarn/lodash-4.17.21|Bump lodash",
                       PR_ISSUES=json.dumps([issue]))
    assert done.returncode == 0, done.stdout + done.stderr
    assert any(c.startswith("pr close 12 ") for c in calls), calls
    log = "\n".join(calls)
    assert "--delete-branch" not in log
    assert ("Closing this PR since the work is tracked via the issue(s) above. "
            "Dependabot normally deletes its own branch once the PR is closed.") in log
    assert "GitHub will" not in log
    assert "auto-delete" not in log
    flags = _flags(tmp_path)
    assert flags and _no_delete_flag(flags), flags


def test_a_failed_pr_close_exits_5(tmp_path):
    repo = _setup(tmp_path)
    done, calls = _run(tmp_path, repo, PRS=_TWO_PRS, CLOSE_RC="1")
    assert any(c.startswith("pr close 1 ") for c in calls), calls
    assert "SKIPPED PR #1 (could not close)" in done.stdout
    assert done.returncode == 5, done.stdout + done.stderr


def test_a_failed_pr_close_wins_over_an_unknown_lookup(tmp_path):
    repo = _setup(tmp_path)
    _unmerged_temp(repo)
    done, _ = _run(tmp_path, repo, PRS=_TWO_PRS, CLOSE_RC="1",
                   ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)), ALL_HOOK=_FAIL_TEMP_LOOKUP)
    assert done.returncode == 5, done.stdout + done.stderr


def test_a_local_branch_checked_out_in_another_worktree_is_not_deleted(tmp_path):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    _git("worktree", "add", "-q", str(tmp_path / "wt"), "feat", cwd=repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(tip))
    assert "SKIPPED local (git refused: " in done.stderr and "feat" in done.stderr
    assert _git("rev-parse", "feat", cwd=repo) == tip
    assert done.returncode == 5, done.stdout + done.stderr


def test_a_local_branch_that_moves_after_the_pr_lookup_is_kept(tmp_path):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    main = _git("rev-parse", "main", cwd=repo)
    # The tip is read again right before the squash delete, after the PR lookup.
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(tip),
                   ALL_HOOK=f"git update-ref refs/heads/feat {main}")
    assert _git("rev-parse", "feat", cwd=repo) == main, done.stdout + done.stderr
    assert "SKIPPED local (changed since the audit): feat" in done.stderr
    assert done.returncode == 5


def test_a_safe_delete_candidate_that_moves_before_the_delete_is_kept(tmp_path):
    repo = _setup(tmp_path)
    _gone_branch(tmp_path, repo)
    _git("merge", "-q", "--ff-only", "feat", cwd=repo)
    # feat is now in HEAD. Move it to a commit the audit never saw, during the ancestry check.
    other = _git("rev-parse", "main~1", cwd=repo)
    _wrap_git(tmp_path, f'[ "$1" = merge-base ] && "$REAL_GIT" update-ref refs/heads/feat {other}')
    done, _ = _run(tmp_path, repo)
    assert _git("rev-parse", "feat", cwd=repo) == other, done.stdout + done.stderr
    assert "SKIPPED local (changed since the audit): feat" in done.stderr
    assert done.returncode == 5


@pytest.mark.parametrize("via", ["squash", "safe"])
def test_a_local_branch_that_is_already_gone_is_not_an_error(tmp_path, via):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    if via == "squash":
        env = dict(ALL_JSON=_merged_pr(tip), ALL_HOOK="git update-ref -d refs/heads/feat")
    else:
        _git("merge", "-q", "--ff-only", "feat", cwd=repo)
        _wrap_git(tmp_path, '[ "$1" = merge-base ] && "$REAL_GIT" update-ref -d refs/heads/feat')
        env = {}
    done, _ = _run(tmp_path, repo, **env)
    assert "Already gone: feat" in done.stdout, done.stdout + done.stderr
    assert done.returncode == 0, done.stdout + done.stderr


def test_a_deleted_local_branch_loses_its_config_section(tmp_path):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(tip))
    assert "feat" not in _branches(repo), done.stdout + done.stderr
    assert subprocess.run(["git", "config", "--get-regexp", r"^branch\.feat\."], cwd=repo,
                          capture_output=True).returncode == 1
    assert done.returncode == 0


def test_a_local_branch_not_merged_into_head_is_kept_by_the_ancestry_guard(tmp_path):
    repo = _setup(tmp_path)
    tip = _gone_branch(tmp_path, repo)
    _wrap_git(tmp_path, '[ "$3" = fetch ] && exit 0')
    done, _ = _run(tmp_path, repo)
    assert "SKIPPED local (not verified merged): feat" in done.stdout + done.stderr
    assert _git("rev-parse", "feat", cwd=repo) == tip
    assert done.returncode == 5


def test_a_refused_remote_delete_shows_git_s_reason_under_the_skipped_line(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:release/refused", cwd=repo)
    hook = tmp_path / "origin.git" / "hooks" / "update"
    lines = "\n".join(f"echo 'reason line {i}' >&2" for i in range(8))
    hook.write_text(f"#!/bin/sh\n{lines}\nexit 1\n")
    hook.chmod(0o755)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)))
    out = done.stdout.splitlines()
    at = out.index("  SKIPPED remote (push refused): release/refused")
    shown = [ln for ln in out[at + 1:at + 9] if ln.startswith("    ")]
    assert 1 <= len(shown) <= 5, out
    assert "reason line 0" in "\n".join(shown)
    assert done.returncode == 5


def test_every_fetch_ignores_the_configured_refmap_and_tags(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    # Without --refmap= this would write refs/heads/mirror/*, and a tag on origin would come along.
    _git("config", "remote.origin.fetch", "+refs/heads/*:refs/heads/mirror/*", cwd=repo)
    _git("tag", "v1", cwd=repo)
    _git("push", "-q", "origin", "v1", cwd=repo)
    _git("tag", "-d", "v1", cwd=repo)
    done, _ = _run(tmp_path, repo, dry_run=True)
    # A host git without --refmap= fails the fetch loudly here: every branch would be UNKNOWN.
    assert done.returncode == 0 and "UNKNOWN" not in done.stdout, done.stdout + done.stderr
    assert "remote temp-x " in done.stdout
    assert _git("for-each-ref", "refs/heads/mirror", cwd=repo) == ""
    assert _git("tag", "--list", cwd=repo) == ""
    assert _git("rev-parse", "refs/remotes/origin/temp-x", cwd=repo) == _git("rev-parse", "main", cwd=repo)
    # A confirmed run also fetches once more at the end: it must keep to the same rules.
    done, _ = _run(tmp_path, repo)
    assert done.returncode == 0 and "Deleted remote: temp-x" in done.stdout, done.stdout + done.stderr
    assert _git("for-each-ref", "refs/heads/mirror", cwd=repo) == ""
    assert _git("tag", "--list", cwd=repo) == ""


def test_a_refused_push_shows_what_git_wrote_to_stdout_too(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:release/refused", cwd=repo)
    _wrap_git(tmp_path, '[ "$1" = push ] && { echo "hook said no (stdout)"; exit 1; }')
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)))
    assert "    hook said no (stdout)" in done.stdout, done.stdout + done.stderr
    assert done.returncode == 5


def test_a_change_to_the_push_url_changes_the_token_and_no_credential_is_shown(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    plain, _ = _run(tmp_path, repo, dry_run=True)
    _git("remote", "set-url", "--push", "origin", "https://bob:s3cret@example.invalid/octo/app.git",
         cwd=repo)
    other, _ = _run(tmp_path, repo, dry_run=True)
    assert _token(plain) and _token(other) and _token(plain) != _token(other)
    _git("remote", "set-url", "--push", "origin", "https://bob:s3cret@example.invalid/octo/app2.git",
         cwd=repo)
    third, _ = _run(tmp_path, repo, dry_run=True)
    assert _token(third) not in (_token(plain), _token(other))
    for run in (other, third):
        assert "s3cret" not in run.stdout + run.stderr and "bob" not in run.stdout + run.stderr
        assert "push https://example.invalid/octo/app" in run.stdout


def test_a_credential_in_the_url_is_not_shown_by_a_confirmed_run(tmp_path):
    repo = _setup(tmp_path)
    url = "https://bob:s3cret@example.invalid/octo/app.git"
    _git("remote", "set-url", "--push", "origin", url, cwd=repo)
    _git("push", "-q", "--no-verify", str(tmp_path / "origin.git"), "main:refs/heads/release/r",
         cwd=repo)
    # A failing push whose stderr holds the raw URL, as git prints it on a network error.
    _wrap_git(tmp_path, f'[ "$1" = push ] && {{ echo "fatal: unable to access \'{url}\': boom" >&2; exit 1; }}')
    # gh resolves this push URL to origin's own repo, so the delete is not refused.
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(_git("rev-parse", "main", cwd=repo)),
                   KNOWN_URLS="https://example.invalid/octo/app.git")
    assert "s3cret" not in done.stdout + done.stderr, done.stdout + done.stderr
    assert "SKIPPED remote (push refused): release/r" in done.stdout
    assert "fatal: unable to access 'https://example.invalid/octo/app.git'" in done.stdout


def test_a_push_insteadof_rewrite_changes_the_token_and_the_push_line(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    plain, _ = _run(tmp_path, repo, dry_run=True)
    other = "git@github.com:octo/mirror.git"
    _git("config", f"url.{other}.pushInsteadOf", ORIGIN_SCP, cwd=repo)
    rewritten, _ = _run(tmp_path, repo, dry_run=True)
    assert _token(plain) and _token(rewritten) and _token(plain) != _token(rewritten)
    assert f"push {other}\n" in rewritten.stdout
    assert f"push {ORIGIN_SCP}\n" not in rewritten.stdout


def test_an_empty_pushurl_resets_the_list_before_the_push_urls_are_counted(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    # Git forgets the first pushurl at the empty one: only the last one stays.
    for value in ("git@github.com:octo/old.git", "", ORIGIN_SCP):
        _git("config", "--add", "remote.origin.pushurl", value, cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    assert "more than one push URL" not in dry.stdout
    done, _ = _run(tmp_path, repo, token=_token(dry))
    assert done.returncode == 0, done.stdout + done.stderr
    assert _origin_tip(tmp_path, "temp-x") is None
    # Two urls after the reset: --delete refuses.
    _git("push", "-q", "origin", "main:temp-y", cwd=repo)
    _git("config", "--add", "remote.origin.pushurl", "git@github.com:octo/mirror.git", cwd=repo)
    warned, _ = _run(tmp_path, repo, dry_run=True)
    assert "WARN: origin has more than one push URL; --delete will refuse." in warned.stdout
    refused, _ = _run(tmp_path, repo, token=_token(warned))
    assert refused.returncode == 2, refused.stdout + refused.stderr
    assert _origin_tip(tmp_path, "temp-y") == _git("rev-parse", "main", cwd=repo)


@pytest.mark.parametrize("url, shown", [
    ("https://bob:s3cret@example.invalid/octo/app.git", "https://example.invalid/octo/app.git"),
    ("ssh://bob:s3cret@example.invalid/octo/app.git", "ssh://example.invalid/octo/app.git"),
    ("bob:s3cret@example.invalid:octo/app.git", "bob@example.invalid:octo/app.git"),
    ("git@example.invalid:octo/app.git", "git@example.invalid:octo/app.git"),
])
def test_the_printed_plan_never_holds_a_password_from_a_push_url(tmp_path, url, shown):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    _git("remote", "set-url", "--push", "origin", url, cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    assert "s3cret" not in dry.stdout + dry.stderr
    assert dry.stdout.split("=== Plan ===\n")[1].splitlines()[:2] == ["repo octo/app", f"push {shown}"]


def test_an_unreadable_push_url_exits_1_before_the_plan(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    _wrap_git(tmp_path, '[ "$1" = remote ] && exit 1')
    done, _ = _run(tmp_path, repo, dry_run=True)
    assert done.returncode == 1, done.stdout + done.stderr
    assert "ERROR: Could not read origin's push URLs. Nothing was changed." in done.stderr
    assert "=== Plan ===" not in done.stdout and not _token(done)


def test_the_fetches_leave_fetch_head_alone(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    fetch_head = repo / ".git" / "FETCH_HEAD"
    fetch_head.write_text("sentinel\n")
    os.utime(fetch_head, (1_000_000_000, 1_000_000_000))
    dry, _ = _run(tmp_path, repo, dry_run=True)
    assert "remote temp-x " in dry.stdout
    done, _ = _run(tmp_path, repo)  # a confirmed run also fetches again at the end
    assert done.returncode == 0, done.stdout + done.stderr
    assert fetch_head.read_text() == "sentinel\n"
    assert fetch_head.stat().st_mtime == 1_000_000_000


def test_a_local_branch_gone_before_the_pr_lookup_is_not_an_error(tmp_path):
    repo = _setup(tmp_path)
    _gone_branch(tmp_path, repo)  # not in HEAD, so the merge-base check fails and the PR lookup would run
    _wrap_git(tmp_path, '[ "$1" = merge-base ] && "$REAL_GIT" update-ref -d refs/heads/feat')
    done, _ = _run(tmp_path, repo, ALL_RC="1")  # a PR lookup would fail
    assert "Already gone: feat" in done.stdout, done.stdout + done.stderr
    assert "could not look up the PR" not in done.stderr
    assert done.returncode == 0, done.stdout + done.stderr


def test_two_push_urls_make_delete_exit_2_and_change_nothing(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    assert _token(dry) and "more than one push URL" not in dry.stdout
    _git("config", "--add", "remote.origin.pushurl", ORIGIN_SCP, cwd=repo)
    _git("config", "--add", "remote.origin.pushurl", "git@github.com:octo/mirror.git", cwd=repo)
    warned, _ = _run(tmp_path, repo, dry_run=True)
    assert warned.returncode == 0
    assert "WARN: origin has more than one push URL; --delete will refuse." in warned.stdout
    done, calls = _run(tmp_path, repo, token=_token(warned))
    assert done.returncode == 2, done.stdout + done.stderr
    assert "Refusing to delete: origin has more than one push URL." in done.stderr
    assert _origin_tip(tmp_path, "temp-x") == _git("rev-parse", "main", cwd=repo)
    assert not any(c.startswith("pr close") for c in calls)


def test_the_printed_plan_starts_with_the_repo_name(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    dry, _ = _run(tmp_path, repo, dry_run=True)
    assert dry.stdout.split("=== Plan ===\n")[1].splitlines()[0] == "repo octo/app", dry.stdout


def test_a_failed_repo_url_lookup_exits_1_before_the_plan(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:temp-x", cwd=repo)
    done, _ = _run(tmp_path, repo, dry_run=True, URL_RC="1")
    assert done.returncode == 1, done.stdout + done.stderr
    assert "repo url" in done.stderr
    assert "=== Plan ===" not in done.stdout and not _token(done)


def test_a_symbolic_ref_branch_never_deletes_the_branch_it_points_to(tmp_path):
    repo = _setup(tmp_path)
    _git("push", "-q", "origin", "main:release/merged", cwd=repo)
    _git("symbolic-ref", "refs/heads/alias", "refs/heads/main", cwd=repo)
    _git("config", "branch.alias.remote", "origin", cwd=repo)
    _git("config", "branch.alias.merge", "refs/heads/alias", cwd=repo)
    main = _git("rev-parse", "main", cwd=repo)
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(main))
    assert done.returncode == 0, done.stdout + done.stderr
    assert _git("rev-parse", "main", cwd=repo) == main
    assert "main" in _branches(repo)
    assert _origin_tip(tmp_path, "release/merged") is None


def test_a_branch_named_by_a_rebase_in_progress_is_kept(tmp_path):
    repo = _setup(tmp_path)
    (repo / "f").write_text("base\n")
    _git("add", "f", cwd=repo)
    _git("commit", "-q", "-m", "base", cwd=repo)
    _git("checkout", "-q", "-b", "topic", cwd=repo)
    (repo / "f").write_text("topic\n")
    _git("commit", "-q", "-am", "topic work", cwd=repo)
    _git("push", "-q", "-u", "origin", "topic", cwd=repo)
    _git("checkout", "-q", "main", cwd=repo)
    (repo / "f").write_text("main\n")
    _git("commit", "-q", "-am", "main work", cwd=repo)
    _git("push", "-q", "origin", "--delete", "topic", cwd=repo)
    _git("fetch", "-q", "--prune", cwd=repo)
    tip = _git("rev-parse", "topic", cwd=repo)
    _git("checkout", "-q", "topic", cwd=repo)
    stopped = subprocess.run(["git", "-c", "user.email=t@e", "-c", "user.name=t", "rebase", "main"],
                             cwd=repo, capture_output=True, text=True)
    assert stopped.returncode != 0 and (repo / ".git" / "rebase-merge").is_dir(), stopped
    done, _ = _run(tmp_path, repo, ALL_JSON=_merged_pr(tip))
    assert "SKIPPED local (git refused: " in done.stderr and "topic" in done.stderr
    assert _git("rev-parse", "refs/heads/topic", cwd=repo) == tip
    assert done.returncode == 5, done.stdout + done.stderr


def test_a_gone_upstream_branch_whose_tip_is_in_head_is_deleted_without_a_pr(tmp_path):
    repo = _setup(tmp_path)
    _gone_branch(tmp_path, repo)
    _git("merge", "-q", "--ff-only", "feat", cwd=repo)
    done, _ = _run(tmp_path, repo)
    assert "Deleted local: feat" in done.stdout, done.stdout + done.stderr
    assert "feat" not in _branches(repo)
    assert done.returncode == 0
