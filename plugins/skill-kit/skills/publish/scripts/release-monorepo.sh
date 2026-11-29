#!/usr/bin/env bash
# release-monorepo.sh — Create a versioned release of the claude-code-skills monorepo
# Bumps version, updates CHANGELOG, commits, tags, and pushes.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Load shared library
source "$SCRIPT_DIR/_lib.sh"

BUMP_LEVEL=""
DRY_RUN=false
MONOREPO_DIR=""
GITHUB_USER=""
CO_AUTHOR=""

usage() {
  cat <<'EOF'
Usage: release-monorepo.sh [options] <bump-level> <monorepo-dir>

Creates a versioned release of the claude-code-skills monorepo.

Bump levels:
  patch    Bug fixes, sync updates, typo fixes (1.0.0 → 1.0.1)
  minor    New skill added, feature improvements (1.0.0 → 1.1.0)
  major    Breaking changes, removed skills, restructured layout (1.0.0 → 2.0.0)

Options:
  --dry-run              Preview changes without writing
  --github-user NAME     GitHub username (default: auto-detect via gh api)
  --co-author "LINE"     End the release commit with LINE, e.g. the session's
                         "Co-Authored-By: ..." attribution line (default: no trailer)
  -h, --help             Show this help

Examples:
  release-monorepo.sh patch ~/dev/claude-code-skills        # Sync/fix release
  release-monorepo.sh minor ~/dev/claude-code-skills        # New skill release
  release-monorepo.sh --dry-run minor ~/dev/claude-code-skills

Workflow (skill-kit:publish SKILL.md, Steps 5 and 6):
  1. On a feature branch: sync-monorepo.sh, stage the paths it wrote by name,
     commit, push the branch and open a PR.
  2. After the PR merges: git switch main && git pull --ff-only
  3. release-monorepo.sh minor ~/dev/claude-code-skills   # Tag + push main

It refuses to run (exit 1, before any commit or tag) unless HEAD is main and
main is not behind origin/main. It commits the CHANGELOG on main and pushes
main and the new release tag to origin.
EOF
  exit 0
}

# --- Parse arguments ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)      DRY_RUN=true; shift ;;
    --github-user)  GITHUB_USER="$2"; shift 2 ;;
    --co-author)
      [[ $# -ge 2 && -n "$2" ]] || { echo "Error: --co-author needs a line" >&2; exit 2; }
      CO_AUTHOR="$2"; shift 2 ;;
    -h|--help)      usage ;;
    patch|minor|major) BUMP_LEVEL="$1"; shift ;;
    -*)             echo "Error: Unknown option: $1" >&2; exit 1 ;;
    *)
      if [[ -z "$MONOREPO_DIR" ]]; then
        MONOREPO_DIR="$1"
      else
        echo "Error: Unexpected argument: $1" >&2; exit 1
      fi
      shift ;;
  esac
done

# --- Validate arguments ---
if [[ -z "$BUMP_LEVEL" ]]; then
  echo "Error: bump level required (patch, minor, or major)" >&2
  echo "Run with --help for usage" >&2
  exit 2
fi

if [[ -z "$MONOREPO_DIR" ]]; then
  echo "Error: monorepo directory required" >&2
  echo "Run with --help for usage" >&2
  exit 2
fi

if [[ ! -d "$MONOREPO_DIR/.git" ]]; then
  echo "Error: $MONOREPO_DIR is not a git repository" >&2
  exit 1
fi

# --- Resolve GitHub user (via shared _lib.sh) ---
resolve_github_user

cd "$MONOREPO_DIR"

# --- Get current version from latest semver tag ---
CURRENT_VERSION=$(git tag -l 'v[0-9]*' --sort=-v:refname | head -1)
if [[ -z "$CURRENT_VERSION" ]]; then
  CURRENT_VERSION="v0.0.0"
fi
CURRENT_VERSION="${CURRENT_VERSION#v}"  # Strip leading v

IFS='.' read -r CUR_MAJOR CUR_MINOR CUR_PATCH <<< "$CURRENT_VERSION"

# --- Calculate next version ---
case "$BUMP_LEVEL" in
  major) NEW_MAJOR=$((CUR_MAJOR + 1)); NEW_MINOR=0; NEW_PATCH=0 ;;
  minor) NEW_MAJOR=$CUR_MAJOR; NEW_MINOR=$((CUR_MINOR + 1)); NEW_PATCH=0 ;;
  patch) NEW_MAJOR=$CUR_MAJOR; NEW_MINOR=$CUR_MINOR; NEW_PATCH=$((CUR_PATCH + 1)) ;;
esac

NEW_VERSION="${NEW_MAJOR}.${NEW_MINOR}.${NEW_PATCH}"
TAG_NAME="v${NEW_VERSION}"
TODAY=$(date +%Y-%m-%d)

echo "Monorepo:        $MONOREPO_DIR"
echo "GitHub user:     $GITHUB_USER"
echo "Current version: v${CURRENT_VERSION}"
echo "Bump level:      $BUMP_LEVEL"
echo "New version:     $TAG_NAME"
echo "Dry run:         $DRY_RUN"
echo ""

# --- Check for uncommitted changes ---
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Error: uncommitted changes detected. Commit or stash first." >&2
  echo "" >&2
  git status --short >&2
  exit 1
fi

# --- Release only from main, and never from a main that is behind origin ---
# Check the branch before making the release commit and tag. A push from a stale
# main can publish the tag even if the branch update fails.
BRANCH="$(git symbolic-ref --short -q HEAD || true)"
if [[ "$BRANCH" != main ]]; then
  echo "Error: not on main (HEAD is ${BRANCH:-detached}). Merge the sync PR, then:" >&2
  echo "  git -C \"$MONOREPO_DIR\" switch main && git -C \"$MONOREPO_DIR\" pull --ff-only" >&2
  exit 1
fi
if $DRY_RUN; then
  # A dry run writes nothing, not even a fetched ref, and works offline: compare with
  # the origin/main this clone already has, which may be stale.
  if git rev-parse -q --verify refs/remotes/origin/main >/dev/null; then
    BEHIND="$(git rev-list --count HEAD..origin/main)"
    echo "Note: compared with the local origin/main ref, not fetched; it may be stale."
    if [[ "$BEHIND" != 0 ]]; then
      echo "WOULD REFUSE  main is $BEHIND commit(s) behind origin/main (pull --ff-only first)"
    fi
  fi
elif git remote get-url origin >/dev/null 2>&1; then
  if ! git fetch -q origin main; then
    echo "Error: git fetch origin main failed, so it is unknown whether main is behind origin/main" >&2
    exit 1
  fi
  BEHIND="$(git rev-list --count HEAD..origin/main)"
  if [[ "$BEHIND" != 0 ]]; then
    echo "Error: main is $BEHIND commit(s) behind origin/main. Run: git -C \"$MONOREPO_DIR\" pull --ff-only" >&2
    exit 1
  fi
fi

# --- Check tag doesn't already exist ---
if git tag -l "$TAG_NAME" | grep -q "$TAG_NAME"; then
  echo "Error: tag $TAG_NAME already exists" >&2
  exit 1
fi

# --- Collect release info ---
# Count skills, in both layouts (#167):
#   top-level  ./<name>/SKILL.md                    (what sync-monorepo.sh writes)
#   plugin     ./plugins/<group>/skills/<name>/SKILL.md
# A monorepo may hold either or both. Counting only one layout gave "Skills: 0"
# for the other, and the release went out with an empty inventory at exit 0.
# list_release_skills prints one "<display name><TAB><path to SKILL.md>" line
# per skill, sorted: a top-level skill is shown as <name>, a plugin skill as
# <group>:<name>, so two plugins' skills with the same short name stay apart.
list_release_skills() {
  local f d
  {
    find . -mindepth 2 -maxdepth 2 -name "SKILL.md" \
      -not -path "./.*" -not -path "./plugins/*" -not -path "./scripts/*" \
      | while IFS= read -r f; do
          d="${f#./}"; printf '%s\t%s\n' "${d%/SKILL.md}" "$f"
        done
    if [[ -d "./plugins" ]]; then
      find ./plugins -mindepth 4 -maxdepth 4 -name "SKILL.md" -path "./plugins/*/skills/*/SKILL.md" \
        | while IFS= read -r f; do
            d="${f#./plugins/}"; d="${d%/SKILL.md}"
            printf '%s:%s\t%s\n' "${d%%/*}" "${d##*/}" "$f"
          done
    fi
  } | LC_ALL=C sort
}
RELEASE_SKILLS="$(list_release_skills)"
SKILL_COUNT=0
if [[ -n "$RELEASE_SKILLS" ]]; then
  SKILL_COUNT=$(printf '%s\n' "$RELEASE_SKILLS" | wc -l | tr -d ' ')
fi
if [[ $SKILL_COUNT -eq 0 ]]; then
  echo "Error: no skills found in $MONOREPO_DIR (looked for <name>/SKILL.md and plugins/<group>/skills/<name>/SKILL.md). Not releasing an empty inventory. Nothing was changed." >&2
  exit 1
fi

# Count plugins
PLUGIN_COUNT=0
if [[ -d "./plugins" ]]; then
  PLUGIN_COUNT=$(find ./plugins -maxdepth 3 -name "plugin.json" -path "*/.claude-plugin/*" 2>/dev/null | wc -l | tr -d ' ')
fi

# Get commits since last tag
COMMITS_SINCE_TAG=$(git log "v${CURRENT_VERSION}..HEAD" --oneline 2>/dev/null || git log --oneline)
COMMIT_COUNT=$(echo "$COMMITS_SINCE_TAG" | wc -l | tr -d ' ')

echo "Skills:          $SKILL_COUNT"
echo "Plugins:         $PLUGIN_COUNT"
echo "Commits since v${CURRENT_VERSION}: $COMMIT_COUNT"
echo ""

# --- Build skill inventory (extract_field, extract_version from _lib.sh) ---
SKILLS_HOME="${SKILLS_HOME:-$HOME/.claude/skills}"

SKILL_INVENTORY=""
# fd 3 and </dev/null, as in sync-monorepo.sh's loops: no child can read the list.
while IFS=$'\t' read -r skill_name skill_md <&3; do
  version=$(extract_version "$skill_md")
  # TWO statements, and short_desc() rather than an inline copy of its sed —
  # see the long note at sync-monorepo.sh's matching inventory loop. Short
  # form: `X=$(extract_field … | sed …)` takes the pipeline's rc (sed's), no
  # script here sets `pipefail`, so extract_field's `exit 3` on an
  # unrecognized block-scalar header became rc 0 with an empty description —
  # a description-less release inventory, and a git tag body to match, at
  # exit 0. `X=$(short_desc "$(extract_field …)")` swallows it identically
  # (the assignment takes the OUTER substitution's rc), hence two statements.
  #
  # This site is the one where that swallow was actually LIVE: sync-monorepo.sh
  # reads every skill's description earlier in its own main loop and aborts
  # there first, whereas this loop is the first and only read in this script.
  #
  # short_desc keeps the sentence's period (`s/\. Use when:.*/\./`) where the
  # inline sed dropped it (`s/\. Use when:.*//`), so inventory rows for
  # descriptions with a "Use when:" clause now end in ".".
  skill_desc=$(extract_field "$skill_md" "description")
  skill_short_desc=$(short_desc "$skill_desc")
  SKILL_INVENTORY="${SKILL_INVENTORY}
- \`$skill_name\` v${version:-?.?.?} — $skill_short_desc"
done 3<<< "$RELEASE_SKILLS" </dev/null

# --- Build plugin inventory ---
PLUGIN_INVENTORY=""
if [[ -d "./plugins" ]]; then
  while IFS= read -r plugin_json; do
    plugin_dir=$(dirname "$(dirname "$plugin_json")")
    plugin_name=$(basename "$plugin_dir")
    p_version=$(jq -r '.version // "?"' "$plugin_json" 2>/dev/null)
    p_desc=$(jq -r '.description // ""' "$plugin_json" 2>/dev/null | sed 's/\. Use when:.*//')
    PLUGIN_INVENTORY="${PLUGIN_INVENTORY}
- \`$plugin_name\` v${p_version} — $p_desc"
  done < <(find ./plugins -maxdepth 3 -name "plugin.json" -path "*/.claude-plugin/*" 2>/dev/null | sort)
fi

# --- Build commit summary ---
# Categorize commits since last tag into Added/Changed/Fixed sections
COMMIT_SUMMARY=""
ADDED=""
CHANGED=""
FIXED=""
OTHER=""

while IFS= read -r line; do
  msg="${line#* }"  # Strip commit hash prefix
  case "$msg" in
    feat:*|feat\(*) ADDED="${ADDED}
- ${msg#*: }" ;;
    fix:*|fix\(*)   FIXED="${FIXED}
- ${msg#*: }" ;;
    chore:*|chore\(*|docs:*|docs\(*|style:*|refactor:*|refactor\(*)
      CHANGED="${CHANGED}
- ${msg#*: }" ;;
    release:*) ;; # Skip release commits
    Merge*) ;; # Skip merge commits
    *)
      OTHER="${OTHER}
- ${msg}" ;;
  esac
done <<< "$COMMITS_SINCE_TAG"

# Build summary sections
if [[ -n "$ADDED" ]]; then
  COMMIT_SUMMARY="${COMMIT_SUMMARY}
### Added
${ADDED}
"
fi
if [[ -n "$CHANGED" ]]; then
  COMMIT_SUMMARY="${COMMIT_SUMMARY}
### Changed
${CHANGED}
"
fi
if [[ -n "$FIXED" ]]; then
  COMMIT_SUMMARY="${COMMIT_SUMMARY}
### Fixed
${FIXED}
"
fi
if [[ -n "$OTHER" && -z "$ADDED" && -z "$CHANGED" && -z "$FIXED" ]]; then
  # Only include "other" if no categorized commits exist
  COMMIT_SUMMARY="${COMMIT_SUMMARY}
### Changes
${OTHER}
"
fi

# --- Update CHANGELOG ---
# Replace the top "Monorepo sync" entry with a versioned release entry,
# or prepend a new versioned entry if the top isn't a sync entry.
CHANGELOG_FILE="$MONOREPO_DIR/CHANGELOG.md"

if [[ -f "$CHANGELOG_FILE" ]]; then
  # Read current changelog
  EXISTING=$(cat "$CHANGELOG_FILE")

  # Extract header (everything before first ## [)
  HEADER=$(echo "$EXISTING" | awk '/^## \[/{exit} {print}')

  # Extract all entries
  ALL_ENTRIES=$(echo "$EXISTING" | awk '/^## \[/{found=1} found{print}')

  # Check if the top entry is today's "Monorepo sync" — if so, replace it with versioned
  FIRST_ENTRY_HEADER=$(echo "$ALL_ENTRIES" | head -1)
  if echo "$FIRST_ENTRY_HEADER" | grep -q "Monorepo sync"; then
    # Replace the sync entry with a versioned release entry
    # Skip the first entry, keep the rest
    REMAINING_ENTRIES=$(echo "$ALL_ENTRIES" | awk '/^## \[/{count++} count>=2{print}')
  else
    # No sync entry to replace — prepend before existing entries
    REMAINING_ENTRIES="$ALL_ENTRIES"
  fi

  PLUGIN_SECTION=""
  if [[ $PLUGIN_COUNT -gt 0 ]]; then
    PLUGIN_SECTION="
### Plugin Inventory ($PLUGIN_COUNT plugins)
$PLUGIN_INVENTORY
"
  fi

  NEW_ENTRY="## [${NEW_VERSION}] - ${TODAY}
${COMMIT_SUMMARY}
### Skill Inventory ($SKILL_COUNT skills)
$SKILL_INVENTORY
${PLUGIN_SECTION}"

  # Rebuild changelog — explicit blank line between header and first entry
  # (bash $() strips trailing newlines, so HEADER never ends with \n)
  NEW_CHANGELOG="${HEADER}

${NEW_ENTRY}"
  if [[ -n "$REMAINING_ENTRIES" ]]; then
    NEW_CHANGELOG="${NEW_CHANGELOG}
${REMAINING_ENTRIES}"
  fi

  if $DRY_RUN; then
    echo "WOULD UPDATE  CHANGELOG.md"
    echo "  Top entry: ## [${NEW_VERSION}] - ${TODAY}"
    echo ""
  else
    echo "$NEW_CHANGELOG" > "$CHANGELOG_FILE"
    echo "UPDATED  CHANGELOG.md (top entry → v${NEW_VERSION})"
  fi
else
  echo "Warning: no CHANGELOG.md found, skipping" >&2
fi

# --- Commit, tag, push ---
if $DRY_RUN; then
  echo "WOULD COMMIT  release: v${NEW_VERSION}"
  echo "WOULD TAG     $TAG_NAME"
  echo "WOULD PUSH    origin main refs/tags/$TAG_NAME"
  echo "WOULD CREATE  GitHub release for $TAG_NAME"
  echo ""
  echo "Dry run complete. No changes made."
else
  # Stage changelog update
  git add CHANGELOG.md

  # Check if there's anything to commit
  if git diff --cached --quiet; then
    echo "No changelog changes to commit (already up to date)"
  else
    RELEASE_MSG="Monorepo release $TAG_NAME with $SKILL_COUNT skills"
    if [[ $PLUGIN_COUNT -gt 0 ]]; then
      RELEASE_MSG="$RELEASE_MSG and $PLUGIN_COUNT plugins"
    fi
    COMMIT_MSG="release: v${NEW_VERSION}

${RELEASE_MSG}."
    if [[ -n "$CO_AUTHOR" ]]; then
      COMMIT_MSG="${COMMIT_MSG}

${CO_AUTHOR}"
    fi
    git commit -m "$COMMIT_MSG"
    echo "COMMITTED  release: v${NEW_VERSION}"
  fi

  # Create annotated tag
  TAG_BODY="$SKILL_COUNT skills:
$SKILL_INVENTORY"
  if [[ $PLUGIN_COUNT -gt 0 ]]; then
    TAG_BODY="$TAG_BODY

$PLUGIN_COUNT plugins:
$PLUGIN_INVENTORY"
  fi
  git tag -a "$TAG_NAME" -m "Release $TAG_NAME

$TAG_BODY"
  echo "TAGGED     $TAG_NAME"

  # --no-follow-tags: push.followTags=true would add other annotated tags.
  git push --no-follow-tags origin main "refs/tags/$TAG_NAME"
  echo "PUSHED     origin main + $TAG_NAME"

  # Create GitHub release from the annotated tag
  RELEASE_TITLE="${TAG_NAME}"
  # Extract a short title from the first Added entry, or use commit summary
  FIRST_FEAT=$(echo "$ADDED" | head -1 | sed 's/^- //')
  if [[ -n "$FIRST_FEAT" ]]; then
    RELEASE_TITLE="${TAG_NAME} — ${FIRST_FEAT}"
  fi

  RELEASE_BODY="## What's Changed
${COMMIT_SUMMARY}
## Inventory

**${SKILL_COUNT} skills** · **${PLUGIN_COUNT} plugins**
${SKILL_INVENTORY}
${PLUGIN_INVENTORY}"

  if gh release create "$TAG_NAME" --title "$RELEASE_TITLE" --notes "$RELEASE_BODY" 2>/dev/null; then
    echo "RELEASED   $TAG_NAME on GitHub"
  else
    echo "Warning: GitHub release creation failed (tag pushed successfully)" >&2
    echo "  Create manually: gh release create $TAG_NAME --generate-notes" >&2
  fi

  echo ""
  echo "Release complete!"
  echo "  Version: $TAG_NAME"
  echo "  Skills:  $SKILL_COUNT"
  echo "  Plugins: $PLUGIN_COUNT"
  echo "  URL:     https://github.com/$GITHUB_USER/claude-code-skills/releases/tag/$TAG_NAME"
fi
