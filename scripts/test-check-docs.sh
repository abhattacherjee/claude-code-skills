#!/usr/bin/env bash
set -euo pipefail

# test-check-docs.sh — tests for scripts/check-docs.sh, the docs drift guard (#190).
#
# Each case copies check-docs.sh and its four checkers into a small fixture repo
# under a temp dir, so nothing here touches the live repo or the network.
#
# Usage: bash scripts/test-check-docs.sh   (CHECK_DOCS=<path> tests another copy)

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK_DOCS="${CHECK_DOCS:-$REPO_ROOT/scripts/check-docs.sh}"
CAT_SRC="$REPO_ROOT/plugins/skill-kit/skills/publish/scripts"
export PYTHONDONTWRITEBYTECODE=1

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [[ -n "${2:-}" ]] && printf '        %s\n' "$(printf '%s' "$2" | tail -n 12)"; return 0; }

[[ -f "$CHECK_DOCS" ]] || { echo "FATAL: check-docs.sh not found at $CHECK_DOCS" >&2; exit 1; }

# fixture <dir>: a clean repo with one plugin (skill-kit, which holds catalogue.py).
fixture() {
  local r="$1" p="$1/plugins/skill-kit"
  mkdir -p "$r/scripts" "$r/.claude-plugin" "$p/.claude-plugin" "$p/skills/publish/scripts"
  cp "$CHECK_DOCS" "$r/scripts/check-docs.sh"
  cp "$REPO_ROOT/scripts/check-doc-refs.py" "$r/scripts/check-doc-refs.py"
  cp "$REPO_ROOT/scripts/check-skill-structure.py" "$r/scripts/check-skill-structure.py"
  cp "$REPO_ROOT/scripts/check-plugin-changelogs.py" "$r/scripts/check-plugin-changelogs.py"
  cp "$CAT_SRC/catalogue.py" "$CAT_SRC/standalone-plugins.txt" "$p/skills/publish/scripts/"
  printf '{"name":"skill-kit","version":"1.0.0","description":"Fixture."}\n' > "$p/.claude-plugin/plugin.json"
  printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$p/CHANGELOG.md"
  printf -- '---\nname: publish\n---\n' > "$p/skills/publish/SKILL.md"
  printf '# skill-kit\n\nSkill `publish`.\n' > "$p/README.md"
  printf '# Repo\n\n<!-- catalogue:start -->\n<!-- catalogue:end -->\n' > "$r/README.md"
  printf '{"name": "m", "owner": {"name": "o"}, "plugins": []}\n' > "$r/.claude-plugin/marketplace.json"
  for d in CONTRIBUTING.md LOCAL-TESTING.md AGENTS.md CLAUDE.md; do printf '# %s\n' "$d" > "$r/$d"; done
  python3 "$p/skills/publish/scripts/catalogue.py" "$r" >/dev/null
}
n=0
fresh() { n=$((n + 1)); R="$TMP/r$n"; fixture "$R"; }
fresh_bumped() {
  fresh
  sed -i.bak 's/"1.0.0"/"1.0.1"/' "$R/plugins/skill-kit/.claude-plugin/plugin.json"
  python3 "$R/plugins/skill-kit/skills/publish/scripts/catalogue.py" "$R" >/dev/null
}
run() { OUT="$(bash "$R/scripts/check-docs.sh" 2>&1)" && RC=0 || RC=$?; }
expect() { if [[ "$RC" == "$2" && "$OUT" == *"$3"* ]]; then ok "$1"; else bad "$1" "rc=$RC (want $2): $OUT"; fi; }

CLEAN="check-docs.sh: catalogue, doc references, skill structure and plugin changelogs are clean"
MISSING_SECTION='no "## [1.0.1]" section'

fresh; run; expect "a clean fixture exits 0" 0 "$CLEAN"
fresh; sed -i.bak 's/"1.0.0"/"1.0.1"/' "$R/plugins/skill-kit/.claude-plugin/plugin.json"; run
expect "seeded catalogue drift exits 1" 1 "README.md: row skill-kit: version 1.0.0 != plugin.json 1.0.1"
fresh; printf '\nSee `scripts/gone.sh`.\n' >> "$R/AGENTS.md"; run
expect "a broken doc reference exits 1" 1 "AGENTS.md:3: scripts/gone.sh: no such path"
fresh; sed -i.bak 's/"1.0.0"/"1.0.1"/' "$R/plugins/skill-kit/.claude-plugin/plugin.json"; printf '\nSee `scripts/gone.sh`.\n' >> "$R/AGENTS.md"; run
expect "with multiple failures, the broken reference is reported" 1 "scripts/gone.sh: no such path"
[[ "$OUT" == *"row skill-kit"* ]] && ok "…the catalogue line too" || bad "…the catalogue line too" "$OUT"
[[ "$OUT" == *"$MISSING_SECTION"* ]] && ok "…the changelog line too" || bad "…the changelog line too" "$OUT"
fresh; printf '# orphan\n' > "$R/plugins/skill-kit/skills/publish/orphan.md"; run
expect "an orphan reference file exits 1" 1 "plugins/skill-kit/skills/publish/orphan.md: S2"

fresh_bumped; run
expect "a missing version section exits 1" 1 "$MISSING_SECTION"
fresh_bumped; printf '\n%s\n' '```markdown' '## [1.0.1]' '```' >> "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "a version heading inside a code fence exits 1" 1 "$MISSING_SECTION"
fresh_bumped; printf '\n%s\n' '~~~' '## [1.0.1]' '~~~' >> "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "a version heading inside a tilde fence exits 1" 1 "$MISSING_SECTION"
fresh_bumped; printf '\n%s\n' '~~~' '```' '~~~' '## [1.0.1] - 2026-02-01' >> "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "a backtick line inside a tilde fence does not keep the fence open" 0 "$CLEAN"
fresh_bumped; printf '\n### [1.0.1]\n' >> "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "a level-three version heading exits 1" 1 "$MISSING_SECTION"
fresh_bumped; printf '# Changelog\n\n## [Unreleased]\n' > "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "an Unreleased heading without a version exits 1" 1 "$MISSING_SECTION"
fresh_bumped; printf '\n## [1.0.10] - 2026-02-01\n' >> "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "a version that only shares the prefix exits 1" 1 "$MISSING_SECTION"
fresh_bumped; printf '\n## [1.0.1] - 2026-02-01\n' >> "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "a dated version section exits 0" 0 "$CLEAN"
fresh_bumped; printf '\n## [1.0.1] - Unreleased\n' >> "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "an unreleased version section exits 0" 0 "$CLEAN"
fresh; rm "$R/plugins/skill-kit/CHANGELOG.md"; run
expect "a missing changelog exits 1" 1 "CHANGELOG.md: missing"
fresh; printf '{not json\n' > "$R/plugins/skill-kit/.claude-plugin/plugin.json"; run
expect "invalid plugin.json exits 2" 2 "plugins/skill-kit/.claude-plugin/plugin.json:"
OUT="$(python3 "$R/scripts/check-plugin-changelogs.py" "$R" 2>&1)" && RC=0 || RC=$?
expect "the changelog checker exits 2 on invalid plugin.json" 2 "plugins/skill-kit/.claude-plugin/plugin.json:"
fresh; rm "$R/plugins/skill-kit/.claude-plugin/plugin.json"
OUT="$(python3 "$R/scripts/check-plugin-changelogs.py" "$R" 2>&1)" && RC=0 || RC=$?
expect "the changelog checker exits 2 when the manifest is removed" 2 'cannot run: no plugins/*/.claude-plugin/plugin.json'
fresh; mv "$R/plugins/skill-kit" "$R/moved-skill-kit"
OUT="$(python3 "$R/scripts/check-plugin-changelogs.py" "$R" 2>&1)" && RC=0 || RC=$?
expect "the changelog checker exits 2 when plugins is empty" 2 'cannot run: no plugins/*/.claude-plugin/plugin.json'
OUT="$(python3 "$R/scripts/check-plugin-changelogs.py" -h 2>&1)" && RC=0 || RC=$?
expect "the changelog checker help exits 0" 0 "Usage: check-plugin-changelogs.py <repo root>"

fresh; rm "$R/plugins/skill-kit/skills/publish/scripts/catalogue.py"; run
expect "catalogue.py removed exits 2" 2 "catalogue.py is missing"
fresh; rm "$R/scripts/check-skill-structure.py"; run
expect "check-skill-structure.py removed exits 2" 2 "check-skill-structure.py is missing"
fresh; rm "$R/scripts/check-doc-refs.py"; run
expect "check-doc-refs.py removed exits 2" 2 "check-doc-refs.py is missing"
fresh; rm "$R/scripts/check-plugin-changelogs.py"; run
expect "check-plugin-changelogs.py removed exits 2" 2 "check-plugin-changelogs.py is missing"
fresh; printf 'import no_such_module_for_190\n' > "$R/scripts/check-doc-refs.py"; run
expect "a checker that crashes (exit 1 with a traceback) exits 2, not 1" 2 "treated as: could not run"
fresh; printf 'def (\n' > "$R/plugins/skill-kit/skills/publish/scripts/catalogue.py"; run
expect "a catalogue.py with a syntax error exits 2" 2 "treated as: could not run"
fresh; printf 'import sys\nsys.exit(5)\n' > "$R/scripts/check-doc-refs.py"; run
expect "a checker that exits 5 exits 2" 2 "exited 5"

fresh; ( unset PYTHONDONTWRITEBYTECODE; bash "$R/scripts/check-docs.sh" >/dev/null 2>&1 ) || true
[[ -z "$(find "$R" -name __pycache__)" ]] && ok "check-doc-refs.py importing catalogue.py leaves no __pycache__ behind" || bad "check-doc-refs.py importing catalogue.py leaves no __pycache__ behind" "$(find "$R" -name __pycache__)"
fresh; rm "$R/plugins/skill-kit/skills/publish/scripts/catalogue.py"
OUT="$(python3 "$R/scripts/check-doc-refs.py" "$R" 2>&1)" && RC=0 || RC=$?
expect "check-doc-refs.py without catalogue.py beside it exits 2" 2 "cannot import catalogue.py"

echo ""
echo "PASS: $PASS  FAIL: $FAIL"
[[ $FAIL -eq 0 ]] || exit 1
