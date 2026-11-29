#!/usr/bin/env bash
# prepare-plugin.sh — Assemble a Claude Code plugin from a build manifest
# Reads a plugin-manifest.json and creates an installable plugin directory.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Load shared library
source "$SCRIPT_DIR/_lib.sh"

# Defaults
DRY_RUN=false
OUTPUT_DIR=""
GITHUB_USER=""
AUTHOR="Abhishek"
YEAR=$(date +%Y)
TODAY=$(date +%Y-%m-%d)

usage() {
  cat <<'EOF'
Usage: prepare-plugin.sh [options] <manifest-file>

Assembles a Claude Code plugin from a build manifest (plugin-manifest.json).
Creates an installable plugin directory with .claude-plugin/plugin.json,
skills, commands, and scaffolding files.

Options:
  --dry-run              Preview what would be created without writing files
  --output-dir DIR       Output directory (default: ./build/<plugin-name>/)
  --github-user NAME     GitHub username for README URLs (default: auto-detect)
  --author NAME          Name for LICENSE copyright (default: Abhishek)
  -h, --help             Show this help

Manifest format (plugin-manifest.json):
  {
    "name": "my-plugin",
    "version": "1.0.0",
    "description": "Short description",
    "skills": [{ "name": "skill-name", "source": "~/.claude/skills/skill-name" }],
    "commands": [{ "name": "cmd-name", "source": "~/.claude/commands/cmd-name.md" }]
  }

Examples:
  prepare-plugin.sh ~/.claude/skills/git-flow/plugin-manifest.json
  prepare-plugin.sh --dry-run ~/.claude/skills/git-flow/plugin-manifest.json
  prepare-plugin.sh --output-dir /tmp/git-flow-plugin manifest.json
EOF
  exit 0
}

# --- Parse arguments ---
MANIFEST_FILE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)      DRY_RUN=true; shift ;;
    --output-dir)   OUTPUT_DIR="$2"; shift 2 ;;
    --github-user)  GITHUB_USER="$2"; shift 2 ;;
    --author)       AUTHOR="$2"; shift 2 ;;
    -h|--help)      usage ;;
    -*)             echo "Error: Unknown option: $1" >&2; exit 1 ;;
    *)              MANIFEST_FILE="$1"; shift ;;
  esac
done

if [[ -z "$MANIFEST_FILE" ]]; then
  echo "Error: manifest file is required" >&2
  echo "Usage: prepare-plugin.sh [options] <manifest-file>" >&2
  exit 1
fi

# --- Check dependencies ---
if ! command -v jq &>/dev/null; then
  echo "Error: jq is required but not installed" >&2
  echo "Install: brew install jq (macOS) or apt install jq (Linux)" >&2
  exit 1
fi

# --- Read manifest ---
MANIFEST_FILE="$(resolve_tilde "$MANIFEST_FILE")"
if [[ ! -f "$MANIFEST_FILE" ]]; then
  echo "Error: manifest file not found: $MANIFEST_FILE" >&2
  exit 1
fi
MANIFEST_DIR="$MANIFEST_FILE"
[[ "$MANIFEST_DIR" == /* ]] || MANIFEST_DIR="$PWD/$MANIFEST_DIR"
MANIFEST_DIR=${MANIFEST_DIR%/*}
MANIFEST_DIR=${MANIFEST_DIR:-/}

# --- Normalise the manifest's shape, once, before anything reads it (#73) ---
#
# A legacy manifest declares skills as bare strings ("skills": ["name"]), and
# every `.skills[…]` read below then dies with
# `jq: error … Cannot index string with "name"`. There are eight such reads;
# they are repointed at a normalised copy in one move rather than each being
# taught the legacy shape, because a fix that converts N-1 of N reproduces the
# original error from whichever it missed. See normalize_manifest() in _lib.sh.
#
# MANIFEST_DIR is captured from the ORIGINAL path above and is deliberately NOT
# recomputed from the copy: resolve_source_path() resolves every relative
# "source" against it, and every manifest in use today uses a relative source
# (most of them "."). Pointing MANIFEST_DIR at the temp copy's directory would
# break all of them — a far worse regression than the bug being fixed.
#
# The ${TMPDIR:-/tmp} template rather than a bare `mktemp`: BSD mktemp on macOS
# ignores TMPDIR unless the template says otherwise, and an honoured TMPDIR is
# what lets the regression harness point this at a directory it owns and then
# assert the file was cleaned up.
MANIFEST_SOURCE_PATH="$MANIFEST_FILE"
NORMALIZED_MANIFEST="$(mktemp "${TMPDIR:-/tmp}/plugin-manifest.XXXXXX")"
# `rm -rf`, not `rm -r`: under `set -e` a trap body that returns non-zero
# rewrites the script's exit status, and `rm -r` on an already-removed path
# exits 1. This is the only EXIT trap in this script — extend it rather than
# replacing it if another cleanup is ever needed.
trap 'rm -rf "$NORMALIZED_MANIFEST"' EXIT
normalize_manifest "$MANIFEST_SOURCE_PATH" "$NORMALIZED_MANIFEST"
# From here on every read goes through the normalised copy, so no read site can
# be left behind. Diagnostics keep naming $MANIFEST_SOURCE_PATH — the path the
# caller actually passed.
MANIFEST_FILE="$NORMALIZED_MANIFEST"

PLUGIN_VERSION=$(jq -r '.version // empty' "$MANIFEST_FILE")
PLUGIN_DESC=$(jq -r '.description // empty' "$MANIFEST_FILE")
PLUGIN_AUTHOR=$(jq -r '.author // empty' "$MANIFEST_FILE")
PLUGIN_LICENSE=$(jq -r '.license // "MIT"' "$MANIFEST_FILE")

if [[ -z "$PLUGIN_VERSION" ]]; then
  echo "Error: manifest missing required field 'version'" >&2
  exit 1
fi
if [[ -z "$PLUGIN_DESC" ]]; then
  echo "Error: manifest missing required field 'description'" >&2
  exit 1
fi

# A bare string is only normalisable in skills[] — see _lib.sh. commands[] and
# agents[] sources are files, so "." would name a directory and mean nothing;
# refuse rather than guess, with the same error shape as their missing-source
# checks below.
for _ARRAY_KEY in commands agents; do
  _BARE_ENTRIES=$(manifest_bare_entries "$MANIFEST_FILE" "$_ARRAY_KEY")
  if [[ -n "$_BARE_ENTRIES" ]]; then
    echo "  ERROR: ${_ARRAY_KEY%s} entry must be an object with 'name' and 'source', not a bare string: $_BARE_ENTRIES" >&2
    echo "         in $MANIFEST_SOURCE_PATH" >&2
    exit 1
  fi
done

if ! errors=$(manifest_name_errors "$MANIFEST_FILE") ||
   ! errors=$(manifest_source_errors "$MANIFEST_FILE" "$MANIFEST_DIR") ||
   ! errors=$(manifest_missing_sources "$MANIFEST_FILE" "$MANIFEST_DIR"); then
  while IFS= read -r line; do printf '  ERROR: %s\n' "$line" >&2; done <<< "$errors"
  printf '         in %s\n' "$MANIFEST_SOURCE_PATH" >&2
  exit 1
fi
PLUGIN_NAME=$(jq -r '.name' "$MANIFEST_FILE")

# Use manifest author if present, fall back to --author flag
if [[ -n "$PLUGIN_AUTHOR" ]]; then
  AUTHOR="$PLUGIN_AUTHOR"
fi

# Resolve GitHub user
if [[ -z "$GITHUB_USER" ]]; then
  GITHUB_USER=$(gh api user --jq '.login' 2>/dev/null || echo "USERNAME")
fi

# Set output directory
if [[ -z "$OUTPUT_DIR" ]]; then
  OUTPUT_DIR="./build/$PLUGIN_NAME"
fi

SKILL_COUNT=$(jq '.skills | length' "$MANIFEST_FILE")
CMD_COUNT=$(jq '.commands | length' "$MANIFEST_FILE")
AGENT_COUNT=$(jq '.agents // [] | length' "$MANIFEST_FILE")
HOOK_COUNT=$(jq 'if .hooks then 1 else 0 end' "$MANIFEST_FILE")

echo "Plugin:     $PLUGIN_NAME v$PLUGIN_VERSION"
echo "Skills:     $SKILL_COUNT"
echo "Commands:   $CMD_COUNT"
echo "Output:     $OUTPUT_DIR"
echo "Dry run:    $DRY_RUN"
echo ""

# --- Create output directory ---
if ! $DRY_RUN; then
  rm -rf "$OUTPUT_DIR"
  mkdir -p "$OUTPUT_DIR"
fi

# --- 1. Generate .claude-plugin/plugin.json ---
echo "--- Plugin manifest ---"

PLUGIN_JSON=$(jq -n \
  --arg name "$PLUGIN_NAME" \
  --arg version "$PLUGIN_VERSION" \
  --arg description "$PLUGIN_DESC" \
  '{name: $name, version: $version, description: $description}')

if $DRY_RUN; then
  echo "  WOULD CREATE  .claude-plugin/plugin.json"
else
  mkdir -p "$OUTPUT_DIR/.claude-plugin"
  echo "$PLUGIN_JSON" > "$OUTPUT_DIR/.claude-plugin/plugin.json"
  echo "  CREATED  .claude-plugin/plugin.json"
fi

# --- 2. Copy skills ---
if [[ $SKILL_COUNT -gt 0 ]]; then
  echo ""
  echo "--- Skills ---"
  SKILL_EXCLUDES=("${PUBLISH_EXCLUDES[@]}" --exclude='.github' --exclude='README.md'
    --exclude='CONTRIBUTING.md' --exclude='LICENSE' --exclude='.gitignore'
    --exclude='plugin-manifest.json' --exclude='build')
  for ((i=0; i<SKILL_COUNT; i++)); do
    SKILL_NAME_I=$(jq -r ".skills[$i].name" "$MANIFEST_FILE")
    SKILL_SRC=$(jq -r ".skills[$i].source" "$MANIFEST_FILE")
    SKILL_SRC=$(resolve_source_path "$SKILL_SRC" "$MANIFEST_DIR")

    if [[ ! -d "$SKILL_SRC" ]]; then
      echo "  ERROR: skill source not found: $SKILL_SRC" >&2
      exit 1
    fi

    SKILL_DST="$OUTPUT_DIR/skills/$SKILL_NAME_I"

    if $DRY_RUN; then
      local_count=$(publish_file_count "${SKILL_EXCLUDES[@]}" "$SKILL_SRC/")
      echo "  WOULD COPY  skills/$SKILL_NAME_I/ ($local_count files)"
    else
      mkdir -p "$SKILL_DST"
      rsync -a "${SKILL_EXCLUDES[@]}" "$SKILL_SRC/" "$SKILL_DST/"
      # Preserve execute permissions on scripts
      find "$SKILL_DST" -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true
      echo "  COPIED  skills/$SKILL_NAME_I/"
    fi
  done
fi

# --- 3. Copy commands ---
if [[ $CMD_COUNT -gt 0 ]]; then
  echo ""
  echo "--- Commands ---"
  for ((i=0; i<CMD_COUNT; i++)); do
    CMD_NAME=$(jq -r ".commands[$i].name" "$MANIFEST_FILE")
    CMD_SRC=$(jq -r ".commands[$i].source" "$MANIFEST_FILE")
    CMD_SRC=$(resolve_source_path "$CMD_SRC" "$MANIFEST_DIR")

    if [[ ! -f "$CMD_SRC" ]]; then
      echo "  ERROR: command source not found: $CMD_SRC" >&2
      exit 1
    fi

    if $DRY_RUN; then
      echo "  WOULD COPY  commands/$CMD_NAME.md"
    else
      mkdir -p "$OUTPUT_DIR/commands"
      cp "$CMD_SRC" "$OUTPUT_DIR/commands/$CMD_NAME.md"
      echo "  COPIED  commands/$CMD_NAME.md"
    fi
  done
fi

# --- 4. Copy agents (optional) ---
if [[ $AGENT_COUNT -gt 0 ]]; then
  echo ""
  echo "--- Agents ---"
  for ((i=0; i<AGENT_COUNT; i++)); do
    AGENT_NAME=$(jq -r ".agents[$i].name" "$MANIFEST_FILE")
    AGENT_SRC=$(jq -r ".agents[$i].source" "$MANIFEST_FILE")
    AGENT_SRC=$(resolve_source_path "$AGENT_SRC" "$MANIFEST_DIR")

    if [[ ! -f "$AGENT_SRC" ]]; then
      echo "  ERROR: agent source not found: $AGENT_SRC" >&2
      exit 1
    fi

    if $DRY_RUN; then
      echo "  WOULD COPY  agents/$AGENT_NAME.md"
    else
      mkdir -p "$OUTPUT_DIR/agents"
      cp "$AGENT_SRC" "$OUTPUT_DIR/agents/$AGENT_NAME.md"
      echo "  COPIED  agents/$AGENT_NAME.md"
    fi
  done
fi

# --- 5. Copy hooks (optional) ---
if [[ $HOOK_COUNT -gt 0 ]]; then
  # A `hooks` value that carries no `source` KEY is malformed, and is refused
  # here (#77, second half). The fatal `else` added for #77 sits inside the
  # `[[ -n … ]] && [[ != null ]]` test below, so it only ever covered a source
  # that was PRESENT but did not resolve. A manifest whose hooks key is
  # misspelled — `{"src": "./hooks"}` is the plausible one — makes
  # `.hooks.source` yield null, fails that test, and fell off the end with no
  # else at all: exit 0, no hooks copied, and `rsync -a --delete` then removed
  # the previously published hooks/ under an AUTO-SYNCED line. Identical
  # consequence to the defect #77 closed, reached by the neighbouring branch.
  #
  # has("source") is what distinguishes the two intents jq otherwise collapses
  # into the same null:
  #   {"source": null} / {"source": ""}  -> DELIBERATE "no hooks", legal no-op
  #   {"src": "./hooks"} / {}            -> the author meant hooks; refuse
  # The explicit-null and empty-string no-ops are preserved on purpose; they
  # were a deliberate design decision, not an oversight, and this check does not
  # reverse it. The type test also catches a non-object `hooks` (e.g.
  # `"hooks": "./hooks"`), where has() would otherwise be a jq type error.
  if [[ "$(jq -r 'if (.hooks | type) == "object" then (.hooks | has("source")) else false end' "$MANIFEST_FILE")" != "true" ]]; then
    echo "" >&2
    echo "  ERROR: 'hooks' is declared but carries no 'source' key: $(jq -c '.hooks' "$MANIFEST_FILE")" >&2
    echo "         in $MANIFEST_SOURCE_PATH" >&2
    echo "         Use {\"source\": null} to declare \"no hooks\" deliberately." >&2
    exit 1
  fi
  HOOKS_SRC=$(jq -r '.hooks.source' "$MANIFEST_FILE")
  # The header prints only for a branch that does something. It used to print
  # unconditionally, so a manifest that silently copied no hooks still produced
  # a "--- Hooks ---" heading and read, in the log, exactly like one that had.
  if [[ -n "$HOOKS_SRC" ]] && [[ "$HOOKS_SRC" != "null" ]]; then
    echo ""
    echo "--- Hooks ---"
    HOOKS_SRC=$(resolve_source_path "$HOOKS_SRC" "$MANIFEST_DIR")
    if [[ -d "$HOOKS_SRC" ]]; then
      if $DRY_RUN; then
        echo "  WOULD COPY  hooks/"
      else
        mkdir -p "$OUTPUT_DIR/hooks"
        rsync -a "${PUBLISH_EXCLUDES[@]}" "$HOOKS_SRC/" "$OUTPUT_DIR/hooks/"
        echo "  COPIED  hooks/"
      fi
    else
      echo "  ERROR: hooks source not found: $HOOKS_SRC" >&2
      exit 1
    fi
  fi
fi

# --- 6. Generate scaffolding ---
echo ""
echo "--- Scaffolding ---"

# .gitignore
GITIGNORE_CONTENT=".DS_Store
*.swp
*~
.claude/"

write_file "$OUTPUT_DIR/.gitignore" "$GITIGNORE_CONTENT" ".gitignore"

# LICENSE
LICENSE_CONTENT="MIT License

Copyright (c) $YEAR $AUTHOR

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the \"Software\"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED \"AS IS\", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."

write_file "$OUTPUT_DIR/LICENSE" "$LICENSE_CONTENT" "LICENSE"

# CHANGELOG.md — copy from source skill if available, else generate template
# The first skill's directory is the canonical source for the plugin's changelog
FIRST_SKILL_SOURCE=""
if [[ "$SKILL_COUNT" -gt 0 ]]; then
  FIRST_SKILL_SOURCE=$(jq -r '.skills[0].source' "$MANIFEST_FILE")
  FIRST_SKILL_SOURCE=$(resolve_source_path "$FIRST_SKILL_SOURCE" "$MANIFEST_DIR")
fi
SOURCE_CHANGELOG="${FIRST_SKILL_SOURCE:+$FIRST_SKILL_SOURCE/CHANGELOG.md}"

if [[ -f "$SOURCE_CHANGELOG" ]]; then
  copy_file "$SOURCE_CHANGELOG" "$OUTPUT_DIR/CHANGELOG.md" "CHANGELOG.md (from source skill)"
else
  CHANGELOG_CONTENT="# Changelog

## [$PLUGIN_VERSION] - $TODAY

Initial plugin release.

### Included

- **$SKILL_COUNT skill(s)**, **$CMD_COUNT command(s)**"

  # Add skill names
  for ((i=0; i<SKILL_COUNT; i++)); do
    SNAME=$(jq -r ".skills[$i].name" "$MANIFEST_FILE")
    CHANGELOG_CONTENT="$CHANGELOG_CONTENT
- Skill: \`$SNAME\`"
  done

  # Add command names
  for ((i=0; i<CMD_COUNT; i++)); do
    CNAME=$(jq -r ".commands[$i].name" "$MANIFEST_FILE")
    CHANGELOG_CONTENT="$CHANGELOG_CONTENT
- Command: \`/$CNAME\`"
  done

  write_file "$OUTPUT_DIR/CHANGELOG.md" "$CHANGELOG_CONTENT" "CHANGELOG.md"
fi

# README.md — enriched extraction from SKILL.md, commands, agents
# Primary skill provides What It Does, Key Features, Usage, See Also
PRIMARY_SKILL_MD="${FIRST_SKILL_SOURCE:+$FIRST_SKILL_SOURCE/SKILL.md}"

# readme_section <SKILL.md> <heading>: the section to copy into the README, or
# nothing. Every SKILL.md section the README inlines goes through here. A
# section whose prose holds a template placeholder such as <github-user> is
# left out, with a note on stderr (#106): a published README must not tell
# people to visit https://github.com/<github-user>/<skill-name>. Placeholders
# in fenced blocks and inline code stay (see section_has_prose_placeholder).
readme_section() {
  local text ph rc
  if ! text=$(extract_section "$1" "$2"); then
    echo "Error: could not read section \"$2\" of $1" >&2
    return 1
  fi
  [[ -z "$text" ]] && return 0
  ph=$(section_has_prose_placeholder "$text") && rc=0 || rc=$?
  case "$rc" in
    0) echo "dropped section \"$2\": placeholder $ph in prose" >&2 ;;
    1) printf '%s\n' "$text" ;;
    # An unclosed fence would leave the README's fence open too, and it hides
    # whatever prose follows it from the check.
    3) echo "Error: section \"$2\" of $1 has a code fence that is never closed" >&2
       return 1 ;;
    # A failed check is not a clean section: stop rather than publish it
    # unchecked. Under set -e the caller's assignment then stops the build.
    *) echo "Error: could not check section \"$2\" of $1 for placeholders (exit $rc)" >&2
       return 1 ;;
  esac
}

# --- Extract data from primary skill ---
FULL_DESC=""
USE_WHEN=""
KEY_FEATURES=""
USAGE_SECTION=""
SEE_ALSO=""
PREREQUISITES=""

if [[ -f "$PRIMARY_SKILL_MD" ]]; then
  FULL_DESC=$(extract_field "$PRIMARY_SKILL_MD" "description")

  # Extract "Use when:" bullets from description
  USE_WHEN_RAW=$(echo "$FULL_DESC" | sed -n 's/.*Use when: *//p')
  if [[ -n "$USE_WHEN_RAW" ]]; then
    USE_WHEN=$(echo "$USE_WHEN_RAW" | sed 's/([0-9]*) */\n/g' | \
      sed '/^[[:space:]]*$/d' | sed 's/^[[:space:]]*//' | sed 's/,$//' | \
      sed 's/^/- /')
  fi

  # Key Features from ## headings (filter out generic sections)
  HEADINGS=$(extract_headings "$PRIMARY_SKILL_MD" 12)
  if [[ -n "$HEADINGS" ]]; then
    KEY_FEATURES=""
    while IFS= read -r heading; do
      case "$heading" in
        "See Also"|"Notes"|"Prerequisites"|"Key Decisions"|"Quick Check"|"Quick Reference"|"") continue ;;
        *) KEY_FEATURES="${KEY_FEATURES}
- **${heading}**" ;;
      esac
    done <<< "$HEADINGS"
    # Trim leading newline
    KEY_FEATURES=$(echo "$KEY_FEATURES" | sed '/./,$!d')
  fi

  # Usage from Quick Check or Quick Reference section
  USAGE_SECTION=$(readme_section "$PRIMARY_SKILL_MD" "Quick Check")
  if [[ -z "$USAGE_SECTION" ]]; then
    USAGE_SECTION=$(readme_section "$PRIMARY_SKILL_MD" "Quick Reference")
  fi

  # Optional sections
  SEE_ALSO=$(readme_section "$PRIMARY_SKILL_MD" "See Also")
  PREREQUISITES=$(readme_section "$PRIMARY_SKILL_MD" "Prerequisites")
fi

# --- Build Contents lists with descriptions ---
SKILL_LIST=""
for ((i=0; i<SKILL_COUNT; i++)); do
  SNAME=$(jq -r ".skills[$i].name" "$MANIFEST_FILE")
  SSRC=$(jq -r ".skills[$i].source" "$MANIFEST_FILE")
  SSRC=$(resolve_source_path "$SSRC" "$MANIFEST_DIR")
  SDESC=$(extract_field "$SSRC/SKILL.md" "description" 2>/dev/null || echo "")
  SDESC_SHORT=$(short_desc "$SDESC")
  if [[ -n "$SDESC_SHORT" && "$SDESC_SHORT" != "." ]]; then
    SKILL_LIST="${SKILL_LIST}
- \`$SNAME\` — $SDESC_SHORT"
  else
    SKILL_LIST="${SKILL_LIST}
- \`$SNAME\`"
  fi
done
SKILL_LIST=$(echo "$SKILL_LIST" | sed '/./,$!d')

CMD_LIST=""
MANUAL_CMD_STEP=""
if [[ $CMD_COUNT -gt 0 ]]; then
  for ((i=0; i<CMD_COUNT; i++)); do
    CNAME=$(jq -r ".commands[$i].name" "$MANIFEST_FILE")
    CSRC=$(jq -r ".commands[$i].source" "$MANIFEST_FILE")
    CSRC=$(resolve_source_path "$CSRC" "$MANIFEST_DIR")
    CDESC=$(extract_field "$CSRC" "description" 2>/dev/null || echo "")
    if [[ -n "$CDESC" ]]; then
      CMD_LIST="${CMD_LIST}
- \`/$CNAME\` — $CDESC"
    else
      CMD_LIST="${CMD_LIST}
- \`/$CNAME\`"
    fi
  done
  CMD_LIST=$(echo "$CMD_LIST" | sed '/./,$!d')
  MANUAL_CMD_STEP="
# Copy commands
cp plugins/$PLUGIN_NAME/commands/*.md ~/.claude/commands/"
fi

AGENT_LIST=""
if [[ $AGENT_COUNT -gt 0 ]]; then
  for ((i=0; i<AGENT_COUNT; i++)); do
    ANAME=$(jq -r ".agents[$i].name" "$MANIFEST_FILE")
    ASRC=$(jq -r ".agents[$i].source" "$MANIFEST_FILE")
    ASRC=$(resolve_source_path "$ASRC" "$MANIFEST_DIR")
    ADESC=$(extract_field "$ASRC" "description" 2>/dev/null || echo "")
    ADESC_SHORT=$(short_desc "$ADESC")
    if [[ -n "$ADESC_SHORT" && "$ADESC_SHORT" != "." ]]; then
      AGENT_LIST="${AGENT_LIST}
- \`$ANAME\` — $ADESC_SHORT"
    else
      AGENT_LIST="${AGENT_LIST}
- \`$ANAME\`"
    fi
  done
  AGENT_LIST=$(echo "$AGENT_LIST" | sed '/./,$!d')
fi

# --- Assemble README ---
README_CONTENT="# $PLUGIN_NAME

$PLUGIN_DESC"

# What It Does (from full description + use-when bullets)
if [[ -n "$FULL_DESC" ]]; then
  WHAT_IT_DOES_PARA=$(short_desc "$FULL_DESC")
  README_CONTENT="$README_CONTENT

## What It Does

$WHAT_IT_DOES_PARA"
  if [[ -n "$USE_WHEN" ]]; then
    README_CONTENT="$README_CONTENT

**Use when:**
$USE_WHEN"
  fi
fi

# Key Features
if [[ -n "$KEY_FEATURES" ]]; then
  README_CONTENT="$README_CONTENT

## Key Features

$KEY_FEATURES"
fi

# Usage
if [[ -n "$USAGE_SECTION" ]]; then
  README_CONTENT="$README_CONTENT

## Usage

$USAGE_SECTION"
fi

# Contents summary
CONTENTS_SUMMARY="- **$SKILL_COUNT** skill(s), **$CMD_COUNT** command(s)"
if [[ $AGENT_COUNT -gt 0 ]]; then
  CONTENTS_SUMMARY="$CONTENTS_SUMMARY, **$AGENT_COUNT** agent(s)"
fi

README_CONTENT="$README_CONTENT

## Contents

$CONTENTS_SUMMARY

### Skills

$SKILL_LIST"

# Commands subsection
if [[ $CMD_COUNT -gt 0 ]]; then
  README_CONTENT="$README_CONTENT

### Commands

$CMD_LIST"
fi

# Agents subsection
if [[ $AGENT_COUNT -gt 0 ]]; then
  README_CONTENT="$README_CONTENT

### Agents

$AGENT_LIST"
fi

# Prerequisites
if [[ -n "$PREREQUISITES" ]]; then
  README_CONTENT="$README_CONTENT

## Prerequisites

$PREREQUISITES"
fi

# Installation
README_CONTENT="$README_CONTENT

## Installation

### Via Claude Code (Recommended)

\`\`\`shell
# Add the marketplace (one-time setup)
/plugin marketplace add $GITHUB_USER/claude-code-skills

# Install this plugin
/plugin install $PLUGIN_NAME@claude-code-skills
\`\`\`

### Via Script

\`\`\`bash
CCS=\"\$(mktemp -d)\"
git clone https://github.com/$GITHUB_USER/claude-code-skills.git \"\$CCS\"
\"\$CCS/scripts/install-plugin.sh\" \"\$CCS/plugins/$PLUGIN_NAME\"
rm -rf \"\$CCS\"
\`\`\`

### Manual

\`\`\`bash
# Copy skills
cp -r plugins/$PLUGIN_NAME/skills/* ~/.claude/skills/
$MANUAL_CMD_STEP
\`\`\`

## Uninstall

\`\`\`bash
# Via Claude Code
/plugin uninstall $PLUGIN_NAME@claude-code-skills

# Via script
CCS=\"\$(mktemp -d)\"
git clone https://github.com/$GITHUB_USER/claude-code-skills.git \"\$CCS\"
\"\$CCS/scripts/install-plugin.sh\" --uninstall \"\$CCS/plugins/$PLUGIN_NAME\"
rm -rf \"\$CCS\"
\`\`\`"

# See Also
if [[ -n "$SEE_ALSO" ]]; then
  README_CONTENT="$README_CONTENT

## See Also

$SEE_ALSO"
fi

# Compatibility + License
README_CONTENT="$README_CONTENT

## Compatibility

This plugin follows the **Claude Code Plugin** format. Skills use the **Agent Skills** standard recognized by:

- [Claude Code](https://docs.anthropic.com/en/docs/agents-and-tools/claude-code/overview) (Anthropic)
- [Cursor](https://www.cursor.com/)
- [Codex CLI](https://github.com/openai/codex) (OpenAI)
- [Gemini CLI](https://github.com/google-gemini/gemini-cli) (Google)

## License

[MIT](LICENSE)"

write_file "$OUTPUT_DIR/README.md" "$README_CONTENT" "README.md"

# --- 7. Validate ---
# A plugin that fails validate-plugin.sh stops here with exit 1. It used to be
# `|| true`: the FAIL lines scrolled past, "Plugin assembled" printed, and the
# caller (sync-monorepo.sh's auto-build) published it at exit 0.
#
# SKILL_KIT_NO_PLUGIN_VALIDATION=1 skips this step and says so. It exists for
# scripts/test-sync-hygiene.sh, whose description-parsing fixtures must be
# skills validate-skill.sh rejects (no description, no "Use when:" list). The
# harness sets it only on those calls (run_prepare_unvalidated), each with a
# reason. Nothing else sets it.
echo ""
VALIDATE_SCRIPT="$SCRIPT_DIR/validate-plugin.sh"
if [[ "${SKILL_KIT_NO_PLUGIN_VALIDATION:-}" == 1 ]] && ! $DRY_RUN; then
  echo "--- Validation skipped (SKILL_KIT_NO_PLUGIN_VALIDATION=1) ---"
elif ! $DRY_RUN; then
  if [[ ! -x "$VALIDATE_SCRIPT" ]]; then
    echo "Error: cannot validate the assembled plugin: $VALIDATE_SCRIPT is missing or not executable" >&2
    exit 1
  fi
  echo "--- Validation ---"
  if ! "$VALIDATE_SCRIPT" "$OUTPUT_DIR"; then
    echo "" >&2
    echo "Error: the plugin assembled at $OUTPUT_DIR fails validation (see the FAIL lines above). Fix it before publishing." >&2
    exit 1
  fi
fi

echo ""
if $DRY_RUN; then
  echo "Dry run complete. No files were written."
else
  echo "Plugin assembled at: $OUTPUT_DIR"
  echo ""
  echo "Next steps:"
  echo "  1. Review the output directory"
  echo "  2. Validate: $SCRIPT_DIR/validate-plugin.sh $OUTPUT_DIR"
  echo "  3. Sync to monorepo: $SCRIPT_DIR/sync-monorepo.sh --add-plugin $PLUGIN_NAME <monorepo-dir>"
fi
