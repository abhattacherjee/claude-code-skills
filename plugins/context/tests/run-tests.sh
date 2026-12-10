#!/usr/bin/env bash
set -euo pipefail

# run-tests.sh — smoke tests for the scripts and agent wiring of the context plugin.
#
# Every script runs the way its SKILL.md calls it: by absolute path, from a temp
# project directory (never the skill directory), in a clean environment (`env -i`,
# so nothing leaks in from the caller's shell). HOME points at a temp dir, so the
# conversation search reads a fixture ~/.claude/projects and never the real one. The
# plugin is copied to a path with a space first, so a script that finds its files
# relative to its own location, or does not quote a path, fails here. Needs bash 3.2+,
# python3 (standard library) and jq. Nothing here touches the network or anything
# outside the temp dir.
#
# Usage: bash plugins/context/tests/run-tests.sh

HERE="$(cd "$(dirname "$0")" && pwd)"
PLUGIN="$(cd "$HERE/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
umask 022
mkdir -p "$TMP/plugin copy" "$TMP/home" "$TMP/proj"
cp -R "$PLUGIN/skills" "$TMP/plugin copy/skills"
cp -R "$PLUGIN/agents" "$TMP/plugin copy/agents"
# SKILLS and AGENTS may each be set by the caller to test another copy of the skills or agents.
SKILLS="${SKILLS:-$TMP/plugin copy/skills}"
AGENTS="${AGENTS:-$TMP/plugin copy/agents}"

SHIELD="$SKILLS/shield/scripts"
SEARCH="$SKILLS/search/scripts"
PROJ="$TMP/proj"
HOME_DIR="$TMP/home"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [[ -n "${2:-}" ]] && printf '        %s\n' "$2"; return 0; }

# run_in <dir> <cmd...>: run in a clean env from <dir>; sets OUT (stdout), ERR (stderr), RC.
run_in() {
  local dir="$1"
  shift
  RC=0
  OUT="$(cd "$dir" && env -i PATH="$PATH" HOME="$HOME_DIR" TMPDIR="$TMP" "$@" 2>"$TMP/err")" || RC=$?
  ERR="$(cat "$TMP/err")"
}

# check <label> <want-rc|nonzero> [stdout-regex [stderr-regex]]  (uses OUT ERR RC from run_in)
check() {
  local label="$1" want="$2" ore="${3:-}" ere="${4:-}"
  if [[ "$want" == nonzero ]]; then
    if [[ "$RC" == 0 ]]; then
      bad "$label" "exit 0, want non-zero. stdout: $(printf '%s' "$OUT" | head -2)"
      return 0
    fi
  elif [[ "$RC" != "$want" ]]; then
    bad "$label" "exit $RC, want $want. stdout: $(printf '%s' "$OUT" | head -2) stderr: $(printf '%s' "$ERR" | head -2)"
    return 0
  fi
  if [[ -n "$ore" ]] && ! printf '%s' "$OUT" | grep -Eq -- "$ore"; then
    bad "$label" "stdout lacks /$ore/: $(printf '%s' "$OUT" | head -4)"
  elif [[ -n "$ere" ]] && ! printf '%s' "$ERR" | grep -Eq -- "$ere"; then
    bad "$label" "stderr lacks /$ere/: $(printf '%s' "$ERR" | head -4)"
  else
    ok "$label"
  fi
}

# json_is <label> <python-expr over d>: OUT must be valid JSON and the expression true.
# The expressions are literals written in this file, never input, so eval is safe here.
json_is() {
  local label="$1" expr="$2" res
  if res="$(printf '%s' "$OUT" | python3 -c 'import json,sys
d = json.load(sys.stdin)
print("yes" if eval(sys.argv[1]) else "no")' "$expr" 2>&1)" && [[ "$res" == "yes" ]]; then
    ok "$label"
  else
    bad "$label" "JSON check failed ($expr): $res; stdout: $(printf '%s' "$OUT" | head -c 300)"
  fi
}

# The scripts start with `#!/usr/bin/env bash`. EXPECT_BASH_MAJOR (set by CI) pins the version.
echo "bash under test: $BASH_VERSION"
run_in "$PROJ" /usr/bin/env bash -c 'echo "${BASH_VERSINFO[0]}"'
[[ "$OUT" == "${BASH_VERSINFO[0]}" ]] && ok "scripts run under bash $OUT, the same major version as the tests" || bad "scripts run under the same bash as the tests" "env bash is $OUT, test shell is ${BASH_VERSINFO[0]}"
if [[ -n "${EXPECT_BASH_MAJOR:-}" ]]; then
  [[ "$OUT" == "$EXPECT_BASH_MAJOR" ]] && ok "bash major version is the expected $EXPECT_BASH_MAJOR" || bad "bash major version is the expected $EXPECT_BASH_MAJOR" "got $OUT"
fi

echo "validate-skill.sh (search ships the repo-root validator)"
ROOT_VALIDATOR="$PLUGIN/../../scripts/validate-skill.sh"
if [[ -f "$ROOT_VALIDATOR" ]]; then
  cmp -s "$ROOT_VALIDATOR" "$SEARCH/validate-skill.sh" && ok "search: validate-skill.sh is byte-identical to the repo-root copy" || bad "search: validate-skill.sh is byte-identical to the repo-root copy" "they differ"
else
  # A skipped check reads as a pass, so a missing root validator fails the run.
  bad "search: validate-skill.sh can be compared with the repo-root copy" "no scripts/validate-skill.sh at $ROOT_VALIDATOR (run the tests from a checkout of the repo)"
fi
run_in "$PROJ" "$SEARCH/validate-skill.sh" "$SKILLS/search"
check "search: validate-skill.sh passes on its own skill" 0 'Result: PASS'
[[ ! -e "$SKILLS/shield/scripts/validate-skill.sh" ]] && ok "shield ships no validator of its own" || bad "shield ships no validator of its own" "scripts/validate-skill.sh exists"

echo "manage-manifest.sh (shield)"
OUTDIR="$TMP/cs run"
# Use a path with a space for the explicit output directory.
run_in "$PROJ" "$SHIELD/manage-manifest.sh" create --task "Analyze designs" --output-dir "$OUTDIR" --batch-size 2 \
  "url:https://example.com/a,label=Page A" \
  "figma:fileKey=abc,nodeId=1:2,label=Hero" \
  "file:specs/story.md,label=Spec"
check "create exits 0 and reports 3 sources in 2 batches" 0 'Sources: 3'
check "create reports the batch count" 0 'Batches: 2 \(batch size: 2\)'
M="$OUTDIR/manifest.json"
[[ -f "$M" ]] && ok "create writes manifest.json under the output dir" || bad "create writes manifest.json under the output dir" "missing $M"
OUT="$(cat "$M" 2>/dev/null || true)"
json_is "manifest has the task and three pending sources, figma coordinates parsed" 'd["task"] == "Analyze designs" and len(d["sources"]) == 3 and all(s["status"] == "pending" for s in d["sources"]) and d["sources"][1]["extra"] == {"fileKey": "abc", "nodeId": "1:2"}'
MM="$SHIELD/manage-manifest.sh"

dir_mode() {
  if [[ "$(uname -s)" == Darwin ]]; then
    stat -f %Lp "$1"
  else
    stat -c %a "$1"
  fi
}
[[ "$(dir_mode "$OUTDIR")" == 700 ]] && ok "new explicit output directory has mode 700" || bad "new explicit output directory has mode 700" "$OUTDIR"
run_in "$PROJ" "$MM" create --task "Default directory" "file:a"
check "create prints the generated manifest path" 0 '^Manifest created: .*/cs-[^/]+/manifest\.json$'
run_in "$PROJ" TMPDIR="$TMP/" "$MM" create --task "Trailing slash" "file:a"
printed_path="$(printf '%s\n' "$OUT" | sed -n 's/^Manifest created: //p')"
if [[ "$printed_path" == "$TMP/cs-"*/manifest.json && "$printed_path" != *//* ]]; then
  ok "a TMPDIR ending in / gives no // in the path"
else
  bad "a TMPDIR ending in / gives no // in the path" "$printed_path"
fi
run_in "$PROJ" "$MM" create --task "Default directory" "file:a"
generated_manifest="$(printf '%s\n' "$OUT" | sed -n 's/^Manifest created: //p')"
if [[ "$generated_manifest" == "$TMP"/cs-*/manifest.json && -f "$generated_manifest" && "$(dir_mode "${generated_manifest%/*}")" == 700 ]]; then
  ok "generated manifest is in a private directory under TMPDIR"
  ln "$generated_manifest" "$TMP/first.json"
  run_in "$PROJ" "$MM" create --task "Replacement" --output-dir "${generated_manifest%/*}" "file:b"
  check "create replaces an existing manifest" 0 '^Manifest created:'
  [[ "$(jq -r .task "$generated_manifest")" == Replacement && "$(jq -r .task "$TMP/first.json")" == 'Default directory' ]] &&
    ok "create publishes a new file" || bad "create publishes a new file" "unexpected manifest contents"
else
  bad "generated manifest is in a private directory under TMPDIR" "$generated_manifest"
fi

mkdir "$TMP/link target" "$TMP/manifest link"
ln -s "$TMP/link target" "$TMP/dir link"
for link in "$TMP/dir link" "$TMP/dir link/" "$TMP/dir link/."; do
  run_in "$PROJ" "$MM" create --task "Directory link" --output-dir "$link" "file:a"
  check "create refuses the directory symlink $link" 1
done
printf 'original\n' > "$TMP/original"
ln -s "$TMP/original" "$TMP/manifest link/manifest.json"
run_in "$PROJ" "$MM" create --task "Manifest link" --output-dir "$TMP/manifest link" "file:a"
check "create refuses a symlinked manifest.json" 1
[[ "$(cat "$TMP/original")" == original ]] && ok "create preserves the link target" || bad "create preserves the link target" "target changed"
run_in "$PROJ" "$MM" create --task "Regular file" --output-dir "$TMP/original" "file:a"
check "create refuses a regular file as the output directory" 1
ln -s "$M" "$TMP/linked.json"
run_in "$PROJ" "$MM" status --manifest "$TMP/linked.json"
check "status refuses a manifest symlink" 1

for size in abc 0 08; do
  cs_before="$(find "$TMP" -maxdepth 1 -name 'cs-*' | wc -l | tr -d ' ')"
  run_in "$PROJ" "$MM" create --task "Batch size" --output-dir "$TMP/invalid size" --batch-size "$size" "file:a"
  check "create refuses batch size '$size'" 1 "" "^ERROR: --batch-size must be an integer >= 1, got '$size'$"
  [[ ! -e "$TMP/invalid size" ]] && ok "create with batch size '$size' does not make the --output-dir" || bad "create with batch size '$size' does not make the --output-dir" "$TMP/invalid size exists"
  run_in "$PROJ" "$MM" create --task "Batch size" --batch-size "$size" "file:a"
  cs_after="$(find "$TMP" -maxdepth 1 -name 'cs-*' | wc -l | tr -d ' ')"
  [[ "$cs_before" == "$cs_after" ]] && ok "create with batch size '$size' makes no cs-* directory" || bad "create with batch size '$size' makes no cs-* directory" "before $cs_before, after $cs_after"
done
run_in "$PROJ" "$MM" create --task "Batch size" "file:a" --batch-size
check "create reports a missing batch size" 1 "" "^ERROR: --batch-size must be an integer >= 1, got ''$"

# Each manifest field should produce exactly its own validation message.
check_manifest_uint() {
  local field="$1" value="$2" min="$3" command="$4" invalid="$TMP/invalid.json"
  shift 4
  jq --arg field "$field" --arg value "$value" '.[$field] = $value' "$M" > "$invalid"
  run_in "$PROJ" "$MM" "$command" --manifest "$invalid" "$@"
  check "$command refuses invalid $field" 1 "" "^ERROR: $field must be an integer >= $min,"
  if [[ "$ERR" == "ERROR: $field must be an integer >= $min, got '$value'" ]]; then
    ok "$command reports only the rejected $field value"
  else
    bad "$command reports only the rejected $field value" "$ERR"
  fi
}
invalid_uint='BASH_VERSINFO[$(echo INJECTED >&2; echo 0)]'
check_manifest_uint batchSize "$invalid_uint" 1 status
check_manifest_uint batchSize "$invalid_uint" 1 next-batch
check_manifest_uint batchSize "$invalid_uint" 1 next-batch --batch-size 2
check_manifest_uint currentBatch "$invalid_uint" 0 status
check_manifest_uint iteration "$invalid_uint" 1 status
check_manifest_uint currentBatch -1 0 status
check_manifest_uint iteration 0 1 status
check_manifest_uint batchSize $'3\n' 1 status
jq '.batchSize = 0' "$M" > "$TMP/zero.json"
for command in status next-batch; do
  run_in "$PROJ" "$MM" "$command" --manifest "$TMP/zero.json"
  check "$command refuses batchSize zero" 1 "" "^ERROR: batchSize must be an integer >= 1, got '0'$"
done
# --batch-size on next-batch uses the same check as create (>= 1).
run_in "$PROJ" "$MM" next-batch --manifest "$M" --batch-size 0
check "next-batch --batch-size 0 is refused" 1 "" "^ERROR: --batch-size must be an integer >= 1, got '0'$"
# A missing option value reaches the script's own check, not a raw 'unbound variable'.
run_in "$PROJ" "$MM" next-batch --manifest "$M" --batch-size
check "next-batch --batch-size with no value gives the script's message" 1 "" "^ERROR: --batch-size must be an integer >= 1"
run_in "$PROJ" "$MM" status --manifest
check "status --manifest with no value gives the script's message" 1 "" "^ERROR: --manifest is required"
run_in "$PROJ" "$MM" create --task
check "create --task with no value gives the script's message" 1 "" "^ERROR: --task is required"

# Manifest numeric fields: each bad value gets the field's own message.
manifest_field_case() {
  local label="$1" want="$2" file="$TMP/field.json"
  run_in "$PROJ" "$MM" status --manifest "$file"
  check "status refuses $label" 1 "" "^ERROR: batchSize must be an integer >= 1, got $want"
}
jq '.batchSize = null' "$M" > "$TMP/field.json"
manifest_field_case "batchSize null" "'null'\$"
jq 'del(.batchSize)' "$M" > "$TMP/field.json"
manifest_field_case "batchSize missing" "'null'\$"
jq '.batchSize = 3.5' "$M" > "$TMP/field.json"
manifest_field_case "batchSize 3.5" "'3.5'\$"
# JSON number spellings such as 1e3 or 3.0 are left out: whether jq accepts them depends on how that jq version prints them.
jq '.batchSize = ""' "$M" > "$TMP/field.json"
manifest_field_case "batchSize empty string" "''\$"
jq '.batchSize = 10000000000' "$M" > "$TMP/field.json"
manifest_field_case "batchSize with too many digits" "'10000000000'\$"
for bs in " 3" "3 " "+3" "0x10"; do
  want_bs="${bs//+/[+]}"
  run_in "$PROJ" "$MM" create --task "Spelling" --output-dir "$TMP/spelling" --batch-size "$bs" "file:a"
  check "create refuses --batch-size '$bs'" 1 "" "^ERROR: --batch-size must be an integer >= 1, got '$want_bs'\$"
done
for bs in 1e3 1234567890; do
  run_in "$PROJ" "$MM" create --task "Spelling" --batch-size "$bs" "file:a"
  check "create refuses --batch-size '$bs'" 1 "" "^ERROR: --batch-size must be an integer >= 1, got '$bs'\$"
done
run_in "$PROJ" "$MM" create --task "Negative" --batch-size -1 "file:a"
check "create --batch-size -1 is refused" 1 "" "^ERROR: --batch-size must be an integer >= 1, got '-1'$"

# Every command refuses a symlinked --manifest and leaves the target alone.
ln -sf "$M" "$TMP/sym.json"
link_before="$(cksum < "$M")"
run_in "$PROJ" "$MM" next-batch --manifest "$TMP/sym.json"
check "next-batch refuses a symlinked manifest" 1 "" "^ERROR: Manifest is a symlink"
run_in "$PROJ" "$MM" mark-done --manifest "$TMP/sym.json" --index 0 --summary x
check "mark-done refuses a symlinked manifest" 1 "" "^ERROR: Manifest is a symlink"
run_in "$PROJ" "$MM" mark-failed --manifest "$TMP/sym.json" --index 0 --reason x
check "mark-failed refuses a symlinked manifest" 1 "" "^ERROR: Manifest is a symlink"
run_in "$PROJ" "$MM" reset --manifest "$TMP/sym.json"
check "reset refuses a symlinked manifest" 1 "" "^ERROR: Manifest is a symlink"
run_in "$PROJ" "$MM" summaries --manifest "$TMP/sym.json"
check "summaries refuses a symlinked manifest" 1 "" "^ERROR: Manifest is a symlink"
[[ "$(cksum < "$M")" == "$link_before" ]] && ok "the symlink target is unchanged" || bad "the symlink target is unchanged" "target changed"

# An existing output directory must be owned by the caller and not writable by others.
if [[ "$(id -u)" == 0 ]]; then
  ok "create refuses a directory owned by another user: skipped: running as root"
else
  run_in "$PROJ" "$MM" create --task "Not mine" --output-dir /usr "file:a"
  check "create refuses /usr (owned by root)" 1 "" 'not owned by the current user'
fi
mkdir "$TMP/manifest dir"
mkdir "$TMP/manifest dir/manifest.json"
run_in "$PROJ" "$MM" create --task "Dir manifest" --output-dir "$TMP/manifest dir" "file:a"
check "create refuses a manifest.json that is a directory" 1 "" 'Manifest is a directory'
mkdir "$TMP/mode775" "$TMP/mode757" "$TMP/mode755"
chmod 775 "$TMP/mode775"
chmod 757 "$TMP/mode757"
chmod 755 "$TMP/mode755"
run_in "$PROJ" "$MM" create --task "Group writable" --output-dir "$TMP/mode775" "file:a"
check "create refuses a group-writable output directory" 1 "" 'Output directory is writable by other users'
run_in "$PROJ" "$MM" create --task "Other writable" --output-dir "$TMP/mode757" "file:a"
check "create refuses an other-writable output directory" 1 "" 'Output directory is writable by other users'
run_in "$PROJ" "$MM" create --task "Fine" --output-dir "$TMP/mode755" "file:a"
check "create accepts a 755 output directory" 0 '^Manifest created:'

# Output directory names that find would read as an option or expression.
mkdir "$TMP/probe"
mkdir "$TMP/probe/!" "$TMP/probe/-x" "$TMP/probe/ok!"
chmod 777 "$TMP/probe/!" "$TMP/probe/-x"
chmod 755 "$TMP/probe/ok!"
run_in "$TMP/probe" "$MM" create --task "Bang" --output-dir '!' "file:a"
check "create refuses a 777 output directory named !" 1 "" "^ERROR: Output directory is writable by other users: !\$"
chmod 755 "$TMP/probe/!"
run_in "$TMP/probe" "$MM" create --task "Bang fixed" --output-dir '!' "file:a"
check "create accepts the ! directory after chmod 755" 0 '^Manifest created:'
[[ -f "$TMP/probe/!/manifest.json" ]] && ok "! directory got manifest.json" || bad "! directory got manifest.json"
run_in "$TMP/probe" "$MM" create --task "Dash" --output-dir -x "file:a"
check "create refuses a 777 output directory named -x" 1 "" "^ERROR: Output directory is writable by other users: -x\$"
run_in "$TMP/probe" "$MM" create --task "Fine bang" --output-dir 'ok!' "file:a"
check "create accepts a 755 output directory named ok!" 0 '^Manifest created:'
# find fails: create must refuse and write nothing.
mkdir -m 700 "$TMP/findfail" "$TMP/fakebin"
printf '#!/bin/sh\nexit 1\n' > "$TMP/fakebin/find"
chmod +x "$TMP/fakebin/find"
SAVED_PATH="$PATH"
PATH="$TMP/fakebin:$PATH"
run_in "$PROJ" "$MM" create --task "Find fails" --output-dir "$TMP/findfail" "file:a"
PATH="$SAVED_PATH"
check "create refuses when the permission probe fails" 1 "" "Cannot check the permissions of the output directory"
[[ ! -e "$TMP/findfail/manifest.json" ]] && ok "no manifest written when the probe fails" || bad "no manifest written when the probe fails"

mkdir "$TMP/probe/!!"
chmod 755 "$TMP/probe/!!"
run_in "$TMP/probe" "$MM" create --task "Fine bang" --output-dir '!!' "file:a"
check "create accepts a 755 output directory named !!" 0 '^Manifest created:'

# Two default runs get different directories.
run_in "$PROJ" "$MM" create --task "One" "file:a"
first_dir="$(printf '%s\n' "$OUT" | sed -n 's/^  Output:  //p')"
run_in "$PROJ" "$MM" create --task "Two" "file:a"
second_dir="$(printf '%s\n' "$OUT" | sed -n 's/^  Output:  //p')"
[[ -n "$first_dir" && -n "$second_dir" && "$first_dir" != "$second_dir" ]] && ok "two default creates print different directories" || bad "two default creates print different directories" "$first_dir vs $second_dir"

# A manifest given as a bare file name (the run directory is the cwd), and a directory name ending in a newline.
mkdir "$TMP/bare"
run_in "$PROJ" "$MM" create --task "Bare" --output-dir "$TMP/bare" "file:a"
run_in "$TMP/bare" "$MM" mark-done --manifest manifest.json --index 0 --summary "bare ok"
check "mark-done works on a bare manifest.json from its own directory" 0 'Marked done: \[0\]'
[[ "$(jq -r '.sources[0].status' "$TMP/bare/manifest.json")" == done ]] && ok "bare mark-done sets sources[0].status to done" || bad "bare mark-done sets sources[0].status to done" "$(jq -c '.sources[0]' "$TMP/bare/manifest.json")"
[[ "$(jq -r '.sources[0].summary' "$TMP/bare/manifest.json")" == "bare ok" ]] && ok "bare mark-done stores the summary" || bad "bare mark-done stores the summary" "$(jq -c '.sources[0]' "$TMP/bare/manifest.json")"
nl_dir="$TMP/nl"$'\n'
run_in "$PROJ" "$MM" create --task "Newline" --output-dir "$nl_dir" "file:a"
check "create works in a directory whose name ends in a newline" 0 '^Manifest created:'
[[ -f "$nl_dir/manifest.json" ]] && ok "manifest is written inside the newline-named directory" || bad "manifest is written inside the newline-named directory" "missing"

# An invalid source leaves no directory behind.
cs_before="$(find "$TMP" -maxdepth 1 -name 'cs-*' | wc -l | tr -d ' ')"
run_in "$PROJ" "$MM" create --task x "ftp:bad"
check "create with a bad source type exits 1" 1 "" "Unknown source type 'ftp'"
cs_after="$(find "$TMP" -maxdepth 1 -name 'cs-*' | wc -l | tr -d ' ')"
[[ "$cs_before" == "$cs_after" ]] && ok "a bad source leaves no new cs-* directory" || bad "a bad source leaves no new cs-* directory" "before $cs_before, after $cs_after"
run_in "$PROJ" "$MM" create --task x --output-dir "$TMP/bad-source-dir" "ftp:bad"
[[ ! -e "$TMP/bad-source-dir" ]] && ok "a bad source leaves no --output-dir" || bad "a bad source leaves no --output-dir" "exists"

run_in "$PROJ" "$MM" status --manifest "$M"
check "status: nothing done yet" 0 'Progress:   0/3 done \(3 pending, 0 failed\)'
check "status says IN PROGRESS" 0 'STATUS: IN PROGRESS — 3 items remaining'
run_in "$PROJ" "$MM" next-batch --manifest "$M"
json_is "next-batch returns the first 2 pending sources" 'len(d) == 2 and d[0]["label"] == "Page A" and d[1]["label"] == "Hero"'
json_is "next-batch adds the manifest task to every item (the distiller reads it)" 'all(i["task"] == "Analyze designs" for i in d)'
run_in "$PROJ" TMPDIR="$TMP/missing" "$MM" mark-done --manifest "$M" --index 0 --summary "page A is blue"
check "mark-done exits 0" 0 'Marked done: \[0\] Page A'
run_in "$PROJ" "$MM" status --manifest "$M"
check "status after the first mark-done counts 1 done" 0 'Progress:   1/3 done \(2 pending'
run_in "$PROJ" "$MM" summaries --manifest "$M"
check "summaries (partial) lists the done source" 0 'page A is blue'
check "summaries (partial) says items are still pending" 0 '2 items still pending'
printf '%s' "$OUT" | grep -q 'Hero' && bad "summaries (partial) leaves out a pending source" "Hero is listed" || ok "summaries (partial) leaves out a pending source"
run_in "$PROJ" "$MM" next-batch --manifest "$M"
json_is "next-batch skips the done source" 'len(d) == 2 and d[0]["label"] == "Hero"'

# Bad indexes must fail and leave the manifest untouched.
before="$(cksum < "$M")"
for badidx in 5 -1 abc 1.5 08 09 010 00 99999999999999999999; do
  run_in "$PROJ" "$MM" mark-done --manifest "$M" --index "$badidx" --summary "x"
  check "mark-done --index '$badidx' exits non-zero with a message" nonzero "" 'Index must be an integer from 0 to 2'
  [[ "$(cksum < "$M")" == "$before" ]] && ok "mark-done --index '$badidx' leaves manifest.json byte-identical" || bad "mark-done --index '$badidx' leaves manifest.json byte-identical" "manifest changed"
done
run_in "$PROJ" "$MM" next-batch --manifest "$M" --batch-size 08
check "next-batch --batch-size 08 exits non-zero with a message" nonzero "" "--batch-size must be an integer >= 1, got '08'"
run_in "$PROJ" "$MM" mark-done --manifest "$M" --index "" --summary "x"
check "mark-done --index '' exits non-zero with a message" nonzero "" '--index is required'
run_in "$PROJ" "$MM" mark-failed --manifest "$M" --index 3 --reason "x"
check "mark-failed --index 3 (out of range) exits non-zero with a message" nonzero "" 'Index must be an integer from 0 to 2'
run_in "$PROJ" "$MM" mark-failed --manifest "$M" --index -1 --reason "x"
check "mark-failed --index -1 exits non-zero with a message" nonzero "" 'Index must be an integer from 0 to 2'
run_in "$PROJ" "$MM" mark-failed --manifest "$M" --index 1
check "mark-failed without --reason exits non-zero with a message" nonzero "" '--reason is required'
[[ "$(cksum < "$M")" == "$before" ]] && ok "mark-failed with a bad index or no reason leaves manifest.json byte-identical" || bad "mark-failed with a bad index or no reason leaves manifest.json byte-identical" "manifest changed"

# The failure path: a 404 or login wall is recorded as failed, not stored as a summary.
run_in "$PROJ" TMPDIR="$TMP/missing" "$MM" mark-failed --manifest "$M" --index 1 --reason "404 not found"
check "mark-failed exits 0" 0 'Marked failed: \[1\] Hero'
OUT="$(cat "$M")"
json_is "mark-failed stores status failed and the reason, and no summary" 'd["sources"][1]["status"] == "failed" and d["sources"][1]["reason"] == "404 not found" and d["sources"][1]["summary"] is None'
run_in "$PROJ" "$MM" status --manifest "$M"
check "status counts the failed source" 0 'Progress:   1/3 done \(1 pending, 1 failed\)'
run_in "$PROJ" "$MM" next-batch --manifest "$M"
json_is "next-batch does not return a failed source" 'len(d) == 1 and d[0]["label"] == "Spec"'
run_in "$PROJ" "$MM" mark-done --manifest "$M" --index 2 --summary "spec says X"
run_in "$PROJ" "$MM" status --manifest "$M"
check "status says BLOCKED when only failed sources remain" 0 'STATUS: BLOCKED — 1 failed items need retry'
run_in "$PROJ" "$MM" summaries --manifest "$M"
check "summaries lists the failed source with its reason" 0 '\[1\] Hero.*404 not found'
printf '%s' "$OUT" | grep -q '^## \[1\] Hero' && bad "summaries does not present a failed source as a summary" "Hero has a summary heading" || ok "summaries does not present a failed source as a summary"
run_in "$PROJ" "$MM" mark-done --manifest "$M" --index 1 --summary "hero is wide"
OUT="$(cat "$M")"
json_is "a retry with mark-done clears the failure" '"reason" not in d["sources"][1] and d["sources"][1]["status"] == "done"'
run_in "$PROJ" "$MM" status --manifest "$M"
check "status says COMPLETE when every source is done" 0 'STATUS: COMPLETE'
run_in "$PROJ" "$MM" summaries --manifest "$M"
check "summaries lists a done source with its summary" 0 '## \[0\] Page A \(url\)'
check "summaries includes the third summary" 0 'spec says X'
run_in "$PROJ" "$MM" mark-failed --manifest "$M" --index 0 --reason "gone"
run_in "$PROJ" TMPDIR="$TMP/missing" "$MM" reset --manifest "$M"
check "reset exits 0" 0 'Reset all items to pending'
OUT="$(cat "$M")"
json_is "reset clears every summary and failure reason" 'all(s["summary"] is None and s["status"] == "pending" and "reason" not in s for s in d["sources"])'
run_in "$PROJ" "$MM" status --manifest "$M"
check "after reset the run is IN PROGRESS again" 0 'STATUS: IN PROGRESS — 3 items'

# Agent output is read literally, including the final newline.
reply_dir="$TMP/reply run"
run_in "$PROJ" "$MM" create --task "Record agent replies" --output-dir "$reply_dir" \
  "file:specs/story.md,label=Spec" "url:https://example.com/a,label=Page A"
check "create a manifest for reply-file tests" 0 '^Manifest created:'
reply_manifest="$reply_dir/manifest.json"
summary_file="$reply_dir/reply-0.md"
reason_file="$reply_dir/reply-1.md"
cat > "$summary_file" <<'EOF'
`id` $(touch PWNED) "q" 'a'
end
EOF
printf '404 "not found"\nTry again later.\n' > "$reason_file"

run_in "$PROJ" "$MM" mark-done --manifest "$reply_manifest" --index 0 --summary-file "$summary_file"
check "mark-done accepts --summary-file" 0 'Marked done: \[0\] Spec'
if jq -e --rawfile reply "$summary_file" '.sources[0] | .status == "done" and .summary == $reply' "$reply_manifest" >/dev/null; then
  ok "mark-done stores the exact file contents"
else
  bad "mark-done stores the exact file contents" "status or summary differs"
fi
[[ ! -e "$PROJ/PWNED" ]] && ok "mark-done does not execute reply text" || bad "mark-done does not execute reply text" "PWNED exists"

run_in "$PROJ" "$MM" mark-failed --manifest "$reply_manifest" --index 1 --reason-file "$reason_file"
check "mark-failed accepts --reason-file" 0 'Marked failed: \[1\] Page A'
if jq -e --rawfile reply "$reason_file" '.sources[1] | .status == "failed" and .reason == $reply and .summary == null' "$reply_manifest" >/dev/null; then
  ok "mark-failed stores the exact file contents and sets status failed"
else
  bad "mark-failed stores the exact file contents and sets status failed" "status, reason, or summary differs"
fi

ln -s "$summary_file" "$reply_dir/symlink"
: > "$reply_dir/empty"
printf ' \t\r\n' > "$reply_dir/whitespace"
before="$(cksum < "$reply_manifest")"
for command in mark-done mark-failed; do
  case "$command" in
    mark-done) field=summary ;;
    mark-failed) field=reason ;;
  esac
  for invalid in both both-with-empty-value missing directory symlink empty whitespace no-text-value no-file-value; do
    case "$invalid" in
      both) args=("--$field" "inline" "--$field-file" "$summary_file"); message='not both' ;;
      both-with-empty-value) args=("--$field-file" "$summary_file" "--$field" ""); message='not both' ;;
      missing) args=("--$field-file" "$reply_dir/missing"); message='not found' ;;
      directory) args=("--$field-file" "$reply_dir"); message='not found' ;;
      symlink) args=("--$field-file" "$reply_dir/symlink"); message='symlink' ;;
      empty|whitespace) args=("--$field-file" "$reply_dir/$invalid"); message='empty' ;;
      no-text-value) args=("--$field"); message="--$field is required" ;;
      no-file-value) args=("--$field-file"); message="--$field is required" ;;
    esac
    run_in "$PROJ" "$MM" "$command" --manifest "$reply_manifest" --index 0 "${args[@]}"
    check "$command refuses $invalid input" 1 "" "$message"
    [[ "$(cksum < "$reply_manifest")" == "$before" ]] && ok "$command with $invalid input leaves the manifest byte-identical" || bad "$command with $invalid input leaves the manifest byte-identical" "manifest changed"
  done
done

run_in "$PROJ" "$SHIELD/manage-manifest.sh" status --manifest "$TMP/no-such-manifest.json"
check "status: missing manifest exits 1 with a message" 1 "" 'Manifest not found'
run_in "$PROJ" "$SHIELD/manage-manifest.sh" status
check "status: no --manifest exits 1 with a message" 1 "" '--manifest is required'
run_in "$PROJ" "$SHIELD/manage-manifest.sh" frobnicate
check "unknown command exits 1 with a message" 1 "" 'Unknown command: frobnicate'
run_in "$PROJ" "$SHIELD/manage-manifest.sh" create --task "x" --output-dir "$TMP/cs-bad" "ftp:somewhere"
check "create: unknown source type exits 1 with a message" 1 "" "Unknown source type 'ftp'"
run_in "$PROJ" "$SHIELD/manage-manifest.sh" create --task "x" --output-dir "$TMP/cs-bad2"
check "create: no sources exits 1 with a message" 1 "" 'At least one source is required'
run_in "$PROJ" "$MM" --help
check "--help exits 0" 0 'Usage: manage-manifest\.sh'
check "--help lists mark-failed" 0 'mark-failed'

# jq 1.6 (Debian 12, Ubuntu 22.04) rejects a keyword as an unquoted object key or as a --arg name ($label).
# This machine's jq may be newer, so look for them in the text.
jq_kw='label|if|then|reduce|foreach|def|import|include|as|and|or|not|try|catch|elif|else|end|__loc__'
kw_hits="$(grep -nE -- "--arg(json)? ($jq_kw) |[{,] *($jq_kw) *:" "$SHIELD/manage-manifest.sh" "$SEARCH/search-conversations.sh" || true)"
[[ -z "$kw_hits" ]] && ok "no jq keyword is an unquoted object key or a variable name in the scripts (jq 1.6)" || bad "a jq keyword is an unquoted object key or a variable name (syntax error in jq 1.6)" "$kw_hits"

echo "visualize.sh (shield)"
# The scenes shield/SKILL.md calls, with NO_COLOR so the output is plain text.
VIZ="$SHIELD/visualize.sh"
for flag in count batch done total iteration remaining; do
  run_in "$PROJ" "$VIZ" manifest "--$flag" x
  check "visualizer refuses non-integer --$flag" 1 "" "^ERROR: --$flag must be a non-negative integer, got 'x'$"
done
for value in '' 08 1000000000; do
  run_in "$PROJ" "$VIZ" manifest --count "$value"
  check "visualizer refuses count '$value'" 1 "" "^ERROR: --count must be a non-negative integer, got '$value'$"
done
run_in "$PROJ" "$VIZ" manifest --count 0
check "manifest scene accepts count zero" 0 '0 items'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" manifest --task "Analyze designs" --count 8
check "manifest scene exits 0" 0 'Sources: 8 items'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" dispatch --batch 1 --labels "Home,Search"
check "dispatch scene exits 0" 0 'BATCH 1: DISPATCHING 2 AGENTS'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" working --labels "Home,Search"
check "working scene exits 0" 0 'Agents working in isolation'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" return --batch 1 --labels "Home,Search"
check "return scene exits 0" 0 'BATCH 1: AGENTS RETURNING'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" ralph-iter --iteration 1 --remaining 4
check "ralph-iter scene exits 0" 0 'Iteration 1 complete'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" synthesize --done 8 --total 8
check "synthesize scene exits 0" 0 'Combining 8 distilled summaries'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" complete --task "Analyze designs"
check "complete scene exits 0" 0 'Task: Analyze designs'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" dispatch --batch 1 --labels ""
check "dispatch with empty --labels exits 0 (empty array under set -u, bash 3.2)" 0 'BATCH 1: DISPATCHING 0 AGENTS'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" working --labels ""
check "working with empty --labels exits 0" 0 'Agents working in isolation'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" --speed instant
check "only a global option, no scene, exits 1 with a message" 1 "" 'Unknown scene'
run_in "$PROJ" env NO_COLOR=1 "$VIZ" bogus-scene
check "unknown scene exits 1 with a message" 1 "" 'Unknown scene: bogus-scene'
run_in "$PROJ" "$VIZ" --help
check "--help exits 0" 0 'Usage: visualize\.sh'

echo "search-conversations.sh (search), against a fixture ~/.claude/projects under a temp HOME"
P1="$HOME_DIR/.claude/projects/-work-other"
P2="$HOME_DIR/.claude/projects/-work-my-app"
mkdir -p "$P1" "$P2"
S1=11111111-aaaa-4aaa-8aaa-aaaaaaaaaaaa
S2=22222222-bbbb-4bbb-8bbb-bbbbbbbbbbbb
S3=33333333-cccc-4ccc-8ccc-cccccccccccc
# S1: no index entry (an orphan), created 2025-02-17 23:59:59 UTC.
printf '%s\n' \
  '{"type":"user","timestamp":"2025-02-17T23:59:59.000Z","cwd":"/work/other","gitBranch":"main","message":{"role":"user","content":"How do I fix the catalog sync?"}}' \
  '{"type":"assistant","timestamp":"2025-02-18T00:00:05.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Re-run the catalog import."}]}}' \
  > "$P1/$S1.jsonl"
# S2: indexed, created 2025-02-18 10:00 UTC. Its text holds a word the index does not (zebracorn)
# (the dot test below needs -F: without it, zebr.corn matches).
printf '%s\n' \
  '{"type":"user","timestamp":"2025-02-18T10:00:00.000Z","cwd":"/work/my-app","gitBranch":"feature/x","message":{"role":"user","content":"deploy to staging, mention zebracorn and foo(bar"}}' \
  '{"type":"assistant","timestamp":"2025-02-18T10:00:09.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Deployed."}]}}' \
  > "$P2/$S2.jsonl"
# S3: indexed, created exactly 2025-02-19 00:00:00 (no zone suffix), a backslash in its prompt
# and in its branch name (hotfix\tmp).
printf '%s\n' \
  '{"type":"user","timestamp":"2025-02-19T00:00:00","cwd":"/work/my-app","gitBranch":"main","message":{"role":"user","content":"later session"}}' \
  > "$P2/$S3.jsonl"
cat > "$P2/sessions-index.json" <<EOF
{"version":1,"entries":[
 {"sessionId":"$S2","projectPath":"/work/my-app","firstPrompt":"deploy to staging","summary":"Deployment work","gitBranch":"feature/x","created":"2025-02-18T10:00:00.000Z","modified":"2025-02-18T10:00:09.000Z","messageCount":2},
 {"sessionId":"$S3","projectPath":"/work/my-app","firstPrompt":"path C:\\\\temp later","summary":"Late work","gitBranch":"hotfix\\\\tmp","created":"2025-02-19T00:00:00","modified":"2025-02-19T00:00:00","messageCount":1}
]}
EOF
SC="$SEARCH/search-conversations.sh"
ids_are() { # <label> <comma-separated 2-char id prefixes, sorted>: OUT is the --json list
  json_is "$1" "sorted(e['sessionId'][:2] for e in d) == '$2'.split(',')"
}

run_in "$PROJ" "$SC" list
check "list exits 0 and finds all 3 conversations" 0 'Found 3 conversations'
run_in "$PROJ" "$SC" list --json --limit 2
json_is "list --json --limit 2 is a JSON array of 2" 'len(d) == 2'
run_in "$PROJ" "$SC" list --json --limit 1
json_is "list --limit 1 still limits" 'len(d) == 1'
run_in "$PROJ" "$SC" search --topic deploy --json --limit 0
json_is "search --limit 0 returns an empty list" 'd == []'
for badlimit in 'abc' '-1' '' '1.5' '08' '09' '010' '00' '99999999999999999999' '0] | {pwned: env.HOME} | .['; do
  run_in "$PROJ" "$SC" list --json --limit "$badlimit"
  check "list --limit '$badlimit' exits 2 with a message" 2 "" '--limit must be a non-negative integer'
  printf '%s' "$OUT" | grep -qF "$HOME_DIR" && bad "list --limit '$badlimit' runs no jq code" "stdout holds \$HOME: $OUT" || ok "list --limit '$badlimit' runs no jq code"
  run_in "$PROJ" "$SC" search --topic deploy --json --limit "$badlimit"
  check "search --limit '$badlimit' exits 2 with a message" 2 "" '--limit must be a non-negative integer'
  printf '%s' "$OUT" | grep -qF "$HOME_DIR" && bad "search --limit '$badlimit' runs no jq code" "stdout holds \$HOME: $OUT" || ok "search --limit '$badlimit' runs no jq code"
done
run_in "$PROJ" "$SC" list --limit 10
check "list (text) --limit 10 works" 0 'Found 3 conversations \(showing 3\)'
run_in "$PROJ" "$SC" list --json --limit 10
json_is "list --json --limit 10 works" 'len(d) == 3'
run_in "$PROJ" "$SC" list --limit abc
check "list (text) --limit abc exits 2 with a message" 2 "" '--limit must be a non-negative integer'
run_in "$PROJ" "$SC" show 22222222 --json --max-messages '1, pwned: 1'
check "show --max-messages that is not a number exits 2 with a message" 2 "" '--max-messages must be a non-negative integer'
for badmax in 08 010; do
  run_in "$PROJ" "$SC" show 22222222 --max-messages "$badmax"
  check "show --max-messages $badmax exits 2 with a message" 2 "" '--max-messages must be a non-negative integer'
  run_in "$PROJ" "$SC" show 22222222 --json --max-messages "$badmax"
  check "show --json --max-messages $badmax exits 2 with a message" 2 "" '--max-messages must be a non-negative integer'
done
run_in "$PROJ" "$SC" show 22222222 --max-messages 10
check "show --max-messages 10 works in text mode" 0 'deploy to staging'
run_in "$PROJ" "$SC" show 22222222 --json --max-messages 10
json_is "show --max-messages 10 works in --json mode" 'isinstance(d, (dict, list))'
run_in "$PROJ" "$SC" list --project "my-app" --json
ids_are "list --project filters on the project path" "22,33"
run_in "$PROJ" "$SC" search --topic "catalog" --json
ids_are "search --topic finds the orphan session by its first prompt" "11"
run_in "$PROJ" "$SC" search --topic "DEPLOY" --json
ids_are "search --topic is case-insensitive" "22"
run_in "$PROJ" "$SC" search --branch "feature" --json
ids_are "search --branch matches a substring of the branch" "22"
run_in "$PROJ" "$SC" search --topic "no-such-topic-anywhere"
check "search with no match exits 0 and says so" 0 'No conversations found'
run_in "$PROJ" "$SC" search --topic "zebracorn"
check "search without --deep does not look inside the conversation" 0 'No conversations found'
run_in "$PROJ" "$SC" search --topic "zebracorn" --deep --json
ids_are "search --deep finds a word that is only in the conversation text" "22"
run_in "$PROJ" "$SC" search --topic "no-such-topic-anywhere" --deep
check "search --deep with no match exits 0 and says so" 0 'No conversations found'
run_in "$PROJ" "$SC" search --topic "zebr.corn" --deep
check "search --deep does not read a dot in the topic as a regex wildcard" 0 'No conversations found'
run_in "$PROJ" "$SC" search --topic 'C:\temp' --json
ids_are "search --topic with a backslash matches the literal text" "33"
run_in "$PROJ" "$SC" search --topic '\("deploy")' --json
check "search --topic with a jq string interpolation is plain text and matches nothing" 0 '^\[\]$'
run_in "$PROJ" "$SC" search --branch '\("feature")' --json
check "search --branch with a jq string interpolation is plain text and matches nothing" 0 '^\[\]$'
run_in "$PROJ" "$SC" search --branch 'hotfix\tmp' --json
ids_are "search --branch with a backslash matches the literal text" "33"
run_in "$PROJ" "$SC" search --after 2025-02-18 --before 2025-02-19 --json
ids_are "a one-day range includes that day and excludes the next midnight" "22"
run_in "$PROJ" "$SC" search --after 2025-02-18 --json
ids_are "search --after includes the start date" "22,33"
run_in "$PROJ" "$SC" search --after 2025-02-18T09:59:59Z --json
ids_are "search --after accepts a full ISO timestamp" "22,33"
# Stored times are UTC: S2 is 10:00:00.000Z, S1 is 23:59:59.000Z the day before, S3 is 00:00:00 on 02-19.
run_in "$PROJ" "$SC" search --after 2025-02-18T10:00:00Z --json
ids_are "search --after at exactly the stored second includes it (no fraction/Z sort bug)" "22,33"
run_in "$PROJ" "$SC" search --after 2025-02-18T10:00:00.000Z --json
ids_are "search --after with .000Z at exactly the stored time includes it" "22,33"
run_in "$PROJ" "$SC" search --after 2025-02-18T10:00:00.5Z --json
ids_are "search --after compares the fraction: 10:00:00.5Z is after a 10:00:00.000Z session" "33"
run_in "$PROJ" "$SC" search --before 2025-02-18T10:00:00Z --json
ids_are "search --before at exactly the stored second excludes it" "11"
run_in "$PROJ" "$SC" search --before 2025-02-18T10:00:00.001Z --json
ids_are "search --before just past the stored time includes it" "11,22"
for offdate in 2025-02-18T09:00:00+05:30 2025-02-18T09:00:00-0000 2025-02-18T10:00:00 2025-02-18T10:00:00.1234Z; do
  run_in "$PROJ" "$SC" search --after "$offdate" --json
  check "search --after '$offdate' (offset, no zone or long fraction) exits 2, not a wrong list" 2 "" 'Invalid date .*YYYY-MM-DD'
done
for baddate in garbage 2025-2-18 2025-13-01 2025-02-30x ""; do
  run_in "$PROJ" "$SC" search --after "$baddate" --topic deploy --json
  check "search --after '$baddate' exits 2 with a message, not an empty list" 2 "" 'Invalid date .*YYYY-MM-DD'
done
run_in "$PROJ" "$SC" search --before 2025-02-18T10 --json
check "search --before with a partial timestamp exits 2 with a message" 2 "" 'Invalid date .*YYYY-MM-DD'
run_in "$PROJ" "$SC" list --after garbage --json
check "list --after garbage exits 2 with a message" 2 "" 'Invalid date .*YYYY-MM-DD'
run_in "$PROJ" "$SC" list --after
check "list --after with no value exits 2 with a message" 2 "" 'Invalid date'
run_in "$PROJ" "$SC" search
check "search with no criterion exits 1 with a message" 1 "" 'At least one search criterion required'
run_in "$PROJ" "$SC" search --no-such-option
check "search: unknown option exits 2 with a message" 2 "" 'Unknown option: --no-such-option'
run_in "$PROJ" "$SC" list --no-such-option
check "list: unknown option exits 2 with a message" 2 "" 'Unknown option: --no-such-option'
run_in "$PROJ" "$SC" frobnicate
check "unknown command exits 2 with a message" 2 "" 'Unknown command: frobnicate'
run_in "$PROJ" "$SC" --no-color
check "--no-color alone prints the usage and exits 0" 0 'Usage: search-conversations\.sh'
run_in "$PROJ" "$SC" --help
check "--help exits 0" 0 'Usage: search-conversations\.sh'
# show: the way search/SKILL.md calls it, by session ID prefix. --json is what the summarizer receives.
run_in "$PROJ" "$SC" show 22222222 --json --max-messages 100
json_is "show --json is the object the summarizer reads: sessionId, metadata and 2 messages" \
  'd["sessionId"] == "'"$S2"'" and d["totalExtracted"] == 2 and [m["role"] for m in d["messages"]] == ["user", "assistant"] and d["messages"][1]["content"] == "Deployed." and d["metadata"]["gitBranch"] == "feature/x" and d["metadata"]["projectPath"] == "/work/my-app" and d["metadata"]["messageCount"] == 2'
run_in "$PROJ" "$SC" show 11111111 --json
json_is "show --json on an orphan session synthesizes its metadata" 'd["metadata"]["isOrphan"] is True and d["metadata"]["projectPath"] == "/work/other" and d["totalExtracted"] == 2'
run_in "$PROJ" "$SC" show 22222222 --max-messages 1
check "show (text) prints the header and the first message only" 0 'Conversation: 22222222-bbbb'
printf '%s' "$OUT" | grep -q 'ASSISTANT' && bad "show --max-messages 1 stops after one message" "the assistant message was printed" || ok "show --max-messages 1 stops after one message"
run_in "$PROJ" "$SC" show 99999999
check "show: no such session exits 1 with a message" 1 "" 'No conversation found matching session ID: 99999999'
run_in "$PROJ" "$SC" show
check "show: no session ID exits 1 with a message" 1 "" 'session ID required'
run_in "$PROJ" "$SC" show 22222222 --bogus
check "show: unknown option exits 1 with a message" 1 "" 'Unknown option: --bogus'
run_in "$PROJ" "$SC" stats --json
json_is "stats --json counts 3 conversations and 5 messages" 'd["totalConversations"] == 3 and d["totalMessages"] == 5'
# An empty HOME has no projects dir: every mode must still exit 0.
mkdir -p "$TMP/empty-home"
RC=0; OUT="$(cd "$PROJ" && env -i PATH="$PATH" HOME="$TMP/empty-home" "$SC" list 2>"$TMP/err")" || RC=$?; ERR="$(cat "$TMP/err")"
check "list with no ~/.claude/projects exits 0 and says so" 0 'No conversations found'
# A malformed sessions-index.json is skipped with one warning line; the rest still works.
BAD_HOME="$TMP/bad-home"
mkdir -p "$BAD_HOME/.claude/projects/-work-broken" "$BAD_HOME/.claude/projects/-work-fine"
printf '{"version":1,"entries":[{"sessionId":' > "$BAD_HOME/.claude/projects/-work-broken/sessions-index.json"
cp "$P1/$S1.jsonl" "$BAD_HOME/.claude/projects/-work-fine/$S1.jsonl"
RC=0; OUT="$(cd "$PROJ" && env -i PATH="$PATH" HOME="$BAD_HOME" "$SC" list --json 2>"$TMP/err")" || RC=$?; ERR="$(cat "$TMP/err")"
check "list with a malformed sessions-index.json still exits 0 and lists the good session" 0 'sessionId' 'warning: skipping unreadable .*-work-broken/sessions-index\.json'
[[ "$(printf '%s\n' "$ERR" | grep -c 'warning: skipping unreadable')" == 1 ]] && ok "the warning for a malformed index is one line" || bad "the warning for a malformed index is one line" "stderr: $ERR"

# A truncated index must not hide its sessions: jq prints the first entry, then fails on the
# trailing text. All or nothing, so the session comes back as an orphan and is listed once.
TRUNC_HOME="$TMP/trunc-home"
mkdir -p "$TRUNC_HOME/.claude/projects/-work-trunc"
printf '{"entries":[{"sessionId":"%s","projectPath":"/work/other","created":"2025-02-17T23:59:59.000Z"}]} garbage' "$S1" > "$TRUNC_HOME/.claude/projects/-work-trunc/sessions-index.json"
cp "$P1/$S1.jsonl" "$TRUNC_HOME/.claude/projects/-work-trunc/$S1.jsonl"
RC=0; OUT="$(cd "$PROJ" && env -i PATH="$PATH" HOME="$TRUNC_HOME" "$SC" list --json 2>"$TMP/err")" || RC=$?; ERR="$(cat "$TMP/err")"
check "list with a trailing-garbage index still lists the session (as an orphan)" 0 '11111111' 'warning: skipping unreadable'
json_is "the trailing-garbage index session is listed exactly once" 'len(d) == 1 and d[0]["sessionId"].startswith("11")'
[[ "$(printf '%s\n' "$ERR" | grep -c 'warning: skipping unreadable')" == 1 ]] && ok "the trailing-garbage index is warned about once" || bad "the trailing-garbage index is warned about once" "stderr: $ERR"

echo "every script named in a SKILL.md exists, is executable and answers --help"
# Pull each "${CLAUDE_SKILL_DIR}/scripts/<name>" out of a SKILL.md, resolve it against that
# skill's directory in the plugin copy, and run it with --help from the project dir.
for skill in shield search; do
  names="$(python3 - "$SKILLS/$skill/SKILL.md" <<'EOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
seen = []
for m in re.finditer(r'"\$\{CLAUDE_SKILL_DIR\}/scripts/([A-Za-z0-9_.-]+\.(?:sh|py))"', text):
    if m.group(1) not in seen:
        seen.append(m.group(1))
print("\n".join(seen))
EOF
)"
  n=0
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    n=$((n + 1))
    if [[ ! -x "$SKILLS/$skill/scripts/$name" ]]; then
      bad "$skill SKILL.md names scripts/$name" "missing or not executable"
      continue
    fi
    run_in "$PROJ" "$SKILLS/$skill/scripts/$name" --help
    check "$skill SKILL.md command runs: scripts/$name --help" 0
  done <<< "$names"
  [[ "$n" -ge 1 ]] && ok "$skill SKILL.md: found $n script command(s) to run" || bad "$skill SKILL.md: found no script commands to run" "the extractor matched nothing"
done

echo "shield and search never show the substituted path tokens in prose"
# Claude Code replaces "${CLAUDE_SKILL_DIR}" and "${CLAUDE_PLUGIN_ROOT}" everywhere in a SKILL.md,
# prose and inline code included, before the model reads it. In a fenced code block the token is a
# real command for this skill's own scripts, which is what we want. Outside one the model would read
# this skill's absolute path where the text says something else. So outside fenced blocks the token
# must not appear.
# One form is allowed: a reference read site, ${CLAUDE_SKILL_DIR}/references/<file>. There the
# absolute path is the point: the model must read this skill's own file, not one in the project (#70).
for skill in shield search; do
  hits="$(python3 - "$SKILLS/$skill/SKILL.md" <<'EOF'
import re, sys
fence = None  # (char, length) of the open fence, or None
for no, line in enumerate(open(sys.argv[1], encoding="utf-8"), 1):
    line = re.sub(r'^\s*(>\s*)*', '', line)  # a fence may sit inside a blockquote
    m = re.match(r'(`{3,}|~{3,})', line)
    if m:
        tok = m.group(1)
        if fence is None:
            fence = (tok[0], len(tok))
            continue
        if tok[0] == fence[0] and len(tok) >= fence[1] and not line.strip()[len(tok):]:
            fence = None
            continue
    if fence is None and re.search(r'\$\{CLAUDE_PLUGIN_ROOT\}|\$\{CLAUDE_SKILL_DIR\}(?!/references/)', line):
        print(f"line {no}: {line.strip()[:100]}")
if fence is not None:
    print("unclosed code fence")
EOF
)"
  [[ -z "$hits" ]] && ok "$skill SKILL.md: no path token outside code blocks" \
    || bad "$skill SKILL.md: path token outside a code block (it is substituted, so the model sees an absolute path)" "$hits"
done

echo "the skills reach their agents as plugin agent types, and nothing points at ~/.claude/agents"
grep -Fq 'subagent_type: "context:content-distiller"' "$SKILLS/shield/SKILL.md" && ok "shield starts subagent_type context:content-distiller" || bad "shield starts subagent_type context:content-distiller" "line not found in shield/SKILL.md"
grep -Fq 'subagent_type: "context:conversation-summarizer"' "$SKILLS/search/SKILL.md" && ok "search starts subagent_type context:conversation-summarizer" || bad "search starts subagent_type context:conversation-summarizer" "line not found in search/SKILL.md"
grep -Eq '^Task\(' "$SKILLS/search/SKILL.md" && bad "search starts its agent with Agent(...), not the old Task(...)" "a Task( line is still there" || ok "search starts its agent with Agent(...), not the old Task(...)"
grep -Fq 'manage-manifest.sh" mark-failed' "$SKILLS/shield/SKILL.md" && ok "shield Step 3 tells the model how to record a failed source (mark-failed)" || bad "shield Step 3 tells the model how to record a failed source (mark-failed)" "no mark-failed command in shield/SKILL.md"
# The docs and scripts are checked as a golden list of LINES, not parsed: tests/doc-commands.py
# keeps every line, wherever it sits (inside or outside a fence, in a quote, a list, HTML or an
# indented block), that has a keyword such as .sh, pip, npm, npx, curl, --install, http.server. The
# list is compared with tests/doc-commands.golden. Any difference fails: a person reads each changed
# row before the golden file is updated. A line that is not in the list cannot be missed by a parser.
GOLDEN="$HERE/doc-commands.golden"
EXTRACT="$HERE/doc-commands.py"
DC_REGEN="python3 -I plugins/context/tests/doc-commands.py --write"
dc_extract() {
  python3 -I "$EXTRACT" --root "$(dirname "$SKILLS")" "$@"
}
if dc_extract > "$TMP/doc-commands.now" 2> "$TMP/doc-commands.err"; then
  if diff -u "$GOLDEN" "$TMP/doc-commands.now" > "$TMP/doc-commands.diff"; then
    ok "the shell commands in shield/SKILL.md match doc-commands.golden"
  else
    bad "the shell commands in shield/SKILL.md match doc-commands.golden" "A line that looks like a shell command or an install changed. Review every changed row against the #366/#371 rules (no untrusted text typed into a command, no --install without asking, no unpinned package), then regenerate the golden file with: $DC_REGEN   $(head -12 "$TMP/doc-commands.diff" | tr '\n' '~')"
  fi
else
  bad "the shell commands in shield/SKILL.md match doc-commands.golden" "the extractor failed: $(cat "$TMP/doc-commands.err")"
fi
# Positive controls: a golden file and an extractor that read nothing would agree with each other.
[[ "$(grep -c . "$GOLDEN")" -ge 10 ]] && ok "doc-commands.golden holds at least 10 rows" || bad "doc-commands.golden holds at least 10 rows" "$(grep -c . "$GOLDEN") rows"
TAB="$(printf '\t')"
# The three copies of the extractor must stay byte-identical (checked only when all three exist).
dc_same=true
dc_copies=0
for dcp in demo-video context ui-design; do
  if [[ -f "$HERE/../../$dcp/tests/doc-commands.py" ]]; then
    dc_copies=$((dc_copies + 1))
    cmp -s "$EXTRACT" "$HERE/../../$dcp/tests/doc-commands.py" || dc_same=false
  fi
done
if [[ "$dc_copies" -lt 3 ]]; then
  echo "  (the three doc-commands.py copies are not compared: only $dc_copies of the three plugins are here)"
elif $dc_same; then
  ok "the three doc-commands.py copies (demo-video, context, ui-design) are byte-identical"
else
  bad "the three doc-commands.py copies (demo-video, context, ui-design) are byte-identical" "they differ: copy the changed file over the other two"
fi
# The extractor on a temporary tree: each of these forms must land in the output, as rows.
DCF="$TMP/dc-fix"
mkdir -p "$DCF/skills/x" "$DCF/skills/y"
printf '%s\n' '> ```bash' '> ./q.sh --install' '> ```' '    ./i.sh --install' 'Run `npm i serve` now.' '/ralph-loop go' '/ralph-loop go' '<pre>wget http://h/x</pre>' 'plain prose line' 'Please say Hello here' > "$DCF/skills/x/SKILL.md"
printf 'curl http://c  \r\npip  install requests\n' >> "$DCF/skills/x/SKILL.md"
printf 'pip3 install requests\n' > "$DCF/skills/y/install.sh"
dc_fix="$(python3 -I "$EXTRACT" --root "$DCF" --prefix plugins/fix --md 'skills/*/SKILL.md' --src 'skills/**/*.sh')"
dc_expect() { # dc_expect <what> <line> <rows> [<path>]
  local row n
  row="$(printf '%s\t%s' "${4:-plugins/fix/skills/x/SKILL.md}" "$2")"
  n="$(printf '%s\n' "$dc_fix" | grep -Fxc -- "$row" || true)"
  [[ "$n" == "$3" ]] && ok "the extractor keeps $1 ($3 row)" || bad "the extractor keeps $1 ($3 row)" "found $n rows of: $row in: $dc_fix"
}
dc_expect "a line inside a blockquoted fence" '> ./q.sh --install' 1
dc_expect "an indented-code line" '    ./i.sh --install' 1
dc_expect "an npm i serve line" 'Run `npm i serve` now.' 1
dc_expect "a duplicated /ralph-loop line twice" '/ralph-loop go' 2
dc_expect "a <pre> line" '<pre>wget http://h/x</pre>' 1
dc_expect "a CRLF line, CR and trailing spaces removed" 'curl http://c' 1
dc_expect "a pip  install line with two spaces, spaces kept" 'pip  install requests' 1
dc_expect "a line from a *.sh source" 'pip3 install requests' 1 plugins/fix/skills/y/install.sh
[[ "$(printf '%s\n' "$dc_fix" | grep -c .)" == 9 ]] && ok "the extractor lists nothing else (9 rows: prose without a keyword is left out)" || bad "the extractor lists nothing else (9 rows)" "$dc_fix"
case "$dc_fix" in *$'\r'*) bad "no CR in the extractor output" "found a CR" ;; *) ok "no CR in the extractor output" ;; esac
# say counts only in the files named by --say.
dc_say="$(python3 -I "$EXTRACT" --root "$DCF" --prefix plugins/fix --md 'skills/*/SKILL.md' --say 'skills/x/SKILL.md')"
printf '%s\n' "$dc_say" | grep -Fxq -- "$(printf '%s\t%s' plugins/fix/skills/x/SKILL.md 'Please say Hello here')" && ok "the word say is listed in a --say file" || bad "the word say is listed in a --say file" "$dc_say"
printf '%s\n' "$dc_fix" | grep -Fq 'say Hello' && bad "the word say is not listed outside --say files" "$dc_fix" || ok "the word say is not listed outside --say files"
# Fixed-string checks on the golden file, in case an update misses one.
grep -F 'mark-done' "$GOLDEN" | grep -Fq -- '--summary-file' && ok "the golden file has a mark-done row with --summary-file" || bad "the golden file has a mark-done row with --summary-file" "none"
grep -F 'mark-failed' "$GOLDEN" | grep -Fq -- '--reason-file' && ok "the golden file has a Step 3 mark-failed row with --reason-file" || bad "the golden file has a Step 3 mark-failed row with --reason-file" "none"
grep -Fq -- '--summary "' "$GOLDEN" && bad "no golden line has --summary \"" "found" || ok "no golden line has --summary \""
grep -F -- '--reason "' "$GOLDEN" | grep -Fv -- '--reason "404 not found"' | grep -q . && bad "no golden line has --reason \"" "found" || ok "no golden line has --reason \""
# The ralph-loop prompt is one row that starts with /ralph-loop (the other rows with that word are
# prose that names the command in backticks), and it ends with the promise and the iteration cap.
[[ "$(grep -c "${TAB}/ralph-loop " "$GOLDEN")" == 1 ]] && ok "the golden file has exactly one ralph-loop prompt row" || bad "the golden file has exactly one ralph-loop prompt row" "$(grep -c "${TAB}/ralph-loop " "$GOLDEN")"
grep -F "${TAB}/ralph-loop " "$GOLDEN" | grep -Fq -- '--completion-promise DONE --max-iterations MAX' && ok "the ralph-loop prompt ends with --completion-promise DONE --max-iterations MAX" || bad "the ralph-loop prompt ends with --completion-promise DONE --max-iterations MAX" "missing"
grep -Fq 'FAILED:' "$AGENTS/content-distiller.md" && grep -Fq 'FAILED:' "$SKILLS/shield/SKILL.md" && ok "the distiller and shield Step 3 agree on the FAILED: prefix" || bad "the distiller and shield Step 3 agree on the FAILED: prefix" "FAILED: missing from agents/content-distiller.md or shield/SKILL.md"
grep -Fq 'subagent_type: "general-purpose"' "$SKILLS/shield/SKILL.md" && bad "shield no longer starts a general-purpose agent for the distiller" "found subagent_type general-purpose" || ok "shield no longer starts a general-purpose agent for the distiller"
# (The README may say where the old loose copies lived, so it is not checked here.)
for f in "$SKILLS/shield/SKILL.md" "$SKILLS/search/SKILL.md" "$AGENTS/content-distiller.md" "$AGENTS/conversation-summarizer.md"; do
  if grep -Fq '~/.claude/agents' "$f"; then
    bad "$(basename "$(dirname "$f")")/$(basename "$f") does not mention ~/.claude/agents" "$(grep -Fn '~/.claude/agents' "$f" | head -2)"
  else
    ok "$(basename "$(dirname "$f")")/$(basename "$f") does not mention ~/.claude/agents"
  fi
done
for a in content-distiller conversation-summarizer; do
  [[ -f "$AGENTS/$a.md" ]] && ok "agents/$a.md is in the plugin" || bad "agents/$a.md is in the plugin" "missing"
  grep -Eq "^name: $a\$" "$AGENTS/$a.md" 2>/dev/null && ok "agents/$a.md keeps the bare name: $a" || bad "agents/$a.md keeps the bare name: $a" "no 'name: $a' line"
done
# Neither skill may carry an agents/ directory of its own: agents live at the plugin root.
for skill in shield search; do
  [[ ! -e "$SKILLS/$skill/agents" ]] && ok "$skill has no agents/ directory (agents live at the plugin root)" || bad "$skill has no agents/ directory" "skills/$skill/agents exists"
done

echo "the README lists every manage-manifest.sh command"
# The README's Scripts table is the only place a user sees the full command list, so a command the
# script gained or the README forgot shows up here.
run_in "$PROJ" "$SHIELD/manage-manifest.sh" --help
help_cmds="$(printf '%s\n' "$OUT" | sed -n '/^Commands:/,/^Options:/p' | grep -Eo '^  [a-z][a-z-]+' | tr -d ' ')"
readme_row="$(grep -F 'manage-manifest.sh' "$PLUGIN/README.md" | head -1)"
[[ -n "$help_cmds" && -n "$readme_row" ]] || bad "found the command list and the README row" "help: '$help_cmds' row: '$readme_row'"
for c in $help_cmds; do
  printf '%s' "$readme_row" | grep -Fq "$c" && ok "README row names manage-manifest.sh $c" || bad "README row names manage-manifest.sh $c" "row: $readme_row"
done

echo "search/SKILL.md date example names the right day"
# "last Tuesday" must be given as --after <that Tuesday> --before <the next day>.
res="$(python3 - "$SKILLS/search/SKILL.md" <<'EOF'
import datetime, re, sys
text = open(sys.argv[1], encoding="utf-8").read()
rows = re.findall(r'last (\w+day)\?.*?--after (\d{4}-\d\d-\d\d) --before (\d{4}-\d\d-\d\d)', text)
if not rows:
    print("no weekday row found")
for name, a, b in rows:
    da = datetime.date.fromisoformat(a)
    db = datetime.date.fromisoformat(b)
    if da.strftime("%A") != name.capitalize():
        print(f"'last {name}' is given as --after {a}, which is a {da.strftime('%A')}")
    if db - da != datetime.timedelta(days=1):
        print(f"--before {b} is not the day after --after {a}")
EOF
)"
[[ -z "$res" ]] && ok "the 'last <weekday>' example uses that weekday and a one-day range" || bad "the 'last <weekday>' example uses that weekday and a one-day range" "$res"

echo
echo "passed: $PASS  failed: $FAIL"
[[ "$FAIL" -eq 0 ]]
