#!/usr/bin/env bash
# apply-branch-protection.sh — Apply GitHub rulesets to skill repos
# Configures branch protection via rulesets (available on GitHub Free for public repos)
#
# Safe by default: it creates a missing 'main-protection' ruleset, but it never
# changes an existing one unless you pass --replace. Every failed `gh api` call
# makes the script exit non-zero; a failure is never read as "no ruleset".
set -euo pipefail

GITHUB_USER=""
DRY_RUN=false
APPLY_ALL=false
REPLACE=false
REPOS=()

# All repos that should have protection
ALL_REPOS=(
  claude-code-skills
  claudeception
  conversation-search
  skill-authoring
  skill-publishing
  changelog-keeper
  worktree
)

# The monorepo runs two CI jobs (job ids in references/workflow-monorepo.yml);
# every other repo runs the single job in references/workflow-individual.yml.
MONOREPO_NAME="claude-code-skills"
MONOREPO_CHECKS=(validate-skills validate-plugins)
INDIVIDUAL_CHECKS=(validate)

usage() {
  cat <<'EOF'
Usage: apply-branch-protection.sh [options] [repo-name...]

Applies a 'main-protection' GitHub ruleset to skill repos to enforce a PR-based workflow:
  - Block direct pushes to main (require PRs)
  - Require 1 approval on PRs
  - Require the CI checks to pass: 'validate-skills' and 'validate-plugins' for
    claude-code-skills (the monorepo), 'validate' for every other repo
  - Block force pushes and branch deletion
  - Allow repo admin bypass (for sync scripts)

A repo with no 'main-protection' ruleset gets one created. A repo that already has
one is NOT changed: the script prints the current and the proposed settings side by
side. Pass --replace to overwrite the existing ruleset. Approvals, bypass and the
other rules come from the proposal. The required checks are the live checks (kept
whole, with their app binding, shown as 'name (app N)') plus any proposed check the
live ruleset lacks. A live check is never dropped. Only the repo's own rulesets
count; rulesets inherited from an organization are ignored.

Options:
  --all                Apply to all 7 repos
  --replace            Overwrite an existing 'main-protection' ruleset (keeps its live checks)
  --dry-run            Show what would be done without writing (also with --replace)
  --github-user NAME   GitHub username (default: auto-detect via gh api)
  -h, --help           Show this help

Examples:
  apply-branch-protection.sh --all                      # All repos
  apply-branch-protection.sh claude-code-skills          # One repo
  apply-branch-protection.sh --dry-run --all             # Preview
  apply-branch-protection.sh --dry-run claude-code-skills
  apply-branch-protection.sh --replace claude-code-skills  # Overwrite the live ruleset

Repos affected by --all:
  claude-code-skills, claudeception, conversation-search,
  skill-authoring, skill-publishing, changelog-keeper, worktree

Exit status: 0 when every repo was applied, compared or skipped; 1 when any gh call failed.
EOF
  exit 0
}

# --- Parse arguments ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)          APPLY_ALL=true; shift ;;
    --dry-run)      DRY_RUN=true; shift ;;
    --replace)      REPLACE=true; shift ;;
    --github-user)
      if [[ $# -lt 2 ]]; then echo "Error: --github-user needs a value" >&2; exit 1; fi
      GITHUB_USER="$2"; shift 2 ;;
    -h|--help)      usage ;;
    -*)             echo "Error: Unknown option: $1" >&2; exit 1 ;;
    *)              REPOS+=("$1"); shift ;;
  esac
done

# Determine target repos
if $APPLY_ALL; then
  REPOS=("${ALL_REPOS[@]}")
elif [[ ${#REPOS[@]} -eq 0 ]]; then
  echo "Error: specify repo names or use --all" >&2
  echo "Usage: apply-branch-protection.sh [options] [repo-name...]" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is required" >&2
  exit 1
fi

GH_ERR="$(mktemp)"
trap 'rm -f "$GH_ERR"' EXIT

# --- Resolve GitHub user ---
if [[ -z "$GITHUB_USER" ]]; then
  if ! USER_JSON=$(gh api user 2>"$GH_ERR"); then
    cat "$GH_ERR" >&2
    echo "Error: could not detect GitHub username. Use --github-user NAME" >&2
    exit 1
  fi
  GITHUB_USER=$(jq -r '.login // empty' <<<"$USER_JSON") || GITHUB_USER=""
  if [[ -z "$GITHUB_USER" ]]; then
    echo "Error: could not detect GitHub username. Use --github-user NAME" >&2
    exit 1
  fi
fi

echo "GitHub user: $GITHUB_USER"
echo "Dry run:     $DRY_RUN"
echo "Replace:     $REPLACE"
echo "Repos:       ${REPOS[*]}"
echo ""

# --- Ruleset JSON ---
# This ruleset enforces:
# 1. No deleting main branch
# 2. No force pushes
# 3. PRs required with 1 approval
# 4. The CI checks for this repo's layout must pass (see required_checks_for)
# 5. Repo admin can bypass (for sync scripts)
required_checks_for() {
  if [[ "$1" == "$MONOREPO_NAME" ]]; then
    printf '%s\n' "${MONOREPO_CHECKS[@]}"
  else
    printf '%s\n' "${INDIVIDUAL_CHECKS[@]}"
  fi
}

build_ruleset_json() {
  local repo="$1" checks_json
  checks_json=$(required_checks_for "$repo" | jq -R . | jq -s 'map({context: .})')
  # Repo admin role id is 5 (repository_roles:admin).
  jq -n --argjson checks "$checks_json" '{
    name: "main-protection",
    target: "branch",
    enforcement: "active",
    conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
    bypass_actors: [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"}],
    rules: [
      {type: "deletion"},
      {type: "non_fast_forward"},
      {type: "pull_request", parameters: {
        required_approving_review_count: 1,
        dismiss_stale_reviews_on_push: false,
        require_code_owner_review: false,
        require_last_push_approval: false,
        required_review_thread_resolution: false}},
      {type: "required_status_checks", parameters: {
        do_not_enforce_on_create: true,
        strict_required_status_checks_policy: false,
        required_status_checks: $checks}}
    ]
  }'
}

# Merge the live ruleset's required checks into the proposal (used by --replace).
# The result lists every live entry as it is (context and integration_id kept), then
# each proposed context that is not already there by name (it carries only context).
# Approvals, bypass and the other rules stay as the proposal has them.
merge_live_checks() {
  local proposed="$1" existing="$2"
  jq -n --argjson p "$proposed" --argjson e "$existing" '
    [$e.rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[]?] as $live
    | [$p.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]] as $prop
    | ($live | map(.context)) as $names
    | ($live + ($prop | map(select(.context as $c | $names | index($c) | not)))) as $merged
    | $p | .rules |= map(if .type == "required_status_checks"
                          then .parameters.required_status_checks = $merged else . end)'
}

# Summaries of a ruleset JSON (live or proposed). A check with an integration_id
# shows as 'name (app N)'.
rs_contexts()  { jq -r '[.rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[]? | if .integration_id != null then "\(.context) (app \(.integration_id))" else .context end] | sort | join(", ")' <<<"$1"; }
rs_approvals() { jq -r '[.rules[]? | select(.type == "pull_request") | .parameters.required_approving_review_count] | map(tostring) | join(", ")' <<<"$1"; }
rs_bypass()    { jq -r '[.bypass_actors[]? | "\(.actor_type)/\(.bypass_mode)"] | sort | join(", ")' <<<"$1"; }

show_ruleset() {
  local label="$1" json="$2" v
  v=$(rs_contexts "$json");  echo "    $label required checks: ${v:-(none)}"
  v=$(rs_approvals "$json"); echo "    $label approvals:       ${v:-(no pull_request rule)}"
  v=$(rs_bypass "$json");    echo "    $label bypass:          ${v:-(none)}"
}

# Run a write call (POST/PUT) with the ruleset JSON on stdin. Prints the result,
# returns non-zero on failure with gh's error on stderr.
write_ruleset() {
  local method="$1" endpoint="$2" verb="$3" json="$4" out
  if ! out=$(printf '%s' "$json" | gh api "$endpoint" --method "$method" --input - 2>"$GH_ERR"); then
    cat "$GH_ERR" >&2
    echo "  ERROR: $method $endpoint failed" >&2
    return 1
  fi
  if ! jq -r --arg verb "$verb" '"  " + .name + " (id: " + (.id | tostring) + ") — " + $verb' <<<"$out"; then
    echo "  ERROR: $method $endpoint returned unexpected output: $out" >&2
    return 1
  fi
}

# --- Apply ruleset to a repo ---
# Returns non-zero when a gh call failed. A skip (missing or archived repo) is not a failure.
apply_to_repo() {
  local repo="$1"
  local full_repo="$GITHUB_USER/$repo"
  local out rc status first body archived list count rid existing proposed

  echo "--- $repo ---"

  # Check the repo exists. `gh api -i` prints the status line even on failure, so a
  # 404 (skip) is told apart from any other failure (error) by the status, not by
  # the exit code alone.
  rc=0
  out=$(gh api -i "repos/$full_repo" 2>"$GH_ERR") || rc=$?
  first="${out%%$'\n'*}"
  status=""
  if [[ "$first" == HTTP/* ]]; then
    read -r _ status _ <<<"$first"
  fi
  if [[ "$status" == "404" ]]; then
    echo "  SKIP: repo $full_repo not found on GitHub"
    echo ""
    return 0
  fi
  if [[ $rc -ne 0 || ! "$status" =~ ^2[0-9][0-9]$ ]]; then
    cat "$GH_ERR" >&2
    echo "  ERROR: could not look up repo $full_repo (HTTP status: ${status:-none}, gh exit $rc)" >&2
    return 1
  fi
  body=$(printf '%s\n' "$out" | awk '{ sub(/\r$/, "") } f { print; next } $0 == "" { f = 1 }')
  if ! archived=$(jq -r '.archived // false' <<<"$body" 2>/dev/null); then
    echo "  ERROR: could not read the repo $full_repo response" >&2
    return 1
  fi
  if [[ "$archived" == "true" ]]; then
    echo "  SKIP: archived"
    echo ""
    return 0
  fi

  # List the repo's own rulesets (includes_parents=false); the source_type filter
  # below also drops any inherited one. A failed call is an error, never "none".
  if ! list=$(gh api "repos/$full_repo/rulesets?per_page=100&includes_parents=false" 2>"$GH_ERR"); then
    cat "$GH_ERR" >&2
    echo "  ERROR: could not list rulesets for $full_repo" >&2
    return 1
  fi
  if ! count=$(jq -r '[.[] | select(.name == "main-protection" and .source_type == "Repository")] | length' <<<"$list" 2>/dev/null) \
     || ! [[ "$count" =~ ^[0-9]+$ ]]; then
    echo "  ERROR: unexpected ruleset list for $full_repo: $list" >&2
    return 1
  fi
  if [[ "$(jq 'length' <<<"$list")" -ge 100 ]]; then
    echo "  ERROR: $full_repo has 100 or more rulesets; this script reads one page only" >&2
    return 1
  fi
  if [[ "$count" -gt 1 ]]; then
    echo "  ERROR: $count rulesets named 'main-protection' in $full_repo; delete the extra ones by hand. Nothing written." >&2
    return 1
  fi

  proposed=$(build_ruleset_json "$repo")

  if [[ "$count" -eq 0 ]]; then
    if $DRY_RUN; then
      echo "  WOULD CREATE: 'main-protection' ruleset"
      echo "    - Block branch deletion"
      echo "    - Block force push"
      echo "    - Require PR with 1 approval"
      echo "    - Require CI checks: $(rs_contexts "$proposed")"
      echo "    - Admin bypass enabled"
    else
      write_ruleset POST "repos/$full_repo/rulesets" created "$proposed" || return 1
    fi
    echo ""
    return 0
  fi

  # The ruleset exists. Show it next to the proposal; change it only with --replace.
  rid=$(jq -r '.[] | select(.name == "main-protection" and .source_type == "Repository") | .id' <<<"$list")
  if ! [[ "$rid" =~ ^[0-9]+$ ]]; then
    echo "  ERROR: unexpected ruleset id for $full_repo: $rid" >&2
    return 1
  fi
  if ! existing=$(gh api "repos/$full_repo/rulesets/$rid" 2>"$GH_ERR"); then
    cat "$GH_ERR" >&2
    echo "  ERROR: could not read ruleset $rid of $full_repo. Nothing written." >&2
    return 1
  fi
  if ! jq -e '.rules | type == "array"' <<<"$existing" >/dev/null 2>&1; then
    echo "  ERROR: unexpected ruleset $rid response for $full_repo. Nothing written." >&2
    return 1
  fi

  # What --replace would write: the proposal with the live checks merged in.
  if ! proposed=$(merge_live_checks "$proposed" "$existing"); then
    echo "  ERROR: could not merge the live checks of ruleset $rid of $full_repo. Nothing written." >&2
    return 1
  fi

  echo "  EXISTS: 'main-protection' ruleset (id: $rid)"
  show_ruleset "current " "$existing"
  show_ruleset "proposed" "$proposed"

  if ! $REPLACE; then
    echo "  UNCHANGED: re-run with --replace to write the proposed ruleset (live checks kept, proposed checks added)"
  elif $DRY_RUN; then
    echo "  WOULD REPLACE: the ruleset would be overwritten; approvals and bypass from the proposal, checks as listed above (live checks kept)"
  else
    echo "  REPLACING: this overwrites the whole ruleset; approvals and bypass come from the proposal, checks are the live ones plus the proposed ones"
    write_ruleset PUT "repos/$full_repo/rulesets/$rid" updated "$proposed" || return 1
  fi

  echo ""
}

# --- Apply to each repo ---
FAILED=0

for repo in "${REPOS[@]}"; do
  if ! apply_to_repo "$repo"; then
    FAILED=$((FAILED + 1))
    echo ""
  fi
done

echo "Done."
if $DRY_RUN; then
  echo "(dry run — no changes were made)"
fi
if [[ "$FAILED" -gt 0 ]]; then
  echo "Error: $FAILED repo(s) failed" >&2
  exit 1
fi
