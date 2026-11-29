---
name: prune-branches
description: "Audits and cleans stale git branches across local and remote. Use when: (1) repository has accumulated stale feature/hotfix/release branches after merges, (2) Dependabot PRs pile up with superseded older versions, (3) temp branches from git-flow-finish scripts linger as orphans, (4) git branch -d fails with 'not fully merged' on squash-merged branches, (5) periodic repo hygiene after multiple releases or hotfix cycles, (6) Dependabot PRs have been triaged into GitHub issues and the original PRs are stale, (7) 'branch cleanup' or /git-branch-cleanup (the old name of this skill)."
metadata:
  version: 2.1.2
---

# Git Branch Cleanup

## Problem

Git Flow workflows and Dependabot generate many branches. After squash-merges, hotfix finishes, and dependency update cycles, stale branches accumulate across local and remote. Manual cleanup is tedious and error-prone — squash-merged branches appear "not fully merged" to `git branch -d`, finished hotfix/release branches linger after tags are created, and temp branches from git-flow-finish scripts become orphans.

## Quick Check

```bash
# 1. Dry run: audit, plan and token. It changes no branch, PR or issue.
#    It does run `git fetch --prune origin`, which updates remote-tracking refs.
"${CLAUDE_SKILL_DIR}/scripts/cleanup-branches.sh"

# 2. Show the user the plan and ask. Only after their yes:
"${CLAUDE_SKILL_DIR}/scripts/cleanup-branches.sh" --delete --confirm <token>

# Usage
"${CLAUDE_SKILL_DIR}/scripts/cleanup-branches.sh" --help
```

Always show the user the `=== Plan ===` lines and get a yes before step 2. Never use a token unless the user has seen the plan it belongs to. If step 2 exits 4, show the new plan and ask again.

The repo is always origin's: the script asks gh about origin's URL (`gh repo view <origin url>`, with any `user[:password]@` removed) and passes `--repo <its url>` to every `gh pr` and `gh issue` call. gh's default repo (`gh repo set-default`, `GH_REPO`) is never used, so in a fork whose default is upstream, an upstream PR does not count. Origin must be a remote URL (https, ssh or `user@host:owner/repo`), never a local path or a `file://` URL: gh would read a relative path such as `octo/app` as a GitHub slug, while git reads it as a directory. If origin is a local path, or gh cannot read it as a GitHub repo (an SSH host alias such as `git@work:owner/repo.git`), the run exits 1 before the audit and before any gh call; use a `github.com` URL for origin. Each push URL is held to the same rules, and gh's repo url (host included) must equal origin's. If a push URL is a local path, resolves to a different repo or host than the fetch URL, or gh cannot read it, `--delete` exits 2 before any write (`Refusing to delete: origin pushes to a different repo than it fetches from.`), and the dry run warns.

The dry run prints the audit, then `=== Plan ===`. The first plan line is `repo <owner/name>`. Next come one `push <url>` line per push URL, as git resolves it (`git remote get-url --push --all origin`, so `insteadOf`, `pushInsteadOf` and an empty `pushurl` reset count), with any `user[:password]@` part removed. The token also hashes the repo's `gh repo view` url and the raw push URLs, which are never printed, so a token only works for the repo and push URLs it was made for. If the repo url lookup or the push URL lookup fails, the run exits 1 before the plan. `--delete` needs one push URL: with more than one it exits 2 (`Refusing to delete: origin has more than one push URL.`) before any write, and the dry run warns. One sorted line per action follows. The line formats are `push <url>`, `local <branch> <sha>`, `remote <branch> <sha>`, `close <pr> superseded-by <newer>`, and `close <pr> tracked`. The last line is `Plan token: <token>`. Step 2 rebuilds the plan and applies it only if the token matches. A missing or different token prints the plan and changes no branch, PR or issue.

- `0` OK.
- `1` Not a git repo, `gh` or `jq` is missing, or the run could not read origin's URL, its GitHub repo or its push URLs, or origin is a local path rather than a remote URL; nothing was changed.
- `2` Usage error (an argument is unknown or `--confirm` has no value), or `--delete` with more than one push URL, or with a push URL that resolves to another repo or host or that gh cannot read.
- `3` A lookup failed. The affected branches were left alone. With `--delete`, the run still applies the planned actions and leaves the UNKNOWN branches alone.
- `4` No token was provided or the plan changed.
- `5` At least one planned action was not applied: a remote delete was refused or the branch moved, a PR close failed, or a local delete was skipped (for example the branch changed, is checked out in a worktree, or was not verified merged). A branch that is already gone is not a skip. 5 wins over 3.

## What It Detects

| Category | Detection Method | Deletion Strategy |
|----------|-----------------|-------------------|
| Local branches with remote `[gone]` | `git for-each-ref` where `%(upstream:track)` is `[gone]` | `git branch -d` when the audited tip is in `HEAD`, or `git branch -D` when a merged PR from the same repo has a head commit equal to the audited tip (checked with `gh pr list`). The script re-reads the tip right before the delete and skips the branch if it moved. Git's own delete refuses a branch in use by a worktree, a rebase or a bisect: `SKIPPED local (git refused: <git's message>)`, exit 5. Otherwise skipped. |
| Finished hotfix/release branches | The tip must be an ancestor of `origin/main` AND equal the `headRefOid` of a merged PR from the same repo (`isCrossRepository == false`). A branch pushed from main with no commits of its own, a reused name, or a release merged locally with no PR is reported as `KEPT (on main, no merged PR at this tip)`. A failed PR lookup reports `UNKNOWN`, leaves the branch alone, and exits 3. | `git push --force-with-lease` on the audited SHA |
| Orphan temp branches | Matches `temp-*` or `feature/temp-*` and has no open PR. The tip must be an ancestor of `origin/main` or `origin/develop`, or equal the `headRefOid` of a merged PR from the same repo (`isCrossRepository == false`). Otherwise the branch is reported as `KEPT (unmerged work, no open PR)`. A failed lookup reports `UNKNOWN`, leaves the branch alone, and exits 3. | `git push --force-with-lease` on the audited SHA |
| Superseded Dependabot PRs | Same dep_key with older PR number | Close PR with comment. Dependabot normally deletes its own branch when its PR closes; the script does not delete it. |
| Issue-tracked Dependabot PRs | Cross-reference PR with GitHub issues (from triage) | Close PR with issue reference comment |
| Stale local tracking refs | N/A | The opening `git fetch --prune` of origin prunes them in every mode, dry run included. It ignores the configured `remote.origin.fetch`, tags and submodules, does not write `FETCH_HEAD`, and writes only `refs/remotes/origin/*`. A confirmed run fetches once more at the end. |

For remote deletes, the script uses `git push --force-with-lease=refs/heads/<branch>:<audited sha> origin :refs/heads/<branch>`. A branch that moved since the audit is kept. The script closes superseded Dependabot PRs without `--delete-branch`. If a Dependabot branch is left after its PR closed, the next dry run does not list it (the script audits PRs, not their branches). Delete it by hand after checking it.

## Key Gotchas

### Squash-merged branches need a PR check

When a PR is squash-merged, the original commits don't appear in the target branch. `git branch -d` rejects the delete because it can't verify the branch was merged:

```
error: the branch 'feature/xyz' is not fully merged
```

The script checks `gh pr list --state all --head <branch> --repo <origin's url>`. It deletes the branch only if a merged PR is from the same repo (`isCrossRepository == false`) and its head commit equals the local tip. The delete is `git branch -D`, after a check that the branch still sits at the audited SHA. Otherwise, or if the lookup fails, the branch is skipped.

### The script does not detect remote-only `feature/*` branches

The script's Category 1 only finds branches that exist LOCALLY with a `[gone]` upstream (`git for-each-ref` with `%(upstream:track)` equal to `[gone]`). It does audit remote `hotfix/*`, `release/*`, `temp-*` and `feature/temp-*` branches; other remote `feature/*` branches are not audited. A `feature/*` branch that was merged and exists only on the remote — with no local tracking ref — is invisible to it. The script will report "Nothing to clean up!" while merged remote `feature/*` branches linger.

Because the branches were squash-merged, `git merge-base --is-ancestor origin/<branch> origin/develop` also returns false (squash discards the original commits), so an ancestor check won't catch them either.

**Manual detection + cleanup** when `git branch -r` shows feature/release/hotfix branches the script ignores:

```bash
(
  set -o pipefail
  export GIT_NO_REPLACE_OBJECTS=1
  git fetch --prune origin '+refs/heads/*:refs/remotes/origin/*' || { printf '%s\n' 'UNKNOWN (fetch failed)'; exit 1; }
  branches=$(git for-each-ref --format='%(refname:strip=3)' \
    'refs/remotes/origin/feature/' 'refs/remotes/origin/release/' \
    'refs/remotes/origin/hotfix/') || { printf '%s\n' 'UNKNOWN (branch lookup failed)'; exit 1; }
  # Ask about origin's repo, not gh's default (an upstream in a fork).
  # Drop the user[:password]@ of a scheme:// URL first: argv shows in ps. An scp-style URL has no password field and passes unchanged.
  origin_url=$(git remote get-url origin | sed -E 's,^([A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@,\1,') \
    || { printf '%s\n' 'UNKNOWN (origin lookup failed)'; exit 1; }
  [[ -n "$origin_url" ]] || { printf '%s\n' 'UNKNOWN (origin lookup failed)'; exit 1; }
  # gh reads a bare owner/name as a GitHub slug, git reads it as a local path: only a remote URL
  # (scheme://, not file; or scp-style host:path with no / before the first :) goes to gh.
  host_part=${origin_url%%:*}
  case "$origin_url" in
    [Ff][Ii][Ll][Ee]://*) remote=no ;;
    [A-Za-z]*://*) remote=yes ;;
    *) if [[ "$origin_url" == *:* && -n "$host_part" && "$host_part" != */* && "${origin_url#*:}" != :* ]]; then
         remote=yes; else remote=no; fi ;;
  esac
  [[ "$remote" == yes ]] || { printf '%s\n' 'UNKNOWN (origin is a local path, not a remote URL)'; exit 1; }
  repo_url=$(gh repo view "$origin_url" --json url -q .url 2>/dev/null)
  [[ -n "$repo_url" ]] || { printf '%s\n' 'UNKNOWN (origin is not a GitHub repo gh can read)'; exit 1; }

  while IFS= read -r b; do
    [[ -n "$b" ]] || continue
    if ! tip=$(git rev-parse "origin/$b"); then
      printf '%s UNKNOWN\n' "$b"
      continue
    fi
    if ! heads=$(gh pr list --state all --head "$b" --json state,headRefOid,isCrossRepository \
      --jq '.[] | select(.state == "MERGED" and .isCrossRepository == false) | .headRefOid' \
      --repo "$repo_url"); then
      printf '%s %s UNKNOWN\n' "$b" "$tip"
      continue
    fi
    if grep -Fxq -- "$tip" <<< "$heads"; then
      printf '%s %s SAFE\n' "$b" "$tip"
      continue
    fi

    status=KEEP
    for base in refs/remotes/origin/develop refs/remotes/origin/main; do
      git show-ref --verify --quiet "$base" || continue
      if git merge-base --is-ancestor "$tip" "$base"; then
        status=SAFE
        break
      elif [[ "$?" -ne 1 ]]; then
        status=UNKNOWN
        break
      fi
    done
    printf '%s %s %s\n' "$b" "$tip" "$status"
  done <<< "$branches"
)
```

Show the user the `SAFE` list with SHAs and get a yes. For each approved branch, run `git push --force-with-lease="refs/heads/<branch>:<tip>" origin ":refs/heads/<branch>"` with the branch and SHA from the list. If the tip has newer commits that neither base branch contains, report `KEEP` even if the PR merged. The branch holds work the merge did not include.

Verified 2026-06-03 on a real repo with an earlier version of this recipe, which checked PR state only: script reported "Nothing to clean up" while 3 squash-merged remote feature branches (PRs #40, #83, #97) still existed; the manual check removed them.

### Issue-tracked Dependabot PRs need cross-referencing

When `dependabot-triage` classifies a PR as Category B (major version bump), it creates a GitHub issue and labels the PR `needs-dedicated-review`. However, the PR itself stays open indefinitely. The script searches GitHub issues for `"PR #N"` for each open Dependabot PR, then keeps only issues that contain the exact token `PR #N` (case-sensitive, at a word boundary) or the PR's full URL, and that were written by the repo owner or by a login listed in the optional github-board config key `prune_branches.tracking_issue_authors` (for example your triage bot, `"app/<name>"` or `"<name>[bot]"`). A bot is not trusted just for being a bot. With no config, only the owner counts. An issue that only mentions the package never counts. If a tracking issue exists (open or closed), the script prints it and the PR is closed with a comment linking to it.

**Key behavior**: Dependabot normally deletes its own branch when its PR closes; the script does not delete it.

### macOS bash 3.2 compatibility

The script avoids `declare -A` (associative arrays, bash 4+) and `=~` with capture groups that behave differently across versions. Dependabot supersession detection uses temp files instead.

## When to Run

- After merging a PR (feature branch cleanup)
- After `/finalize-release` or `/review-dependabot-prs` (hotfix/release branch cleanup)
- Weekly as general hygiene
- When `git branch -r` output looks cluttered

## See Also

- `release-and-git-flow` (separate skill, not in this plugin) — the git-flow-finish.sh script that creates temp branches
- `dev-flow:worktree` (separate plugin, not this one) — worktree management (creates branches that should NOT be cleaned while in use)
- `dependabot-triage` agent (separate, not in this plugin) — creates GitHub issues for Category B PRs (upstream of Category 5)
- `dependabot-pr-reviewer` agent (separate, not in this plugin) — batches safe Dependabot PRs into hotfix releases
