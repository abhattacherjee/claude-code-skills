#!/usr/bin/env bash
# Test hook pins with bash scripts/test-check-hook-pins.sh (CHECKER overrides the script). Exit 0 on success, 1 on failure.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECKER="${CHECKER:-$REPO_ROOT/scripts/check-hook-pins.py}"
CHECKER="$(cd "$(dirname "$CHECKER")" && pwd)/$(basename "$CHECKER")"
[[ -f "$CHECKER" ]] || { printf 'Missing checker %s\n' "$CHECKER" >&2; exit 1; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 PYTHONDONTWRITEBYTECODE=1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
hook=.claude/hooks/a.py
extra=.claude/hooks/extra.py
outside=scripts/local.sh
pins=scripts/hook-pins.json
template=templates/hooks/a.py
cache="$TMP/cache"

ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; tail -n 8 "$TMP/output"; }
assert_ok() {
  local label="$1"
  shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

commit() {
  git add -A
  git -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -qm "$1"
}

fixture() {
  cd "$(mktemp -d "$TMP/repo.XXXXXX")"
  git init -q -b develop
  mkdir -p .claude/hooks scripts
  printf 'vendored hook\n' > "$hook"
  printf 'local script\n' > "$outside"
  python3 - "$hook" "$outside" "$pins" "$template" <<'PY'
import hashlib, json, sys
from pathlib import Path

hook, local, manifest, template = sys.argv[1:]
files = [
    {"path": hook, "source": "repo-hardener", "version": "1.2.0", "template": template},
    {"path": local, "source": "local"},
]
for pin in files:
    pin["sha256"] = hashlib.sha256(Path(pin["path"]).read_bytes()).hexdigest()
doc = {"version": 1, "watch": [".claude/hooks/", ".claude/settings.json"], "files": files}
Path(manifest).write_text(json.dumps(doc, indent=2) + "\n")
PY
  commit base
  base="$(git rev-parse HEAD)"
}

hash12() {
  python3 -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()[:12])' "$1"
}

run() {
  RC=0
  python3 "$CHECKER" "$@" > "$TMP/output" 2>&1 || RC=$?
}

expect() {
  local code="$1" label="$2" line
  shift 2
  [[ $RC -eq $code ]] || { bad "$label (exit $RC, expected $code)"; return; }
  for line in "$@"; do
    grep -Fxq -e "$line" "$TMP/output" || { bad "$label (missing line $line)"; return; }
  done
  ok "$label"
}

only() {
  printf '%s\n' "$3" > "$TMP/expected"
  if [[ $RC -eq $1 ]] && cmp -s "$TMP/expected" "$TMP/output"; then
    ok "$2"
  else
    bad "$2 (exit $RC, expected $1 and one exact line)"
  fi
}

fixture
run
only 0 'clean working tree' 'hook-pins: 2 files match'
(cd scripts && python3 "$CHECKER") > "$TMP/output" 2>&1 && RC=0 || RC=$?
only 0 'discover root from a subdirectory' 'hook-pins: 2 files match'
fixture_root="$PWD"
cd "$TMP"
run --root "$fixture_root"
only 0 'explicit root from an unrelated directory' 'hook-pins: 2 files match'
cd "$fixture_root"
old_hash="$(hash12 "$hook")"
printf x >> "$hook"
new_hash="$(hash12 "$hook")"
mismatch="FAIL $hook: sha256 $new_hash != pin $old_hash"
run
only 1 'one byte changed' "$mismatch"
run --rev HEAD
only 0 'uncommitted edits do not change HEAD' 'hook-pins: 2 files match'
commit edited
run --rev HEAD
only 1 'committed edit is checked in HEAD' "$mismatch"
rm "$hook"
run
only 1 'missing pinned hook' "FAIL $hook: missing"

fixture
printf 'extra\n' > "$extra"
run
only 0 'untracked watched file' 'hook-pins: 2 files match'
git add -- "$extra"
run
only 1 'newly tracked watched file' "FAIL $extra: unpinned"
rm "$outside"
run
expect 1 'all independent problems reported' "FAIL $outside: missing" "FAIL $extra: unpinned"

fixture
mv "$hook" "$TMP/identical"
ln -s "$TMP/identical" "$hook"
run
only 1 'working-tree symlink to identical bytes' "FAIL $hook: not a regular file"
commit symlink
run --rev HEAD
only 1 'committed symlink mode' "FAIL $hook: not a regular file"
rm "$hook"
mkdir "$hook"
touch "$hook/child"
commit directory
run --rev HEAD
expect 1 'committed directory replacing a pin' "FAIL $hook: not a regular file" "FAIL $hook/child: unpinned"

fixture
mv .claude/hooks "$TMP/copied-hooks"
ln -s "$TMP/copied-hooks" .claude/hooks
run
only 1 'symlinked parent of a working-tree pin' "FAIL $hook: not a regular file"

fixture
old_hash="$(hash12 "$hook")"
printf 'PR\n' >> "$hook"
mismatch="FAIL $hook: sha256 $(hash12 "$hook") != pin $old_hash"
run --update --upstream "$TMP/absent"
expect 0 'prepare PR pins in the fixture' "not verified: $hook (repo-hardener 1.2.0 not cached)"
commit PR
pr="$(git rev-parse HEAD)"
run --pins-rev "$base" --rev "$pr"
only 1 'base pins catch PR changing hook and pin together' "$mismatch"
run --pins "$pins" --rev "$pr"
only 0 'PR pins match the same revision' 'hook-pins: 2 files match'
run --pins-rev "$base" --rev "$pr" --changed-from "$base"
expect 1 'revision change report with base pins' "$mismatch" "changed: $hook" "changed: $pins"
run --changed-from "$base"
expect 0 'working-tree change report with PR pins' "changed: $hook" "changed: $pins" 'hook-pins: 2 files match'
run --changed-from "$pr" --rev "$pr"
only 0 'identical snapshots report no changes' 'hook-pins: 2 files match'
printf 'invalid' > "$pins"
rm "$hook"
run --pins-rev "$pr" --rev "$pr" --changed-from "$pr"
only 0 'revision-only check ignores broken working-tree files and pins' 'hook-pins: 2 files match'

fixture
printf extra > "$extra"
commit added
added="$(git rev-parse HEAD)"
git rm -q --cached -- "$extra"
run --changed-from "$added"
expect 0 'tracked removal reported even if an untracked copy remains' "changed: $extra"
run --rev "$added" --changed-from "$base"
expect 1 'added unpinned path in revision report' "changed: $extra" "FAIL $extra: unpinned"
run --rev "$base" --changed-from "$added"
expect 0 'removed watched path in revision report' "changed: $extra"
printf 'edit\n' >> "$outside"
run --changed-from "$base"
expect 1 'changed pin outside watch list' "changed: $outside"

fixture
mkdir "$TMP/bad-pins"
python3 - "$pins" "$TMP/bad-pins" <<'PY'
import copy, json, sys
from pathlib import Path

base = json.loads(Path(sys.argv[1]).read_bytes())
out = Path(sys.argv[2])
cases = [
    ("parent", "path", "a/../b"), ("absolute", "path", "/hook"), ("dot", "path", "./hook"),
    ("empty-component", "path", "a//b"), ("empty-path", "path", ""), ("backslash", "path", "a\\b"),
    ("nul", "path", "a\0"), ("del", "path", "a\x7f"), ("newline", "path", "a\nb"),
    ("short-hash", "sha256", "0"*63), ("uppercase-hash", "sha256", "A"*64),
    ("hash-newline", "sha256", "a"*64 + "\n"), ("unknown-pin-key", "extra", True),
    ("template-parent", "template", "templates/../secret"), ("template-prefix", "template", "else/x"),
    ("invalid-release", "version", "1.2.3\n"),
]
for name, field, value in cases:
    doc = copy.deepcopy(base)
    doc["files"][0][field] = value
    (out/name).write_text(json.dumps(doc))
for name, changes in [
    ("unknown-source", {"files": [dict(base["files"][1], source="unknown")]}),
    ("local-template", {"files": [dict(base["files"][1], template="templates/x")]}),
    ("duplicate-path", {"files": base["files"] * 2}), ("empty-files", {"files": []}),
    ("unknown-key", {"extra": 1}), ("version-2", {"version": 2}),
    ("boolean-version", {"version": True}), ("float-version", {"version": 1.0}),
    ("empty-watch", {"watch": []}), ("watch-parent", {"watch": ["a/../b/"]}),
    ("watch-slashes", {"watch": ["a//"]}), ("watch-type", {"watch": [7]}),
]:
    (out/name).write_text(json.dumps(dict(base, **changes)))
(out/"duplicate-key").write_text('{"version": 2,' + json.dumps(base)[1:])
(out/"non-JSON").write_text("{")
(out/"non-object").write_text("[]")
PY
for invalid in "$TMP"/bad-pins/*; do
  run --pins "$invalid"
  expect 2 "invalid manifest (${invalid##*/})"
done
run --pins "$pins" --pins-rev HEAD
expect 2 'mutually exclusive pins sources'
for flag in --rev --pins-rev; do
  run --update "$flag" HEAD
  expect 2 "update refuses $flag"
done

fixture
mkdir -p "$cache/1.2.0/templates/hooks"
cp "$hook" "$cache/1.2.0/$template"
run --upstream "$cache"
only 0 'matching upstream template' 'hook-pins: 2 files match'
printf x >> "$cache/1.2.0/$template"
run --upstream "$cache"
only 1 'mismatching upstream template' "FAIL $hook: differs from repo-hardener 1.2.0 template"
mv "$cache/1.2.0" "$cache/uncached"
run --upstream "$cache"
expect 0 'missing upstream version' "not verified: $hook (repo-hardener 1.2.0 not cached)"

fixture
for flag in --rev --pins-rev --changed-from; do
  run "$flag=--output=$TMP/unwanted"
  expect 2 "option-like $flag"
  if [[ -e "$TMP/unwanted" || -e "$TMP/unwanted^{commit}" ]]; then bad 'revision produced an output file'; fi
done
run --rev definitely-no-such-ref
expect 2 'unknown revision'
mkdir 'nested^{commit}'
cp -R .claude scripts 'nested^{commit}/'
commit nested
run --rev HEAD:nested
expect 2 'a tree named with the peel suffix cannot stand in for a commit'

fixture
# Only a.py is watched exactly. Wildcards must not pull in the other tracked files.
printf 'extra' > "$extra"
mkdir .claude/settings.json
touch .claude/settings.json/child unwatched
commit extra
python3 - "$pins" "$TMP/literals.json" "$hook" <<'PY'
import json, sys
from pathlib import Path
doc = json.loads(Path(sys.argv[1]).read_bytes())
doc["watch"] = ["*", ":(glob)**", ".claude/settings.json", sys.argv[3]]
doc["files"] = [doc["files"][1]]
Path(sys.argv[2]).write_text(json.dumps(doc))
PY
REAL_GIT="$(command -v git)"
export REAL_GIT
mkdir "$TMP/bin"
cat > "$TMP/bin/git" <<'SH'
#!/usr/bin/env bash
[[ "$1" == -C && "${GIT_LITERAL_PATHSPECS:-}" == 1 ]] || { echo 'unsafe git invocation' >&2; exit 99; }
for arg in "$@"; do
  case "$arg" in
    HEAD) echo 'unresolved revision passed to git' >&2; exit 99 ;;
    *'^{commit}') [[ $3 == rev-parse && $4 == --verify && $5 == --end-of-options ]] || exit 99 ;;
  esac
done
if [[ $3 == cat-file && $4 == blob ]]; then
  [[ $5 =~ ^[0-9a-f]{40}$ ]] || exit 99
  [[ -z "${FAIL_BLOB:-}" ]] || exit 99
fi
exec "$REAL_GIT" "$@"
SH
chmod +x "$TMP/bin/git"
PATH="$TMP/bin:$PATH" run --pins "$TMP/literals.json"
only 1 'literal pathspecs and exact watch in the index' "FAIL $hook: unpinned"
PATH="$TMP/bin:$PATH" run --rev HEAD --changed-from HEAD --pins "$TMP/literals.json"
only 1 'literal pathspecs and exact watch in the object store' "FAIL $hook: unpinned"
PATH="$TMP/bin:$PATH" run --rev HEAD --pins-rev HEAD
only 1 'literal paths and explicit Git directory for manifest reads' "FAIL $extra: unpinned"
PATH="$TMP/bin:$PATH" FAIL_BLOB=1 run --rev HEAD
expect 2 'Git blob read failure is operational'

fixture
weird=$'.claude/hooks/a\nhook-pins: 7 files match'
touch "$weird"
commit newline
escaped='FAIL .claude/hooks/a\x0ahook-pins: 7 files match: unpinned'
run
only 1 'newline cannot forge a success line' "$escaped"
run --rev HEAD
only 1 'newline escaped in revision diagnostics' "$escaped"
weird=$'.claude/hooks/\\\t\177\r::warning::##[warning]file'
touch "$weird"
git add -- "$weird"
run --changed-from HEAD
escaped='.claude/hooks/\x5c\x09\x7f\x0d::warning::#\x23[warning]file'
expect 1 'escaped control characters, backslash and legacy Actions command' "FAIL $escaped: unpinned" "changed: $escaped"

fixture
cp "$pins" "$TMP/original"
ln "$pins" "$TMP/old-inode"
printf x >> "$hook"
printf y >> "$outside"
run --update --upstream "$TMP/absent"
expect 0 'update without a cache' "not verified: $hook (repo-hardener 1.2.0 not cached)"
assert_ok 'update replaces the manifest without modifying its old inode' cmp -s "$TMP/original" "$TMP/old-inode"
run
only 0 'working tree matches refreshed hashes' 'hook-pins: 2 files match'
verify_update() {
  python3 - "$TMP/original" "$pins" "$1" <<'PY'
import hashlib, json, sys
from pathlib import Path
original, pins, version = sys.argv[1:]
expected = json.loads(Path(original).read_bytes())
expected["files"][0]["version"] = version
for pin in expected["files"]:
    pin["sha256"] = hashlib.sha256(Path(pin["path"]).read_bytes()).hexdigest()
sys.exit(0 if Path(pins).read_bytes() == (json.dumps(expected, indent=2) + "\n").encode() else 1)
PY
}
assert_ok 'absent cache preserves version and only hashes change' verify_update 1.2.0
mkdir -p "$cache/1.2.0/templates/hooks" "$cache/1.10.0/templates/hooks"
printf old > "$cache/1.2.0/$template"
cp "$hook" "$cache/1.10.0/$template"
run --update --upstream "$cache"
expect 0 'update finds the matching release'
assert_ok 'exact manifest after update' verify_update 1.10.0
cp "$hook" "$cache/1.2.0/$template"
run --update --upstream "$cache"
expect 0 'both cached releases match'
assert_ok '1.10.0 sorts above 1.2.0' verify_update 1.10.0
cp "$pins" "$TMP/before-failure"
printf y >> "$hook"
printf z >> "$outside"
run --update --upstream "$cache"
only 1 'no release matches' "FAIL $hook: matches no cached repo-hardener release; set \"source\": \"local\" by hand"
assert_ok 'failed update leaves pins intact' cmp -s "$pins" "$TMP/before-failure"

fixture
python3 - "$pins" <<'PY'
import json, sys
from pathlib import Path
path = Path("self.json")
doc = json.loads(Path(sys.argv[1]).read_bytes())
doc["files"].append(dict(doc["files"][1], path=str(path)))
path.write_text(json.dumps(doc))
PY
cp self.json "$TMP/self-before"
run --pins self.json --update --upstream "$TMP/absent"
expect 2 'self-referential update cannot certify its output'
assert_ok 'self-referential manifest left intact' cmp -s self.json "$TMP/self-before"

fixture
RC=0
python3 - "$CHECKER" > "$TMP/output" 2>&1 <<'PY' || RC=$?
import os, subprocess, sys
reader, writer = os.pipe()
os.close(reader)
sys.exit(subprocess.run([sys.executable, sys.argv[1]], stdout=writer).returncode)
PY
expect 2 'failure flushing the success line is operational'
if [[ $(id -u) -eq 0 ]]; then
  printf '  SKIP  unreadable pins (running as root)\n'
else
  chmod 000 "$pins"
  run
  chmod 644 "$pins"
  expect 2 'unreadable pins'
fi

cd "$REPO_ROOT"
# Only a permission denial reading a real .claude pin qualifies for the sandbox skip.
probe=0
python3 - "$pins" <<'PY' || probe=$?
import json, sys
from pathlib import Path
try:
    for pin in json.loads(Path(sys.argv[1]).read_bytes())["files"]:
        if pin["path"].startswith(".claude/"):
            Path(pin["path"]).read_bytes()
except PermissionError as exc:
    sys.exit(77 if exc.filename.startswith(".claude/") else 1)
PY
if [[ $probe -eq 77 ]]; then
  printf '  SKIP  sandbox cannot read real .claude pins\n'
else
  run
  expect 0 'real repository from its root'
fi

printf '\nPASS: %s  FAIL: %s\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]] || exit 1
