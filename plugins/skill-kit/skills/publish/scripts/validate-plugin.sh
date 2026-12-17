#!/usr/bin/env bash
# validate-plugin.sh — Validate a Claude Code plugin directory against quality rules
# Exit codes: 0 = pass, 1 = fail, 2 = usage error
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# --- Usage ---
usage() {
  cat <<'EOF'
Usage: validate-plugin.sh [options] <plugin-directory>

Validates a Claude Code plugin directory against quality rules:
  - .claude-plugin/plugin.json exists with required fields
  - name: kebab-case, ≤64 characters
  - version: valid semver (X.Y.Z)
  - Commands have YAML frontmatter or description header
  - Skills pass validate-skill.sh
  - Scripts are executable with proper shebang
  - Agent references in SKILL.md matched against agents/ directory
  - Namespaced calls in SKILL.md warn for plugins outside the nearest marketplace
  - Agents declare a tools: line in their frontmatter
  - Items declared in plugin.json exist on disk

Options:
  -h, --help    Show this help

Examples:
  validate-plugin.sh ./build/git-flow
  validate-plugin.sh plugins/git-flow/

Exit codes:
  0  All checks passed
  1  One or more checks failed
  2  Usage error (missing argument, directory not found)
EOF
  exit 0
}

# --- Parse arguments ---
PLUGIN_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage ;;
    -*)        echo "Error: Unknown option: $1" >&2; exit 2 ;;
    *)         PLUGIN_DIR="$1"; shift ;;
  esac
done

if [[ -z "$PLUGIN_DIR" ]]; then
  echo "Error: plugin directory is required" >&2
  echo "Usage: validate-plugin.sh [options] <plugin-directory>" >&2
  exit 2
fi

if [[ ! -d "$PLUGIN_DIR" ]]; then
  echo "Error: directory not found: $PLUGIN_DIR" >&2
  exit 2
fi

PLUGIN_DIR="$(cd "$PLUGIN_DIR" && pwd)"

ERRORS=0
WARNINGS=0

pass() { echo "  PASS  $1"; }
fail() { echo "  FAIL  $1"; ERRORS=$((ERRORS + 1)); }
warn() { echo "  WARN  $1"; WARNINGS=$((WARNINGS + 1)); }

echo "Validating plugin: $PLUGIN_DIR"
echo ""

# ============================================================
# 1. plugin.json exists
# ============================================================
echo "--- plugin.json ---"

PLUGIN_JSON="$PLUGIN_DIR/.claude-plugin/plugin.json"

if [[ ! -f "$PLUGIN_JSON" ]]; then
  fail ".claude-plugin/plugin.json not found"
  echo ""
  echo "Result: FAIL ($ERRORS error(s), $WARNINGS warning(s))"
  exit 1
fi
pass ".claude-plugin/plugin.json exists"

# Check dependencies
if ! command -v jq &>/dev/null; then
  echo "Error: jq is required for plugin validation" >&2
  exit 2
fi

# ============================================================
# 2. Required fields
# ============================================================
NAME=$(jq -r '.name // empty' "$PLUGIN_JSON")
VERSION=$(jq -r '.version // empty' "$PLUGIN_JSON")
DESCRIPTION=$(jq -r '.description // empty' "$PLUGIN_JSON")

if [[ -z "$NAME" ]]; then
  fail "name: field missing or empty"
else
  pass "name: present ($NAME)"
fi

if [[ -z "$VERSION" ]]; then
  fail "version: field missing or empty"
else
  pass "version: present ($VERSION)"
fi

if [[ -z "$DESCRIPTION" ]]; then
  fail "description: field missing or empty"
else
  pass "description: present"
fi

# ============================================================
# 3. Name format: kebab-case, ≤64 chars
# ============================================================
echo ""
echo "--- name format ---"

if [[ -n "$NAME" ]]; then
  if echo "$NAME" | grep -qE '^[a-z][a-z0-9-]*$'; then
    pass "name: valid kebab-case format"
  else
    fail "name: must be lowercase letters, digits, and hyphens (got: $NAME)"
  fi

  NAME_LEN=${#NAME}
  if [[ $NAME_LEN -le 64 ]]; then
    pass "name: length OK ($NAME_LEN chars, max 64)"
  else
    fail "name: too long ($NAME_LEN chars, max 64)"
  fi
fi

# ============================================================
# 4. Version: valid semver
# ============================================================
echo ""
echo "--- version ---"

if [[ -n "$VERSION" ]]; then
  if echo "$VERSION" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    pass "version: valid semver ($VERSION)"
  else
    fail "version: invalid semver (expected X.Y.Z, got: $VERSION)"
  fi
fi

# ============================================================
# 5. Commands validation
# ============================================================
if [[ -d "$PLUGIN_DIR/commands" ]]; then
  echo ""
  echo "--- commands ---"

  CMD_COUNT=0
  while IFS= read -r cmd_file; do
    CMD_COUNT=$((CMD_COUNT + 1))
    CMD_NAME=$(basename "$cmd_file")

    # Check for YAML frontmatter or description
    FIRST_LINE=$(head -1 "$cmd_file")
    if [[ "$FIRST_LINE" == "---" ]]; then
      pass "$CMD_NAME: has YAML frontmatter"
    elif echo "$FIRST_LINE" | grep -qi "description\|#"; then
      pass "$CMD_NAME: has description header"
    else
      warn "$CMD_NAME: no YAML frontmatter or description header"
    fi
  done < <(find "$PLUGIN_DIR/commands" -name '*.md' -type f | sort)

  if [[ $CMD_COUNT -eq 0 ]]; then
    warn "commands/ directory exists but contains no .md files"
  else
    pass "commands: $CMD_COUNT command(s) found"
  fi
fi

# ============================================================
# 6. Skills validation (delegate to validate-skill.sh)
# ============================================================
if [[ -d "$PLUGIN_DIR/skills" ]]; then
  echo ""
  echo "--- skills ---"

  VALIDATE_SKILL="$SCRIPT_DIR/validate-skill.sh"
  SKILL_COUNT=0

  while IFS= read -r skill_dir; do
    SKILL_COUNT=$((SKILL_COUNT + 1))
    SKILL_NAME=$(basename "$skill_dir")

    if [[ -f "$VALIDATE_SKILL" ]] && [[ -x "$VALIDATE_SKILL" ]]; then
      echo ""
      echo "  Validating skill: $SKILL_NAME"
      # Capture the exit code: in a pipe, `if` would see sed's status, not the validator's.
      SKILL_RC=0
      SKILL_OUT="$("$VALIDATE_SKILL" "$skill_dir" 2>&1)" || SKILL_RC=$?
      printf '%s\n' "$SKILL_OUT" | sed 's/^/    /'
      if [[ $SKILL_RC -eq 0 ]]; then
        pass "skill $SKILL_NAME: passes validation"
      else
        fail "skill $SKILL_NAME: fails validation"
      fi
    else
      # Fail closed: a skill nobody validated must not count as a pass.
      fail "skill $SKILL_NAME: not validated: $VALIDATE_SKILL is missing or not executable"
    fi
  done < <(find "$PLUGIN_DIR/skills" -maxdepth 1 -mindepth 1 -type d | sort)

  if [[ $SKILL_COUNT -eq 0 ]]; then
    fail "skills/ directory exists but contains no skill subdirectories"
  fi
fi

# ============================================================
# 7. Scripts executable with proper shebang
# ============================================================
SCRIPTS_FOUND=false
for scripts_dir in "$PLUGIN_DIR/scripts" "$PLUGIN_DIR/skills"/*/scripts; do
  if [[ -d "$scripts_dir" ]]; then
    if ! $SCRIPTS_FOUND; then
      echo ""
      echo "--- scripts ---"
      SCRIPTS_FOUND=true
    fi

    while IFS= read -r script; do
      SCRIPT_NAME=$(basename "$script")
      REL_PATH="${script#$PLUGIN_DIR/}"

      if [[ -x "$script" ]]; then
        pass "$REL_PATH: executable"
      else
        warn "$REL_PATH: not executable"
      fi

      SHEBANG=$(head -1 "$script")
      if [[ "$SHEBANG" == "#!/usr/bin/env bash" ]]; then
        pass "$REL_PATH: correct shebang"
      elif echo "$SHEBANG" | grep -q '^#!'; then
        warn "$REL_PATH: non-standard shebang ($SHEBANG)"
      else
        warn "$REL_PATH: missing shebang"
      fi
    done < <(find "$scripts_dir" -name '*.sh' -type f | sort)
  fi
done

# ============================================================
# 8. Agent cross-reference: SKILL.md mentions vs agents/ directory
# ============================================================
echo ""
echo "--- agent references ---"

# Resolve the target's marketplace once, including an empty plugin list.
ancestor="$PLUGIN_DIR"
has_marketplace=false
while :; do
  market="${ancestor%/}/.claude-plugin/marketplace.json"
  if [[ -e "$market" || -L "$market" ]]; then
    if [[ -f "$market" ]] && names=$(jq -ers '
      if length == 1 and (.[0].plugins | type == "array" and
          all(.[]; .name | type == "string" and length > 0 and
            (test("[[:cntrl:]]") | not))) then
        .[0].plugins | map(.name) | join("\n")
      else error("invalid plugin list") end' "$market" 2>/dev/null); then
      has_marketplace=true
    else
      warn "invalid marketplace: $market (expected a plugins array with named entries)"
    fi
    break
  fi
  [[ "$ancestor" != / ]] || break
  ancestor=$(dirname "$ancestor")
done

namespace_warnings() {
  MARKET_NAMES="$names" awk '
    BEGIN {
      n = split(ENVIRON["MARKET_NAMES"], names, "\n")
      for (i = 1; i <= n; i++) listed[names[i]] = 1
      id = "[A-Za-z0-9_-]+:[A-Za-z0-9_-]+"
      boundary = "(^|[^A-Za-z0-9_-])"
      value = "(" id "|\"" id "\"|\047" id "\047|`" id "`)"
      call = boundary "Skill\\([[:blank:]]*" value "[[:blank:]]*\\)"
      dispatch = boundary "subagent_type:[[:blank:]]*" value
    }
    function check(ref, parts) {
      split(ref, parts, ":")
      if (!(parts[1] in listed)) print NR ": " ref
    }
    {
      rest = $0
      while (match(rest, call "|" dispatch)) {
        token = substr(rest, RSTART, RLENGTH)
        rest = substr(rest, RSTART + RLENGTH)
        sub(/^([^A-Za-z0-9_-])?(Skill\(|subagent_type:)[[:blank:]]*/, "", token)
        match(token, id)
        check(substr(token, RSTART, RLENGTH))
      }
    }
    # Only whole Type cells in a pipe table headed Agent and Type.
    /^[[:blank:]]*\|/ {
      n = split($0, cell, /\|/)
      agent = type = 0
      for (i = 2; i <= n; i++) {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", cell[i])
        if (cell[i] == "Agent") agent = i
        if (cell[i] == "Type") type = i
      }
      if (agent && type) {
        column = type
        header = NR
      } else if (NR == header + 1 && column) {
        if ($0 !~ /^[[:space:]:|-]+$/) column = 0
      } else if (column && cell[column] ~ ("^(" id "|`" id "`)$")) {
        gsub(/`/, "", cell[column])
        check(cell[column])
      }
      next
    }
    { column = 0 }
  ' "$1"
}

AGENT_REFS_FOUND=false
while IFS= read -r skill_md; do
  if $has_marketplace; then
    refs=$(namespace_warnings "$skill_md")
    while IFS= read -r ref; do
      [[ -z "$ref" ]] || warn "${skill_md#$PLUGIN_DIR/}:$ref"
    done <<< "$refs"
  fi
  # Extract agent filenames referenced in SKILL.md (patterns: agents/name.md, ~/.claude/agents/name.md)
  REFERENCED_AGENTS=$(grep -ohE 'agents/[a-z][-a-z0-9]+\.md' "$skill_md" 2>/dev/null | sed 's|.*/||' | sort -u)

  if [[ -n "$REFERENCED_AGENTS" ]]; then
    AGENT_REFS_FOUND=true
    SKILL_REL="${skill_md#$PLUGIN_DIR/}"

    while IFS= read -r agent_file; do
      AGENT_NAME="${agent_file%.md}"
      if [[ -f "$PLUGIN_DIR/agents/$agent_file" ]]; then
        pass "$SKILL_REL references $AGENT_NAME: found in agents/"
      else
        warn "$SKILL_REL references $AGENT_NAME: NOT found in agents/ (add to plugin-manifest.json agents array)"
      fi
    done <<< "$REFERENCED_AGENTS"
  fi
done < <(find "$PLUGIN_DIR/skills" -name 'SKILL.md' -type f 2>/dev/null | sort)

if ! $AGENT_REFS_FOUND; then
  pass "no agent references found in skills (none expected)"
fi

# ============================================================
# 8b. Agent tools: every agent declares a tools: line in its frontmatter
# ============================================================
# Only the YAML frontmatter is read (line 1 is "---", it ends at the next
# "---"). A "tools:" line in the body does not count.
AGENT_FILES=()
if [[ -d "$PLUGIN_DIR/agents" ]]; then
  for f in "$PLUGIN_DIR"/agents/*.md; do
    [[ -f "$f" ]] && AGENT_FILES+=("$f")
  done
fi
if [[ ${#AGENT_FILES[@]} -gt 0 ]]; then
  echo ""
  echo "--- agent tools ---"
  for f in "${AGENT_FILES[@]}"; do
    base="$(basename "$f")"
    # awk prints one status line, with a tab-separated value for BADITEM and TOOLS.
    RESULT="$(awk '
      function trim(value) {
        sub(/^[[:space:]]+/, "", value)
        sub(/[[:space:]]+$/, "", value)
        return value
      }
      function strip_properties(value) {
        while (sub(/^(![^[:space:]]*|&[^[:space:]]+)([[:space:]]+|$)/, "", value)) {}
        return value
      }
      function strip_comment(value,    rest, offset) {
        if (value ~ /^#/) return ""
        rest = value
        # Skip quoted spans before looking for a whitespace-prefixed comment.
        while (match(rest, /[[:space:]]#|"(\\.|[^"\\])*"|\047[^\047]*\047/)) {
          if (substr(rest, RSTART, 1) ~ /[[:space:]]/) {
            return substr(value, 1, offset + RSTART - 1)
          }
          offset += RSTART + RLENGTH - 1
          rest = substr(value, offset + 1)
        }
        return value
      }
      # Split on commas at parenthesis depth 0, outside quotes, into the global
      # parts array. Quotes are tracked only so a quoted item keeps its commas.
      function split_top(value,    n, i, ch, depth, cur, q) {
        n = 0; depth = 0; cur = ""; q = ""
        for (i = 1; i <= length(value); i++) {
          ch = substr(value, i, 1)
          if (q != "") { if (ch == q) q = "" }
          else if (ch == "\"" || ch == "\047") q = ch
          else if (ch == "(") depth++
          else if (ch == ")" && depth > 0) depth--
          if (ch == "," && depth == 0 && q == "") {
            parts[++n] = cur; cur = ""
          } else {
            cur = cur ch
          }
        }
        parts[++n] = cur
        return n
      }
      function add_item(item) {
        item = trim(strip_properties(trim(item)))
        if (item == "~" || item == "null") return
        if (item ~ /^".*"$/ || item ~ /^\047.*\047$/) {
          item = substr(item, 2, length(item) - 2)
        }
        if (item == "") return
        if (item == "*") {
          star = 1
        } else if (item ~ /^\*/) {
          alias = 1
        } else if (item !~ /^[A-Za-z][A-Za-z0-9_-]*(\([^()]*\))?$/) {
          if (baditem == "") baditem = item
        } else {
          items = (items == "" ? item : items ", " item)
        }
      }
      { sub(/\r$/, "") }
      NR == 1 { if ($0 != "---") { print "NOFM"; done = 1; exit } ; infm = 1; next }
      infm && $0 == "---" { closed = 1; infm = 0; exit }
      infm {
        if (!seen && $0 ~ /^tools:/) {
          seen = 1
          v = strip_properties(trim(strip_comment(substr($0, length("tools:") + 1))))
          inlist = (v == "")
          # A folded or literal block (">-", "|") is a string, not a tool list.
          if (v ~ /^[>|]/) blockscalar = 1
          if (!inlist && !blockscalar) {
            if (v ~ /^\[.*\]$/) {
              v = substr(v, 2, length(v) - 2)
            } else if ((v ~ /^".*"$/ && substr(v, 2, length(v) - 2) !~ /"/) || (v ~ /^\047.*\047$/ && substr(v, 2, length(v) - 2) !~ /\047/)) {
              # A whole value in matching quotes is a string of comma-separated names.
              v = substr(v, 2, length(v) - 2)
            }
            count = split_top(v)
            for (i = 1; i <= count; i++) add_item(parts[i])
          }
          next
        }
        if (inlist) {
          if ($0 ~ /^[[:space:]]*-[[:space:]]+/) {
            it = $0
            sub(/^[[:space:]]*-[[:space:]]+/, "", it)
            add_item(strip_comment(it))
            next
          }
          if ($0 ~ /^[[:space:]]*(#|$)/) next
          inlist = 0
        }
      }
      END {
        if (done) exit
        if (!closed) { print "NOFM"; exit }
        if (!seen) { print "NOTOOLS"; exit }
        if (blockscalar) { print "BLOCK"; exit }
        if (star) { print "STAR"; exit }
        if (alias) { print "ALIAS"; exit }
        if (baditem != "") { print "BADITEM\t" baditem; exit }
        if (items == "") { print "EMPTY"; exit }
        print "TOOLS\t" items
      }' "$f")"
    case "$RESULT" in
      NOFM)    fail "agents/$base: no YAML frontmatter" ;;
      NOTOOLS) fail "agents/$base: no tools: line in frontmatter" ;;
      BLOCK)   fail "agents/$base: tools: must be a list or comma-separated names, not a block string" ;;
      STAR)    fail "agents/$base: tools: must not be *" ;;
      ALIAS)   fail "agents/$base: tools: must not use an alias" ;;
      BADITEM*) fail "agents/$base: tools: item is not a tool name: ${RESULT#BADITEM	}" ;;
      EMPTY)   fail "agents/$base: tools: is empty" ;;
      TOOLS*)  pass "agents/$base: tools: ${RESULT#TOOLS	}" ;;
      *)       fail "agents/$base: could not read frontmatter" ;;
    esac
  done
fi

# ============================================================
# 9. Cross-reference: structure integrity
# ============================================================
echo ""
echo "--- structure ---"

# Check essential directories exist
if [[ -d "$PLUGIN_DIR/skills" ]] || [[ -d "$PLUGIN_DIR/commands" ]]; then
  pass "plugin has content (skills and/or commands)"
else
  fail "plugin has no skills/ or commands/ directory"
fi

# Check README
if [[ -f "$PLUGIN_DIR/README.md" ]]; then
  pass "README.md exists"
else
  warn "no README.md"
fi

# Check LICENSE
if [[ -f "$PLUGIN_DIR/LICENSE" ]]; then
  pass "LICENSE exists"
else
  warn "no LICENSE"
fi

# ============================================================
# Summary
# ============================================================
echo ""
echo "============================================================"
if [[ $ERRORS -eq 0 ]]; then
  echo "Result: PASS ($WARNINGS warning(s))"
  exit 0
else
  echo "Result: FAIL ($ERRORS error(s), $WARNINGS warning(s))"
  exit 1
fi
