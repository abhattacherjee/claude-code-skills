#!/usr/bin/env bash
set -eu

# cleanup-branches.sh — Audit and clean stale git branches (local + remote)
#
# Identifies: merged feature branches, finished hotfix/release branches,
# merged temp branches without open PRs, superseded Dependabot PRs, issue-tracked
# Dependabot PRs, and stale local tracking refs.
#
# Usage:
#   cleanup-branches.sh                           # Audit and print the plan token
#   cleanup-branches.sh --delete --confirm TOKEN  # Apply that exact plan
#   cleanup-branches.sh --help                    # Show usage

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DRY_RUN=true
CONFIRM=""

usage() {
  cat <<'EOF'
Usage: cleanup-branches.sh [OPTIONS]

Audit local and remote git branches for staleness, then optionally delete them.

Options:
  --delete           Apply the plan (default: dry-run report only)
  --confirm <token>  Confirm the plan token from a dry run (also --confirm=<token>)
  --help, -h         Show this help message

Categories detected:
  1. Local branches whose upstream is gone (including verified squash merges)
  2. Remote hotfix/* and release/* branches already merged to main
  3. Merged remote temp-* and feature/temp-* branches with no open PR
  4. Superseded Dependabot PRs (older version replaced by newer)
  5. Issue-tracked Dependabot PRs (triaged into GitHub issues)

Every run starts with `git fetch --prune origin`, which updates remote-tracking refs.

Examples:
  cleanup-branches.sh                           # Review the actions and token
  cleanup-branches.sh --delete --confirm TOKEN  # Apply the reviewed plan

Requires: git, gh (GitHub CLI, authenticated), jq
EOF
}

# --- Parse args ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --delete) DRY_RUN=false ;;
    --confirm)
      if [[ -z "${2:-}" || "$2" == -* ]]; then usage >&2; exit 2; fi
      CONFIRM=$2
      shift ;;
    --confirm=) usage >&2; exit 2 ;;
    --confirm=*) CONFIRM=${1#--confirm=} ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# --- Preflight ---
if ! git rev-parse --is-inside-work-tree &>/dev/null; then
  echo "ERROR: Not inside a git repository." >&2
  exit 1
fi

if ! command -v gh &>/dev/null; then
  echo "ERROR: gh (GitHub CLI) not found. Install: https://cli.github.com" >&2
  exit 1
fi

if ! command -v jq &>/dev/null; then
  echo "ERROR: jq not found (needed to match tracking issues). Install: brew install jq" >&2
  exit 1
fi

REPO=$(gh repo view --json nameWithOwner -q '.nameWithOwner' 2>/dev/null) || {
  echo "ERROR: Could not determine GitHub repo. Run 'gh auth login' first." >&2
  exit 1
}
REPO_OWNER="${REPO%%/*}"
# The plan names the repo by its full URL (host included) and the push URL, so a token made for
# one cannot apply to another. Credentials in the push URL are cut out before it is printed.
REPO_URL=$(gh repo view --json url -q '.url' 2>/dev/null) && [[ -n "$REPO_URL" ]] || {
  echo "ERROR: Could not read the repo url (gh repo view --json url). Nothing was changed." >&2
  exit 1
}
PUSH_URL=$(git remote get-url --push origin 2>/dev/null) && [[ -n "$PUSH_URL" ]] || {
  echo "ERROR: Could not read the push url (git remote get-url --push origin). Nothing was changed." >&2
  exit 1
}
PUSH_URL=$(printf '%s' "$PUSH_URL" | sed -E 's#^([A-Za-z][A-Za-z0-9+.-]*://)[^/@]*@#\1#; s#^[^/@:]+(:[^/@]*)?@##')
# Who may write a tracking issue: the repo owner, plus the logins in the optional config list
# prune_branches.tracking_issue_authors (e.g. a triage bot). No config means owner only. A
# bot is never trusted just for being a bot: any installed GitHub App can open issues.
. "$SCRIPT_DIR/../../../lib/config.sh"
if ! TRACKING_AUTHORS=$(gb_config_get prune_branches.tracking_issue_authors --lines --optional); then
  echo "ERROR: the github-board config is invalid (see above); nothing was changed." >&2
  exit 2
fi
AUTHORS_JSON=$(printf '%s\n%s\n' "$REPO_OWNER" "$TRACKING_AUTHORS" \
  | jq -R 'select(length > 0) | ascii_downcase' | jq -s 'unique')
CURRENT_BRANCH=$(git branch --show-current)

echo "=== Git Branch Cleanup Audit ==="
echo "Repo: $REPO"
echo "Current branch: $CURRENT_BRANCH"
echo "Mode: $($DRY_RUN && echo 'DRY RUN' || echo 'DELETE')"
echo ""

DELETE_LOCAL=()
DELETE_REMOTE=()
CLOSE_PRS=()
LOOKUP_FAILED=()

TMPDIR_CLEANUP=$(mktemp -d)
trap 'rm -rf -- "$TMPDIR_CLEANUP"' EXIT

unknown_branch() {
  echo "  UNKNOWN ($2; left alone): $1"
  LOOKUP_FAILED+=("$1")
}

merged_pr_heads() {
  gh pr list --state all --head "$1" --json state,headRefOid,isCrossRepository \
    --jq '.[] | select(.state == "MERGED" and .isCrossRepository == false) | .headRefOid'
}

# A replace ref must not make an unmerged commit look like an ancestor.
export GIT_NO_REPLACE_OBJECTS=1

# Fetch once, up front. If it fails, the remote-tracking refs may be stale, so
# every remote branch is UNKNOWN and left alone. The lease on each delete is the
# second guard: it fails when origin no longer holds the audited SHA.
fetch_ok=false
# The refspec is explicit, so a user's remote.origin.fetch can only change what we read, never
# write outside refs/remotes/origin/*.
FETCH_REFSPEC='+refs/heads/*:refs/remotes/origin/*'
if git fetch --prune origin "$FETCH_REFSPEC" &>/dev/null; then
  fetch_ok=true
fi

# ─────────────────────────────────────────────────────────
# Category 1: Local branches with remote tracking [gone]
# ─────────────────────────────────────────────────────────
echo "--- Category 1: Local branches with remote [gone] ---"
LC_ALL=C git for-each-ref --format='%(refname:strip=2) %(upstream:track)' refs/heads > "$TMPDIR_CLEANUP/local"
while read -r branch tracking; do
  [[ "$tracking" == '[gone]' ]] || continue
  # Skip protected branches
  [[ "$branch" == "main" || "$branch" == "develop" || "$branch" == "master" ]] && continue
  [[ "$branch" == "$CURRENT_BRANCH" ]] && continue
  # A symbolic ref (alias of another branch) is never a delete candidate.
  if git symbolic-ref -q "refs/heads/$branch" >/dev/null 2>&1; then
    echo "  SKIPPED local (symbolic ref): $branch"
    continue
  fi
  if ! sha=$(git rev-parse --verify -q "refs/heads/$branch"); then
    unknown_branch "$branch" "local tip lookup failed"
    continue
  fi
  echo "  STALE (local, remote gone): $branch"
  DELETE_LOCAL+=("$branch|$sha")
done < "$TMPDIR_CLEANUP/local"

[[ ${#DELETE_LOCAL[@]} -eq 0 ]] && echo "  (none found)"
echo ""

# ─────────────────────────────────────────────────────────
# Category 2: Remote hotfix/release branches merged to main
# ─────────────────────────────────────────────────────────
echo "--- Category 2: Finished hotfix/release branches ---"
git for-each-ref --format='%(refname:strip=3)' refs/remotes/origin > "$TMPDIR_CLEANUP/remotes"

has_remote_base() {
  # rev-parse can resolve a missing ref through refs/heads/<ref>. Require
  # the exact tracking ref in the fetched namespace before resolving it.
  git show-ref --verify --quiet "$1" && git rev-parse --verify -q "$1" >/dev/null
}

# Set sha once per candidate. Both the plan and the lease use this value.
read_remote_tip() {
  if ! sha=$(git rev-parse --verify -q "refs/remotes/origin/$1"); then
    unknown_branch "$1" "remote tip lookup failed"
    return 1
  fi
  if ! $fetch_ok; then
    unknown_branch "$1" "fetch failed"
    return 1
  fi
}

while IFS= read -r branch; do
  [[ "$branch" == hotfix/* || "$branch" == release/* ]] || continue
  read_remote_tip "$branch" || continue
  if ! has_remote_base refs/remotes/origin/main; then
    unknown_branch "$branch" "origin/main lookup failed"
  elif git merge-base --is-ancestor "$sha" refs/remotes/origin/main 2>/dev/null; then
    echo "  STALE (merged to main): $branch"
    DELETE_REMOTE+=("$branch|$sha")
  elif [[ $? -ne 1 ]]; then
    unknown_branch "$branch" "ancestry lookup failed"
  fi
done < "$TMPDIR_CLEANUP/remotes"

[[ ${#DELETE_REMOTE[@]} -eq 0 ]] && echo "  (none found)"
echo ""

# ─────────────────────────────────────────────────────────
# Category 3: Orphan temp branches (no open PR)
# ─────────────────────────────────────────────────────────
echo "--- Category 3: Orphan temp branches ---"
saw_temp=false
while IFS= read -r branch; do
  [[ "$branch" == temp-* || "$branch" == feature/temp-* ]] || continue
  saw_temp=true
  read_remote_tip "$branch" || continue
  if ! open_prs=$(gh pr list --state open --head "$branch" --json number --jq 'length' 2>/dev/null) \
      || ! [[ "$open_prs" =~ ^[0-9]+$ ]]; then
    unknown_branch "$branch" "PR lookup failed"
    continue
  elif [[ "$open_prs" != "0" ]]; then
    echo "  ACTIVE (has open PR): $branch"
    continue
  fi

  merged=false
  for base in refs/remotes/origin/main refs/remotes/origin/develop; do
    has_remote_base "$base" || continue
    if git merge-base --is-ancestor "$sha" "$base" 2>/dev/null; then
      merged=true
      break
    elif [[ $? -ne 1 ]]; then
      unknown_branch "$branch" "ancestry lookup failed"
      continue 2
    fi
  done
  if ! $merged; then
    if ! merged_oids=$(merged_pr_heads "$branch" 2>/dev/null); then
      unknown_branch "$branch" "merged PR lookup failed"
      continue
    fi
    if grep -qxF "$sha" <<< "$merged_oids"; then merged=true; fi
  fi
  if $merged; then
    echo "  ORPHAN (merged, no open PR): $branch"
    DELETE_REMOTE+=("$branch|$sha")
  else
    echo "  KEPT (unmerged work, no open PR): $branch"
  fi
done < "$TMPDIR_CLEANUP/remotes"

$saw_temp || echo "  (none found)"
echo ""

# ─────────────────────────────────────────────────────────
# Category 4: Superseded Dependabot branches
# Uses temp files instead of associative arrays (bash 3.2 compat)
# ─────────────────────────────────────────────────────────
echo "--- Category 4: Superseded Dependabot PRs ---"

# Fetch all open Dependabot PRs: number|headRefName|title
gh pr list --state open --author "app/dependabot" \
  --json number,headRefName,title \
  --jq '.[] | "\(.number)|\(.headRefName)|\(.title)"' \
  2>/dev/null > "$TMPDIR_CLEANUP/dependabot_prs.txt" || true

# For each PR with a versioned branch name, extract dep_key and PR number
# Write: dep_key|pr_number|head_ref
while IFS='|' read -r number head_ref title; do
  number=$(echo "$number" | xargs)
  head_ref=$(echo "$head_ref" | xargs)

  # Strip dependabot prefix
  dep_path="${head_ref#dependabot/npm_and_yarn/}"
  last_segment="${dep_path##*/}"

  # Match name-X.Y.Z pattern
  if [[ "$last_segment" =~ ^(.+)-([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
    dep_name="${BASH_REMATCH[1]}"
    # A root package (dependabot/npm_and_yarn/lodash-4.17.21) has no directory part, and
    # ${dep_path%/*} would keep the whole versioned name, so each version got its own key.
    if [[ "$dep_path" == */* ]]; then
      dep_key="${dep_path%/*}/$dep_name"
    else
      dep_key="$dep_name"
    fi
    echo "${dep_key}|${number}|${head_ref}" >> "$TMPDIR_CLEANUP/versioned_prs.txt"
  fi
done < "$TMPDIR_CLEANUP/dependabot_prs.txt"

# Find superseded PRs: for each dep_key, the highest PR number wins
superseded_count=0
if [[ -f "$TMPDIR_CLEANUP/versioned_prs.txt" ]]; then
  # Get unique dep_keys
  cut -d'|' -f1 "$TMPDIR_CLEANUP/versioned_prs.txt" | sort -u > "$TMPDIR_CLEANUP/dep_keys.txt"

  while IFS= read -r dep_key; do
    # Get all PRs for this dep_key, sorted by PR number descending
    # Compare the whole first field as a literal string. A grep regex let the `.` in
    # socket.io match socket-io, so one package's PR closed another's (X-009).
    # The "" concatenation forces string comparison; awk would treat 1e2 and 100 as equal numbers (X-010).
    prs_for_key=$(awk -F'|' -v k="$dep_key" '$1 "" == k ""' "$TMPDIR_CLEANUP/versioned_prs.txt" \
      | sort -t'|' -k2 -rn)
    pr_count=$(echo "$prs_for_key" | wc -l | tr -d ' ')

    if [[ "$pr_count" -gt 1 ]]; then
      # First line is the newest; rest are superseded
      newest_number=$(echo "$prs_for_key" | head -1 | cut -d'|' -f2)
      echo "$prs_for_key" | tail -n +2 | while IFS='|' read -r _key old_number old_ref; do
        echo "  SUPERSEDED: PR #$old_number ($old_ref) — newer: PR #$newest_number"
        # Write to file since we're in a subshell
        echo "${old_number}|${newest_number}" >> "$TMPDIR_CLEANUP/to_close.txt"
      done
      superseded_count=$((superseded_count + pr_count - 1))
    fi
  done < "$TMPDIR_CLEANUP/dep_keys.txt"
fi

# Read CLOSE_PRS from file (subshell wrote them)
if [[ -f "$TMPDIR_CLEANUP/to_close.txt" ]]; then
  while IFS='|' read -r pr_number newer_number; do
    CLOSE_PRS+=("${pr_number}|${newer_number}")
  done < "$TMPDIR_CLEANUP/to_close.txt"
fi

[[ $superseded_count -eq 0 ]] && echo "  (none found)"
echo ""

# ─────────────────────────────────────────────────────────
# Category 5: Issue-tracked Dependabot PRs
# Open Dependabot PRs whose updates are tracked through GitHub issues
# (created by dependabot-triage agent). The PR is stale because
# the work is being tracked/resolved via the issue instead. Only an issue by
# the repo owner (or an allowlisted login) that names the PR exactly
# (`PR #<n>` or its URL) counts.
# ─────────────────────────────────────────────────────────
echo "--- Category 5: Issue-tracked Dependabot PRs ---"

ISSUE_TRACKED_PRS=()
issue_tracked_count=0

# Re-read open Dependabot PRs (already fetched for Category 4)
if [[ -f "$TMPDIR_CLEANUP/dependabot_prs.txt" ]]; then
  while IFS='|' read -r number head_ref title; do
    number=$(echo "$number" | xargs)
    title=$(echo "$title" | xargs)

    # A tracking issue must name this PR exactly: the token `PR #<n>` (case-sensitive, at a
    # word boundary on both sides) or the PR's full URL, in its title or body. The URL check
    # splits on the exact URL and needs one occurrence not followed by a digit, letter or `_`,
    # so pull/123 never counts as PR #12. (jq's index() returns a byte offset but slices by
    # codepoint, so an index()+slice check broke after any multi-byte character.) And it must be
    # written by the repo owner or a login in prune_branches.tracking_issue_authors. GitHub's search is fuzzy, so its
    # hits are only candidates; the filter below decides. There is deliberately no search by
    # package name: an issue that merely mentions the package says nothing about this PR, and
    # closing a PR on that evidence was a real defect.
    issue_refs=""
    if [[ "$number" =~ ^[0-9]+$ ]]; then
      if ! raw_issues=$(gh issue list --state all --search "PR #$number" --limit 100 \
          --json number,title,state,body,author 2>/dev/null); then
        echo "  WARN: could not search issues for PR #$number; leaving it open"
        continue
      fi
      issue_refs=$(printf '%s' "$raw_issues" | jq -r \
        --arg n "$number" --argjson authors "$AUTHORS_JSON" --arg url "https://github.com/$REPO/pull/$number" '
        .[]
        | select(((.title // "") + "\n" + (.body // ""))
                 | test("(^|[^A-Za-z0-9_])PR #" + $n + "([^0-9A-Za-z_]|$)")
                   or (split($url) | .[1:] | any(test("^[0-9A-Za-z_]") | not)))
        | select(((.author.login // "") | ascii_downcase) as $a | $authors | index($a) != null)
        | "\(.number)|\(.title | gsub("[|\n\r]"; " "))|\(.state)"' 2>/dev/null) || {
        echo "  WARN: could not read the issue search for PR #$number; leaving it open"
        continue
      }
    fi

    # If we found tracking issues, this PR is issue-tracked
    if [[ -n "$issue_refs" ]]; then
      # Format issue references for the close comment
      issue_summary=""
      while IFS='|' read -r issue_num issue_title issue_state; do
        [[ -z "$issue_num" ]] && continue
        issue_summary="${issue_summary}  - #${issue_num} (${issue_state}): ${issue_title}\n"
      done <<< "$issue_refs"

      if [[ -n "$issue_summary" ]]; then
        echo "  ISSUE-TRACKED: PR #$number ($title)"
        echo "    Tracking issues:"
        echo -e "$issue_summary" | sed 's/^/    /'
        # Store: pr_number|issue_summary (newlines replaced with semicolons for storage)
        flat_issues=$(echo -e "$issue_summary" | tr '\n' ';' | sed 's/;$//')
        ISSUE_TRACKED_PRS+=("${number}|${flat_issues}")
        issue_tracked_count=$((issue_tracked_count + 1))
      fi
    fi
  done < "$TMPDIR_CLEANUP/dependabot_prs.txt"
fi

[[ $issue_tracked_count -eq 0 ]] && echo "  (none found)"
echo ""

# ─────────────────────────────────────────────────────────
# Summary
# ─────────────────────────────────────────────────────────
echo "=== Summary ==="
echo "  Local branches to delete:     ${#DELETE_LOCAL[@]}"
echo "  Remote branches to delete:    ${#DELETE_REMOTE[@]}"
echo "  Superseded Dependabot PRs:    ${#CLOSE_PRS[@]}"
echo "  Issue-tracked Dependabot PRs: ${#ISSUE_TRACKED_PRS[@]}"
echo "  Branches with failed lookups: ${#LOOKUP_FAILED[@]}"
echo ""

FINAL_RC=0
if [[ ${#LOOKUP_FAILED[@]} -gt 0 ]]; then
  echo "WARN: lookup failed for ${#LOOKUP_FAILED[@]} branch(es); left alone: ${LOOKUP_FAILED[*]}" >&2
  FINAL_RC=3
fi

total=$((${#DELETE_LOCAL[@]} + ${#DELETE_REMOTE[@]} + ${#CLOSE_PRS[@]} + ${#ISSUE_TRACKED_PRS[@]}))
if [[ $total -eq 0 ]]; then
  echo "Nothing to clean up!"
  exit "$FINAL_RC"
fi

# Keep the exact bytes displayed to the user, including the final newline.
{
  for entry in ${DELETE_LOCAL[@]+"${DELETE_LOCAL[@]}"}; do
    printf 'local %s %s\n' "${entry%|*}" "${entry##*|}"
  done
  for entry in ${DELETE_REMOTE[@]+"${DELETE_REMOTE[@]}"}; do
    printf 'remote %s %s\n' "${entry%|*}" "${entry##*|}"
  done
  for entry in ${CLOSE_PRS[@]+"${CLOSE_PRS[@]}"}; do
    printf 'close %s superseded-by %s\n' "${entry%%|*}" "${entry##*|}"
  done
  for entry in ${ISSUE_TRACKED_PRS[@]+"${ISSUE_TRACKED_PRS[@]}"}; do
    printf 'close %s tracked\n' "${entry%%|*}"
  done
} > "$TMPDIR_CLEANUP/actions"
# The first line binds the plan (and so the token) to this repo.
{
  printf 'repo %s\n' "$REPO_URL"
  printf 'push %s\n' "$PUSH_URL"
  LC_ALL=C sort "$TMPDIR_CLEANUP/actions"
} > "$TMPDIR_CLEANUP/plan"
token=$(git hash-object --stdin < "$TMPDIR_CLEANUP/plan")
echo "=== Plan ==="
cat "$TMPDIR_CLEANUP/plan"
echo "Plan token: $token"

if $DRY_RUN; then
  echo "Run with --delete --confirm $token to apply these changes."
  exit "$FINAL_RC"
fi
if [[ -z "$CONFIRM" ]]; then
  echo "Refusing to delete: --delete needs --confirm <token> from a dry run of this same plan. No branch, PR or issue was changed." >&2
  exit 4
elif [[ "$CONFIRM" != "$token" ]]; then
  echo "Refusing to delete: the plan changed since the dry run (token mismatch). No branch, PR or issue was changed." >&2
  exit 4
fi

# ─────────────────────────────────────────────────────────
# Execute deletions
# ─────────────────────────────────────────────────────────
echo "=== Executing cleanup ==="

# Delete a local branch only while it still points at the audited SHA, then drop its config.
delete_local_branch() {
  git update-ref --no-deref -d "refs/heads/$1" "$2" 2>/dev/null || return 1
  git config --remove-section "branch.$1" 2>/dev/null || true
}

# A missing or unreadable local branch: a missing one is already gone, anything else is a skip.
report_missing_branch() {
  local gone_rc=0
  git show-ref --verify --quiet "refs/heads/$1" || gone_rc=$?
  if [[ $gone_rc -eq 1 ]]; then
    echo "  Already gone: $1"
  else
    echo "  SKIPPED local (could not read the branch): $1" >&2
    FINAL_RC=5
  fi
}

# Is the branch in use? 0 = in use, 1 = not in use, 2 = could not tell (the caller skips).
# In use means checked out in any worktree, named by a rebase in progress (rebase-merge or
# rebase-apply head-name), or named by a bisect (BISECT_START). The worktree list is read fresh
# on every call, so a worktree added during the run is seen.
branch_in_use() {
  local b=$1 wt common dir f rc
  wt=$(git worktree list --porcelain 2>/dev/null) || return 2
  grep -qxF "branch refs/heads/$b" <<< "$wt" && return 0
  common=$(git rev-parse --git-common-dir 2>/dev/null) || return 2
  for dir in "$common" "$common"/worktrees/*/; do
    [[ -d "$dir" ]] || continue
    for f in rebase-merge/head-name rebase-apply/head-name; do
      [[ -e "$dir/$f" ]] || continue
      rc=0
      grep -qxF "refs/heads/$b" "$dir/$f" 2>/dev/null || rc=$?
      [[ $rc -eq 0 ]] && return 0
      [[ $rc -eq 1 ]] || return 2
    done
    if [[ -e "$dir/BISECT_START" ]]; then
      rc=0
      grep -qxF -- "$b" "$dir/BISECT_START" 2>/dev/null || rc=$?
      [[ $rc -eq 0 ]] && return 0
      [[ $rc -eq 1 ]] || return 2
    fi
  done
  return 1
}

# Delete local branches
for entry in ${DELETE_LOCAL[@]+"${DELETE_LOCAL[@]}"}; do
  branch=${entry%|*}
  sha=${entry##*|}
  if ! tip=$(git rev-parse --verify -q "refs/heads/$branch"); then
    report_missing_branch "$branch"
    continue
  fi
  if [[ "$tip" != "$sha" ]]; then
    echo "  SKIPPED local (changed since the audit): $branch" >&2
    FINAL_RC=5
    continue
  fi
  in_use_rc=0
  branch_in_use "$branch" || in_use_rc=$?
  if [[ $in_use_rc -eq 2 ]]; then
    echo "  SKIPPED local (could not list worktrees): $branch" >&2
    FINAL_RC=5
    continue
  elif [[ $in_use_rc -eq 0 ]]; then
    echo "  SKIPPED local (in use by a worktree): $branch" >&2
    FINAL_RC=5
    continue
  fi
  # Every delete below is conditional on the audited SHA: update-ref fails if the
  # branch moved after the last check.
  # A safe delete needs the tip in HEAD. When the fetch failed, the stale
  # upstream ref can still exist, so the upstream is never trusted.
  if git merge-base --is-ancestor "$sha" HEAD; then
    if delete_local_branch "$branch" "$sha"; then
      echo "  Deleted local: $branch"
    else
      echo "  SKIPPED local (delete refused): $branch" >&2
      FINAL_RC=5
    fi
    continue
  fi
  # Check if it was squash-merged via a PR.
  # The local tip must be the head commit the PR merged, or the branch holds work the
  # merge did not include. A lookup failure keeps the branch.
  if ! merged_oids=$(merged_pr_heads "$branch" 2>/dev/null); then
    echo "  SKIPPED local (could not look up the PR): $branch" >&2
    FINAL_RC=5
  elif ! tip=$(git rev-parse --verify -q "refs/heads/$branch"); then
    report_missing_branch "$branch"
  elif [[ "$tip" != "$sha" ]]; then
    echo "  SKIPPED local (changed since the audit): $branch" >&2
    FINAL_RC=5
  elif grep -qxF "$sha" <<< "$merged_oids"; then
    if delete_local_branch "$branch" "$sha"; then
      echo "  Deleted local (squash-merged): $branch"
    else
      echo "  SKIPPED local (delete refused): $branch" >&2
      FINAL_RC=5
    fi
  elif [[ -n "$merged_oids" ]]; then
    echo "  SKIPPED local (has commits the merged PR did not): $branch" >&2
    FINAL_RC=5
  else
    echo "  SKIPPED local (not verified merged): $branch"
    FINAL_RC=5
  fi
done

# Delete remote branches
for entry in ${DELETE_REMOTE[@]+"${DELETE_REMOTE[@]}"}; do
  branch=${entry%|*}
  sha=${entry##*|}
  ref="refs/heads/$branch"
  if push_err=$(git push --force-with-lease="$ref:$sha" origin ":$ref" 2>&1); then
    echo "  Deleted remote: $branch"
    continue
  fi
  if remote=$(git ls-remote origin "$ref" 2>/dev/null); then
    if [[ -z "$remote" ]]; then
      echo "  Already gone: $branch"
      continue
    elif [[ "${remote%%[[:space:]]*}" != "$sha" ]]; then
      echo "  SKIPPED remote (moved since the audit): $branch"
      FINAL_RC=5
      continue
    fi
  fi
  echo "  SKIPPED remote (push refused): $branch"
  # Show why git refused, at most 5 lines. Credentials in a remote URL are cut out.
  if [[ -n "$push_err" ]]; then
    printf '%s\n' "$push_err" | head -n 5 | sed -E 's#(://)[^/@[:space:]]*@#\1#g; s/^/    /'
  fi
  FINAL_RC=5
done

# Close superseded Dependabot PRs
for entry in ${CLOSE_PRS[@]+"${CLOSE_PRS[@]}"}; do
  pr_number="${entry%%|*}"
  newer_pr="${entry##*|}"

  if gh pr close "$pr_number" --comment "Superseded by PR #$newer_pr (newer version). Closed by cleanup script." 2>/dev/null; then
    echo "  Closed PR #$pr_number (superseded by #$newer_pr)"
  else
    echo "  SKIPPED PR #$pr_number (could not close)"
    FINAL_RC=5
  fi
done

# Close issue-tracked Dependabot PRs
for entry in ${ISSUE_TRACKED_PRS[@]+"${ISSUE_TRACKED_PRS[@]}"}; do
  pr_number="${entry%%|*}"
  issue_info="${entry#*|}"

  # Build a readable issue list for the close comment
  # issue_info is semicolon-separated lines like "  - #491 (OPEN): Migrate ESLint..."
  readable_issues=$(echo "$issue_info" | tr ';' '\n' | sed '/^$/d')

  close_comment="This Dependabot PR is tracked through GitHub issue(s) created during triage. The update will be handled through the issue workflow instead.

Tracking issues:
${readable_issues}

Closing this PR since the work is tracked via the issue(s) above. Dependabot normally deletes its own branch once the PR is closed.

---
*Closed by cleanup-branches.sh (Category 5: issue-tracked)*"

  if gh pr close "$pr_number" --comment "$close_comment" 2>/dev/null; then
    echo "  Closed PR #$pr_number (tracked via issues)"
  else
    echo "  SKIPPED PR #$pr_number (could not close)"
    FINAL_RC=5
  fi
done

# Prune stale tracking refs
echo ""
echo "Pruning stale remote tracking refs..."
git fetch --prune origin "$FETCH_REFSPEC" 2>&1 | grep -E '^\s*-\s*\[deleted\]' || echo "  (no stale refs)"

echo ""
echo "=== Cleanup complete ==="
exit "$FINAL_RC"
