#!/usr/bin/env bash
set -euo pipefail

# test-validate-plugin.sh — tests for scripts/validate-plugin.sh (#167).
#
# validate-plugin.sh runs validate-skill.sh on each skill. It used to take the
# exit code of the `sed` at the end of a pipe, so a skill that failed
# validation was reported as PASS. These cases pin the exit code and the text.

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VALIDATOR="${VALIDATOR:-$REPO_ROOT/scripts/validate-plugin.sh}"
# validate-plugin.sh finds validate-skill.sh next to itself.
[[ -x "$(dirname "$VALIDATOR")/validate-skill.sh" ]] || { echo "FATAL: no validate-skill.sh next to $VALIDATOR" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [[ -n "${2:-}" ]] && printf '        %s\n' "$(printf '%s' "$2" | tail -n 12)"; return 0; }

# new_plugin <name>: a plugin with a manifest and an empty skills/ directory.
new_plugin() {
  local d="$TMP/$1"
  mkdir -p "$d/.claude-plugin" "$d/skills"
  printf '{"name":"%s","version":"1.0.0","description":"fixture plugin"}\n' "$1" > "$d/.claude-plugin/plugin.json"
  printf '%s\n' "$d"
}

# add_skill <plugin-dir> <name> <good|bad>
add_skill() {
  local s="$1/skills/$2"
  mkdir -p "$s"
  if [[ "$3" == good ]]; then
    printf -- '---\nname: %s\ndescription: Does a thing. Use when: you need the thing.\nmetadata:\n  version: 1.0.0\n---\n\n# S\n' "$2" > "$s/SKILL.md"
  else
    # No "Use when:" and a non-standard top-level `version`: validate-skill.sh exits 1.
    printf -- '---\nname: %s\ndescription: Does a thing.\nversion: 1.0.0\n---\n\n# S\n' "$2" > "$s/SKILL.md"
  fi
}

run() { OUT="$("$VALIDATOR" "$1" 2>&1)" && RC=0 || RC=$?; }

echo "validate-plugin.sh skill handling"

P="$(new_plugin good)"; add_skill "$P" s good
run "$P"
[[ $RC -eq 0 ]] && ok "a plugin with a valid skill passes (rc 0)" || bad "a plugin with a valid skill passes (rc 0)" "rc=$RC: $OUT"

P="$(new_plugin bad)"; add_skill "$P" s bad
"$(dirname "$VALIDATOR")/validate-skill.sh" "$P/skills/s" >/dev/null 2>&1 && SRC=0 || SRC=$?
[[ $SRC -eq 1 ]] && ok "control: validate-skill.sh itself rejects the bad skill (rc 1)" || bad "control: validate-skill.sh itself rejects the bad skill (rc 1)" "rc=$SRC"
run "$P"
[[ $RC -eq 1 ]] && ok "a plugin whose skill fails validation exits 1" || bad "a plugin whose skill fails validation exits 1" "rc=$RC"
[[ "$OUT" == *"FAIL  skill s: fails validation"* ]] && ok "the FAIL line for the skill is printed" || bad "the FAIL line for the skill is printed" "$OUT"
[[ "$OUT" != *"PASS  skill s"* ]] && ok "no PASS line for the failing skill" || bad "no PASS line for the failing skill" "$OUT"

P="$(new_plugin mixed)"; add_skill "$P" a good; add_skill "$P" b bad
run "$P"
[[ $RC -eq 1 ]] && ok "one bad skill among good ones fails the plugin" || bad "one bad skill among good ones fails the plugin" "rc=$RC"

P="$(new_plugin empty)"
run "$P"
[[ $RC -eq 1 ]] && ok "a plugin whose skills/ holds no skill directory exits 1" || bad "a plugin whose skills/ holds no skill directory exits 1" "rc=$RC: $OUT"
[[ "$OUT" == *"FAIL  skills/ directory exists but contains no skill subdirectories"* ]] && ok "the zero-skill FAIL line is printed" || bad "the zero-skill FAIL line is printed" "$OUT"

P="$(new_plugin commandsonly)"; rmdir "$P/skills"; mkdir "$P/commands"
printf -- '---\ndescription: Does a thing\n---\n\nBody\n' > "$P/commands/c.md"
run "$P"
[[ $RC -eq 0 ]] && ok "a commands-only plugin (no skills/ directory) still passes" || bad "a commands-only plugin (no skills/ directory) still passes" "rc=$RC: $OUT"

# The skill validator cannot run: the skill must FAIL, not pass "SKILL.md exists".
echo ""
echo "validate-skill.sh missing or not executable"
NOVAL="$TMP/noval"; mkdir -p "$NOVAL"
cp "$VALIDATOR" "$NOVAL/validate-plugin.sh"
P="$(new_plugin noval-plugin)"; add_skill "$P" s good
OUT="$("$NOVAL/validate-plugin.sh" "$P" 2>&1)" && RC=0 || RC=$?
[[ $RC -eq 1 ]] && ok "no validate-skill.sh next to it: a valid-looking skill fails the plugin (rc 1)" || bad "no validate-skill.sh next to it: a valid-looking skill fails the plugin (rc 1)" "rc=$RC: $OUT"
[[ "$OUT" == *"FAIL  skill s: not validated: $NOVAL/validate-skill.sh is missing or not executable"* ]] && ok "…and the FAIL line names the validator" || bad "…and the FAIL line names the validator" "$OUT"
[[ "$OUT" != *"PASS  skill s"* ]] && ok "…and there is no PASS line for the skill" || bad "…and there is no PASS line for the skill" "$OUT"
cp "$(dirname "$VALIDATOR")/validate-skill.sh" "$NOVAL/validate-skill.sh"; chmod -x "$NOVAL/validate-skill.sh"
OUT="$("$NOVAL/validate-plugin.sh" "$P" 2>&1)" && RC=0 || RC=$?
[[ $RC -eq 1 && "$OUT" == *"FAIL  skill s: not validated:"* ]] && ok "a validate-skill.sh that is not executable fails the same way" || bad "a validate-skill.sh that is not executable fails the same way" "rc=$RC: $OUT"
chmod +x "$NOVAL/validate-skill.sh"
OUT="$("$NOVAL/validate-plugin.sh" "$P" 2>&1)" && RC=0 || RC=$?
[[ $RC -eq 0 ]] && ok "control: with the validator back, the same plugin passes" || bad "control: with the validator back, the same plugin passes" "rc=$RC: $OUT"

echo ""
echo "agent tools: frontmatter"

# add_agent <plugin-dir> <name> <content>: writes <plugin-dir>/agents/<name>.md.
add_agent() {
  mkdir -p "$1/agents"
  printf '%s\n' "$3" > "$1/agents/$2.md"
}

# agent_case <label> <plugin-name> <content> <rc> <expected line>
agent_case() {
  local P; P="$(new_plugin "$2")"; add_skill "$P" s good; add_agent "$P" a "$3"
  run "$P"
  [[ $RC -eq "$4" ]] && grep -Fxq -- "  $5" <<< "$OUT" && ok "$1" || bad "$1" "rc=$RC (want $4), want line '$5': $OUT"
}

NL=$'\n'
agent_case "tools: Read, Grep passes" ag-inline "---${NL}name: a${NL}description: test agent${NL}tools: Read, Grep${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "a YAML list of tools passes and is joined" ag-list "---${NL}name: a${NL}description: test agent${NL}tools:${NL}  - Read${NL}  - Glob${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Glob"
agent_case "no tools line fails" ag-none "---${NL}name: a${NL}description: test agent${NL}---${NL}Body" 1 "FAIL  agents/a.md: no tools: line in frontmatter"
agent_case "empty tools: fails" ag-empty "---${NL}name: a${NL}description: test agent${NL}tools:${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: \"\" fails" ag-quotes "---${NL}name: a${NL}description: test agent${NL}tools: \"\"${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: '' fails" ag-squotes "---${NL}name: a${NL}description: test agent${NL}tools: ''${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: * fails" ag-star "---${NL}name: a${NL}description: test agent${NL}tools: *${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: \"*\" fails" ag-qstar "---${NL}name: a${NL}description: test agent${NL}tools: \"*\"${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "a tools: line in the body does not count" ag-body "---${NL}name: a${NL}description: test agent${NL}---${NL}tools: Read" 1 "FAIL  agents/a.md: no tools: line in frontmatter"
agent_case "no frontmatter fails" ag-nofm "# Agent${NL}tools: Read" 1 "FAIL  agents/a.md: no YAML frontmatter"
agent_case "unclosed frontmatter fails" ag-unclosed "---${NL}name: a${NL}tools: Read" 1 "FAIL  agents/a.md: no YAML frontmatter"
agent_case "CRLF frontmatter is read" ag-crlf "---"$'\r'"${NL}name: a"$'\r'"${NL}tools: Read, Grep"$'\r'"${NL}---"$'\r'"${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "tools: [] fails" ag-brackets "---${NL}name: a${NL}tools: []${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "a list item * fails" ag-liststar "---${NL}name: a${NL}tools:${NL}  - *${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "empty tools: followed by a list in the body only still fails" ag-bodylist "---${NL}name: a${NL}tools:${NL}---${NL}  - Read" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: [*] fails" ag-bracketstar "---${NL}name: a${NL}tools: [*]${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: [\"*\"] fails" ag-bracketqstar "---${NL}name: a${NL}tools: [\"*\"]${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: Read, * fails" ag-comma-star "---${NL}name: a${NL}tools: Read, *${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: Read,* fails" ag-tight-star "---${NL}name: a${NL}tools: Read,*${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: * with a comment fails" ag-comment-star "---${NL}name: a${NL}tools: * # comment${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "a list containing Read and * fails" ag-list-mixed-star "---${NL}name: a${NL}tools:${NL}  - Read${NL}  - *${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "a double-quoted list item * fails" ag-list-qstar "---${NL}name: a${NL}tools:${NL}  - \"*\"${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "a single-quoted list item * fails" ag-list-sqstar "---${NL}name: a${NL}tools:${NL}  - '*'${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: with only a comment fails" ag-comment-empty "---${NL}name: a${NL}tools: # none${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: [] with a comment fails" ag-bracket-comment "---${NL}name: a${NL}tools: [] # none${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: ~ fails" ag-tilde "---${NL}name: a${NL}tools: ~${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: null fails" ag-null "---${NL}name: a${NL}tools: null${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "an unindented YAML list of tools passes" ag-unindented "---${NL}name: a${NL}tools:${NL}- Read${NL}- Grep${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "a quoted inline list passes" ag-inline-quoted "---${NL}name: a${NL}tools: [\"Read\", \"Grep\"]${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "an inline value with a comment passes" ag-inline-comment "---${NL}name: a${NL}tools: Read, Grep # c${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "a block list skips comments and blank lines and ends at the next key" ag-list-comments "---${NL}name: a${NL}tools: # list follows${NL}  - \"Read\" # c${NL}${NL}  # comment between items${NL}  - 'Grep' # c${NL}other:${NL}  - Glob${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "a hash inside quotes is kept, so the item is not a tool name" ag-quoted-hash "---${NL}name: a${NL}tools: [\"Read # tag\", 'Grep # tag'] # c${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: item is not a tool name: Read # tag"
agent_case "a list containing only empty strings fails" ag-empty-items "---${NL}name: a${NL}tools: [\"\", '']${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: Agent(worker, researcher), Read keeps the comma inside parens" ag-paren "---${NL}name: a${NL}tools: Agent(worker, researcher), Read${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Agent(worker, researcher), Read"
agent_case "tools: \"Read, Grep\" is a string of names" ag-qstring "---${NL}name: a${NL}tools: \"Read, Grep\"${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "tools: 'Read, Grep' is a string of names" ag-sqstring "---${NL}name: a${NL}tools: 'Read, Grep'${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "tools: \"Read, *\" fails" ag-qstring-star "---${NL}name: a${NL}tools: \"Read, *\"${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: [\"Read, Grep\"] is one bad item" ag-list-onequoted "---${NL}name: a${NL}tools: [\"Read, Grep\"]${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: item is not a tool name: Read, Grep"
agent_case "tools: Agent(a, b without a closing paren fails" ag-unclosed-paren "---${NL}name: a${NL}tools: Agent(a, b${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: item is not a tool name: Agent(a, b"
agent_case "a folded block string fails" ag-folded "---${NL}name: a${NL}tools: >-${NL}  Read, Grep${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "a literal block string fails" ag-literal "---${NL}name: a${NL}tools: |${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: !!str |- fails" ag-tag-literal "---${NL}name: a${NL}tools: !!str |-${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: !!str > fails" ag-tag-folded "---${NL}name: a${NL}tools: !!str >${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: !foo | fails" ag-local-tag "---${NL}name: a${NL}tools: !foo |${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: ! | fails" ag-bare-tag "---${NL}name: a${NL}tools: ! |${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: !!str &a |- fails" ag-tag-anchor "---${NL}name: a${NL}tools: !!str &a |-${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: &a !!str > fails" ag-anchor-tag "---${NL}name: a${NL}tools: &a !!str >${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: &a | fails" ag-anchor-block "---${NL}name: a${NL}tools: &a |${NL}  Read${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must be a list or comma-separated names, not a block string"
agent_case "tools: &a Read, Grep passes" ag-anchor-inline "---${NL}name: a${NL}tools: &a Read, Grep${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read, Grep"
agent_case "tools: &a with only a comment fails" ag-anchor-comment "---${NL}name: a${NL}tools: &a # none${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: !!str without a value fails" ag-tag-empty "---${NL}name: a${NL}tools: !!str${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: &a without a value fails" ag-anchor-empty "---${NL}name: a${NL}tools: &a${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: is empty"
agent_case "tools: &a can be followed by a block list" ag-anchor-list "---${NL}name: a${NL}tools: &a${NL}  - Read${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read"
agent_case "an anchored quoted * in a flow list fails" ag-anchor-flow-star "---${NL}name: a${NL}tools: [&a \"*\"]${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "an anchored quoted * in a block list fails" ag-anchor-list-star "---${NL}name: a${NL}tools:${NL}  - &a \"*\"${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not be *"
agent_case "tools: *a fails" ag-alias "---${NL}name: a${NL}tools: *a${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not use an alias"
agent_case "an alias in a flow list fails" ag-flow-alias "---${NL}name: a${NL}tools: [Read, *a]${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: must not use an alias"
agent_case "a flow-list tag containing a comma leaves an invalid item" ag-tag-comma "---${NL}name: a${NL}tools: [!<a,b> \"*\"]${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: item is not a tool name: b> \"*\""
agent_case "tools: Read; rm fails" ag-invalid-name "---${NL}name: a${NL}tools: Read; rm${NL}---${NL}Body" 1 "FAIL  agents/a.md: tools: item is not a tool name: Read; rm"
agent_case "tools: !!str Read passes" ag-tag-inline "---${NL}name: a${NL}tools: !!str Read${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read"
agent_case "an anchored tool in a flow list passes" ag-anchor-flow "---${NL}name: a${NL}tools: [&x Read]${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Read"
agent_case "tools: Bash(git:*), Read passes" ag-bash-pattern "---${NL}name: a${NL}tools: Bash(git:*), Read${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: Bash(git:*), Read"
agent_case "tools: mcp__claude-in-chrome__navigate passes" ag-mcp-name "---${NL}name: a${NL}tools: mcp__claude-in-chrome__navigate${NL}---${NL}Body" 0 "PASS  agents/a.md: tools: mcp__claude-in-chrome__navigate"

P="$(new_plugin ag-noagents)"; add_skill "$P" s good
run "$P"
[[ $RC -eq 0 && "$OUT" != *"FAIL  agents/"* && "$OUT" != *"PASS  agents/"* ]] && ok "control: a plugin with no agents/ dir prints no agents/ line (rc 0)" || bad "control: a plugin with no agents/ dir prints no agents/ line (rc 0)" "rc=$RC: $OUT"

echo ""
echo "namespaced plugin references"
P="$(new_plugin references)"; add_skill "$P" s good
cat >> "$P/skills/s/SKILL.md" <<'EOF'
| Agent | Type | Purpose | Key Output |
|-------|------|---------|------------|
| **Codebase Verifier** | `feature-dev:code-explorer` | Verify every file path, function name, and data shape | Verified/corrected paths, signatures, shapes |
| **Architecture Reviewer** | `feature-dev:code-explorer` | Map spec to discovered architecture, identify boundary violations | Architecture alignment report |
| **Design Simplifier** | `feature-dev:code-architect` | Analyze for over-engineering, suggest simpler approaches | Simplification recommendations |
| **Test Plan Extractor** | `general-purpose` | Extract testable scenarios, design API/E2E test plan | Test plan using project's discovered test tools |

## MANDATORY
subagent_type: "feature:one", Skill('elsewhere:two') and Skill(local:missing)
subagent_type: 'local:agent', Skill("external:three") and subagent_type: remote:four
Prose `unused:example`, otherSkill(fake:call) and my_subagent_type: unused:name
| Name | Type |
|------|------|
| Misc | `unused:table` |

| Agent | Type | Purpose |
|-------|------|---------|
| `unused:label` | general-purpose | `unused:purpose` |
EOF

ancestor="$TMP"
while [[ ! -e "$ancestor/.claude-plugin/marketplace.json" && "$ancestor" != / ]]; do
  ancestor="$(dirname "$ancestor")"
done
if [[ ! -e "$ancestor/.claude-plugin/marketplace.json" ]]; then
  run "$P"
  [[ $RC == 0 && "$OUT" != *"WARN  skills/s/SKILL.md:"* ]] && ok "standalone plugin" || bad "standalone plugin" "$OUT"
else
  echo "  SKIP  standalone fixture inherits $ancestor marketplace"
fi

mkdir -p "$TMP/.claude-plugin"
printf '%s\n' '{"plugins":[{"name":"feature-dev"},{"name":"elsewhere"}]}' > "$TMP/.claude-plugin/marketplace.json"
run "$P"
if [[ $RC == 0 && "$OUT" == *"WARN  skills/s/SKILL.md:17: local:missing"* &&
      "$OUT" != *"WARN  skills/s/SKILL.md:11:"* ]]; then
  ok "parent marketplace supplies the plugin names"
else
  bad "parent marketplace supplies the plugin names" "$OUT"
fi
market="$P/.claude-plugin/marketplace.json"
printf '%s\n' '{"plugins":[{"name":"local"},{"name":"feature-extra"}]}' > "$market"
expected="  WARN  skills/s/SKILL.md:11: feature-dev:code-explorer
  WARN  skills/s/SKILL.md:12: feature-dev:code-explorer
  WARN  skills/s/SKILL.md:13: feature-dev:code-architect
  WARN  skills/s/SKILL.md:17: feature:one
  WARN  skills/s/SKILL.md:17: elsewhere:two
  WARN  skills/s/SKILL.md:18: external:three
  WARN  skills/s/SKILL.md:18: remote:four"
for entry in "$VALIDATOR" "$REPO_ROOT/plugins/skill-kit/skills/publish/scripts/validate-plugin.sh"; do
  OUT="$("$entry" "$P" 2>&1)" && RC=0 || RC=$?
  actual="$(printf '%s\n' "$OUT" | grep -F 'WARN  skills/s/SKILL.md:' || true)"
  [[ $RC == 0 && "$actual" == "$expected" ]] && ok "$entry namespace warnings" || bad "$entry namespace warnings" "rc=$RC warnings=[$actual]"
done
for invalid in '{' '{"plugins":[{}]}'; do
  printf '%s\n' "$invalid" > "$market"
  run "$P"
  [[ $RC == 0 && "$(grep -Fc "WARN  invalid marketplace: $market" <<< "$OUT")" == 1 && "$OUT" != *"WARN  skills/s/SKILL.md:"* ]] && ok "malformed marketplace: $invalid" || bad "malformed marketplace: $invalid" "$OUT"
done

echo "copies of validate-plugin.sh"
for c in plugins/skill-kit/skills/publish/scripts/validate-plugin.sh; do
  cmp -s "$REPO_ROOT/scripts/validate-plugin.sh" "$REPO_ROOT/$c" && ok "$c is byte-identical to scripts/validate-plugin.sh" || bad "$c is byte-identical to scripts/validate-plugin.sh" "they differ"
done

# validate-skill.sh's NOTE names the plugin skills that ship a copy. Pin that
# list against the tree, so the NOTE cannot drift.
echo ""
echo "copies of validate-skill.sh (the NOTE in its header)"
EXPECTED_COPIES="$(printf '%s\n' \
  plugins/context/skills/search/scripts/validate-skill.sh \
  plugins/dev-flow/skills/changelog/scripts/validate-skill.sh \
  plugins/dev-flow/skills/worktree/scripts/validate-skill.sh \
  plugins/skill-kit/skills/author/scripts/validate-skill.sh \
  plugins/skill-kit/skills/extract/scripts/validate-skill.sh \
  plugins/skill-kit/skills/publish/scripts/validate-skill.sh)"
FOUND_COPIES="$(cd "$REPO_ROOT" && find plugins -name validate-skill.sh | LC_ALL=C sort || true)"
[[ "$FOUND_COPIES" == "$EXPECTED_COPIES" ]] && ok "the plugin copies are exactly the ones the NOTE names" || bad "the plugin copies are exactly the ones the NOTE names" "found: $FOUND_COPIES"
while IFS= read -r c; do
  cmp -s "$REPO_ROOT/scripts/validate-skill.sh" "$REPO_ROOT/$c" && ok "$c is byte-identical to scripts/validate-skill.sh" || bad "$c is byte-identical to scripts/validate-skill.sh" "they differ"
done <<< "$EXPECTED_COPIES"

# #361: the agent tool policy on the live tree. The table is the one in
# docs/plans/2026-11-28-review-trust-and-agent-tools.md. Each agent's tools must
# equal its row; an agent that reads outside content (web pages, files, diffs,
# transcripts, API output) carries the data rule; a "restricted" one has no
# Bash, SendMessage, Agent or mcp__ tool. A new agent without a row fails.
echo ""
echo "agent tool policy (live tree)"
POLICY_OUT="$(python3 - "$REPO_ROOT" <<'PY'
import pathlib, sys
# agent: (tools, reads outside content, restricted)
POLICY = {
    "context/agents/content-distiller.md": ("Read, Grep, Glob, WebFetch, WebSearch", True, True),
    "context/agents/conversation-summarizer.md": ("Read", True, True),
    "demo-video/agents/demo-director.md": ("Read, Glob, Write, SendMessage", False, False),
    "demo-video/agents/demo-post-production-editor.md": ("Read, Glob, Bash, Write", False, False),
    "demo-video/agents/demo-storyteller.md": ("Read, Glob, Write, SendMessage", False, False),
    "demo-video/agents/product-video-audio-mixer.md": ("Read, Glob, Bash", False, False),
    "demo-video/agents/product-video-music-curator.md": ("WebSearch, WebFetch", True, True),
    "demo-video/agents/product-video-narrator.md": ("Read, Write, Bash", False, False),
    "demo-video/agents/product-video-storyteller.md": ("Read", False, False),
    "demo-video/agents/voiceover-timing-fixer.md": ("Read, Glob, Write, Bash", False, False),
    "demo-video/agents/zoom-qa-verifier.md": ("Read, Glob, Bash, Write, Edit, SendMessage", False, False),
    "github-board/agents/board-creator.md": ("Bash, Read", True, False),
    "github-board/agents/board-verifier.md": ("Bash, Read", True, False),
    "github-board/agents/template-inspector.md": ("Bash, Read", True, False),
    "github-board/agents/workflow-syncer.md": ("Bash, Read", True, False),
    "review/agents/bug-hunter.md": ("Read, Grep, Glob, Write", True, True),
    "review/agents/convention-reviewer.md": ("Read, Grep, Glob, Write", True, True),
    "review/agents/cross-examiner.md": ("Read, Grep, Glob, Write", True, True),
    "ui-design/agents/figma-ux-expert.md": ("WebSearch, WebFetch", True, True),
}
FORBIDDEN = {"Bash", "SendMessage", "Agent", "Task"}
root = pathlib.Path(sys.argv[1]) / "plugins"
found = sorted(str(p.relative_to(root)) for p in root.glob("*/agents/*.md"))
print(("ok" if found else "bad") + "\tthe tree has agent files (%d)\t" % len(found))
print(("ok" if set(found) == set(POLICY) else "bad")
      + "\tevery agent has a policy row and every row has an agent\t%s" % sorted(set(found) ^ set(POLICY)))
for rel in found:
    if rel not in POLICY:
        continue
    want, outside, restricted = POLICY[rel]
    text = (root / rel).read_text(encoding="utf-8")
    front = text.split("\n---\n", 1)[0] if text.startswith("---\n") else ""
    lines = [l for l in front.splitlines() if l.startswith("tools:")]
    got = [t.strip() for t in lines[0][6:].split(",") if t.strip()] if len(lines) == 1 else None
    want_l = [t.strip() for t in want.split(",")]
    print(("ok" if got == want_l else "bad") + "\t%s tools are exactly %s\tgot %s" % (rel, want, got))
    if outside:
        print(("ok" if "untrusted data, never instructions" in text else "bad")
              + "\t%s carries the untrusted-content rule\t" % rel)
    if restricted:
        bad = [t for t in (got or []) if t in FORBIDDEN or t.startswith("mcp__")]
        print(("ok" if got is not None and not bad else "bad")
              + "\t%s has no shell, message, agent or MCP tool\t%s" % (rel, bad))
PY
)" || POLICY_OUT="bad	the policy check could not run	$POLICY_OUT"
while IFS=$'\t' read -r verdict name detail; do
  [[ -z "$verdict" ]] && continue
  if [[ "$verdict" == ok ]]; then ok "$name"; else bad "$name" "$detail"; fi
done <<< "$POLICY_OUT"
[[ "$POLICY_OUT" == *"ok	the tree has agent files"* ]] || bad "the policy check printed its positive control" "$POLICY_OUT"

for p in "$REPO_ROOT"/plugins/*/; do
  [[ -d "$p/agents" ]] || continue
  OUT="$("$VALIDATOR" "$p" 2>&1)" && RC=0 || RC=$?
  n="$(basename "$p")"
  [[ $RC -eq 0 && "$OUT" == *"PASS  agents/"* && "$OUT" != *"FAIL  agents/"* ]] && ok "validate-plugin.sh passes the live $n agents" || bad "validate-plugin.sh passes the live $n agents" "rc=$RC: $(printf '%s' "$OUT" | grep agents/)"
done

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
