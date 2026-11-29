#!/usr/bin/env bash
set -euo pipefail

# test-ci-skill-detect.sh — tests for the changed-skill and changed-plugin steps
# of the validate-skills and validate-plugins jobs (#167).
#
# The steps are `run:` blocks inside a workflow file. This test pulls each step
# out of the YAML text, with its `env:` mapping, and runs it in a fixture git
# repo. `${{ steps.changed.outputs.X }}` is resolved from the GITHUB_OUTPUT file
# the detect step wrote, the way Actions does it, so a validate step that loses
# its `env:` binding sees an empty variable here too. It checks both workflows:
#   .github/workflows/validate-skill.yml   this repo; plugin skills only
#   plugins/skill-kit/.../workflow-monorepo.yml
#                                          the template skill-kit:publish installs
#                                          into other monorepos; plugin skills AND
#                                          top-level <name>/ skills

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export PYTHONDONTWRITEBYTECODE=1

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [[ -n "${2:-}" ]] && printf '        %s\n' "$(printf '%s' "$2" | tail -n 12)"; return 0; }
check() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "expected [$2] got [$3]"; fi; }

# render_step <workflow> <step name> <GITHUB_OUTPUT file or ""> <out script>
# Writes a bash script: `export` lines for the step's env: mapping, then its
# `run: |` body, with ${{ steps.changed.outputs.X }} replaced by the value in the
# output file (empty when absent, as in Actions). Exits 2 with a message when the
# step, or its `run: |` block, is not found.
render_step() {
  python3 - "$@" <<'PY'
import re, sys, shlex
wf, name, ghout, out = sys.argv[1:5]
lines = open(wf).read().split("\n")
def die(msg):
    sys.stderr.write("render_step: %s: %s\n" % (wf, msg)); sys.exit(2)
starts = [n for n, l in enumerate(lines) if l.strip() == "- name: " + name]
if len(starts) != 1:
    die("expected one step named %r, found %d" % (name, len(starts)))
i = starts[0]
ind = len(lines[i]) - len(lines[i].lstrip())
end = len(lines)
for n in range(i + 1, len(lines)):
    l = lines[n]
    if l.strip() and len(l) - len(l.lstrip()) <= ind:
        end = n; break
block = lines[i:end]
outputs = {}
if ghout:
    g = open(ghout).read().split("\n"); k = 0
    while k < len(g):
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_-]*)<<(.+)$", g[k])
        if m:
            key, delim, vals = m.group(1), m.group(2), []
            k += 1
            while k < len(g) and g[k] != delim:
                vals.append(g[k]); k += 1
            outputs[key] = "\n".join(vals)
        elif "=" in g[k]:
            key, v = g[k].split("=", 1); outputs[key] = v
        k += 1
def resolve(text):
    def sub(m):
        return outputs.get(m.group(1), "")
    text = re.sub(r"\$\{\{\s*steps\.changed\.outputs\.([A-Za-z0-9_-]+)\s*\}\}", sub, text)
    if "${{" in text:
        die("unresolved expression in step %r: %s" % (name, text))
    return text
env = []
run_at = None
for n, l in enumerate(block):
    s = l.strip()
    if s == "env:":
        base = len(l) - len(l.lstrip())
        for e in block[n + 1:]:
            if e.strip() and len(e) - len(e.lstrip()) <= base:
                break
            if e.strip():
                k, v = e.strip().split(":", 1)
                env.append((k.strip(), v.strip()))
    if s.startswith("run:"):
        if s != "run: |":
            die("step %r has %r; only a literal `run: |` block is supported" % (name, s))
        run_at = n
if run_at is None:
    die("step %r has no `run: |` block" % name)
base = len(block[run_at]) - len(block[run_at].lstrip()) + 2
body = []
for l in block[run_at + 1:]:
    if l.strip() and len(l) - len(l.lstrip()) < base:
        break
    body.append(l[base:])
with open(out, "w") as f:
    for k, v in env:
        f.write("export %s=%s\n" % (k, shlex.quote(resolve(v))))
    f.write(resolve("\n".join(body)) + "\n")
PY
}

# step_env <workflow> <step name> <var>: the raw YAML value of that env entry.
step_env() {
  python3 - "$@" <<'PY'
import sys
wf, name, var = sys.argv[1:4]
lines = open(wf).read().split("\n")
i = next((n for n, l in enumerate(lines) if l.strip() == "- name: " + name), None)
if i is None:
    sys.exit(0)
ind = len(lines[i]) - len(lines[i].lstrip())
for l in lines[i + 1:]:
    if l.strip() and len(l) - len(l.lstrip()) <= ind:
        break
    if l.strip().startswith(var + ":"):
        print(l.strip().split(":", 1)[1].strip()); break
PY
}

# new_repo <dir>: a git repo whose origin/main has
#   old/            top-level skill, changed in HEAD
#   oldgone/        top-level skill, removed in HEAD
#   docs/           a top-level directory that is not a skill, changed in HEAD
#   plugins/pg/     plugin with skills gone (removed), kept (changed twice), and
#                   nomd (gains a file but has no SKILL.md); its README and a file
#                   directly under skills/ change too, and neither is a skill dir
#   plugins/oldplug/  a plugin removed in HEAD
new_repo() {
  local r="$1"
  mkdir -p "$r"
  (
    cd "$r"
    git init -q . && git config user.email t@t && git config user.name t && git config commit.gpgsign false
    mkdir -p old oldgone docs plugins/pg/skills/gone plugins/pg/skills/kept plugins/pg/skills/nomd plugins/oldplug scripts
    echo x > old/SKILL.md; echo x > oldgone/SKILL.md; echo x > docs/notes.md
    echo x > plugins/pg/skills/gone/SKILL.md; echo x > plugins/pg/skills/kept/SKILL.md
    echo x > plugins/pg/README.md; echo x > plugins/pg/skills/README.md; echo x > plugins/oldplug/README.md
    printf '#!/usr/bin/env bash\necho "validated $1"\n' > scripts/validate-skill.sh
    printf '#!/usr/bin/env bash\necho "validated plugin $1"\n' > scripts/validate-plugin.sh
    chmod +x scripts/*.sh
    git add -A && git commit -q -m base
    git update-ref refs/remotes/origin/main HEAD
    git checkout -q -b change
    echo y >> old/SKILL.md
    git rm -q -r oldgone
    echo y >> docs/notes.md
    echo y >> plugins/pg/README.md
    echo y >> plugins/pg/skills/README.md
    echo y >> plugins/pg/skills/kept/SKILL.md
    mkdir -p plugins/pg/skills/kept/scripts && echo y > plugins/pg/skills/kept/scripts/run.sh
    git rm -q -r plugins/pg/skills/gone
    echo y > plugins/pg/skills/nomd/notes.txt
    git rm -q -r plugins/oldplug
    git add -A && git commit -q -m change
  )
}

# run_in <repo> <script> <GITHUB_OUTPUT file>: sets OUT and RC. bash -e, as Actions runs `run:`.
run_in() { OUT="$(cd "$1" && GITHUB_OUTPUT="$3" bash -e "$2" 2>&1)" && RC=0 || RC=$?; }

PLUGIN_SKILLS="$(printf '%s\n' plugins/pg/skills/gone plugins/pg/skills/kept plugins/pg/skills/nomd)"

for WF in "$REPO_ROOT/.github/workflows/validate-skill.yml" "$REPO_ROOT/plugins/skill-kit/skills/publish/references/workflow-monorepo.yml"; do
  LABEL="${WF#"$REPO_ROOT"/}"
  echo "$LABEL"
  case "$LABEL" in
    .github/*) TOP=false; EXPECT="$PLUGIN_SKILLS" ;;
    *)         TOP=true;  EXPECT="$(printf '%s\n%s\n%s\n' old oldgone "$PLUGIN_SKILLS")" ;;
  esac
  W="$TMP/$(printf '%s' "$LABEL" | tr '/.' '__')"; mkdir -p "$W"
  new_repo "$W/repo"

  # --- env bindings, read from the YAML (a validate step without one sees nothing) ---
  check "the validate-skills step binds DIRS to the detect step's output" \
    '${{ steps.changed.outputs.dirs }}' "$(step_env "$WF" "Validate changed skills" DIRS)"
  check "the validate-plugins step binds PLUGINS to the detect step's output" \
    '${{ steps.changed.outputs.plugins }}' "$(step_env "$WF" "Validate changed plugins" PLUGINS)"

  # --- skills: detect ---
  render_step "$WF" "Detect changed skill directories" "" "$W/detect.sh"
  : > "$W/gh_out"
  run_in "$W/repo" "$W/detect.sh" "$W/gh_out"
  check "detect step exits 0" 0 "$RC"
  DIRS="$(sed -n '/^dirs<<EOF$/,/^EOF$/p' "$W/gh_out" | sed '1d;$d')"
  if $TOP; then
    check "detect lists the plugin skill dirs and the top-level skill dirs (old, removed oldgone), each once" "$EXPECT" "$DIRS"
  else
    check "detect lists the three changed plugin skill dirs once each, and no top-level dir" "$EXPECT" "$DIRS"
  fi
  [[ "$DIRS" != *docs* ]] && ok "a top-level dir with no SKILL.md (docs/) is not a skill dir" || bad "a top-level dir with no SKILL.md (docs/) is not a skill dir" "$DIRS"
  [[ "$DIRS" != *README* ]] && ok "plugins/pg/README.md and plugins/pg/skills/README.md are not skill dirs" || bad "plugins/pg/README.md and plugins/pg/skills/README.md are not skill dirs" "$DIRS"

  # --- skills: validate, with DIRS coming from the env binding ---
  render_step "$WF" "Validate changed skills" "$W/gh_out" "$W/validate.sh"
  run_in "$W/repo" "$W/validate.sh" /dev/null
  check "validate step fails when a changed skill dir has no SKILL.md" 1 "$RC"
  [[ "$OUT" == *"plugins/pg/skills/nomd"*"no SKILL.md"* ]] && ok "the error names the dir" || bad "the error names the dir" "$OUT"
  [[ "$OUT" == *"validated plugins/pg/skills/kept"* ]] && ok "an existing plugin skill is validated" || bad "an existing plugin skill is validated" "$OUT"
  [[ "$OUT" == *"Skipping plugins/pg/skills/gone: removed"* ]] && ok "a removed plugin skill dir is skipped with a note" || bad "a removed plugin skill dir is skipped with a note" "$OUT"
  if $TOP; then
    [[ "$OUT" == *"validated old"* ]] && ok "a top-level skill is validated" || bad "a top-level skill is validated" "$OUT"
    [[ "$OUT" == *"Skipping oldgone: removed"* ]] && ok "a removed top-level skill is skipped with a note" || bad "a removed top-level skill is skipped with a note" "$OUT"
  fi

  # Removed plus valid only: passes.
  printf 'dirs<<EOF\nplugins/pg/skills/gone\nplugins/pg/skills/kept\nEOF\n' > "$W/gh_out_ok"
  render_step "$WF" "Validate changed skills" "$W/gh_out_ok" "$W/validate_ok.sh"
  run_in "$W/repo" "$W/validate_ok.sh" /dev/null
  check "removed plus valid skills: validate step passes" 0 "$RC"

  # --- skills: only a top-level skill changed ---
  new_repo "$W/repo2"
  (cd "$W/repo2" && git reset -q --hard origin/main && echo z >> old/SKILL.md && git commit -q -am top)
  : > "$W/gh_out2"
  run_in "$W/repo2" "$W/detect.sh" "$W/gh_out2"
  if $TOP; then
    check "the template: a change to a top-level skill is a skill change" "$(printf 'dirs<<EOF\nold\nEOF')" "$(cat "$W/gh_out2")"
  else
    check "this repo: a change to a top-level dir is not a skill change" "dirs=" "$(cat "$W/gh_out2")"
  fi

  # --- skills: no origin/main → the step fails, it does not report "no changes" ---
  new_repo "$W/repo3"
  git -C "$W/repo3" update-ref -d refs/remotes/origin/main
  : > "$W/gh_out3"
  run_in "$W/repo3" "$W/detect.sh" "$W/gh_out3"
  [[ $RC -ne 0 ]] && ok "detect skills fails when git diff fails (no origin/main)" || bad "detect skills fails when git diff fails (no origin/main)" "rc=$RC $OUT"
  [[ "$OUT" == *"git diff origin/main...HEAD failed"* ]] && ok "…and says the diff failed" || bad "…and says the diff failed" "$OUT"
  [[ "$OUT" != *"No skill directories changed"* ]] && ok "…and does not say no skill changed" || bad "…and does not say no skill changed" "$OUT"
  check "…and writes no output" "" "$(cat "$W/gh_out3")"

  # --- plugins: detect and validate ---
  render_step "$WF" "Detect changed plugin directories" "" "$W/pdetect.sh"
  : > "$W/pgh_out"
  run_in "$W/repo" "$W/pdetect.sh" "$W/pgh_out"
  check "detect plugins exits 0" 0 "$RC"
  check "detect plugins lists oldplug and pg once each" "$(printf 'oldplug\npg')" \
    "$(sed -n '/^plugins<<EOF$/,/^EOF$/p' "$W/pgh_out" | sed '1d;$d')"
  render_step "$WF" "Validate changed plugins" "$W/pgh_out" "$W/pvalidate.sh"
  run_in "$W/repo" "$W/pvalidate.sh" /dev/null
  check "validate plugins passes" 0 "$RC"
  [[ "$OUT" == *"validated plugin plugins/pg"* ]] && ok "an existing plugin is validated" || bad "an existing plugin is validated" "$OUT"
  [[ "$OUT" == *"Skipping plugins/oldplug: removed in this PR"* ]] && ok "a removed plugin dir is skipped with a note" || bad "a removed plugin dir is skipped with a note" "$OUT"
  : > "$W/pgh_out3"
  run_in "$W/repo3" "$W/pdetect.sh" "$W/pgh_out3"
  [[ $RC -ne 0 && "$OUT" == *"git diff origin/main...HEAD failed"* ]] && ok "detect plugins fails when git diff fails (no origin/main)" || bad "detect plugins fails when git diff fails (no origin/main)" "rc=$RC $OUT"
done

# render_step must say what is missing, not print a traceback.
echo "render_step on a missing step"
render_step "$REPO_ROOT/.github/workflows/validate-skill.yml" "No such step" "" "$TMP/none.sh" 2>"$TMP/none.err" && RC=0 || RC=$?
check "a missing step exits 2" 2 "$RC"
grep -q "expected one step named 'No such step', found 0" "$TMP/none.err" && ok "…with a message" || bad "…with a message" "$(cat "$TMP/none.err")"
grep -q Traceback "$TMP/none.err" && bad "…and no traceback" "$(cat "$TMP/none.err")" || ok "…and no traceback"

# --- publish workflow template hardening ---
checkout_refs() {
  sed -nE 's/^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]+actions\/checkout@([^[:space:]]+).*/\2/p' "$1" | sort -u
}

CHECKOUT_SHA=$(checkout_refs "$REPO_ROOT/.github/workflows/validate-skill.yml")
if [[ ! "$CHECKOUT_SHA" =~ ^[[:xdigit:]]{40}$ ]]; then
  bad ".github/workflows/validate-skill.yml uses one full-SHA checkout pin" "found [$CHECKOUT_SHA]"
fi

# template_scan <file>: parses the workflow as YAML (python3 yaml.safe_load, else
# ruby's Psych) and checks it. Prints "steps=<n with uses>", "checkout=<shas>" and one
# "problem: ..." line per defect. Exit 0 = parsed (see the problem lines), 3 = no YAML
# parser available, which the caller treats as a failure, never a skip.
# CI_YAML_FORCE_RUBY=1 skips python's yaml (used to test the ruby path).
template_scan() {
  python3 -I - "$1" <<'PY'
import json, os, re, subprocess, sys
path = sys.argv[1]
doc = None
if not os.environ.get("CI_YAML_FORCE_RUBY"):
    try:
        import yaml
        doc = yaml.safe_load(open(path))
    except ImportError:
        pass
if doc is None:
    try:
        r = subprocess.run(
            ["ruby", "-ryaml", "-rjson", "-e",
             "puts JSON.generate(YAML.safe_load(File.read(ARGV[0]), permitted_classes: [], aliases: false))", path],
            capture_output=True, text=True)
    except OSError:
        r = None
    if r is None or r.returncode != 0:
        why = "python3 yaml and ruby are both unavailable" if r is None else r.stderr.strip()
        print("noparser: " + why); sys.exit(3)
    doc = json.loads(r.stdout)
problems = []
def prob(m): problems.append(m)
if not isinstance(doc, dict):
    prob("the file is not a YAML mapping"); doc = {}
# YAML 1.1 loaders turn the key `on` into True; nothing below reads it.
if doc.get("permissions") != {"contents": "read"}:
    prob("top-level permissions must equal {contents: read}, got %r" % (doc.get("permissions"),))
jobs = doc.get("jobs")
if not isinstance(jobs, dict) or not jobs:
    prob("no jobs found"); jobs = {}
n = 0
shas = set()
pins = []
def check_pin(where, u):
    # local ./ refs are commit-bound; docker:// needs a sha256 digest; remote needs a 40-hex SHA
    if isinstance(u, str) and u.startswith("./"):
        return
    if isinstance(u, str) and u.startswith("docker://"):
        if not re.fullmatch(r"docker://[^@]+@sha256:[0-9a-f]{64}", u):
            prob("%s: uses %r is not pinned by @sha256:<64 hex>" % (where, u))
        return
    if isinstance(u, str) and re.fullmatch(r"[^@]+@[0-9a-f]{40}", u):
        pins.append(u)
    else:
        prob("%s: uses %r is not a full-SHA pin" % (where, u))
for jn, job in jobs.items():
    if not isinstance(job, dict):
        prob("job %s is not a mapping" % jn); continue
    if "permissions" in job:
        prob("job %s sets permissions" % jn)
    if "uses" in job:  # reusable workflow call
        n += 1
        check_pin("job %s" % jn, job["uses"])
    for i, st in enumerate(job.get("steps") or []):
        if not isinstance(st, dict) or "uses" not in st:
            continue
        n += 1
        u = st["uses"]
        check_pin("job %s step %d" % (jn, i), u)
        if isinstance(u, str) and "@" in u and u.split("@", 1)[0].lower() == "actions/checkout":
            shas.add(u.split("@", 1)[1])
            w = st.get("with")
            if not (isinstance(w, dict) and w.get("persist-credentials") is False):
                prob("job %s step %d: checkout lacks with.persist-credentials: false" % (jn, i))
if n < 1:
    prob("no step uses an action, so the pin checks covered nothing")
print("steps=%d" % n)
print("checkout=%s" % ",".join(sorted(shas)))
for u in pins:
    print("pin: " + u)
for m in problems:
    print("problem: " + m)
PY
}

# pin_comments <file>: per-pin check. Line 1 = number of remote pins in the YAML parse;
# line 2 = problems: each pin whose exact owner/repo@<sha> text is not on a raw line
# ending in "# vX.Y.Z", plus a count mismatch between such raw lines and the pins.
# (Comments are not in the YAML parse, so the raw lines are read separately.)
pin_comments() {
  local pins line pin n=0 miss="" good=0 found
  local vre='[[:space:]]#[[:space:]]v[0-9]+(\.[0-9]+)*$'
  pins=$(template_scan "$1" | sed -n 's/^pin: //p')
  while IFS= read -r pin; do
    [[ -n "$pin" ]] || continue
    n=$((n + 1)); found=0
    while IFS= read -r line || [[ -n "$line" ]]; do
      if [[ "$line" == *"$pin"* && "$line" =~ $vre ]]; then found=1; break; fi
    done < "$1"
    [[ "$found" -eq 1 ]] || miss+="${miss:+; }$pin"
  done <<<"$pins"
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ @[0-9a-f]{40}$vre ]] && good=$((good + 1))
  done < "$1"
  [[ "$good" -eq "$n" ]] || miss+="${miss:+; }$good commented raw lines for $n pins"
  printf '%s\n%s\n' "$n" "$miss"
}

# Self-test of the checks on synthetic workflows: each mutation must be flagged.
GUARD_TMP="$TMP/guard"; mkdir -p "$GUARD_TMP"
PIN_SHA=3d3c42e5aac5ba805825da76410c181273ba90b1
guard_wf() { # <name> <top perms block> <job-level line or ""> <steps block>
  {
    printf 'name: t\non:\n  pull_request:\n'
    printf '%s\n' "$2"
    printf 'jobs:\n  a:\n    runs-on: ubuntu-24.04\n'
    [[ -n "$3" ]] && printf '%s\n' "$3"
    printf '    steps:\n%s\n' "$4"
  } > "$GUARD_TMP/$1.yml"
  echo "$GUARD_TMP/$1.yml"
}
GOOD_PERMS=$'permissions:\n  contents: read'
GOOD_STEP=$'      - uses: actions/checkout@'"$PIN_SHA"$' # v7.0.1\n        with:\n          persist-credentials: false'
scan_problems() { template_scan "$1" | sed -n 's/^problem: //p'; }
scan_expect() { # <label> <file> <substring of a problem>
  if scan_problems "$2" | grep -qF -- "$3"; then ok "scan catches: $1"; else bad "scan catches: $1" "$(template_scan "$2")"; fi
}
GF=$(guard_wf good "$GOOD_PERMS" "" "$GOOD_STEP")
check "scan: a good workflow has no problems" "" "$(scan_problems "$GF")"
check "scan: a good workflow counts one uses step" "steps=1" "$(template_scan "$GF" | sed -n 1p)"
HAVE_RUBY=0; ruby -ryaml -e 1 >/dev/null 2>&1 && HAVE_RUBY=1
if [[ "$HAVE_RUBY" -eq 1 ]]; then
  check "scan: the ruby parser agrees on the good workflow" "steps=1|" "$(CI_YAML_FORCE_RUBY=1 template_scan "$GF" | sed -n 1p)|$(CI_YAML_FORCE_RUBY=1 template_scan "$GF" | sed -n 's/^problem: //p')"
else
  echo "SKIP: scan: the ruby parser agrees on the good workflow (ruby with yaml not available)"
fi
GF=$(guard_wf m1 "$GOOD_PERMS" "" $'      - "uses": actions/checkout@v4\n        with:\n          persist-credentials: false')
scan_expect 'a quoted "uses" key with @v4' "$GF" "full-SHA pin"
if [[ "$HAVE_RUBY" -eq 1 ]]; then
  CI_YAML_FORCE_RUBY=1 template_scan "$GF" | grep -q "full-SHA pin" && ok "scan catches it under ruby too" || bad "scan catches it under ruby too"
else
  echo "SKIP: scan catches it under ruby too (ruby with yaml not available)"
fi
GF=$(guard_wf m2 "$GOOD_PERMS" '    "permissions": {contents: write}' "$GOOD_STEP")
scan_expect 'a JSON-style job-level "permissions"' "$GF" "sets permissions"
GF=$(guard_wf m3 "$GOOD_PERMS" "" $'      - uses: actions/checkout@'"$PIN_SHA"$' # v7.0.1\n        env:\n          X: |\n            persist-credentials: false')
scan_expect "persist-credentials inside a multiline env value" "$GF" "persist-credentials"
GF=$(guard_wf m4 "$GOOD_PERMS" "" $'      - uses: actions/checkout@v4\n        with:\n          persist-credentials: false')
scan_expect "an unpinned @v4" "$GF" "full-SHA pin"
GF=$(guard_wf m5 $'permissions:\n  contents: read\n  id-token: write' "" "$GOOD_STEP")
scan_expect "id-token: write at the top level" "$GF" "top-level permissions"
GF=$(guard_wf m6 "$GOOD_PERMS" "" "      - run: echo hi")
scan_expect "a template with no steps using actions" "$GF" "no step uses an action"
GF=$(guard_wf m7 "$GOOD_PERMS" "" $'      - uses: actions/checkout@'"$PIN_SHA"$' # v7.0.1\n        with:\n          persist-credentials: "false"')
scan_expect "persist-credentials as the string false" "$GF" "persist-credentials"
GF=$(guard_wf m9 "$GOOD_PERMS" '    uses: owner/repo/.github/workflows/ci.yml@main' "$GOOD_STEP")
scan_expect "a job-level reusable workflow not pinned to a SHA" "$GF" "full-SHA pin"
GF=$(guard_wf m10 "$GOOD_PERMS" '    uses: owner/repo/.github/workflows/ci.yml@'"$PIN_SHA" "$GOOD_STEP")
check "scan: a pinned job-level uses counts toward the steps total" "steps=2" "$(template_scan "$GF" | sed -n 1p)"
check "scan: a fully pinned job-level fixture has no problems" "" "$(scan_problems "$GF")"
GF=$(guard_wf m12 "$GOOD_PERMS" '    uses: ./.github/workflows/ci.yml' "$GOOD_STEP")
check "scan: a local ./ job call needs no SHA" "" "$(scan_problems "$GF")"
GF=$(guard_wf m13 "$GOOD_PERMS" "" $'      - uses: ./.github/actions/x\n      - uses: actions/checkout@'"$PIN_SHA"$' # v7.0.1\n        with:\n          persist-credentials: false')
check "scan: a local ./ step action needs no SHA" "" "$(scan_problems "$GF")"
GF=$(guard_wf m14 "$GOOD_PERMS" '    uses: docker://alpine:3' "$GOOD_STEP")
scan_expect "a docker:// ref without a sha256 digest" "$GF" "sha256"
GF=$(guard_wf m11 "$GOOD_PERMS" "" $'      - uses: Actions/checkout@'"$PIN_SHA"$' # v7.0.1')
scan_expect "a mixed-case Actions/checkout without persist-credentials" "$GF" "persist-credentials"
GF=$(guard_wf m8 "$GOOD_PERMS" "" $'      - uses: actions/checkout@'"$PIN_SHA"$'\n        with:\n          persist-credentials: false')
check "pin comment: a pin without a version comment is flagged" "1|actions/checkout@$PIN_SHA; 0 commented raw lines for 1 pins" "$(pin_comments "$GF" | sed -n 1p)|$(pin_comments "$GF" | sed -n 2p)"
GF=$(guard_wf good2 "$GOOD_PERMS" "" "$GOOD_STEP")
check "pin comment: a commented pin is accepted" "1|" "$(pin_comments "$GF" | sed -n 1p)|$(pin_comments "$GF" | sed -n 2p)"
GF=$(guard_wf m15 "$GOOD_PERMS" "" $'      - uses: actions/checkout@'"$PIN_SHA"$' # v7.0.1\n        with:\n          persist-credentials: false\n      - uses: "actions/setup-node@ab\\x33c42e5aac5ba805825da76410c181273ba90b1"')
check "pin comment: an escaped SHA with its comment deleted is flagged" "2|actions/setup-node@ab3c42e5aac5ba805825da76410c181273ba90b1; 1 commented raw lines for 2 pins" "$(pin_comments "$GF" | sed -n 1p)|$(pin_comments "$GF" | sed -n 2p)"
# No parser at all: python3 on PATH, ruby not, and python's yaml skipped. Must exit 3.
mkdir -p "$GUARD_TMP/bin"; ln -sf "$(command -v python3)" "$GUARD_TMP/bin/python3"
CI_YAML_FORCE_RUBY=1 PATH="$GUARD_TMP/bin" template_scan "$GF" >"$GUARD_TMP/np.out" 2>&1 && NP_RC=0 || NP_RC=$?
check "scan: with no YAML parser it exits 3 and says so" "3|noparser: python3 yaml and ruby are both unavailable" "$NP_RC|$(cat "$GUARD_TMP/np.out")"

TEMPLATE_DIR="${TEMPLATE_DIR:-$REPO_ROOT/plugins/skill-kit/skills/publish/references}"
for LABEL in workflow-individual.yml workflow-monorepo.yml; do
  WF="$TEMPLATE_DIR/$LABEL"
  SCAN=$(template_scan "$WF") && SRC=0 || SRC=$?
  if [[ "$SRC" -ne 0 ]]; then
    bad "$LABEL could not be parsed as YAML" "$SCAN"
    continue
  fi
  STEPS=$(sed -n 's/^steps=//p' <<<"$SCAN")
  PROBS=$(sed -n 's/^problem: //p' <<<"$SCAN" | paste -sd';' -)
  if [[ "$STEPS" -ge 1 ]]; then ok "$LABEL has $STEPS step(s) using actions"; else bad "$LABEL has no step using an action"; fi
  if [[ -z "$PROBS" ]]; then
    ok "$LABEL: contents: read only, no job permissions, every action SHA-pinned, checkout keeps no credentials"
  else
    bad "$LABEL fails the workflow hardening checks" "$PROBS"
  fi
  PIN_N=$(pin_comments "$WF" | sed -n 1p); PIN_MISS=$(pin_comments "$WF" | sed -n 2p)
  if [[ "$PIN_N" -ge 1 && -z "$PIN_MISS" ]]; then
    ok "$LABEL: every pin has a # vX.Y.Z comment"
  else
    bad "$LABEL: every pin needs a # vX.Y.Z comment" "pins=$PIN_N missing: $PIN_MISS"
  fi
  check "$LABEL checkout pin matches .github/workflows/validate-skill.yml" \
    "$CHECKOUT_SHA" "$(sed -n 's/^checkout=//p' <<<"$SCAN")"
done

echo ""
echo "Results: $PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
