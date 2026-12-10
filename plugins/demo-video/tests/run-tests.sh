#!/usr/bin/env bash
set -euo pipefail

# run-tests.sh — smoke tests for the scripts and the wiring of the demo-video plugin.
#
# Every script runs the way its SKILL.md calls it: by absolute path, from a temp
# project directory (never the skill directory), in a clean environment (`env -i`,
# so nothing leaks in from the caller's shell). HOME points at a temp dir. The plugin
# is copied to a path with a space first, so a script that finds its files relative
# to its own location, or does not quote a path, fails here.
#
# Nothing here touches the network, the screen, npm, Homebrew or a TTS service. The
# scripts run with stub `brew`, `pip`, `pip3`, `npm`, `npx`, `curl`, `gh` and `open` first on
# PATH. A stub only logs its call, and the run fails at the end if any call was
# logged, so a script that starts an install or a request cannot pass.
#
# Needs bash 3.2+ and python3 (standard library). ffmpeg, opencv and a screen are NOT
# needed: a test that would need one prints a SKIP line, or is run with the module
# blocked, so it gives the same answer on a runner that has none.
#
# Usage: bash plugins/demo-video/tests/run-tests.sh

HERE="$(cd "$(dirname "$0")" && pwd)"
PLUGIN="$(cd "$HERE/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1

TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/plugin copy" "$TMP/home" "$TMP/proj" "$TMP/work" "$TMP/stubs" "$TMP/nocv" "$TMP/tmp"
# Copy everything but tests/, so a scan of the copy does not read this file.
for item in .claude-plugin skills agents README.md CHANGELOG.md LICENSE; do
  cp -R "$PLUGIN/$item" "$TMP/plugin copy/$item"
done
ROOT="$TMP/plugin copy"
SKILLS="$ROOT/skills"
AGENTS="$ROOT/agents"
REC="$SKILLS/record/scripts"
PRO="$SKILLS/produce/scripts"
echo "plugin under test: $ROOT"

PROJ="$TMP/proj"
HOME_DIR="$TMP/home"
STUB_LOG="$TMP/stub-calls"
: > "$STUB_LOG"

# Stubs that log a call and do nothing. If a script reaches one, the final check fails.
for name in brew pip pip3 npm npx curl gh open; do
  printf '#!/bin/sh\necho "%s $*" >> "$STUB_LOG"\nexit 0\n' "$name" > "$TMP/stubs/$name"
  chmod +x "$TMP/stubs/$name"
done
# A module that cannot be imported, to make "opencv is not installed" true on any machine.
for mod in cv2 numpy Quartz; do
  printf 'raise ImportError("blocked by run-tests.sh")\n' > "$TMP/nocv/$mod.py"
done
# A fake opencv (and an empty numpy), first on PYTHONPATH, so the scripts that read video run
# without opencv or a real video. A "video" is a text file: line 1 is "FAKEVIDEO <frames>
# <width> <height> <fps>". Any other file does not open. Frames are tiny byte strings.
mkdir -p "$TMP/fakecv"
: > "$TMP/fakecv/numpy.py"
cat > "$TMP/fakecv/cv2.py" <<'PYEND'
CAP_PROP_POS_FRAMES, CAP_PROP_FRAME_WIDTH, CAP_PROP_FRAME_HEIGHT, CAP_PROP_FPS, CAP_PROP_FRAME_COUNT = 1, 3, 4, 5, 7
INTER_LANCZOS4 = 4
IMWRITE_JPEG_QUALITY = 1


class _Frame:
    def __init__(self, w, h):
        self.shape = (h, w, 3)
        self.size = w * h * 3

    def __getitem__(self, key):
        return self

    def tobytes(self):
        return b"f"


class VideoCapture:
    def __init__(self, path):
        self.pos = 0
        self.ok = False
        try:
            head = open(path).readline().split()
        except (OSError, UnicodeDecodeError):
            return
        if head[:1] == ["FAKEVIDEO"]:
            self.n, self.w, self.h, self.fps = int(head[1]), int(head[2]), int(head[3]), float(head[4])
            self.ok = True

    def isOpened(self):
        return self.ok

    def get(self, prop):
        if not self.ok:
            return 0
        return {CAP_PROP_FPS: self.fps, CAP_PROP_FRAME_COUNT: self.n,
                CAP_PROP_FRAME_WIDTH: self.w, CAP_PROP_FRAME_HEIGHT: self.h}.get(prop, 0)

    def set(self, prop, value):
        if prop == CAP_PROP_POS_FRAMES:
            self.pos = int(value)

    def read(self):
        if self.ok and 0 <= self.pos < self.n:
            self.pos += 1
            return True, _Frame(self.w, self.h)
        return False, None

    def release(self):
        pass


def resize(frame, size, interpolation=None):
    return _Frame(size[0], size[1])


def imwrite(path, frame, params=None):
    with open(path, "wb") as f:
        f.write(b"jpg")
    return True
PYEND

PASS=0
FAIL=0
SKIPPED=0
ok()   { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [[ -n "${2:-}" ]] && printf '        %s\n' "$2"; return 0; }
skip() { SKIPPED=$((SKIPPED + 1)); printf '  SKIP  %s\n' "$1"; }

# A clean environment with the stubs first on PATH.
cenv() {
  env -i PATH="$TMP/stubs:$PATH" HOME="$HOME_DIR" TMPDIR="$TMP/tmp" STUB_LOG="$STUB_LOG" PYTHONDONTWRITEBYTECODE=1 \
    GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file "$@"
}

# run_in <dir> <cmd...>: run in a clean env from <dir>; sets OUT (stdout), ERR (stderr), RC.
run_in() {
  local dir="$1"
  shift
  RC=0
  OUT="$(cd "$dir" && cenv "$@" 2>"$TMP/err")" || RC=$?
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

# file_json_is <label> <file> <python-expr over d>: the file must be valid JSON and the expression true.
file_json_is() {
  local label="$1" file="$2" expr="$3" res
  if res="$(python3 -c 'import json,sys
d = json.load(open(sys.argv[1]))
print("yes" if eval(sys.argv[2]) else "no")' "$file" "$expr" 2>&1)" && [[ "$res" == "yes" ]]; then
    ok "$label"
  else
    bad "$label" "JSON check failed ($expr): $res"
  fi
}

# has <label> <file> <fixed-string>: the file contains the text.
has()   { grep -Fq -- "$3" "$2" && ok "$1" || bad "$1" "no '$3' in $2"; }
# lacks <label> <file> <fixed-string>: the file does not contain the text.
lacks() { grep -Fq -- "$3" "$2" && bad "$1" "found '$3' in $2" || ok "$1"; }
# usage_on_stderr <label>: the last run printed its usage to stderr and nothing to stdout.
usage_on_stderr() {
  if ! printf '%s' "$ERR" | grep -Eq '(Usage|USAGE):'; then
    bad "$1" "no Usage: in stderr: $(printf '%s' "$ERR" | head -2)"
  elif [[ -n "$OUT" ]]; then
    bad "$1" "stdout is not empty: $(printf '%s' "$OUT" | head -2)"
  else
    ok "$1"
  fi
}
# no_traceback <label>: the last run's stderr has no Python traceback.
no_traceback() { case "$ERR" in *Traceback*) bad "$1" "$(printf '%s' "$ERR" | tail -3)" ;; *) ok "$1" ;; esac; }

# The scripts start with `#!/usr/bin/env bash`. EXPECT_BASH_MAJOR (set by CI) pins the version.
echo "bash under test: $BASH_VERSION"
run_in "$PROJ" /usr/bin/env bash -c 'echo "${BASH_VERSINFO[0]}"'
[[ "$OUT" == "${BASH_VERSINFO[0]}" ]] && ok "scripts run under bash $OUT, the same major version as the tests" || bad "scripts run under the same bash as the tests" "env bash is $OUT, test shell is ${BASH_VERSINFO[0]}"
if [[ -n "${EXPECT_BASH_MAJOR:-}" ]]; then
  [[ "$OUT" == "$EXPECT_BASH_MAJOR" ]] && ok "bash major version is the expected $EXPECT_BASH_MAJOR" || bad "bash major version is the expected $EXPECT_BASH_MAJOR" "got $OUT"
fi

# ---------------------------------------------------------------------------
echo "plugin layout"
EXPECTED_AGENTS="demo-storyteller demo-director zoom-qa-verifier voiceover-timing-fixer demo-post-production-editor product-video-storyteller product-video-narrator product-video-music-curator product-video-audio-mixer"
n_agents="$(find "$AGENTS" -maxdepth 1 -name '*.md' | wc -l | tr -d ' ')"
[[ "$n_agents" == 9 ]] && ok "agents/ has 9 agent files" || bad "agents/ has 9 agent files" "found $n_agents"
for a in $EXPECTED_AGENTS; do
  if [[ -f "$AGENTS/$a.md" ]] && grep -Eq "^name: $a\$" "$AGENTS/$a.md"; then
    ok "agents/$a.md exists and keeps the bare name: $a"
  else
    bad "agents/$a.md exists and keeps the bare name: $a" "missing file or no 'name: $a' line"
  fi
done
plugin_version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$ROOT/.claude-plugin/plugin.json")"
for skill in record produce; do
  [[ -f "$SKILLS/$skill/SKILL.md" ]] && ok "skills/$skill/SKILL.md exists" || bad "skills/$skill/SKILL.md exists" "missing"
  grep -Eq "^name: $skill\$" "$SKILLS/$skill/SKILL.md" && ok "$skill SKILL.md has name: $skill" || bad "$skill SKILL.md has name: $skill" "no such line"
  grep -Eq "^  version: $plugin_version\$" "$SKILLS/$skill/SKILL.md" && ok "$skill SKILL.md version is the plugin version ($plugin_version)" || bad "$skill SKILL.md version is the plugin version ($plugin_version)" "no 'version: $plugin_version' line"
done
for dir in "$SKILLS"/*/; do
  [[ "$(basename "$dir")" == record || "$(basename "$dir")" == produce ]] || bad "only record and produce are skills" "found $(basename "$dir")"
done

# ---------------------------------------------------------------------------
echo "every script named in a SKILL.md exists, is executable and answers --help"
# Pull each "${CLAUDE_SKILL_DIR}/scripts/<name>" out of a SKILL.md, resolve it against that
# skill's directory in the plugin copy, and run it with --help from the project dir. The
# stubs are first on PATH, so an installer that ignores --help only logs a call, and the
# stub-call check at the end fails.
for skill in record produce; do
  names="$(python3 - "$SKILLS/$skill/SKILL.md" <<'PYEND'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
seen = []
for m in re.finditer(r'"\$\{CLAUDE_SKILL_DIR\}/scripts/([A-Za-z0-9_.-]+\.(?:sh|py))"', text):
    if m.group(1) not in seen:
        seen.append(m.group(1))
print("\n".join(seen))
PYEND
)" || names=""  # a python error leaves no names, and the count check below fails
  n=0
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    n=$((n + 1))
    if [[ ! -x "$SKILLS/$skill/scripts/$name" ]]; then
      bad "$skill SKILL.md names scripts/$name" "missing or not executable"
      continue
    fi
    # Without opencv and numpy (the blocked modules), --help must still work.
    run_in "$PROJ" env PYTHONPATH="$TMP/nocv" "$SKILLS/$skill/scripts/$name" --help
    check "$skill SKILL.md command runs: scripts/$name --help (no opencv)" 0
  done <<< "$names"
  # record names 5 scripts as commands, produce 6 (fetch-music.sh joined in #366). A count
  # that drops means the extractor or the text broke, and the commands it lost would go unchecked.
  want=5
  [[ "$skill" == produce ]] && want=6
  [[ "$n" -eq "$want" ]] && ok "$skill SKILL.md: found the $want script commands to run" || bad "$skill SKILL.md: found the $want script commands to run" "found $n"
done

echo "SKILL.md never shows the substituted path tokens in prose"
# Claude Code replaces "${CLAUDE_SKILL_DIR}" and "${CLAUDE_PLUGIN_ROOT}" everywhere in a SKILL.md,
# prose and inline code included, before the model reads it. In a fenced code block the token is a
# real command for this skill's own scripts, which is what we want. Outside one the model would read
# this skill's absolute path where the text says something else. So outside fenced blocks the token
# must not appear.
# One form is allowed: a reference read site, ${CLAUDE_SKILL_DIR}/references/<file>. There the
# absolute path is the point: the model must read this skill's own file, not one in the project (#70).
for skill in record produce; do
  hits="$(python3 - "$SKILLS/$skill/SKILL.md" <<'PYEND'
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
PYEND
)" || hits="the python check failed (exit $?)"
  [[ -z "$hits" ]] && ok "$skill SKILL.md: no path token outside code blocks" \
    || bad "$skill SKILL.md: path token outside a code block (it is substituted, so the model sees an absolute path)" "$hits"
done

# ---------------------------------------------------------------------------
echo "nothing under the plugin depends on an old install path"
# The skills and agents run from the plugin cache. A path in a user's ~/.claude skills or
# agents folder is a loose copy that the plugin replaces.
hits="$(grep -rEn '\.claude/(agents|skills)' "$ROOT" 2>/dev/null | head -3 || true)"
[[ -z "$hits" ]] && ok "no .claude/agents or .claude/skills path anywhere in the plugin" || bad "no .claude/agents or .claude/skills path anywhere in the plugin" "$hits"
for skill in record produce; do
  grep -Eq '^description: "Was the (smart-screen-recorder|product-video-creation) skill' "$SKILLS/$skill/SKILL.md" \
    && ok "$skill description names the old skill (a \"Was\" note)" || bad "$skill description names the old skill (a \"Was\" note)" "no 'Was the ... skill' at the start of the description"
done
hits="$(grep -rEn 'smart-screen-recorder|product-video-creation' "$SKILLS"/*/scripts "$AGENTS" 2>/dev/null | head -3 || true)"
[[ -z "$hits" ]] && ok "no script or agent names an old skill" || bad "no script or agent names an old skill" "$hits"

# ---------------------------------------------------------------------------
echo "agents are started by plugin agent type"
# Each SKILL.md names its agents as subagent_type: "demo-video:<agent>". Every such name has an
# agent file with that bare name, and every agent is started by some SKILL.md.
types="$(grep -hoE 'subagent_type: "[^"]*"' "$SKILLS"/record/SKILL.md "$SKILLS"/produce/SKILL.md | sort -u || true)"
n_types="$(printf '%s\n' "$types" | grep -c . || true)"
[[ "$n_types" -ge 1 ]] && ok "found $n_types subagent_type launch name(s)" || bad "found subagent_type launch names" "none found"
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  t="${line#subagent_type: \"}"
  t="${t%\"}"
  case "$t" in
    demo-video:*)
      a="${t#demo-video:}"
      if [[ -f "$AGENTS/$a.md" ]] && grep -Eq "^name: $a\$" "$AGENTS/$a.md"; then
        ok "launch type $t has an agent file with that name"
      else
        bad "launch type $t has an agent file with that name" "no agents/$a.md with 'name: $a'"
      fi ;;
    *) bad "launch type $t is demo-video:<agent>" "other types are not plugin agents" ;;
  esac
done <<< "$types"
for a in $EXPECTED_AGENTS; do
  if grep -Fq "subagent_type: \"demo-video:$a\"" "$SKILLS/record/SKILL.md" "$SKILLS/produce/SKILL.md"; then
    ok "agent $a is started by a SKILL.md as demo-video:$a"
  else
    bad "agent $a is started by a SKILL.md as demo-video:$a" "no subagent_type: \"demo-video:$a\" in either SKILL.md"
  fi
done
for skill in record produce; do
  grep -Fq 'general-purpose' "$SKILLS/$skill/SKILL.md" && bad "$skill SKILL.md does not start a general-purpose agent" "$(grep -Fn general-purpose "$SKILLS/$skill/SKILL.md" | head -1)" || ok "$skill SKILL.md does not start a general-purpose agent"
done

# ---------------------------------------------------------------------------
echo "the agents describe the files the way the scripts read them"
# apply-zoom-script.py and render-timeline.py read zoom-script.json "events" with start, end,
# transition_in and transition_out; build-timeline.py reads "hold_frames" from it;
# generate-tts.py needs each voiceover segment's "id".
hits="$(grep -rn 'zoom_events' "$AGENTS" "$SKILLS"/*/SKILL.md || true)"
[[ -z "$hits" ]] && ok "no agent or SKILL.md calls the zoom list zoom_events (the scripts read events)" || bad "no agent or SKILL.md calls the zoom list zoom_events" "$hits"
for key in '"events"' '"transition_in"' '"transition_out"' '"hold_frames"' '"id": "seg_00"'; do
  has "demo-director.md shows $key in its output formats" "$AGENTS/demo-director.md" "$key"
done
lacks "demo-director.md does not put hold_frames in the voiceover script" "$AGENTS/demo-director.md" 'hold_frames` to the voiceover script'
lacks "demo-director.md does not call start_time an output-timeline value" "$AGENTS/demo-director.md" 'relative to the OUTPUT video timeline'
python3 - "$SKILLS/record/SKILL.md" <<'PYEND' && ok "record SKILL.md: TTS (Step 6), timing check (6b), timeline (7), preview (7.5), render (7.6), in that order" || bad "record SKILL.md: steps 6, 6b, 7, 7.5 and 7.6 in order" "see the headings"
import re, sys
heads = re.findall(r"^### Step ([0-9.]+b?):", open(sys.argv[1]).read(), re.M)
want = ["6", "6b", "7", "7.5", "7.6"]
pos = [heads.index(w) for w in want]
sys.exit(0 if pos == sorted(pos) else 1)
PYEND
has "the verifier takes an analysis run directory as input" "$AGENTS/zoom-qa-verifier.md" 'Path to the analysis run dir'
has "the verifier writes frames under the analysis run directory" "$AGENTS/zoom-qa-verifier.md" '<analysis-dir>/verify-frames/'
# Run the verifier's own python block with a fake cv2 and check where the frame lands.
mkdir -p "$TMP/vercv" "$TMP/ver-cwd" "$TMP/ver-analysis"
cat > "$TMP/vercv/cv2.py" <<'PYEND'
CAP_PROP_POS_FRAMES = 1
class VideoCapture:
    def __init__(self, path): pass
    def set(self, prop, value): pass
    def read(self): return True, "frame"
def imwrite(path, frame):
    open(path, "w").write(frame)
    return True
PYEND
cat > "$TMP/ver-run.py" <<'PYEND'
import re, sys, textwrap
text = open(sys.argv[1], encoding="utf-8").read()
block = textwrap.dedent(re.search(r"```python\n(.*?)```", text, re.S).group(1))
exec(block, {"analysis_dir": sys.argv[2], "video_path": "video.mp4", "frame_number": 0, "event_index": 3})
PYEND
VER_RC=0
(cd "$TMP/ver-cwd" && PYTHONPATH="$TMP/vercv" python3 "$TMP/ver-run.py" "$AGENTS/zoom-qa-verifier.md" "$TMP/ver-analysis") >"$TMP/ver-out" 2>&1 || VER_RC=$?
[[ "$VER_RC" == 0 ]] && ok "the verifier's python block runs against a fake cv2" || bad "the verifier's python block runs against a fake cv2" "$(cat "$TMP/ver-out")"
[[ -f "$TMP/ver-analysis/verify-frames/verify_frame_3.png" ]] \
  && ok "the verifier saves the frame under <analysis-dir>/verify-frames/" || bad "the verifier saves the frame under <analysis-dir>/verify-frames/" "$(find "$TMP/ver-analysis" -type f)"
[[ -z "$(ls -A "$TMP/ver-cwd")" ]] \
  && ok "the verifier leaves nothing in the working directory" || bad "the verifier leaves nothing in the working directory" "$(ls -A "$TMP/ver-cwd")"
grep -A 1 -F 'subagent_type: "demo-video:zoom-qa-verifier"' "$SKILLS/record/SKILL.md" \
  | grep -E 'Pass .*Step 2.*-o.*run dir' >/dev/null \
  && ok "record SKILL.md passes the Step 2 analysis directory to the verifier" \
  || bad "record SKILL.md passes the Step 2 analysis directory to the verifier" "missing run directory instruction at the verifier launch"
awk '
  /^### Step 1: Record/ { exit }
  /Before recording, tell the user that the whole screen is recorded and frames are later read by an AI model/ { notice = 1 }
  END { exit !notice }
' "$SKILLS/record/SKILL.md" \
  && ok "record SKILL.md tells the agent to notify the user before Step 1" \
  || bad "record SKILL.md tells the agent to notify the user before Step 1" "missing pre-recording notice"

# ---------------------------------------------------------------------------
echo "install-deps.sh (record)"
run_in "$PROJ" "$REC/install-deps.sh" --help
check "--help exits 0 and shows usage" 0 'USAGE:'
run_in "$PROJ" "$REC/install-deps.sh" --bogus
check "an unknown option exits 2 with a message" 2 "" 'Unknown option: --bogus'
usage_on_stderr "an unknown option prints the usage on stderr, nothing on stdout"
# The installer with a fake python3 first on PATH. It answers the version query itself
# (FAKE_PY_VERSION, default 3.12), so the host python never decides what the tests see. It logs
# `-m pip` calls, copies the constraints file after -c to DEPS_CONSTRAINTS_SEEN, and answers per
# FAKE_PIP: "pep668" refuses like a Homebrew Python, "ok" claims success but installs nothing.
# Every other call (the import checks) goes to the real python3, whose modules are blocked
# (nocv), faked as present (allmods), or missing only Quartz (qmiss) through PYTHONPATH.
mkdir -p "$TMP/deps-bin"
REAL_PY3="$(command -v python3)"
cat > "$TMP/deps-bin/python3.tmpl" <<'PYSTUB'
#!/bin/sh
if [ "$1" = "-c" ]; then
  case "$2" in
    *version_info*) echo "${FAKE_PY_VERSION:-3.12}"; exit 0 ;;
    *importlib.metadata*)
      # The installed-version query: python3 -c '<code>' NAME. FAKE_VER_<name> (dashes as
      # underscores) is the installed version; unset means the package is not installed.
      n=$(printf '%s' "$3" | tr '-' '_')
      eval "v=\${FAKE_VER_$n:-}"
      if [ -n "$v" ]; then echo "$v"; exit 0; fi
      echo "PackageNotFoundError" >&2; exit 1 ;;
  esac
fi
if [ "$1" = "-m" ] && [ "$2" = "pip" ]; then
  echo "pip $*" >> "$DEPS_LOG"
  prev=""
  for a in "$@"; do
    [ "$prev" = "-c" ] && [ -n "${DEPS_CONSTRAINTS_SEEN:-}" ] && cp "$a" "$DEPS_CONSTRAINTS_SEEN"
    prev="$a"
  done
  if [ "$FAKE_PIP" = pep668 ]; then echo "error: externally-managed-environment" >&2; exit 1; fi
  echo "Successfully installed $4"; exit 0
fi
exec "@REAL_PY3@" "$@"
PYSTUB
sed "s|@REAL_PY3@|$REAL_PY3|" "$TMP/deps-bin/python3.tmpl" > "$TMP/deps-bin/python3"
rm -f "$TMP/deps-bin/python3.tmpl"
printf '#!/bin/sh\necho "ffmpeg version 9.9 fake"\n' > "$TMP/deps-bin/ffmpeg"
chmod +x "$TMP/deps-bin/python3" "$TMP/deps-bin/ffmpeg"
# Import checks: allmods has every module, qmiss lacks only Quartz, nmiss lacks only numpy.
mkdir -p "$TMP/allmods" "$TMP/qmiss" "$TMP/nmiss"
printf 'CGEventCreate = None\n' > "$TMP/allmods/Quartz.py"
: > "$TMP/allmods/cv2.py"
: > "$TMP/allmods/numpy.py"
cp "$TMP/allmods/cv2.py" "$TMP/allmods/numpy.py" "$TMP/qmiss/"
printf 'raise ImportError("blocked by run-tests.sh")\n' > "$TMP/qmiss/Quartz.py"
cp "$TMP/allmods/Quartz.py" "$TMP/allmods/cv2.py" "$TMP/nmiss/"
printf 'raise ImportError("blocked by run-tests.sh")\n' > "$TMP/nmiss/numpy.py"
: > "$TMP/deps-log"
# Without --install nothing is installed: it lists the pinned set and exits 3 (#371).
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/nocv" DEPS_LOG="$TMP/deps-log" FAKE_PIP=ok "$REC/install-deps.sh"
check "missing packages without --install: exit 3, the pinned list and the ask step" 3 'Would install:'
case "$OUT" in *"pyobjc-framework-Quartz==13.0 opencv-python==4.14.0.94 numpy==2.5.4"*"Versions that would change:"*"Ask the user, then run again with --install."*) ok "the would-install list shows the exact pins, the versions that change, then the ask step" ;; *) bad "the would-install list shows the exact pins, the versions that change, then the ask step" "$OUT" ;; esac
[[ ! -s "$TMP/deps-log" ]] && ok "without --install pip is never run" || bad "without --install pip is never run" "$(cat "$TMP/deps-log")"
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/nocv" DEPS_LOG="$TMP/deps-log" FAKE_PIP=pep668 "$REC/install-deps.sh" --install
check "a Python that refuses pip (PEP 668): exit 1, pointing at a venv" 1 "" 'python3 -m venv'
grep -Eq '^pip -m pip install --only-binary :all: -c [^ ]+ pyobjc-framework-Quartz==13.0 opencv-python==4.14.0.94 numpy==2.5.4$' "$TMP/deps-log" \
  && ok "--install runs one python3 -m pip call: wheels only, a constraints file, exact pins" \
  || bad "--install runs one python3 -m pip call: wheels only, a constraints file, exact pins" "$(cat "$TMP/deps-log")"
[[ "$(grep -c '^pip ' "$TMP/deps-log")" == 1 ]] && ok "--install calls pip once for the whole set" || bad "--install calls pip once for the whole set" "$(cat "$TMP/deps-log")"
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/nocv" DEPS_LOG="$TMP/deps-log" FAKE_PIP=ok "$REC/install-deps.sh" --install --bogus
check "a second argument exits 2" 2 "" 'Unknown option: --bogus'
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/nocv" DEPS_LOG="$TMP/deps-log" DEPS_CONSTRAINTS_SEEN="$TMP/constraints-seen" FAKE_PIP=ok "$REC/install-deps.sh" --install
check "pip says yes but the imports still fail: exit 1 and names them" 1 "" 'still missing after the install: pyobjc-framework-Quartz opencv-python numpy'
# The constraints file pip is given pins the whole set, dependencies included.
[[ "$(cat "$TMP/constraints-seen" 2>/dev/null)" == "$(printf '%s\n' pyobjc-core==13.0 pyobjc-framework-Cocoa==13.0 pyobjc-framework-Quartz==13.0 opencv-python==4.14.0.94 numpy==2.5.4)" ]] \
  && ok "the constraints file holds exactly the five pins" || bad "the constraints file holds exactly the five pins" "$(cat "$TMP/constraints-seen" 2>/dev/null)"
case "$OUT" in *"All dependencies installed"*) bad "no 'All dependencies installed' when something is missing" "$OUT" ;; *) ok "no 'All dependencies installed' when something is missing" ;; esac
# A python3 older than 3.12 (or one that cannot say its version) is refused before any check.
mkdir -p "$TMP/oldpy-bin" "$TMP/badpy-bin"
printf '#!/bin/sh\necho "python3 $*" >> "$DEPS_LOG"\necho 3.11\n' > "$TMP/oldpy-bin/python3"
printf '#!/bin/sh\nexit 1\n' > "$TMP/badpy-bin/python3"
chmod +x "$TMP/oldpy-bin/python3" "$TMP/badpy-bin/python3"
: > "$TMP/deps-log"
run_in "$PROJ" env PATH="$TMP/oldpy-bin:$TMP/deps-bin:$TMP/stubs:$PATH" DEPS_LOG="$TMP/deps-log" "$REC/install-deps.sh" --install
check "python3 3.11: exit 1, naming the 3.12 floor" 1 "" 'version 3.11; the pinned packages need Python 3.12 or newer'
[[ "$(grep -c . "$TMP/deps-log")" == 1 ]] && ok "python3 3.11: only the version is asked, pip never runs" || bad "python3 3.11: only the version is asked, pip never runs" "$(cat "$TMP/deps-log")"
run_in "$PROJ" env PATH="$TMP/badpy-bin:$TMP/deps-bin:$TMP/stubs:$PATH" DEPS_LOG="$TMP/deps-log" "$REC/install-deps.sh"
check "a python3 that cannot report its version counts as too old: exit 1" 1 "" 'version unknown'
# Python 3.12 exactly is accepted; 3.11 is refused (both through the fake version answer).
: > "$TMP/deps-log"
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/allmods" DEPS_LOG="$TMP/deps-log" FAKE_PY_VERSION=3.12 "$REC/install-deps.sh"
check "python3 3.12 exactly is accepted, everything present: exit 0, All dependencies installed" 0 'python3: +3\.12 .*'
case "$OUT" in *"All dependencies installed."*) ok "everything present: says All dependencies installed" ;; *) bad "everything present: says All dependencies installed" "$OUT" ;; esac
[[ ! -s "$TMP/deps-log" ]] && ok "everything present: pip is never run" || bad "everything present: pip is never run" "$(cat "$TMP/deps-log")"
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/allmods" DEPS_LOG="$TMP/deps-log" FAKE_PY_VERSION=3.11 "$REC/install-deps.sh"
check "python3 3.11 (fake version answer): exit 1, naming the 3.12 floor" 1 "" 'version 3.11; the pinned packages need Python 3.12 or newer'
# Anything Python missing: ONE pip call with all three pins and the full five-line constraints file,
# so every package ends at its exact pin. The versions that change are listed first, with and
# without --install. FAKE_VER_<name> is the installed version the fake python3 reports.
mkdir -p "$TMP/cmiss"
cp "$TMP/allmods/Quartz.py" "$TMP/allmods/numpy.py" "$TMP/cmiss/"
printf 'raise ImportError("blocked by run-tests.sh")\n' > "$TMP/cmiss/cv2.py"
FIVE_PINS="$(printf '%s\n' pyobjc-core==13.0 pyobjc-framework-Cocoa==13.0 pyobjc-framework-Quartz==13.0 opencv-python==4.14.0.94 numpy==2.5.4)"
ALL_PINS_RE='pyobjc-framework-Quartz==13\.0 opencv-python==4\.14\.0\.94 numpy==2\.5\.4'
: > "$TMP/deps-log"
rm -f "$TMP/constraints-seen"
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/cmiss" DEPS_LOG="$TMP/deps-log" FAKE_VER_numpy=2.4.0 FAKE_VER_pyobjc_core=13.0 FAKE_VER_pyobjc_framework_Cocoa=13.0 FAKE_VER_pyobjc_framework_Quartz=13.0 "$REC/install-deps.sh"
check "numpy 2.4.0 and cv2 missing, no --install: exit 3" 3 'Would install:'
case "$OUT" in *"  numpy: 2.4.0 -> 2.5.4"*) ok "the list shows numpy: 2.4.0 -> 2.5.4" ;; *) bad "the list shows numpy: 2.4.0 -> 2.5.4" "$OUT" ;; esac
case "$OUT" in *"  opencv-python: not installed -> 4.14.0.94"*) ok "the list shows opencv-python: not installed -> 4.14.0.94" ;; *) bad "the list shows opencv-python: not installed -> 4.14.0.94" "$OUT" ;; esac
if printf '%s\n' "$OUT" | grep -Eq '^  pyobjc-[A-Za-z-]+: .* -> '; then bad "a package already at its pin is not listed as a change" "$OUT"; else ok "a package already at its pin is not listed as a change"; fi
[[ ! -s "$TMP/deps-log" ]] && ok "numpy 2.4.0: without --install pip is never run" || bad "numpy 2.4.0: without --install pip is never run" "$(cat "$TMP/deps-log")"
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/cmiss" DEPS_LOG="$TMP/deps-log" DEPS_CONSTRAINTS_SEEN="$TMP/constraints-seen" FAKE_PIP=ok FAKE_VER_numpy=2.4.0 "$REC/install-deps.sh" --install
check "numpy 2.4.0 and cv2 missing, --install: the changes are shown before pip runs" 1 'numpy: 2.4.0 -> 2.5.4'
case "$OUT" in *"opencv-python: not installed -> 4.14.0.94"*) ok "--install also shows opencv-python: not installed -> 4.14.0.94" ;; *) bad "--install also shows opencv-python: not installed -> 4.14.0.94" "$OUT" ;; esac
grep -Eq "^pip -m pip install --only-binary :all: -c [^ ]+ $ALL_PINS_RE\$" "$TMP/deps-log" \
  && ok "numpy 2.4.0 and cv2 missing: the pip call names all three pins" \
  || bad "numpy 2.4.0 and cv2 missing: the pip call names all three pins" "$(cat "$TMP/deps-log")"
[[ "$(grep -c '^pip ' "$TMP/deps-log")" == 1 ]] && ok "numpy 2.4.0 and cv2 missing: one pip call" || bad "numpy 2.4.0 and cv2 missing: one pip call" "$(cat "$TMP/deps-log")"
[[ "$(cat "$TMP/constraints-seen" 2>/dev/null)" == "$FIVE_PINS" ]] \
  && ok "numpy 2.4.0 and cv2 missing: the constraints file holds exactly the five pins" || bad "numpy 2.4.0 and cv2 missing: the constraints file holds exactly the five pins" "$(cat "$TMP/constraints-seen" 2>/dev/null)"
# Each single missing package still installs the whole set.
for pair in "qmiss|only Quartz" "nmiss|only numpy"; do
  : > "$TMP/deps-log"
  rm -f "$TMP/constraints-seen"
  run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/${pair%%|*}" DEPS_LOG="$TMP/deps-log" DEPS_CONSTRAINTS_SEEN="$TMP/constraints-seen" FAKE_PIP=ok "$REC/install-deps.sh" --install
  grep -Eq "^pip -m pip install --only-binary :all: -c [^ ]+ $ALL_PINS_RE\$" "$TMP/deps-log" \
    && ok "${pair#*|} missing: the pip call names all three pins" || bad "${pair#*|} missing: the pip call names all three pins" "$(cat "$TMP/deps-log")"
  [[ "$(cat "$TMP/constraints-seen" 2>/dev/null)" == "$FIVE_PINS" ]] && ok "${pair#*|} missing: the constraints file holds the five pins" || bad "${pair#*|} missing: the constraints file holds the five pins" "$(cat "$TMP/constraints-seen" 2>/dev/null)"
done
# Everything importable: no pip call, exit 0 (also covered above with FAKE_PY_VERSION=3.12).
: > "$TMP/deps-log"
run_in "$PROJ" env PATH="$TMP/deps-bin:$TMP/stubs:$PATH" PYTHONPATH="$TMP/allmods" DEPS_LOG="$TMP/deps-log" FAKE_PIP=ok "$REC/install-deps.sh" --install
check "everything importable, --install: exit 0" 0 'All dependencies installed'
[[ ! -s "$TMP/deps-log" ]] && ok "everything importable, --install: no pip call" || bad "everything importable, --install: no pip call" "$(cat "$TMP/deps-log")"
help_out="$("$REC/install-deps.sh" --help 2>&1 | tr '\n' ' ' | sed 's/  */ /g')"
case "$help_out" in *"Every package in this set is installed at its exact pin. A different installed version is replaced, and the list above shows each change before you are asked."*) ok "install-deps help says every package is installed at its exact pin and changes are listed" ;; *) bad "install-deps help says every package is installed at its exact pin and changes are listed" "$help_out" ;; esac
case "$help_out" in *"left alone"*) bad "install-deps help no longer says installed packages are left alone" "$help_out" ;; *) ok "install-deps help no longer says installed packages are left alone" ;; esac
# ffmpeg missing, every module importable: only the brew line; --install calls brew and no pip.
# The PATH has no ffmpeg (a fake python3, and a brew that logs to its own file).
mkdir -p "$TMP/noff-bin"
cp "$TMP/deps-bin/python3" "$TMP/noff-bin/python3"
cat > "$TMP/noff-bin/brew" <<'BREWSTUB'
#!/bin/sh
echo "brew $*" >> "$BREW_LOG"
[ -n "${FAKE_BREW_MAKES:-}" ] && printf '#!/bin/sh\necho "ffmpeg version 9.9 fake"\n' > "$FAKE_BREW_MAKES" && chmod +x "$FAKE_BREW_MAKES"
exit 0
BREWSTUB
chmod +x "$TMP/noff-bin/brew"
NOFF_PATH="$TMP/noff-bin:/usr/bin:/bin"
if PATH="$NOFF_PATH" command -v ffmpeg >/dev/null 2>&1; then
  skip "install-deps.sh with ffmpeg missing: this machine has ffmpeg in /usr/bin or /bin"
else
  : > "$TMP/deps-log"
  : > "$TMP/brew-log"
  run_in "$PROJ" env PATH="$NOFF_PATH" PYTHONPATH="$TMP/allmods" DEPS_LOG="$TMP/deps-log" BREW_LOG="$TMP/brew-log" "$REC/install-deps.sh"
  check "ffmpeg missing, every module importable, no --install: exit 3" 3 'ffmpeg: +missing'
  case "$OUT" in *"Would install:"$'\n'"  brew install ffmpeg"$'\n'"Ask the user, then run again with --install."*) ok "ffmpeg missing: Would install lists only brew install ffmpeg" ;; *) bad "ffmpeg missing: Would install lists only brew install ffmpeg" "$OUT" ;; esac
  [[ ! -s "$TMP/brew-log" && ! -s "$TMP/deps-log" ]] && ok "ffmpeg missing without --install: neither brew nor pip runs" || bad "ffmpeg missing without --install: neither brew nor pip runs" "$(cat "$TMP/brew-log" "$TMP/deps-log")"
  run_in "$PROJ" env PATH="$NOFF_PATH" PYTHONPATH="$TMP/allmods" DEPS_LOG="$TMP/deps-log" BREW_LOG="$TMP/brew-log" FAKE_BREW_MAKES="$TMP/noff-bin/ffmpeg" "$REC/install-deps.sh" --install
  check "ffmpeg missing, --install: brew runs, then everything is present: exit 0" 0 'All dependencies installed'
  [[ "$(cat "$TMP/brew-log")" == "brew install ffmpeg" ]] && ok "ffmpeg missing, --install: one brew install ffmpeg" || bad "ffmpeg missing, --install: one brew install ffmpeg" "$(cat "$TMP/brew-log")"
  [[ ! -s "$TMP/deps-log" ]] && ok "ffmpeg missing, --install: pip is not run (every package is there)" || bad "ffmpeg missing, --install: pip is not run" "$(cat "$TMP/deps-log")"
  rm -f "$TMP/noff-bin/ffmpeg"
fi

echo "record.sh"
run_in "$PROJ" "$REC/record.sh" --help
check "--help exits 0 and shows usage" 0 'USAGE:'
case "$OUT" in
  *"$REC/install-deps.sh"*) ok "--help names the install-deps.sh path next to the script" ;;
  *) bad "--help names the install-deps.sh path next to the script" "got: $(printf '%s' "$OUT" | tail -2)" ;;
esac
run_in "$PROJ" "$REC/record.sh" --bogus
check "an unknown option exits 2" 2 "" 'Unknown option: --bogus'
usage_on_stderr "an unknown option prints the usage on stderr, nothing on stdout"
for opt in -o --output -n --name -d --duration -f --fps --zoom-max --zoom-min --resolution --zoom-mode --dwell --move; do
  run_in "$PROJ" "$REC/record.sh" "$opt"
  check "$opt with no value exits 2 with a message" 2 "" "Option $opt needs a value"
done
run_in "$PROJ" "$REC/record.sh" -o
check "an option with no value exits 2 with a message" 2 "" 'Option -o needs a value'
run_in "$PROJ" "$REC/record.sh" --fps
check "--fps with no value exits 2 with a message" 2 "" 'Option --fps needs a value'
run_in "$PROJ" "$REC/record.sh" --zoom-mode spiral
check "an unknown --zoom-mode exits 2 with a message" 2 "" 'Unknown --zoom-mode: spiral'

# Recording with fakes: python3 passes the dependency checks, runs a fake cursor tracker
# (header, plus a position when FAKE_TRACKER_POSITIONS is set) and a fake smart-zoom (logs
# its arguments, writes the output). ffmpeg is a fake that lists one screen, records until
# SIGINT (or exits at once with -t, or fails with FAKE_FFMPEG=fail) and remuxes by copying.
echo "record.sh recording (fake ffmpeg, tracker and smart-zoom)"
REAL_PY="$(command -v python3)"
mkdir -p "$TMP/rec-bin"
cat > "$TMP/rec-bin/python3" <<'SHEND'
#!/bin/sh
case "$1" in
  -c) exit 0 ;;
  *cursor-tracker.py)
    out=""
    while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
    echo '{"type": "header", "screen_w": 40, "screen_h": 20, "scale": 1, "fps": 30}' > "$out"
    [ -n "$FAKE_TRACKER_POSITIONS" ] && echo '{"t": 0.0, "x": 1, "y": 1}' >> "$out"
    trap 'exit 0' TERM
    while :; do sleep 0.1; done ;;
  *smart-zoom.py)
    echo "smart-zoom $*" >> "$REC_LOG"
    out=""
    while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
    echo zoomed > "$out"
    exit 0 ;;
esac
echo "unexpected python3 call: $*" >&2
exit 3
SHEND
{ printf '#!%s\n' "$REAL_PY"; cat <<'PYEND'
import os, shutil, signal, sys, time
args = sys.argv[1:]
if "-list_devices" in args:
    sys.stderr.write("[AVFoundation indev @ 0x1] [1] Capture screen 0\n")
    sys.exit(1)
out = args[-1]
if "copy" not in args:
    sys.stderr.write("FAKE-FFMPEG-CAPTURE-START\n")
if "copy" in args:
    shutil.copy(args[args.index("-i") + 1], out)
    sys.exit(0)
if os.environ.get("FAKE_FFMPEG") == "fail":
    sys.stderr.write("fake ffmpeg: cannot open the screen\n")
    sys.exit(1)
open(out, "w").write("mkv")
if "-t" in args:
    sys.exit(0)
stop = []
signal.signal(signal.SIGINT, lambda *a: stop.append(1))
open(os.environ["REC_READY"], "w").write("1")
for _ in range(400):
    if stop:
        sys.exit(255)
    time.sleep(0.05)
sys.exit(9)
PYEND
} > "$TMP/rec-bin/ffmpeg"
chmod +x "$TMP/rec-bin/python3" "$TMP/rec-bin/ffmpeg"
RECENV="PATH=$TMP/rec-bin:$TMP/stubs:$PATH"
: > "$TMP/rec-log"
run_in "$PROJ" env "$RECENV" REC_LOG="$TMP/rec-log" FAKE_FFMPEG=fail "$REC/record.sh" --raw-only -d 1 -o "$TMP/rec1" -n demo
check "ffmpeg that records nothing: exit 1 with a message" 1 "" 'ffmpeg wrote no video'
# The notice must reach stderr before the capture starts, in the --raw-only mode the skill uses.
notice_before_capture() {
  printf '%s\n' "$ERR" | awk '
    /The whole screen is recorded and frames are later read by an AI model/ { if (!n) n = NR }
    /FAKE-FFMPEG-CAPTURE-START/ { if (!c) c = NR }
    END { exit !(n && c && n < c) }'
}
notice_before_capture && ok "--raw-only: the recording notice reaches stderr before the capture starts" \
  || bad "--raw-only: the recording notice reaches stderr before the capture starts" "$ERR"
case "$OUT" in *"whole screen is recorded"*) bad "the recording notice stays off stdout" "$OUT" ;; *) ok "the recording notice stays off stdout" ;; esac
case "$OUT" in *"Recording complete"*) bad "ffmpeg that records nothing: no 'Recording complete' line" "$OUT" ;; *) ok "ffmpeg that records nothing: no 'Recording complete' line" ;; esac
mkdir -p "$TMP/recdash"
run_in "$TMP/recdash" env "$RECENV" REC_LOG="$TMP/rec-log" "$REC/record.sh" --raw-only -d 1 -o -recdash -n demo
check "-o -recdash (a directory that starts with a dash): exit 0" 0 'Recording complete'
[[ -f "$TMP/recdash/-recdash/demo-raw.mp4" ]] && ok "-o -recdash: the recording lands in ./-recdash" || bad "-o -recdash: the recording lands in ./-recdash" "$(ls "$TMP/recdash")"
run_in "$PROJ" env "$RECENV" REC_LOG="$TMP/rec-log" "$REC/record.sh" -d 1 -o "$TMP/rec2" -n demo
check "a cursor log with no positions (no --raw-only): exit 1 with a message" 1 "" 'wrote no positions'
notice_before_capture && ok "without --raw-only: the recording notice reaches stderr before the capture starts" \
  || bad "without --raw-only: the recording notice reaches stderr before the capture starts" "$ERR"
[[ -f "$TMP/rec2/demo-raw.mp4" ]] && ok "a cursor log with no positions: the raw recording is kept" || bad "a cursor log with no positions: the raw recording is kept" "$(ls "$TMP/rec2" 2>&1)"
[[ ! -s "$TMP/rec-log" ]] && ok "a cursor log with no positions: smart-zoom is not run" || bad "a cursor log with no positions: smart-zoom is not run" "$(cat "$TMP/rec-log")"
run_in "$PROJ" env "$RECENV" REC_LOG="$TMP/rec-log" FAKE_TRACKER_POSITIONS=1 "$REC/record.sh" -d 1 -o "$TMP/rec3" -n demo \
  --zoom-mode velocity --dwell 100 --move 500
check "--zoom-mode velocity with --dwell and --move: exit 0" 0 'Recording complete'
grep -Fq -- '--mode velocity' "$TMP/rec-log" && grep -Fq -- '--dwell-threshold 100 --move-threshold 500' "$TMP/rec-log" \
  && ok "--zoom-mode, --dwell and --move reach smart-zoom.py" || bad "--zoom-mode, --dwell and --move reach smart-zoom.py" "$(cat "$TMP/rec-log")"
# Ctrl+C: SIGINT to the whole process group, the way a terminal sends it. The script must
# let ffmpeg finish, remux, and print its summary.
cat > "$TMP/rec-int.py" <<'PYEND'
import os, signal, subprocess, sys, time
script, outdir, ready, env_path, home = sys.argv[1:6]
env = {"PATH": env_path, "HOME": home, "REC_READY": ready, "REC_LOG": os.devnull}
p = subprocess.Popen([script, "--raw-only", "-o", outdir, "-n", "demo"], env=env, start_new_session=True,
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                     preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
for _ in range(200):
    if os.path.exists(ready):
        break
    time.sleep(0.05)
time.sleep(0.2)
os.killpg(p.pid, signal.SIGINT)
try:
    out, err = p.communicate(timeout=30)
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    out, err = p.communicate()
print("RC=%d" % p.returncode)
print(out)
print(err, file=sys.stderr)
PYEND
rm -f "$TMP/rec-ready"
RC=0
OUT="$("$REAL_PY" "$TMP/rec-int.py" "$REC/record.sh" "$TMP/rec4" "$TMP/rec-ready" "$TMP/rec-bin:$TMP/stubs:$PATH" "$HOME_DIR" 2>"$TMP/err")" || RC=$?
ERR="$(cat "$TMP/err")"
case "$OUT" in RC=0*) ok "Ctrl+C stops the recording and the script exits 0" ;; *) bad "Ctrl+C stops the recording and the script exits 0" "$(printf '%s' "$OUT" | head -3) / $(printf '%s' "$ERR" | tail -3)" ;; esac
[[ -f "$TMP/rec4/demo-raw.mp4" && ! -e "$TMP/rec4/demo-raw.mkv" ]] && ok "Ctrl+C: the MKV is remuxed to demo-raw.mp4" || bad "Ctrl+C: the MKV is remuxed to demo-raw.mp4" "$(ls "$TMP/rec4" 2>&1)"
case "$OUT" in *"Recording complete (raw only)"*) ok "Ctrl+C: the summary is printed" ;; *) bad "Ctrl+C: the summary is printed" "$OUT" ;; esac

# ---------------------------------------------------------------------------
# build-timeline.py, generate-tts.py, render-timeline.py and mix-audio.py read and write
# fixed paths under ~/Desktop/zoom-analysis. HOME is a temp dir here, so the fixture goes
# in $HOME/Desktop/zoom-analysis. build-timeline.py also has a fixed list of speech groups
# (seg_00, seg_02 ...), so the fixture uses those ids.
ZA="$HOME_DIR/Desktop/zoom-analysis"
mkdir -p "$ZA/tts"
cat > "$ZA/zoom-script.json" <<'PYEND'
{"trim": {"start": 0, "end": 40},
 "hold_frames": [
   {"source_time": 2.0,  "hold_duration": 3.0, "description": "landing"},
   {"source_time": 19.0, "hold_duration": 3.0, "description": "interests"},
   {"source_time": 28.0, "hold_duration": 2.0, "description": "generation"}]}
PYEND
cat > "$ZA/voiceover-script.json" <<'PYEND'
{"voice": "nova",
 "segments": [{"id": "seg_00", "text": "Hello.", "duration": 2, "start_time": 0}]}
PYEND
cat > "$ZA/tts/tts-manifest.json" <<PYEND
[{"id": "seg_00", "file": "$ZA/tts/seg_00.mp3", "actual_duration": 4.0},
 {"id": "seg_06", "file": "$ZA/tts/seg_06.mp3", "actual_duration": 2.0},
 {"id": "seg_07", "file": "$ZA/tts/seg_07.mp3", "actual_duration": 2.5},
 {"id": "seg_09", "file": "$ZA/tts/seg_09.mp3", "actual_duration": 3.0}]
PYEND

echo "build-timeline.py"
run_in "$PROJ" "$REC/build-timeline.py"
check "builds the timeline from the fixture" 0 'Timeline segments: 7'
file_json_is "the output has the source duration, the output duration, a timeline and TTS placements" "$ZA/integrated-timeline.json" \
  'd["source_duration"] == 40 and isinstance(d["output_duration"], float) and isinstance(d["timeline"], list) and isinstance(d["tts_placement"], list)'
file_json_is "3 holds and 4 plays, in the order play/hold" "$ZA/integrated-timeline.json" \
  '[t["type"] for t in d["timeline"]] == ["play","hold_narrate","play","hold_narrate","play","hold_narrate","play"]'
file_json_is "the output duration is the sum of the segment durations" "$ZA/integrated-timeline.json" \
  'abs(sum(t.get("duration", t.get("hold_duration", 0)) for t in d["timeline"]) - d["output_duration"]) < 1e-6'
file_json_is "a hold lasts as long as its speech: seg_00 is 4.0s plus a 0.3s buffer, seg_06 and seg_07 are 2.0s and 2.5s plus a 0.5s gap and the buffer" "$ZA/integrated-timeline.json" \
  'abs(d["timeline"][1]["hold_duration"] - 4.3) < 1e-6 and abs(d["timeline"][3]["hold_duration"] - 5.3) < 1e-6'
file_json_is "all 4 TTS segments are placed, in time order, the first after the first play (1.5s) and a 0.3s lead-in" "$ZA/integrated-timeline.json" \
  'len(d["tts_placement"]) == 4 and [p["output_time"] for p in d["tts_placement"]] == sorted(p["output_time"] for p in d["tts_placement"]) and abs(d["tts_placement"][0]["output_time"] - 1.8) < 1e-6 and d["tts_placement"][0]["file"].endswith("seg_00.mp3")'
# The fixed speech groups of the 3 holds used here need seg_00, seg_02-04, seg_06-07, seg_09
# and seg_11. The fixture manifest lacks seg_02, seg_03, seg_04 and seg_11.
n_warn="$(printf '%s\n' "$ERR" | grep -c 'is not in tts-manifest.json' || true)"
missing_ids="$(printf '%s\n' "$ERR" | sed -n -E 's/^Warning: speech id ([a-z0-9_]+) is not in tts-manifest.json.*/\1/p' | tr '\n' ' ')"
[[ "$n_warn" == 4 && "$missing_ids" == "seg_02 seg_03 seg_04 seg_11 " ]] && ok "a warning for each speech id the timeline needs but the manifest lacks (4)" || bad "a warning for each speech id the timeline needs but the manifest lacks (4)" "got $n_warn: $missing_ids"
mv "$ZA/zoom-script.json" "$ZA/zoom-script.json.off"
run_in "$PROJ" "$REC/build-timeline.py"
check "a missing zoom-script.json exits non-zero with a message" nonzero "" 'zoom-script.json'
no_traceback "a missing zoom-script.json gives a clean message, not a traceback"
mv "$ZA/zoom-script.json.off" "$ZA/zoom-script.json"

echo "generate-tts.py"
run_in "$PROJ" "$REC/generate-tts.py"
check "no OPENAI_API_KEY exits 1 with a message, before any request" 1 "" 'OPENAI_API_KEY not set'
mv "$ZA/voiceover-script.json" "$ZA/voiceover-script.json.off"
run_in "$PROJ" "$REC/generate-tts.py"
check "a missing voiceover-script.json exits non-zero with a message" nonzero "" 'voiceover-script.json'
no_traceback "a missing voiceover-script.json gives a clean message, not a traceback"
mv "$ZA/voiceover-script.json.off" "$ZA/voiceover-script.json"

# A fake OpenAI API on a free 127.0.0.1 port (OPENAI_BASE_URL points there). It answers 401
# with a JSON error body for any input holding "FAIL", and fake mp3 bytes otherwise, and logs
# each request. curl is the logging stub: the key must never go on a command line.
cat > "$TMP/tts-harness.py" <<'PYEND'
import http.server, json, os, subprocess, sys, threading
script, home, stubs, log = sys.argv[1:5]
seen = []
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        seen.append((self.path, self.headers.get("Authorization"), body))
        if "FAIL" in body["input"]:
            out, code, ctype = b'{"error": {"message": "bad key"}}', 401, "application/json"
        else:
            out, code, ctype = b"ID3 fake mp3 " + body["input"].encode(), 200, "audio/mpeg"
        self.send_response(code); self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(out))); self.end_headers(); self.wfile.write(out)
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
za = os.path.join(home, "Desktop", "zoom-analysis")
os.makedirs(za, exist_ok=True)
results = []
def check(name, cond, detail=""):
    results.append(("PASS " if cond else "FAIL ") + name + ("" if cond else " :: " + str(detail)[:300]))
def run(segments):
    json.dump({"voice": "nova", "segments": segments}, open(os.path.join(za, "voiceover-script.json"), "w"))
    env = {"PATH": stubs + os.pathsep + os.environ["PATH"], "HOME": home, "STUB_LOG": log,
           "OPENAI_API_KEY": "sk-test-secret", "OPENAI_BASE_URL": "http://127.0.0.1:%d/v1" % srv.server_address[1]}
    return subprocess.run([script], env=env, capture_output=True, text=True)
seg = lambda i, t: {"id": i, "text": t, "duration": 1.5, "start_time": 0.0}
r = run([seg("seg_ok", "Hello there."), seg("seg_bad", "FAIL please"), seg("seg_quiet", "")])
check("one failed segment of two exits 1 with a count", r.returncode == 1 and "1 of 2 segments failed: seg_bad" in r.stderr, (r.returncode, r.stderr[-300:]))
check("no traceback", "Traceback" not in r.stderr, r.stderr[-300:])
tts = os.path.join(za, "tts")
check("the good segment is saved as an mp3", os.path.exists(os.path.join(tts, "seg_ok.mp3")) and open(os.path.join(tts, "seg_ok.mp3"), "rb").read().startswith(b"ID3"))
check("the error body is not saved as an mp3", not os.path.exists(os.path.join(tts, "seg_bad.mp3")))
try:
    man = json.load(open(os.path.join(tts, "tts-manifest.json")))
except Exception as e:
    man = e
check("the manifest lists only the good segment", isinstance(man, list) and [m["id"] for m in man] == ["seg_ok"], man)
check("the key went in the Authorization header", bool(seen) and all(a == "Bearer sk-test-secret" for _, a, _ in seen), seen[:1])
check("the empty-text segment (a silence beat) made no request", len(seen) == 2, len(seen))
check("no curl call (it would put the key on a command line)", not os.path.exists(log) or "curl" not in open(log).read(), open(log).read() if os.path.exists(log) else "")
n0 = len(seen)
r = run([seg("seg_00", "Hi."), seg("../evil", "Escape.")])
check("an id with ../ exits 1 before any request", r.returncode == 1 and "'../evil' must be letters" in r.stderr and len(seen) == n0, (r.returncode, r.stderr[-200:], len(seen) - n0))
check("an id with ../ writes nothing outside the tts dir", not os.path.exists(os.path.join(za, "evil.mp3")))
print("\n".join(results))
PYEND
mkdir -p "$TMP/tts-home"
printf '#!/bin/sh\necho "{\\"format\\": {\\"duration\\": \\"2.25\\"}}"\n' > "$TMP/tts-ffprobe"
mkdir -p "$TMP/tts-bin" && mv "$TMP/tts-ffprobe" "$TMP/tts-bin/ffprobe" && chmod +x "$TMP/tts-bin/ffprobe"
: > "$TMP/tts-curl-log"
res="$(python3 "$TMP/tts-harness.py" "$REC/generate-tts.py" "$TMP/tts-home" "$TMP/tts-bin:$TMP/stubs" "$TMP/tts-curl-log" 2>&1)" || true
n=0
while IFS= read -r line; do
  case "$line" in
    "PASS "*) ok "generate-tts.py: ${line#PASS }"; n=$((n + 1)) ;;
    "FAIL "*) bad "generate-tts.py: ${line#FAIL }"; n=$((n + 1)) ;;
  esac
done <<< "$res"
[[ "$n" -eq 10 ]] && ok "generate-tts.py: the harness ran all 10 checks" || bad "generate-tts.py: the harness ran all 10 checks" "ran $n; output: $(printf '%s' "$res" | tail -5)"

echo "mix-audio.py"
printf '{"tts_placement": []}' > "$ZA/integrated-timeline.json"
run_in "$PROJ" "$REC/mix-audio.py"
check "a timeline with no TTS placements exits 1 with a message" 1 "" 'No TTS segments'
rm -f "$ZA/integrated-timeline.json"
run_in "$PROJ" "$REC/mix-audio.py"
check "a missing integrated-timeline.json exits non-zero with a message" nonzero "" 'integrated-timeline.json'
no_traceback "a missing integrated-timeline.json gives a clean message, not a traceback"

# The fallback path: a fake ffmpeg fails the one-pass mix (amix of 3), then makes each
# fallback file, and fails the last step (merging audio and video, "-map 1:a") unless
# FAKE_MERGE_OK is set. A demo-final.mp4 from an earlier run is there before each run.
mkdir -p "$TMP/mix-bin"
cat > "$TMP/mix-bin/ffmpeg" <<'SHEND'
#!/bin/sh
case "$*" in
  *"amix=inputs=3"*) echo "fake: complex filter failed" >&2; exit 1 ;;
  *"-map 1:a"*) [ -n "$FAKE_MERGE_OK" ] || { echo "fake: merge failed" >&2; exit 1; } ;;
esac
for a in "$@"; do last="$a"; done
echo data > "$last"
SHEND
printf '#!/bin/sh\necho "{\\"format\\": {\\"duration\\": \\"9.5\\"}}"\n' > "$TMP/mix-bin/ffprobe"
chmod +x "$TMP/mix-bin/ffmpeg" "$TMP/mix-bin/ffprobe"
for i in 0 1 2; do echo mp3 > "$ZA/tts/mix-seg_$i.mp3"; done
printf 'video' > "$HOME_DIR/Desktop/demo-video-only.mp4"
cat > "$ZA/integrated-timeline.json" <<PYEND
{"tts_placement": [{"file": "$ZA/tts/mix-seg_0.mp3", "output_time": 0.3, "duration": 1.0},
                   {"file": "$ZA/tts/mix-seg_1.mp3", "output_time": 2.0, "duration": 1.0},
                   {"file": "$ZA/tts/mix-seg_2.mp3", "output_time": 4.0, "duration": 1.0}]}
PYEND
printf 'stale' > "$HOME_DIR/Desktop/demo-final.mp4"
run_in "$PROJ" env PATH="$TMP/mix-bin:$TMP/stubs:$PATH" "$REC/mix-audio.py"
check "a failed fallback merge exits 1 with a message" 1 "" 'merging the audio with the video failed'
case "$ERR" in *"Final output"*) bad "a failed fallback merge does not report a final output" "$ERR" ;; *) ok "a failed fallback merge does not report a final output" ;; esac
[[ ! -e "$HOME_DIR/Desktop/demo-final.mp4" ]] && ok "the stale demo-final.mp4 from an earlier run is removed" || bad "the stale demo-final.mp4 from an earlier run is removed" "still there: $(cat "$HOME_DIR/Desktop/demo-final.mp4")"
printf 'stale' > "$HOME_DIR/Desktop/demo-final.mp4"
run_in "$PROJ" env PATH="$TMP/mix-bin:$TMP/stubs:$PATH" FAKE_MERGE_OK=1 "$REC/mix-audio.py"
check "the fallback path with every step working: exit 0" 0 "" 'Final output'
[[ "$(cat "$HOME_DIR/Desktop/demo-final.mp4" 2>/dev/null)" == data ]] && ok "the fallback path writes a new demo-final.mp4" || bad "the fallback path writes a new demo-final.mp4" "$(cat "$HOME_DIR/Desktop/demo-final.mp4" 2>&1)"
rm -f "$HOME_DIR/Desktop/demo-final.mp4" "$HOME_DIR/Desktop/demo-video-only.mp4" "$ZA/integrated-timeline.json"

echo "render-timeline.py and the opencv scripts"
run_in "$PROJ" env PYTHONPATH="$TMP/nocv" "$REC/render-timeline.py"
check "render-timeline.py without opencv exits 1 and says what to install" 1 "" 'opencv-python numpy. Run install-deps.sh'
run_in "$PROJ" env PYTHONPATH="$TMP/nocv" "$REC/extract-frames.py" video.mp4 cursor.jsonl
check "extract-frames.py without opencv exits 1 and says what to install" 1 "" 'opencv-python. Run install-deps.sh'

echo "smart-zoom.py and cursor-tracker.py (opencv and Quartz blocked)"
# Not named as commands in SKILL.md (record.sh runs them), so their --help is checked here.
for name in smart-zoom.py cursor-tracker.py; do
  run_in "$PROJ" env PYTHONPATH="$TMP/nocv" "$REC/$name" --help
  check "$name --help exits 0 without opencv or Quartz" 0 'usage:'
done
SZ="$TMP/sz"
mkdir -p "$SZ"
printf '{"type": "header", "screen_w": 40, "screen_h": 20, "scale": 1, "fps": 30}\n' > "$SZ/header-only.jsonl"
run_in "$PROJ" env PYTHONPATH="$TMP/nocv" "$REC/smart-zoom.py" video.mp4 "$SZ/header-only.jsonl" -o out.mp4
check "smart-zoom.py: a cursor log with only a header exits 1 with a message" 1 "" 'has no cursor positions'
cat > "$SZ/mixed.jsonl" <<'PYEND'
{"type": "header", "screen_w": 40, "screen_h": 20, "scale": 1, "fps": 30}
{"t": 0.0, "x": 10, "y": 10}
{"app": "Safari", "x": 0, "y": 0, "w": 40, "h": 20, "type": "window", "t": 0.01}
{"t": 0.5, "x": 12, "y": 11, "click": "left"}
{"t": 1.0, "x": 20, "y": 15}
PYEND
res="$(PYTHONPATH="$TMP/nocv" python3 -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("sz", sys.argv[1])
sz = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sz)
h, pos, clicks = sz.load_cursor_log(sys.argv[2])
print([(p["x"], p["y"]) for p in pos], len(clicks))' "$REC/smart-zoom.py" "$SZ/mixed.jsonl" 2>&1)" || true
[[ "$res" == "[(10, 10), (20, 15)] 1" ]] && ok "smart-zoom.py: window lines are not read as cursor positions" || bad "smart-zoom.py: window lines are not read as cursor positions" "$res"
res="$(PYTHONPATH="$TMP/nocv" python3 -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("ct", sys.argv[1])
ct = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ct)
print(ct.get_active_window_bounds(2.0), ct.get_active_window_bounds(2.0))' "$REC/cursor-tracker.py" 2>"$TMP/ct-err")" || true
n_warn="$(grep -c 'cannot read the active window bounds' "$TMP/ct-err" || true)"
[[ "$res" == "None None" && "$n_warn" == 1 ]] && ok "cursor-tracker.py: a window-bounds failure is reported on stderr once" || bad "cursor-tracker.py: a window-bounds failure is reported on stderr once" "result '$res', warnings $n_warn: $(head -3 "$TMP/ct-err")"
if python3 -c 'import cv2, numpy' >/dev/null 2>&1 && command -v ffmpeg >/dev/null 2>&1; then
  # A real 2 s, 60-frame clip. A timeline whose last play segment ends at the end of the
  # trim (0 to 2.0 s) must render, not stop one frame short.
  RRH="$TMP/real-home"
  mkdir -p "$RRH/Desktop/zoom-analysis"
  if ffmpeg -y -hide_banner -loglevel error -f lavfi -i testsrc=duration=2:size=64x48:rate=30 -pix_fmt yuv420p \
      "$RRH/Desktop/screen-recording-20260315-084024-raw.mp4" </dev/null 2>/dev/null; then
    printf '{"trim": {"start": 0, "end": 2.0}, "events": []}' > "$RRH/Desktop/zoom-analysis/zoom-script.json"
    printf '{"output_duration": 2.0, "tts_placement": [], "timeline": [{"type": "play", "source_start": 0, "source_end": 2.0, "duration": 2.0}]}' > "$RRH/Desktop/zoom-analysis/integrated-timeline.json"
    run_in "$PROJ" env HOME="$RRH" PYTHONPATH="$(python3 -c 'import cv2,os;print(os.path.dirname(os.path.dirname(cv2.__file__)))')" "$REC/render-timeline.py"
    check "render-timeline.py with a real recording: a play that runs to the end of the trim exits 0" 0 "" 'Encoding complete: 60 frames'
  else
    skip "render-timeline.py with a real recording: ffmpeg could not make a test clip"
  fi
else
  skip "render-timeline.py with a real recording: needs opencv and ffmpeg"
fi

# The video scripts with the fake opencv (a 1 s, 30-frame "video") and a fake ffmpeg
# encoder that reads the frames and writes the output file.
echo "render-timeline.py and apply-zoom-script.py (fake opencv and encoder)"
mkdir -p "$TMP/enc-bin"
printf '#!/bin/sh\ncat > /dev/null\nfor a in "$@"; do last="$a"; done\necho video > "$last"\n' > "$TMP/enc-bin/ffmpeg"
chmod +x "$TMP/enc-bin/ffmpeg"
ENCENV="PATH=$TMP/enc-bin:$TMP/stubs:$PATH"
RTH="$TMP/rt-home"
RTZA="$RTH/Desktop/zoom-analysis"
mkdir -p "$RTZA"
printf '{"trim": {"start": 0, "end": 1}, "events": []}' > "$RTZA/zoom-script.json"
printf '{"output_duration": 1.6, "tts_placement": [], "timeline": [{"type": "play", "source_start": 0, "source_end": 0.5, "duration": 0.5}, {"type": "hold_narrate", "source_time": 0.5, "hold_duration": 1.0}, {"type": "hold_narrate", "source_time": 5.0, "hold_duration": 2.0}]}' > "$RTZA/integrated-timeline.json"
run_in "$PROJ" env "$ENCENV" HOME="$RTH" PYTHONPATH="$TMP/fakecv" "$REC/render-timeline.py"
check "render-timeline.py: a raw video that does not open exits 1 with a message" 1 "" 'cannot open the raw video'
printf 'FAKEVIDEO 30 40 20 30\n' > "$RTH/Desktop/screen-recording-20260315-084024-raw.mp4"
run_in "$PROJ" env "$ENCENV" HOME="$RTH" PYTHONPATH="$TMP/fakecv" "$REC/render-timeline.py"
check "render-timeline.py: a hold past the end of the video exits 1 and names it" 1 "" 'hold at source t=5.00s skipped'
case "$ERR" in *"Holds: 1 of 2 rendered"*) ok "render-timeline.py: prints holds rendered of planned" ;; *) bad "render-timeline.py: prints holds rendered of planned" "$(printf '%s' "$ERR" | tail -4)" ;; esac
printf '{"output_duration": 1.6, "tts_placement": [], "timeline": [{"type": "play", "source_start": 0, "source_end": 2.0, "duration": 0.5}]}' > "$RTZA/integrated-timeline.json"
run_in "$PROJ" env "$ENCENV" HOME="$RTH" PYTHONPATH="$TMP/fakecv" "$REC/render-timeline.py"
check "render-timeline.py: a play past the end of the video exits 1 with a short-read message" 1 "" 'no frame at source t=.*wrote [0-9]+ of 15 frames'
printf '{"output_duration": 1.5, "tts_placement": [], "timeline": [{"type": "play", "source_start": 0, "source_end": 0.5, "duration": 0.5}, {"type": "hold_narrate", "source_time": 0.5, "hold_duration": 1.0}]}' > "$RTZA/integrated-timeline.json"
run_in "$PROJ" env "$ENCENV" HOME="$RTH" PYTHONPATH="$TMP/fakecv" "$REC/render-timeline.py"
check "render-timeline.py: a timeline inside the video exits 0" 0 "" 'Holds: 1 of 1 rendered'
# A play segment that runs to the very end of the trim: the last frame must be a frame the video has.
printf 'FAKEVIDEO 60 40 20 30\n' > "$RTH/Desktop/screen-recording-20260315-084024-raw.mp4"
printf '{"trim": {"start": 0, "end": 2.0}, "events": []}' > "$RTZA/zoom-script.json"
printf '{"output_duration": 2.0, "tts_placement": [], "timeline": [{"type": "play", "source_start": 0, "source_end": 2.0, "duration": 2.0}]}' > "$RTZA/integrated-timeline.json"
run_in "$PROJ" env "$ENCENV" HOME="$RTH" PYTHONPATH="$TMP/fakecv" "$REC/render-timeline.py"
check "render-timeline.py: a play to the end of a 60-frame video exits 0 with all 60 frames" 0 "" 'Encoding complete: 60 frames'
printf '{"output_duration": 2.0, "tts_placement": [], "timeline": [{"type": "play", "source_start": 0, "source_end": 2.5, "duration": 2.0}]}' > "$RTZA/integrated-timeline.json"
run_in "$PROJ" env "$ENCENV" HOME="$RTH" PYTHONPATH="$TMP/fakecv" "$REC/render-timeline.py"
check "render-timeline.py: a play that reaches past the end of the video still exits 1 with a short read" 1 "" 'no frame at source t=.*wrote [0-9]+ of 60 frames'
printf '{"trim": {"start": 0, "end": 1}, "events": []}' > "$RTZA/zoom-script.json"
rm -f "$RTZA/integrated-timeline.json"
run_in "$PROJ" env "$ENCENV" HOME="$RTH" PYTHONPATH="$TMP/fakecv" "$REC/render-timeline.py"
check "render-timeline.py: a missing timeline exits 1 with a message" 1 "" 'input not found: .*integrated-timeline.json'
no_traceback "render-timeline.py: a missing timeline gives no traceback"

AZ="$TMP/az"
mkdir -p "$AZ"
printf 'FAKEVIDEO 30 40 20 30\n' > "$AZ/raw.mp4"
# An output name that starts with "-": ffmpeg must get it as ./-out.mp4, not as an option.
mkdir -p "$TMP/dash-enc"
printf '#!/bin/sh\ncat > /dev/null\nfor a in "$@"; do last="$a"; done\ncase "$last" in -*) echo "ffmpeg: Unrecognized option $last" >&2; exit 1;; esac\necho video > "$last"\n' > "$TMP/dash-enc/ffmpeg"
chmod +x "$TMP/dash-enc/ffmpeg"
printf '{"trim": {"start": 0, "end": 1}, "events": []}' > "$AZ/plain.json"
run_in "$AZ" env "PATH=$TMP/dash-enc:$TMP/stubs:$PATH" PYTHONPATH="$TMP/fakecv" "$REC/apply-zoom-script.py" "$AZ/raw.mp4" "$AZ/plain.json" "-o=-out.mp4" --resolution 40x20
check "apply-zoom-script.py: -o=-out.mp4 reaches ffmpeg as ./-out.mp4, exit 0" 0
[[ -f "$AZ/-out.mp4" ]] && ok "apply-zoom-script.py: the video is written to ./-out.mp4" || bad "apply-zoom-script.py: the video is written to ./-out.mp4" "$(ls "$AZ")"
printf 'junk\n' > "$AZ/bad.mp4"
printf '{"trim": {"start": 0, "end": 1}, "events": [], "hold_frames": [{"source_time": 0.955, "hold_duration": 0.2}, {"source_time": 0.96, "hold_duration": 0.2}, {"source_time": 0.97, "hold_duration": 0.2}]}' > "$AZ/same-frame.json"
run_in "$PROJ" env "$ENCENV" PYTHONPATH="$TMP/fakecv" "$REC/apply-zoom-script.py" "$AZ/raw.mp4" "$AZ/same-frame.json" -o "$AZ/out.mp4" --resolution 40x20
check "apply-zoom-script.py: three holds in the last frame, none on a frame time, all fire, exit 0" 0 "" 'Holds: 3 of 3 fired'
printf '{"trim": {"start": 0, "end": 2}, "events": [], "hold_frames": [{"source_time": 0.5, "hold_duration": 0.2}, {"source_time": 5.0, "hold_duration": 1.0}]}' > "$AZ/past-end.json"
run_in "$PROJ" env "$ENCENV" PYTHONPATH="$TMP/fakecv" "$REC/apply-zoom-script.py" "$AZ/raw.mp4" "$AZ/past-end.json" -o "$AZ/out.mp4" --resolution 40x20
check "apply-zoom-script.py: a hold past the end exits 1 and names it" 1 "" 'hold at source t=5.0s never fired'
case "$ERR" in *"Holds: 1 of 2 fired"*) ok "apply-zoom-script.py: prints holds fired of planned" ;; *) bad "apply-zoom-script.py: prints holds fired of planned" "$(printf '%s' "$ERR" | tail -4)" ;; esac
case "$ERR" in *"read 30 of 60 source frames"*) ok "apply-zoom-script.py: a trim end past the video is reported as a short read" ;; *) bad "apply-zoom-script.py: a trim end past the video is reported as a short read" "$(printf '%s' "$ERR" | tail -4)" ;; esac
run_in "$PROJ" env "$ENCENV" PYTHONPATH="$TMP/fakecv" "$REC/apply-zoom-script.py" "$AZ/bad.mp4" "$AZ/same-frame.json" -o "$AZ/out.mp4"
check "apply-zoom-script.py: a video that does not open exits 1 with a message" 1 "" 'cannot open'
skip "record.sh with a real screen: needs a screen, ffmpeg and Screen Recording permission"

echo "preview-timeline.py (fake opencv)"
PV="$TMP/pv proj"
mkdir -p "$PV/tts"
printf 'FAKEVIDEO 30 40 20 30\n' > "$PV/raw.mp4"
printf 'junk\n' > "$PV/bad.mp4"
printf '{"trim": {"start": 0, "end": 1}, "events": []}' > "$PV/zoom.json"
printf '{"timeline": [{"type": "play", "source_start": 0, "source_end": 0.5, "duration": 0.5}, {"type": "hold_narrate", "source_time": 9.0, "hold_duration": 1.0, "segments": [], "description": "late"}], "tts_placement": []}' > "$PV/timeline.json"
run_in "$PV" env PYTHONPATH="$TMP/fakecv" "$REC/preview-timeline.py" bad.mp4 zoom.json timeline.json tts --no-serve
check "a video that does not open exits 1 with a message" 1 "" 'cannot open the video bad.mp4'
run_in "$PV" env PYTHONPATH="$TMP/fakecv" "$REC/preview-timeline.py" raw.mp4 zoom.json timeline.json tts --no-serve
check "a hold past the end of the video: exit 0 with a warning" 0 "" '1 of 2 preview frames could not be read'
run_in "$PV" env PYTHONPATH="$TMP/nocv" "$REC/preview-timeline.py" raw.mp4 zoom.json timeline.json tts --no-serve
check "without opencv: exit 1 and says what to install" 1 "" 'opencv-python. Run install-deps.sh'

# The server, the HTML and the mp3 copy, driven through the module: a server on a free
# 127.0.0.1 port in a thread, and requests with chosen Host and Origin headers.
cat > "$TMP/pv-harness.py" <<'PYEND'
import http.client, importlib.util, json, os, sys, threading, time
spec = importlib.util.spec_from_file_location("pt", sys.argv[1])
pt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pt)
work = sys.argv[2]
out = os.path.join(work, "site")
tts = os.path.join(work, "tts")
os.makedirs(out, exist_ok=True)
os.makedirs(tts, exist_ok=True)
results = []
def check(name, cond, detail=""):
    results.append(("PASS " if cond else "FAIL ") + name + ("" if cond else " :: " + str(detail)))

try:
    server, token = pt.make_server(out, 0, "tok123")
except Exception as e:
    print("FAIL make_server exists and builds a server :: %r" % (e,))
    sys.exit(0)
host, port = server.server_address
check("the server listens on 127.0.0.1 only", host == "127.0.0.1", host)
open(os.path.join(out, "preview.html"), "w").write("<p>hi</p>")
threading.Thread(target=server.serve_forever, daemon=True).start()

def req(method, path, body=None, headers=None, host_header=None):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    c.putrequest(method, path, skip_host=True)
    c.putheader("Host", host_header or ("127.0.0.1:%d" % port))
    for k, v in (headers or {}).items():
        c.putheader(k, v)
    if body is not None:
        c.putheader("Content-Length", str(len(body)))
    c.endheaders()
    if body is not None:
        c.send(body)
    r = c.getresponse()
    data = r.read()
    return r.status, dict(r.getheaders()), data

st, h, d = req("GET", "/tok123/preview.html")
check("GET with the token serves the page", st == 200 and d == b"<p>hi</p>", (st, d[:40]))
st, _, _ = req("GET", "/preview.html")
check("GET without the token is refused (403)", st == 403, st)
st, _, _ = req("GET", "/wrong1/preview.html")
check("GET with a wrong token is refused (403)", st == 403, st)
st, _, _ = req("GET", "/tok123/preview.html", host_header="evil.example:%d" % port)
check("GET with a foreign Host header is refused (403, DNS rebinding)", st == 403, st)
fb = os.path.join(out, "feedback.json")
good = json.dumps([{"section": 0, "label": "HOLD", "feedback": "too fast"}]).encode()
jh = {"Content-Type": "application/json"}
st, _, _ = req("POST", "/feedback", good, jh)
check("POST without the token is refused (403)", st == 403, st)
st, _, _ = req("POST", "/tok123/feedback", good, dict(jh, Origin="http://evil.example"))
check("POST from another origin is refused (403)", st == 403, st)
st, _, _ = req("POST", "/tok123/feedback", good, {"Content-Type": "text/plain"})
check("POST that is not application/json is refused (415)", st == 415, st)
st, _, _ = req("POST", "/tok123/feedback", b"not json", jh)
check("POST of invalid JSON is refused (400)", st == 400, st)
st, _, _ = req("POST", "/tok123/feedback", b'{"a": 1}', jh)
check("POST of JSON that is not a list of objects is refused (400)", st == 400, st)
c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
c.putrequest("POST", "/tok123/feedback", skip_host=True)
c.putheader("Host", "127.0.0.1:%d" % port)
c.putheader("Content-Type", "application/json")
c.putheader("Content-Length", str(pt.MAX_FEEDBACK_BYTES + 1))
c.endheaders()
st = c.getresponse().status
check("POST larger than the cap is refused (413) before reading it", st == 413, st)
check("no refused POST wrote feedback.json", not os.path.exists(fb))
st, h, _ = req("POST", "/tok123/feedback", good, dict(jh, Origin="http://127.0.0.1:%d" % port))
check("POST with the token, JSON and our Origin is saved (200)", st == 200, st)
check("the reply has no Access-Control-Allow-Origin header", not any(k.lower() == "access-control-allow-origin" for k in h), h)
saved = json.load(open(fb)) if os.path.exists(fb) else None
check("feedback.json holds the posted list", saved == json.loads(good), saved)
server.shutdown()

# HTML: text from the JSON files is escaped. A regenerated mp3 is copied again.
open(os.path.join(tts, "seg_00.mp3"), "w").write("old")
json.dump([{"file": os.path.join(tts, "seg_00.mp3"), "text": "</div><script>alert(1)</script>"}],
          open(os.path.join(tts, "tts-manifest.json"), "w"))
timeline = [{"type": "hold_narrate", "source_time": 1.0, "hold_duration": 2.0, "segments": ["seg_00"],
             "description": "<img src=x onerror=alert(2)>"}]
placement = [{"file": os.path.join(tts, "seg_00.mp3"), "output_time": 0.3, "duration": 1.0}]
page = open(pt.generate_html(timeline, placement, ["frames/hold_00.jpg"], tts, out)).read()
check("a description with markup is escaped in the page", "<img src=x" not in page and "&lt;img src=x" in page)
check("narration text with markup is escaped in the page", "<script>alert(1)" not in page and "&lt;script&gt;alert(1)" in page)
check("the page posts feedback to a relative URL (under the token)", "fetch('feedback'" in page)
copy = os.path.join(out, "tts", "seg_00.mp3")
check("the mp3 is copied into the preview", open(copy).read() == "old")
time.sleep(0.05)
open(os.path.join(tts, "seg_00.mp3"), "w").write("new")
t = time.time() + 5
os.utime(os.path.join(tts, "seg_00.mp3"), (t, t))
pt.generate_html(timeline, placement, ["frames/hold_00.jpg"], tts, out)
check("a regenerated (newer) mp3 replaces the old copy", open(copy).read() == "new", open(copy).read())
print("\n".join(results))
PYEND
res="$(cd "$PV" && PYTHONPATH="$TMP/fakecv" python3 "$TMP/pv-harness.py" "$REC/preview-timeline.py" "$TMP/pv-work" 2>&1)" || true
n=0
while IFS= read -r line; do
  case "$line" in
    "PASS "*) ok "preview server: ${line#PASS }"; n=$((n + 1)) ;;
    "FAIL "*) bad "preview server: ${line#FAIL }"; n=$((n + 1)) ;;
  esac
done <<< "$res"
[[ "$n" -ge 20 ]] && ok "preview server: the harness ran all $n checks" || bad "preview server: the harness ran all checks" "ran $n; output: $(printf '%s' "$res" | tail -5)"

# ---------------------------------------------------------------------------
echo "task-manifest.sh (produce)"
for wf in full-video visual-only screenshots brand-update voiceover-only; do
  run_in "$PROJ" "$PRO/task-manifest.sh" "$wf"
  check "$wf exits 0" 0
  json_is "$wf is a JSON array of tasks, each with subject, activeForm and description" \
    'isinstance(d, list) and len(d) >= 1 and all(set(t) == {"subject","activeForm","description"} and all(isinstance(v, str) and v for v in t.values()) for t in d)'
  # The help says how many tasks each workflow has. Count them from the JSON.
  want="$(printf '%s' "$OUT" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))' 2>/dev/null || echo '?')"
  run_in "$PROJ" "$PRO/task-manifest.sh" --help
  got="$(printf '%s\n' "$OUT" | sed -n -E "s/^ +$wf +.*\(([0-9]+) tasks\).*/\1/p")"
  [[ "$got" == "$want" ]] && ok "the help says $wf has $want tasks" || bad "the help says $wf has $want tasks" "help says '$got'"
  # Any agent the manifest tells you to launch is a plugin agent type.
  run_in "$PROJ" "$PRO/task-manifest.sh" "$wf"
  bare="$(printf '%s' "$OUT" | grep -oE 'Launch [A-Za-z:_-]+' | grep -v 'Launch demo-video:' || true)"
  [[ -z "$bare" ]] && ok "$wf: every Launch line names demo-video:<agent>" || bad "$wf: every Launch line names demo-video:<agent>" "$bare"
  # An empty match passes the check above, so pin how many Launch lines each workflow has.
  n_launch="$(printf '%s' "$OUT" | grep -oE 'Launch demo-video:[A-Za-z-]+' | grep -c . || true)"
  case "$wf" in full-video) want_launch=2 ;; visual-only) want_launch=1 ;; *) want_launch=0 ;; esac
  [[ "$n_launch" == "$want_launch" ]] && ok "$wf: $want_launch Launch demo-video: line(s)" || bad "$wf: $want_launch Launch demo-video: line(s)" "found $n_launch"
  for t in $(printf '%s' "$OUT" | grep -oE 'Launch demo-video:[A-Za-z-]+' | sed 's/Launch demo-video://' | sort -u); do
    [[ -f "$AGENTS/$t.md" ]] && ok "$wf: agent $t exists" || bad "$wf: agent $t exists" "no agents/$t.md"
  done
done
run_in "$PROJ" "$PRO/task-manifest.sh" --list
check "--list names 5 workflows" 0 'voiceover-only'
[[ "$(printf '%s\n' "$OUT" | grep -c .)" == 5 ]] && ok "--list prints exactly 5 names" || bad "--list prints exactly 5 names" "$OUT"
run_in "$PROJ" "$PRO/task-manifest.sh" nope
check "an unknown workflow exits 2 with a message" 2 "" 'Unknown workflow: nope'
run_in "$PROJ" "$PRO/task-manifest.sh"
check "no workflow exits 2 with the usage" 2 "" 'Usage: task-manifest.sh'
usage_on_stderr "no workflow prints the usage on stderr, nothing on stdout"
run_in "$PROJ" "$PRO/task-manifest.sh" --help
check "--help exits 0 and shows usage" 0 'Usage: task-manifest.sh'

echo "scaffold-project.sh (produce)"
# The produce SKILL.md must show --name on scaffold-project.sh. A live run read the old text
# and told the user the script takes no name.
for opt in --name; do
  grep -E 'scripts/scaffold-project\.sh' "$SKILLS/produce/SKILL.md" | grep -qF -- "$opt" \
    && ok "produce SKILL.md shows $opt on the scaffold-project.sh command" \
    || bad "produce SKILL.md shows $opt on the scaffold-project.sh command" "no scaffold-project.sh line in SKILL.md has $opt"
done
SP="$TMP/work/my video"
run_in "$PROJ" "$PRO/scaffold-project.sh" "$SP" --skip-install --aspect 16:9
check "scaffolds into a directory with a space (--skip-install)" 0 'Project scaffolded'
for f in package.json remotion.config.ts tsconfig.json eslint.config.mjs src/index.css src/index.ts src/Root.tsx src/Composition.tsx; do
  [[ -f "$SP/$f" ]] && ok "scaffold wrote $f" || bad "scaffold wrote $f" "missing"
done
for d in src/scenes public/screenshots public/audio; do
  [[ -d "$SP/$d" ]] && ok "scaffold made $d/" || bad "scaffold made $d/" "missing"
done
for pattern in 'node_modules/' 'out/' 'public/screenshots/' 'public/audio/' '.env*'; do
  grep -Fxq -- "$pattern" "$SP/.gitignore" 2>/dev/null \
    && ok "scaffold .gitignore includes $pattern" \
    || bad "scaffold .gitignore includes $pattern" "missing pattern"
done
file_json_is "package.json is valid JSON, named after the directory, and does not name an old skill" "$SP/package.json" \
  'd["name"] == "my video" and "product-video-creation" not in d["description"] and "demo-video:produce" in d["description"] and "remotion" in d["dependencies"]'
has "--aspect 16:9 sets the width in Root.tsx" "$SP/src/Root.tsx" "width={1920}"
has "--aspect 16:9 sets the height in Root.tsx" "$SP/src/Root.tsx" "height={1080}"
before="$(cksum < "$SP/package.json")"
run_in "$PROJ" "$PRO/scaffold-project.sh" "$SP" --skip-install
check "an existing Remotion project is left alone, exit 0" 0 'already exists'
[[ "$(cksum < "$SP/package.json")" == "$before" ]] && ok "the existing project's package.json is unchanged" || bad "the existing project's package.json is unchanged" "checksum changed"
run_in "$PROJ" "$PRO/scaffold-project.sh" "$TMP/work/quoted" --skip-install --name 'a"b\c'
check "a quote and a backslash in --name: exits 0" 0
file_json_is "a quote and a backslash in --name still give valid JSON, with the name intact" "$TMP/work/quoted/package.json" 'd["name"] == "a\"b\\c"'
run_in "$PROJ" "$PRO/scaffold-project.sh" "$TMP/work/ctrl" --skip-install --name "$(printf 'a\tb\001c')"
check "a tab and a control character in --name: exits 0" 0
file_json_is "a tab and a control character in --name still give valid JSON, with the name intact" "$TMP/work/ctrl/package.json" 'd["name"] == "a\tb\x01c"'
# A name that starts with "-" must reach JSON.stringify as text. node used to read it as its own option.
for nm in '--version' '--import=data:text/javascript,console.log("NAME_"+"EXECUTED")' '-launch reel-'; do
  d="$TMP/work/dash-$(printf '%s' "$nm" | cksum | cut -d' ' -f1)"
  run_in "$PROJ" "$PRO/scaffold-project.sh" "$d" --skip-install --name "$nm"
  check "--name '$nm': exits 0" 0
  NM="$nm" file_json_is "--name '$nm' gives valid JSON with the name intact" "$d/package.json" 'd["name"] == __import__("os").environ["NM"]'
done
# A directory whose name starts with "-" (given as ./-dir) gives a project name that starts with "-".
(cd "$TMP/work" && cenv "$PRO/scaffold-project.sh" ./-dashdir --skip-install >/dev/null 2>&1) \
  && file_json_is "a project directory named -dashdir: the name is -dashdir" "$TMP/work/-dashdir/package.json" 'd["name"] == "-dashdir"' \
  || bad "a project directory named -dashdir: scaffolds" "exit non-zero"
# With --install the script runs npm install. A failing install must fail the script
# (a pipe to tail used to hide it), and a working one must be called once, in the project.
# Without --install it writes the files, installs nothing and says how to install (#371).
mkdir -p "$TMP/npm-fail" "$TMP/npm-ok"
printf '#!/bin/sh\necho "npm ERR! boom"\nexit 1\n' > "$TMP/npm-fail/npm"
printf '#!/bin/sh\necho "$PWD: npm $*" >> "%s/npm-ok-log"\necho added 1 package\n' "$TMP" > "$TMP/npm-ok/npm"
chmod +x "$TMP/npm-fail/npm" "$TMP/npm-ok/npm"
run_in "$PROJ" env PATH="$TMP/npm-ok:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/no-flag"
check "no --install: the files are written, exit 0" 0 'Would install: the npm packages pinned in'
case "$OUT" in *"Ask the user, then run again with --install."*) ok "no --install: it says to ask, then rerun with --install" ;; *) bad "no --install: it says to ask, then rerun with --install" "$OUT" ;; esac
[[ -f "$TMP/work/no-flag/package.json" && ! -e "$TMP/npm-ok-log" ]] && ok "no --install: package.json is written and npm never runs" || bad "no --install: package.json is written and npm never runs" "log: $(cat "$TMP/npm-ok-log" 2>/dev/null)"
run_in "$PROJ" env PATH="$TMP/npm-ok:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/no-flag"
check "no --install on an existing project: exit 0, says what it would install" 0 'Would install:'
[[ ! -e "$TMP/npm-ok-log" ]] && ok "no --install on an existing project: npm never runs" || bad "no --install on an existing project: npm never runs" "log: $(cat "$TMP/npm-ok-log")"
run_in "$PROJ" "$PRO/scaffold-project.sh" "$TMP/work/both" --install --skip-install
check "--install with --skip-install exits 2" 2 "" 'not both'
[[ ! -e "$TMP/work/both" ]] && ok "--install with --skip-install creates nothing" || bad "--install with --skip-install creates nothing" "directory exists"
file_json_is "package.json pins every dependency to an exact version (no latest, no ^ or ~)" "$TMP/work/no-flag/package.json" 'all(__import__("re").fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", v) for s in ("dependencies", "devDependencies") for v in d[s].values())'
file_json_is "lucide-react is pinned to 1.72.0" "$TMP/work/no-flag/package.json" 'd["dependencies"]["lucide-react"] == "1.72.0"'
run_in "$PROJ" env PATH="$TMP/npm-fail:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/npm-fails" --install
check "a failing npm install exits 1 and says so" 1 "" 'npm install failed'
case "$ERR" in *"npm ERR! boom"*) ok "a failing npm install shows the end of the npm output on stderr" ;; *) bad "a failing npm install shows the end of the npm output on stderr" "$ERR" ;; esac
mkdir -p "$TMP/work/npm-works"
printf 'custom/' > "$TMP/work/npm-works/.gitignore"
run_in "$PROJ" env PATH="$TMP/npm-ok:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/npm-works" --install
check "a working npm install exits 0" 0 'Project scaffolded'
[[ "$(cat "$TMP/npm-ok-log" 2>/dev/null)" == "$TMP/work/npm-works: npm install --no-audit --no-fund" ]] && ok "npm install ran once, inside the new project" || bad "npm install ran once, inside the new project" "log: $(cat "$TMP/npm-ok-log" 2>/dev/null)"
grep -Fxq 'custom/' "$TMP/work/npm-works/.gitignore" && grep -Fxq 'node_modules/' "$TMP/work/npm-works/.gitignore" \
  && ok "scaffold keeps existing .gitignore entries and adds its own" \
  || bad "scaffold keeps existing .gitignore entries and adds its own" "missing separate ignore entries"
# A .gitignore that is a symlink is refused before anything is written, and its target is untouched.
mkdir -p "$TMP/work/ig-link" "$TMP/work/ig-target"
printf 'target-line\n' > "$TMP/work/ig-target/outside"
ln -s "$TMP/work/ig-target/outside" "$TMP/work/ig-link/.gitignore"
run_in "$PROJ" env PATH="$TMP/npm-ok:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/ig-link" --skip-install
check "a symlinked .gitignore is refused with a message" 1 "" 'symlink'
[[ "$(cat "$TMP/work/ig-target/outside")" == target-line ]] \
  && ok "the symlinked .gitignore target is unchanged" || bad "the symlinked .gitignore target is unchanged" "$(cat "$TMP/work/ig-target/outside")"
[[ ! -e "$TMP/work/ig-link/package.json" ]] \
  && ok "a refused symlinked .gitignore leaves no scaffold files" || bad "a refused symlinked .gitignore leaves no scaffold files" "package.json was written"
# A rerun after a failed install finishes the install (the files exist from the first run).
rm -f "$TMP/npm-ok-log"
run_in "$PROJ" env PATH="$TMP/npm-ok:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/npm-fails" --install
check "a rerun after a failed npm install exits 0" 0 'already exists'
[[ "$(cat "$TMP/npm-ok-log" 2>/dev/null)" == "$TMP/work/npm-fails: npm install --no-audit --no-fund" ]] && ok "a rerun after a failed npm install runs npm install in the project" || bad "a rerun after a failed npm install runs npm install in the project" "log: $(cat "$TMP/npm-ok-log" 2>/dev/null)"
rm -f "$TMP/npm-ok-log"
run_in "$PROJ" env PATH="$TMP/npm-ok:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/npm-fails" --skip-install
check "a rerun with --skip-install exits 0" 0 'already exists'
[[ ! -e "$TMP/npm-ok-log" ]] && ok "a rerun with --skip-install runs no npm install" || bad "a rerun with --skip-install runs no npm install" "log: $(cat "$TMP/npm-ok-log")"
run_in "$PROJ" env PATH="$TMP/npm-fail:$TMP/stubs:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/npm-fails" --install
check "a rerun whose npm install fails again exits 1" 1 "" 'npm install failed'
# An existing project whose manifest floats (an old scaffold with "latest"): --install is refused
# before npm runs, and without --install the note names what floats and does not call it pinned.
OLD="$TMP/work/old-scaffold"
mkdir -p "$OLD"
: > "$OLD/remotion.config.ts"
sed 's/"lucide-react": "1.72.0"/"lucide-react": "latest"/' "$TMP/work/no-flag/package.json" > "$OLD/package.json"
grep -Fq '"lucide-react": "latest"' "$OLD/package.json" && ok "the old-scaffold fixture floats lucide-react" || bad "the old-scaffold fixture floats lucide-react" "sed did not change package.json"
rm -f "$TMP/npm-ok-log"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD" --install
check "an existing project with a floating version and --install: exit 1, naming lucide-react" 1 "" 'lucide-react@latest'
case "$ERR" in *'"lucide-react": "1.72.0"'*) ok "that refusal says how to pin it" ;; *) bad "that refusal says how to pin it" "$ERR" ;; esac
[[ ! -e "$TMP/npm-ok-log" ]] && ok "an existing project with a floating version and --install: npm is never called" || bad "an existing project with a floating version and --install: npm is never called" "$(cat "$TMP/npm-ok-log")"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD"
check "an existing project with a floating version, no --install: exit 0, names lucide-react as floating" 0 'lucide-react@latest'
case "$OUT" in *"packages pinned in"*) bad "a floating manifest is not called pinned" "$OUT" ;; *float*) ok "a floating manifest is not called pinned, and the note says float" ;; *) bad "the note says float" "$OUT" ;; esac
case "$OUT" in *"react@19.2.3"*) bad "the note lists only what floats" "$OUT" ;; *) ok "the note lists only what floats" ;; esac
[[ ! -e "$TMP/npm-ok-log" ]] && ok "no --install on a floating manifest: npm is never called" || bad "no --install on a floating manifest: npm is never called" "$(cat "$TMP/npm-ok-log")"
# A ^ range in devDependencies floats too.
sed 's/"typescript": "5.9.3"/"typescript": "^5.9.3"/' "$TMP/work/no-flag/package.json" > "$OLD/package.json"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD" --install
check "a ^ range in devDependencies floats: --install exit 1" 1 "" 'typescript@\^5\.9\.3'
# A floating version in optionalDependencies or peerDependencies counts too (direct dependencies).
for blk in optionalDependencies:lucide-react:latest peerDependencies:react:^19.2.3; do
  IFS=: read -r bkey bname bspec <<EOF_BLK
$blk
EOF_BLK
  node -e 'const fs=require("fs");const p=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));p[process.argv[2]]={[process.argv[3]]:process.argv[4]};fs.writeFileSync(process.argv[5],JSON.stringify(p,null,2));' -- "$TMP/work/no-flag/package.json" "$bkey" "$bname" "$bspec" "$OLD/package.json"
  rm -f "$TMP/npm-ok-log"
  run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD" --install
  check "a floating $bname@$bspec in $bkey and --install: exit 1, naming it" 1 "" "$bname@"
  [[ ! -e "$TMP/npm-ok-log" ]] && ok "a floating $bkey entry: npm is never called" || bad "a floating $bkey entry: npm is never called" "$(cat "$TMP/npm-ok-log")"
done
# A block that is not an object cannot be checked: refused, like unreadable JSON.
node -e 'const fs=require("fs");const p=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));p.peerDependencies="react";fs.writeFileSync(process.argv[2],JSON.stringify(p,null,2));' -- "$TMP/work/no-flag/package.json" "$OLD/package.json"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD" --install
check "a peerDependencies block that is not an object and --install: exit 1" 1 "" 'cannot check that the dependency versions are exact'
# A manifest that cannot be read is never called pinned: --install refuses it.
printf '{ not json' > "$OLD/package.json"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD" --install
check "an unreadable package.json and --install: exit 1, nothing installed" 1 "" 'cannot check that the dependency versions are exact'
rm -f "$OLD/package.json"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD" --install
check "a missing package.json and --install: exit 1, nothing installed" 1 "" 'cannot check that the dependency versions are exact'
[[ ! -e "$TMP/npm-ok-log" ]] && ok "an unreadable or missing package.json: npm is never called" || bad "an unreadable or missing package.json: npm is never called" "$(cat "$TMP/npm-ok-log")"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD"
check "a missing package.json, no --install: exit 0, says the versions were not checked" 0 'versions were not checked'
# An npm workspaces root: its member manifests are not checked. --install refuses before npm;
# without --install the note says so and does not call the manifest pinned.
node -e 'const fs=require("fs");const p=JSON.parse(fs.readFileSync(process.argv[1],"utf8"));p.workspaces=["packages/*"];fs.writeFileSync(process.argv[2],JSON.stringify(p,null,2));' -- "$TMP/work/no-flag/package.json" "$OLD/package.json"
rm -f "$TMP/npm-ok-log"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD" --install
check "a workspaces root and --install: exit 1, says the member manifests are not checked" 1 "" 'this project uses npm workspaces; its member manifests are not checked. Pin them and run npm install yourself.'
[[ ! -e "$TMP/npm-ok-log" ]] && ok "a workspaces root and --install: npm is never called" || bad "a workspaces root and --install: npm is never called" "$(cat "$TMP/npm-ok-log")"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$OLD"
check "a workspaces root, no --install: exit 0, the note says the member manifests are not checked" 0 'this project uses npm workspaces; its member manifests are not checked. Pin them and run npm install yourself.'
case "$OUT" in *"packages pinned in"*) bad "a workspaces root is not called pinned" "$OUT" ;; *) ok "a workspaces root is not called pinned" ;; esac
[[ ! -e "$TMP/npm-ok-log" ]] && ok "a workspaces root, no --install: npm is never called" || bad "a workspaces root, no --install: npm is never called" "$(cat "$TMP/npm-ok-log")"
# A fully pinned existing project with --install still runs npm once.
rm -f "$TMP/npm-ok-log"
run_in "$PROJ" env PATH="$TMP/npm-ok:$PATH" "$PRO/scaffold-project.sh" "$TMP/work/no-flag" --install
check "a fully pinned existing project with --install: exit 0" 0 'already exists'
[[ "$(cat "$TMP/npm-ok-log" 2>/dev/null)" == "$TMP/work/no-flag: npm install --no-audit --no-fund" ]] && ok "a fully pinned existing project with --install runs npm install once" || bad "a fully pinned existing project with --install runs npm install once" "log: $(cat "$TMP/npm-ok-log" 2>/dev/null)"
rm -f "$TMP/npm-ok-log"
run_in "$PROJ" "$PRO/scaffold-project.sh" "$TMP/work/bad-aspect" --skip-install --aspect 4:3
check "an unknown aspect ratio exits 2 with a message" 2 "" 'Unknown aspect ratio'
[[ ! -e "$TMP/work/bad-aspect" ]] && ok "an unknown aspect ratio creates nothing" || bad "an unknown aspect ratio creates nothing" "directory exists"
run_in "$PROJ" "$PRO/scaffold-project.sh" --skip-install
check "no project directory exits 2 with a message" 2 "" 'project directory is required'
usage_on_stderr "no project directory prints the usage on stderr, nothing on stdout"
for opt in --name --aspect; do
  run_in "$PROJ" "$PRO/scaffold-project.sh" "$TMP/work/x" "$opt"
  check "$opt with no value exits 2 with a message" 2 "" "Option $opt needs a value"
done
run_in "$PROJ" "$PRO/scaffold-project.sh" "$TMP/work/x" --name
check "--name with no value exits 2 with a message" 2 "" 'Option --name needs a value'
run_in "$PROJ" "$PRO/scaffold-project.sh" "$TMP/work/x" --bogus
check "an unknown option exits 2" 2 "" 'Unknown option: --bogus'

echo "generate-voiceover.sh (produce)"
run_in "$PROJ" "$PRO/generate-voiceover.sh" --list-voices --provider openai
check "--list-voices --provider openai exits 0" 0 'coral'
[[ "$(printf '%s\n' "$OUT" | grep -cE '^  [a-z]+ +- ')" == 13 ]] && ok "--list-voices lists 13 OpenAI voices" || bad "--list-voices lists 13 OpenAI voices" "$(printf '%s\n' "$OUT" | grep -cE '^  [a-z]+ +- ') listed"
# Every voice the script lists is in the voice table of SKILL.md.
for v in $(printf '%s\n' "$OUT" | sed -n -E 's/^  ([a-z]+) +- .*/\1/p'); do
  grep -Fq "| **$v** |" "$SKILLS/produce/SKILL.md" && ok "voice $v is in the SKILL.md voice table" || bad "voice $v is in the SKILL.md voice table" "missing"
done
run_in "$PROJ" "$PRO/generate-voiceover.sh" --list-voices --provider nope
check "--list-voices with an unknown provider exits 2 with a message" 2 "" 'Unknown provider: nope'
run_in "$PROJ" "$PRO/generate-voiceover.sh" --provider nope narration.json out
check "an unknown provider exits 2" 2 "" 'Unknown provider: nope'
run_in "$PROJ" "$PRO/generate-voiceover.sh" --provider openai
check "no script file and output dir exits 2 with a message" 2 "" 'script file and output directory are required'
usage_on_stderr "no script file prints the usage on stderr, nothing on stdout"
for opt in --provider --voice --model --instructions --speed; do
  run_in "$PROJ" "$PRO/generate-voiceover.sh" "$opt"
  check "$opt with no value exits 2 with a message" 2 "" "Option $opt needs a value"
done
run_in "$PROJ" "$PRO/generate-voiceover.sh" --provider openai missing.json "$TMP/work/audio"
check "a missing script file exits 1 with a message" 1 "" 'script file not found'
printf '[{"scene":"hook","text":"Hi."}]' > "$TMP/work/narration.json"
run_in "$PROJ" "$PRO/generate-voiceover.sh" --provider openai "$TMP/work/narration.json" "$TMP/work/audio"
check "openai with no OPENAI_API_KEY exits 1 with a message, before any request" 1 "" 'OPENAI_API_KEY not set'
run_in "$PROJ" "$PRO/generate-voiceover.sh" --voice
check "--voice with no value exits 2 with a message" 2 "" 'Option --voice needs a value'
run_in "$PROJ" "$PRO/generate-voiceover.sh" --speed 'fast' n.json out
check "a --speed that is not a number exits 2 with a message" 2 "" '--speed must be a number'

# The OpenAI path runs a JavaScript program that imports "openai". A fake openai package in
# the project's node_modules stands in for the real one: it logs each request and writes no
# network traffic. The program must find it from the project directory (an ESM file in /tmp
# could not), and every value must reach it as data, so quotes cannot break it.
echo "generate-voiceover.sh: the OpenAI program (fake openai package, needs node)"
if command -v node >/dev/null 2>&1; then
  GV="$TMP/gv proj"
  mkdir -p "$GV/node_modules/openai"
  printf '{"name":"openai","version":"0.0.0","main":"index.js"}\n' > "$GV/node_modules/openai/package.json"
  cat > "$GV/node_modules/openai/index.js" <<'JSEND'
const fs = require("fs");
class OpenAI {
  constructor() {
    this.audio = { speech: { create: async (req) => {
      fs.appendFileSync(process.env.FAKE_OPENAI_LOG, JSON.stringify(req) + "\n");
      if (process.env.FAKE_OPENAI_FAIL) throw new Error("fake API failure");
      return { arrayBuffer: async () => new TextEncoder().encode("fake mp3").buffer };
    } } };
  }
}
module.exports = OpenAI;
module.exports.default = OpenAI;
JSEND
  cat > "$GV/n.json" <<'JSEND'
[{"scene": "hook", "text": "It's \"here\"."},
 {"scene": "../up", "text": "Second.", "instructions": "Per-scene ${x} `y`"}]
JSEND
  INSTR='Say "hi" \ and $(touch pwned) '"'"'now'"'"
  run_in "$GV" env OPENAI_API_KEY=dummy FAKE_OPENAI_LOG="$TMP/openai-log" "$PRO/generate-voiceover.sh" \
    --provider openai --voice ash --speed 1.1 --instructions "$INSTR" n.json "out dir"
  check "openai: runs from the project dir and finds its openai package, exit 0" 0 'Generated 2 audio files'
  [[ -f "$GV/out dir/01-hook.mp3" ]] && ok "openai: wrote 01-hook.mp3" || bad "openai: wrote 01-hook.mp3" "missing; stderr: $(printf '%s' "$ERR" | head -3)"
  [[ -f "$GV/out dir/02----up.mp3" && ! -e "$GV/up.mp3" ]] && ok "openai: a scene name with ../ stays inside the output dir (02----up.mp3)" || bad "openai: a scene name with ../ stays inside the output dir" "$(ls "$GV/out dir" 2>&1)"
  [[ ! -e "$GV/pwned" ]] && ok "openai: \$(...) in --instructions is not run" || bad "openai: \$(...) in --instructions is not run" "pwned exists"
  if res="$(INSTR="$INSTR" python3 -c 'import json,os,sys
reqs = [json.loads(l) for l in open(sys.argv[1])]
want = os.environ["INSTR"]
ok = (len(reqs) == 2 and reqs[0]["instructions"] == want and reqs[1]["instructions"] == "Per-scene ${x} `y`"
      and reqs[0]["input"] == "It'"'"'s \"here\"." and reqs[0]["voice"] == "ash" and reqs[0]["speed"] == 1.1)
print("yes" if ok else reqs)' "$TMP/openai-log" 2>&1)" && [[ "$res" == yes ]]; then
    ok "openai: text, quotes, voice, speed and both kinds of instructions reach the API unchanged"
  else
    bad "openai: text, quotes, voice, speed and both kinds of instructions reach the API unchanged" "$res"
  fi
  run_in "$GV" env OPENAI_API_KEY=dummy FAKE_OPENAI_LOG="$TMP/openai-log" FAKE_OPENAI_FAIL=1 "$PRO/generate-voiceover.sh" \
    --provider openai n.json "out2"
  check "openai: an API failure exits 1 and names the scene" 1 "" '01-hook failed after 0 of 2'
  printf '{"scene": "hook", "text": "not a list"}' > "$GV/obj.json"
  run_in "$GV" env OPENAI_API_KEY=dummy FAKE_OPENAI_LOG="$TMP/openai-log" "$PRO/generate-voiceover.sh" --provider openai obj.json out3
  check "openai: a script file that is not a JSON array exits 1 with a message" 1 "" 'non-empty JSON array'
else
  skip "generate-voiceover.sh OpenAI program: node is not installed"
fi

# The macOS path runs `say` and `ffmpeg`. Stubs stand in for both: `say -v ?` lists two
# voices, and a call that makes audio copies the text file it was given.
echo "generate-voiceover.sh: the macOS path (stub say and ffmpeg, needs node)"
if command -v node >/dev/null 2>&1; then
  mkdir -p "$TMP/macos-stubs"
  cat > "$TMP/macos-stubs/say" <<'SHEND'
#!/bin/sh
if [ "$1" = "-v" ] && [ "$2" = "?" ]; then
  printf 'Samantha            en_US    # Hello! My name is Samantha.\n'
  printf 'Eddy (English (US)) en_US    # Hello! My name is Eddy.\n'
  exit 0
fi
out=""; in=""; text=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -f) in="$2"; shift 2 ;;
    -v) shift 2 ;;
    *) text="$1"; shift ;;
  esac
done
if [ -n "$in" ]; then cat "$in" >> "$SAY_LOG"; cp "$in" "$out"; else printf '%s' "$text" >> "$SAY_LOG"; printf '%s' "$text" > "$out"; fi
echo >> "$SAY_LOG"
SHEND
  cat > "$TMP/macos-stubs/ffmpeg" <<'SHEND'
#!/bin/sh
in=""; last=""
for a in "$@"; do last="$a"; done
while [ $# -gt 0 ]; do if [ "$1" = "-i" ]; then in="$2"; fi; shift; done
cp "$in" "$last"
SHEND
  chmod +x "$TMP/macos-stubs/say" "$TMP/macos-stubs/ffmpeg"
  MAC="$TMP/mac proj"
  mkdir -p "$MAC"
  printf '[{"scene":"hook","text":"-n starts with a dash"},{"scene":"cta","text":"Try it."}]' > "$MAC/n.json"
  : > "$TMP/say-log"
  run_in "$MAC" env PATH="$TMP/macos-stubs:$TMP/stubs:$PATH" SAY_LOG="$TMP/say-log" "$PRO/generate-voiceover.sh" \
    --provider macos --voice 'Eddy (English (US))' n.json audio
  check "macos: a voice name with spaces and parentheses works, exit 0" 0 'Generated 2 audio files'
  [[ "$(cat "$MAC/audio/01-hook.mp3" 2>/dev/null)" == "-n starts with a dash" && -f "$MAC/audio/02-cta.mp3" ]] \
    && ok "macos: each scene's text is spoken as text, even when it starts with -" || bad "macos: each scene's text is spoken as text" "$(ls "$MAC/audio" 2>&1)"
  : > "$TMP/say-log"
  run_in "$MAC" env PATH="$TMP/macos-stubs:$TMP/stubs:$PATH" SAY_LOG="$TMP/say-log" "$PRO/generate-voiceover.sh" \
    --provider macos --voice Nobody n.json audio
  check "macos: an unknown --voice exits 2 with a message" 2 "" 'unknown macOS voice: Nobody'
  [[ ! -s "$TMP/say-log" ]] && ok "macos: an unknown voice makes no audio" || bad "macos: an unknown voice makes no audio" "$(cat "$TMP/say-log")"
  printf '[{"scene":"hook","text":"Hi."},{"scene":"cta"}]' > "$MAC/notext.json"
  run_in "$MAC" env PATH="$TMP/macos-stubs:$TMP/stubs:$PATH" SAY_LOG="$TMP/say-log" "$PRO/generate-voiceover.sh" \
    --provider macos notext.json audio2
  check "macos: a scene with no text exits 1 with a message" 1 "" 'scene 2 has no "text"'
  if grep -q undefined "$TMP/say-log" || [[ -s "$TMP/say-log" ]]; then
    bad "macos: a scene with no text speaks nothing (not \"undefined\")" "$(cat "$TMP/say-log")"
  else
    ok "macos: a scene with no text speaks nothing (not \"undefined\")"
  fi
  printf '{"not": "a list"}' > "$MAC/obj.json"
  run_in "$MAC" env PATH="$TMP/macos-stubs:$TMP/stubs:$PATH" SAY_LOG="$TMP/say-log" "$PRO/generate-voiceover.sh" \
    --provider macos obj.json audio3
  check "macos: a script file that is not a JSON array exits 1 (no success line)" 1 "" 'non-empty JSON array'
  case "$OUT" in *Generated*) bad "macos: a bad script file prints no success line" "$OUT" ;; *) ok "macos: a bad script file prints no success line" ;; esac
else
  skip "generate-voiceover.sh macOS path: node is not installed"
fi

echo "capture-screenshots.sh (produce)"
run_in "$PROJ" "$PRO/capture-screenshots.sh"
check "no output directory exits 2 with a message" 2 "" 'output directory is required'
usage_on_stderr "no output directory prints the usage on stderr, nothing on stdout"
for opt in --url --shared-url --viewport --dpr --hide-selectors; do
  run_in "$PROJ" "$PRO/capture-screenshots.sh" "$opt"
  check "$opt with no value exits 2 with a message" 2 "" "Option $opt needs a value"
done
run_in "$PROJ" "$PRO/capture-screenshots.sh" --url
check "--url with no value exits 2 with a message" 2 "" 'Option --url needs a value'
run_in "$PROJ" "$PRO/capture-screenshots.sh" --bogus out
check "an unknown option exits 2" 2 "" 'Unknown option: --bogus'
run_in "$PROJ" "$PRO/capture-screenshots.sh" --flow-script x.mjs out
check "--flow-script is gone (it was never used): exit 2" 2 "" 'Unknown option: --flow-script'
run_in "$PROJ" "$PRO/capture-screenshots.sh" --viewport big out
check "a --viewport that is not WxH exits 2 with a message" 2 "" '--viewport must be WIDTHxHEIGHT'
skip "capture-screenshots.sh capture: needs Playwright, a browser and a running app"

# A fake playwright package in the project's node_modules stands in for the real one. Its
# browser logs each call and "screenshots" by writing the path. FAKE_PW_FAIL makes goto throw.
echo "capture-screenshots.sh and generate-voiceover.sh: a missing package (needs node)"
# With no playwright or openai in the project: exit 3 and install nothing without --install;
# with --install, one npm call for the exact pinned version, scripts off (#371).
if command -v node >/dev/null 2>&1; then
  NI="$TMP/no-pkg proj"
  mkdir -p "$NI" "$TMP/ni-bin"
  printf '#!/bin/sh\necho "npm $*" >> "$NI_LOG"\nexit 0\n' > "$TMP/ni-bin/npm"
  printf '#!/bin/sh\necho "npx $*" >> "$NI_LOG"\nexit 0\n' > "$TMP/ni-bin/npx"
  chmod +x "$TMP/ni-bin/npm" "$TMP/ni-bin/npx"
  printf '[{"scene":"hook","text":"Hi."}]' > "$NI/n.json"
  : > "$TMP/ni-log"
  run_in "$NI" env PATH="$TMP/ni-bin:$TMP/stubs:$PATH" NI_LOG="$TMP/ni-log" "$PRO/capture-screenshots.sh" shots
  check "capture: no playwright and no --install exits 3" 3 "" 'Would install: playwright@1.65.1'
  case "$ERR" in *"Ask the user, then run again with --install."*) ok "capture: says to ask, then rerun with --install" ;; *) bad "capture: says to ask, then rerun with --install" "$ERR" ;; esac
  run_in "$NI" env PATH="$TMP/ni-bin:$TMP/stubs:$PATH" NI_LOG="$TMP/ni-log" OPENAI_API_KEY=dummy "$PRO/generate-voiceover.sh" --provider openai n.json out
  check "voiceover: no openai package and no --install exits 3" 3 "" 'Would install: openai@7.57.0'
  [[ ! -s "$TMP/ni-log" ]] && ok "without --install neither script runs npm or npx" || bad "without --install neither script runs npm or npx" "$(cat "$TMP/ni-log")"
  run_in "$NI" env PATH="$TMP/ni-bin:$TMP/stubs:$PATH" NI_LOG="$TMP/ni-log" "$PRO/capture-screenshots.sh" shots --install
  check "capture --install: the stub installs nothing, so it still cannot load playwright: exit 1" 1 "" 'still cannot be loaded'
  grep -Fxq 'npm install --no-save --ignore-scripts --no-audit --no-fund playwright@1.65.1' "$TMP/ni-log" && ok "capture --install: npm installs playwright@1.65.1 with scripts off" || bad "capture --install: npm installs playwright@1.65.1 with scripts off" "$(cat "$TMP/ni-log")"
  grep -Fxq 'npx --no-install playwright install chromium' "$TMP/ni-log" && ok "capture --install: the browser comes from the installed playwright (npx --no-install)" || bad "capture --install: npx --no-install playwright install chromium" "$(cat "$TMP/ni-log")"
  : > "$TMP/ni-log"
  run_in "$NI" env PATH="$TMP/ni-bin:$TMP/stubs:$PATH" NI_LOG="$TMP/ni-log" OPENAI_API_KEY=dummy "$PRO/generate-voiceover.sh" --provider openai --install n.json out
  check "voiceover --install: the stub installs nothing: exit 1" 1 "" 'still cannot be loaded'
  grep -Fxq 'npm install --no-save --ignore-scripts --no-audit --no-fund openai@7.57.0' "$TMP/ni-log" && ok "voiceover --install: npm installs openai@7.57.0 with scripts off" || bad "voiceover --install: npm installs openai@7.57.0 with scripts off" "$(cat "$TMP/ni-log")"
else
  skip "capture-screenshots.sh and generate-voiceover.sh missing package: node is not installed"
fi

echo "capture-screenshots.sh: the capture program (fake playwright package, needs node)"
if command -v node >/dev/null 2>&1; then
  CS="$TMP/cs proj"
  mkdir -p "$CS/node_modules/playwright"
  printf '{"name":"playwright","version":"0.0.0","main":"index.js"}\n' > "$CS/node_modules/playwright/package.json"
  cat > "$CS/node_modules/playwright/index.js" <<'JSEND'
const fs = require("fs");
const log = (s) => fs.appendFileSync(process.env.FAKE_PW_LOG, s + "\n");
const page = {
  goto: async (url) => { log("goto " + url); if (process.env.FAKE_PW_FAIL) throw new Error("fake goto failure"); },
  waitForTimeout: async () => {},
  evaluate: async (fn, arg) => { if (arg !== undefined) log("hide " + arg); return { scrollHeight: 1, clientHeight: 1 }; },
  screenshot: async (o) => { fs.writeFileSync(o.path, "png"); log("shot " + o.path); },
};
// launch() resolves unless FAKE_PW_LAUNCH_MSG is set. With it, launch() rejects with that message
// until the file named by FAKE_PW_BROWSER exists (the fake npx creates it: the browser is "installed").
exports.chromium = {
  launch: async () => {
    const msg = process.env.FAKE_PW_LAUNCH_MSG;
    if (msg && !(process.env.FAKE_PW_BROWSER && fs.existsSync(process.env.FAKE_PW_BROWSER))) throw new Error(msg);
    return {
    newContext: async (o) => { log("ctx " + JSON.stringify(o)); return { newPage: async () => page }; },
    close: async () => log("close"),
    };
  },
};
JSEND
  : > "$TMP/pw-log"
  run_in "$CS" env FAKE_PW_LOG="$TMP/pw-log" "$PRO/capture-screenshots.sh" "shots dir" \
    --url 'http://localhost:5173/?q="x"&y=$(touch pwned)' --hide-selectors '.a,[data-x="1"]' --viewport 400x800 --dpr 3
  check "capture: runs from the project dir and finds its playwright package, exit 0" 0 'Done! Screenshots saved'
  [[ -f "$CS/shots dir/hero.png" ]] && ok "capture: wrote hero.png" || bad "capture: wrote hero.png" "stderr: $(printf '%s' "$ERR" | head -3)"
  grep -Fxq 'goto http://localhost:5173/?q="x"&y=$(touch pwned)' "$TMP/pw-log" && ok "capture: a URL with quotes and \$(...) reaches the browser unchanged" || bad "capture: a URL with quotes reaches the browser unchanged" "$(cat "$TMP/pw-log")"
  grep -Fxq 'hide .a,[data-x="1"]' "$TMP/pw-log" && ok "capture: selectors with quotes reach the page unchanged" || bad "capture: selectors with quotes reach the page unchanged" "$(cat "$TMP/pw-log")"
  grep -Fq '"viewport":{"width":400,"height":800},"deviceScaleFactor":3' "$TMP/pw-log" && ok "capture: --viewport and --dpr set the browser context" || bad "capture: --viewport and --dpr set the browser context" "$(grep ctx "$TMP/pw-log")"
  [[ ! -e "$CS/pwned" ]] && ok "capture: \$(...) in --url is not run" || bad "capture: \$(...) in --url is not run" "pwned exists"
  : > "$TMP/pw-log"
  run_in "$CS" env FAKE_PW_LOG="$TMP/pw-log" FAKE_PW_FAIL=1 "$PRO/capture-screenshots.sh" "shots2"
  check "capture: a failure in the browser exits 1 with a message" 1 "" 'screenshot capture failed: fake goto failure'
  [[ "$(tail -1 "$TMP/pw-log")" == close ]] && ok "capture: the browser is closed after a failure" || bad "capture: the browser is closed after a failure" "$(cat "$TMP/pw-log")"
  # Playwright's own error decides. Only "Executable doesn't exist at" means a missing browser.
  # The fake npx creates the browser file only when FAKE_NPX_MAKES is set.
  MISSING_MSG="Executable doesn't exist at /x/chrome-headless-shell"
  mkdir -p "$TMP/cs-bin"
  printf '#!/bin/sh\necho "npx $*" >> "$NI_LOG"\n[ -n "${FAKE_NPX_MAKES:-}" ] && : > "$FAKE_NPX_MAKES"\nexit 0\n' > "$TMP/cs-bin/npx"
  chmod +x "$TMP/cs-bin/npx"
  CSPATH="$TMP/cs-bin:$TMP/stubs:$PATH"
  : > "$TMP/ni-log"
  : > "$TMP/pw-log"
  run_in "$CS" env PATH="$CSPATH" NI_LOG="$TMP/ni-log" FAKE_PW_LOG="$TMP/pw-log" FAKE_PW_LAUNCH_MSG="$MISSING_MSG" "$PRO/capture-screenshots.sh" shots3
  check "capture: Playwright says the browser is missing, no --install: exit 3" 3 "" 'Would install: the Chromium browser for playwright \(npx --no-install playwright install chromium\)'
  case "$ERR" in *"Ask the user, then run again with --install."*) ok "capture: a missing browser says to ask, then rerun with --install" ;; *) bad "capture: a missing browser says to ask, then rerun with --install" "$ERR" ;; esac
  [[ ! -s "$TMP/ni-log" && ! -s "$TMP/pw-log" ]] && ok "capture: a missing browser without --install runs no npx and takes no screenshot" || bad "capture: a missing browser without --install runs no npx and takes no screenshot" "$(cat "$TMP/ni-log" "$TMP/pw-log")"
  run_in "$CS" env PATH="$CSPATH" NI_LOG="$TMP/ni-log" FAKE_PW_LOG="$TMP/pw-log" FAKE_PW_LAUNCH_MSG="$MISSING_MSG" FAKE_PW_BROWSER="$TMP/made-browser" FAKE_NPX_MAKES="$TMP/made-browser" "$PRO/capture-screenshots.sh" shots3 --install
  check "capture --install: a missing browser is installed, then the capture runs again: exit 0" 0 'Done! Screenshots saved'
  [[ "$(cat "$TMP/ni-log")" == "npx --no-install playwright install chromium" ]] && ok "capture --install: one npx --no-install playwright install chromium, and no npm" || bad "capture --install: one npx --no-install playwright install chromium, and no npm" "$(cat "$TMP/ni-log")"
  : > "$TMP/ni-log"
  run_in "$CS" env PATH="$CSPATH" NI_LOG="$TMP/ni-log" FAKE_PW_LOG="$TMP/pw-log" FAKE_PW_LAUNCH_MSG="$MISSING_MSG" FAKE_PW_BROWSER="$TMP/never-made" "$PRO/capture-screenshots.sh" shots3 --install
  check "capture --install: an install that leaves the browser missing: exit 1" 1 "" 'still missing after the install'
  case "$ERR" in *"Executable doesn't exist at /x/chrome-headless-shell"*) ok "capture --install: the real Playwright error is shown after a failed install" ;; *) bad "capture --install: the real Playwright error is shown after a failed install" "$ERR" ;; esac
  [[ "$(cat "$TMP/ni-log")" == "npx --no-install playwright install chromium" ]] && ok "capture --install: a still-missing browser gets exactly one install" || bad "capture --install: a still-missing browser gets exactly one install" "$(cat "$TMP/ni-log")"
  : > "$TMP/ni-log"
  run_in "$CS" env PATH="$CSPATH" NI_LOG="$TMP/ni-log" FAKE_PW_LOG="$TMP/pw-log" "$PRO/capture-screenshots.sh" shots3 --install
  check "capture --install: the browser is there already: exit 0" 0 'Done! Screenshots saved'
  [[ ! -s "$TMP/ni-log" ]] && ok "capture --install: a browser that is there is not reinstalled (no npx call)" || bad "capture --install: a browser that is there is not reinstalled (no npx call)" "$(cat "$TMP/ni-log")"
  # Any other launch failure is shown unchanged, exits 1 and never installs anything.
  for opt in "" "--install"; do
    : > "$TMP/ni-log"
    : > "$TMP/pw-log"
    run_in "$CS" env PATH="$CSPATH" NI_LOG="$TMP/ni-log" FAKE_PW_LOG="$TMP/pw-log" FAKE_PW_LAUNCH_MSG="spawn EACCES: permission denied" "$PRO/capture-screenshots.sh" shots4 $opt
    check "capture ${opt:-(no --install)}: a permission error is shown and exits 1" 1 "" 'spawn EACCES: permission denied'
    case "$ERR" in *"Would install"*|*"missing"*) bad "capture ${opt:-(no --install)}: a permission error is not called a missing browser" "$ERR" ;; *) ok "capture ${opt:-(no --install)}: a permission error is not called a missing browser" ;; esac
    [[ ! -s "$TMP/ni-log" ]] && ok "capture ${opt:-(no --install)}: a permission error never calls npx" || bad "capture ${opt:-(no --install)}: a permission error never calls npx" "$(cat "$TMP/ni-log")"
  done
else
  skip "capture-screenshots.sh capture program: node is not installed"
fi

echo "render-and-preview.sh (produce)"
for opt in --output --quality --frames; do
  run_in "$PROJ" "$PRO/render-and-preview.sh" "$opt"
  check "$opt with no value exits 2 with a message" 2 "" "Option $opt needs a value"
done
run_in "$PROJ" "$PRO/render-and-preview.sh" --bogus
check "an unknown option exits 2" 2 "" 'Unknown option: --bogus'
run_in "$PROJ" "$PRO/render-and-preview.sh" --no-open
check "no src/Root.tsx and no composition id exits 1 with a message, before lint" 1 "" 'Could not auto-detect composition ID'
skip "render-and-preview.sh render: needs a Remotion project, npm install and ffmpeg"

# A fake Remotion project: Root.tsx, and node_modules/.bin/eslint and tsc that exit with
# $FAKE_ESLINT_RC and $FAKE_TSC_RC. Fake npx (remotion render writes the output), ffprobe
# (prints nothing) and ffmpeg (exits $FAKE_FFMPEG_RC) come first on PATH.
RP="$TMP/rp proj"
mkdir -p "$RP/src" "$RP/node_modules/.bin" "$TMP/rp-bin"
printf '#!/bin/sh\necho "eslint ran"\nexit "${FAKE_ESLINT_RC:-0}"\n' > "$RP/node_modules/.bin/eslint"
printf '#!/bin/sh\nexit "${FAKE_TSC_RC:-0}"\n' > "$RP/node_modules/.bin/tsc"
printf '#!/bin/sh\nexit 0\n' > "$RP/node_modules/.bin/remotion"
chmod +x "$RP/node_modules/.bin/remotion"
printf '#!/bin/sh\necho "npx $*" >> "$RP_LOG"\n[ "$1" = --no-install ] && [ "$2" = remotion ] && [ "$3" = render ] && : > "$5"\nexit 0\n' > "$TMP/rp-bin/npx"
printf '#!/bin/sh\nexit 0\n' > "$TMP/rp-bin/ffprobe"
printf '#!/bin/sh\necho "ffmpeg: boom" >&2\nexit "${FAKE_FFMPEG_RC:-0}"\n' > "$TMP/rp-bin/ffmpeg"
chmod +x "$RP/node_modules/.bin/eslint" "$RP/node_modules/.bin/tsc" "$TMP/rp-bin/npx" "$TMP/rp-bin/ffprobe" "$TMP/rp-bin/ffmpeg"
RPENV="PATH=$TMP/rp-bin:$TMP/stubs:$PATH"
printf '<Composition id="Main" />\n<Composition id="Teaser" />\n' > "$RP/src/Root.tsx"
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" "$PRO/render-and-preview.sh" --no-open
check "two compositions and no id exits 1 and names both" 1 "" 'has 2 compositions: Main Teaser'
printf '<Composition id="Main" />\n' > "$RP/src/Root.tsx"
: > "$TMP/rp-log"
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" "$PRO/render-and-preview.sh" --no-open
check "one composition is auto-detected and rendered, exit 0" 0 'Auto-detected composition: Main'
grep -Fxq 'npx --no-install remotion render Main out/video.mp4' "$TMP/rp-log" && ok "the render runs the project's remotion with npx --no-install" || bad "the render runs the project's remotion with npx --no-install" "$(cat "$TMP/rp-log")"
mv "$RP/node_modules/.bin/remotion" "$TMP/rp-remotion.off"
: > "$TMP/rp-log"
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" "$PRO/render-and-preview.sh" --no-open
check "no remotion in node_modules/.bin: exit 1, names it" 1 "" 'remotion is not installed in this project'
[[ ! -s "$TMP/rp-log" ]] && ok "no remotion in node_modules/.bin: npx is never called" || bad "no remotion in node_modules/.bin: npx is never called" "$(cat "$TMP/rp-log")"
mv "$TMP/rp-remotion.off" "$RP/node_modules/.bin/remotion"
: > "$TMP/rp-log"
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" "$PRO/render-and-preview.sh" --no-open --output -dash.mp4
check "--output -dash.mp4 is not read as an option by dirname, exit 0" 0 'Rendering Main'
grep -Fq 'npx --no-install remotion render Main ./-dash.mp4' "$TMP/rp-log" && ok "--output -dash.mp4 reaches the render as ./-dash.mp4" || bad "--output -dash.mp4 reaches the render as ./-dash.mp4" "$(cat "$TMP/rp-log")"
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" FAKE_ESLINT_RC=1 "$PRO/render-and-preview.sh" --no-open
check "eslint exit 1 is reported as lint errors" 1 "" 'ESLint errors found'
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" FAKE_ESLINT_RC=2 "$PRO/render-and-preview.sh" --no-open
check "eslint exit 2 is reported as eslint not able to run" 1 "" 'ESLint could not run \(exit 2\)'
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" FAKE_TSC_RC=2 "$PRO/render-and-preview.sh" --no-open
check "tsc errors are reported as TypeScript errors" 1 "" 'TypeScript errors found'
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" FAKE_FFMPEG_RC=1 "$PRO/render-and-preview.sh" --no-open --contact-sheet
check "a failed contact sheet exits 1 with a message and the ffmpeg output" 1 "" 'contact sheet failed'
case "$ERR" in *"ffmpeg: boom"*) ok "a failed contact sheet shows the ffmpeg output" ;; *) bad "a failed contact sheet shows the ffmpeg output" "$ERR" ;; esac
mv "$RP/node_modules" "$RP/node_modules.off"
run_in "$RP" env "$RPENV" RP_LOG="$TMP/rp-log" "$PRO/render-and-preview.sh" --no-open
check "no eslint in the project is reported as not installed, not as lint errors" 1 "" 'eslint is not installed in this project'
mv "$RP/node_modules.off" "$RP/node_modules"

echo "fetch-music.sh (produce)"
# A fake curl, first on PATH. Every call appends "--call--" and its argv (one per line) to FM_LOG
# and its last argument (the URL) to FM_URLS. Answers come from the file FAKE_CHAIN, one line per
# call: "<code> <redirect_url>" (the line number is the call count). With no FAKE_CHAIN it answers
# FAKE_CODE (default 200). It writes FAKE_BODY to the -o file, and prints the -w answer only when
# -w was passed. FAKE_CURL_RC makes it fail.
FM="$TMP/fm proj"
mkdir -p "$FM/public/audio" "$TMP/fm-bin"
cat > "$TMP/fm-bin/curl" <<'SHEND'
#!/bin/sh
out=""
w=""
last=""
printf '%s\n' '--call--' >> "$FM_LOG"
for a in "$@"; do
  printf '%s\n' "$a" >> "$FM_LOG"
  [ "$last" = "-o" ] && out="$a"
  [ "$last" = "-w" ] && w="$a"
  last="$a"
done
printf '%s\n' "$last" >> "$FM_URLS"
n="$(cat "$FM_COUNT" 2>/dev/null || true)"
n=$(( ${n:-0} + 1 ))
printf '%s' "$n" > "$FM_COUNT"
code="${FAKE_CODE:-200}"
red=""
if [ -n "${FAKE_CHAIN:-}" ]; then
  line="$(sed -n "${n}p" "$FAKE_CHAIN")"
  code="${line%% *}"
  red="${line#* }"
  [ "$red" = "$line" ] && red=""
fi
[ -n "$out" ] && printf '%s' "${FAKE_BODY-ID3data}" > "$out"
[ -n "$w" ] && printf '%s %s' "$code" "$red"
exit "${FAKE_CURL_RC:-0}"
SHEND
chmod +x "$TMP/fm-bin/curl"
FMENV="PATH=$TMP/fm-bin:$TMP/stubs:$PATH"
fm_run() { # fm_run <url-file-content (printf format)> [env...]
  local content="$1"
  shift
  printf "$content" > "$FM/url.txt"
  rm -f "$FM/public/audio/bg-music-raw.mp3"
  : > "$TMP/fm-log"
  : > "$TMP/fm-urls"
  : > "$TMP/fm-count"
  run_in "$FM" env "$FMENV" FM_LOG="$TMP/fm-log" FM_URLS="$TMP/fm-urls" FM_COUNT="$TMP/fm-count" "$@" "$PRO/fetch-music.sh" --url-file url.txt --out public/audio/bg-music-raw.mp3
}
# fm_chain <line>...: write the scripted curl answers ("<code> <redirect_url>", one per call).
fm_chain() { printf '%s\n' "$@" > "$TMP/fm-chain"; }
# fm_adjacent <flag> <value>: the logged curl call has <value> right after <flag>.
fm_adjacent() { awk -v f="$1" -v v="$2" 'prev == f && $0 == v { found = 1 } { prev = $0 } END { exit !found }' "$TMP/fm-log"; }
# fm_every_call <label> [expected-calls]: the log holds one block per curl call, each starting with a
# "--call--" line. Every block must have -q as its first argument, --globoff, --proto =https and
# --max-redirs 0, and no -L, --location or short-option bundle holding L (for example -fsSL).
# Prints the failing reason and the call number; exits 1 when there is no call at all.
fm_every_call() {
  local label="$1" want="${2:-}" res
  res="$(awk '
    function finish(   i, bad) {
      if (n == 0) return
      calls++
      if (a[1] != "-q") print "call " calls ": -q is not argv[1] (it is " a[1] ")"
      globoff = 0; proto = 0; redirs = 0
      for (i = 1; i <= n; i++) {
        if (a[i] == "--globoff") globoff = 1
        if (a[i] == "--proto" && a[i+1] == "=https") proto = 1
        if (a[i] == "--max-redirs" && a[i+1] == "0") redirs = 1
        if (a[i] == "-L" || a[i] ~ /^--location/ || (a[i] ~ /^-[A-Za-z]+$/ && a[i] ~ /L/)) print "call " calls ": follows redirects (" a[i] ")"
      }
      if (!globoff) print "call " calls ": no --globoff"
      if (!proto) print "call " calls ": no --proto =https"
      if (!redirs) print "call " calls ": no --max-redirs 0"
      n = 0
    }
    $0 == "--call--" { finish(); next }
    { a[++n] = $0 }
    END { finish(); print "CALLS=" calls + 0 }
  ' "$TMP/fm-log")"
  local count="${res##*CALLS=}"
  res="${res%CALLS=*}"
  if [[ -n "$res" || "$count" == 0 || ( -n "$want" && "$count" != "$want" ) ]]; then
    bad "$label: every curl call has -q first, --globoff, --proto =https, --max-redirs 0 and no -L (calls: $count)" "$res$(tr '\n' ' ' < "$TMP/fm-log")"
  else
    ok "$label: every curl call has -q first, --globoff, --proto =https, --max-redirs 0 and no -L (calls: $count)"
  fi
}
fm_nothing_written() {
  if [[ -e "$FM/public/audio/bg-music-raw.mp3" ]] || ls -A "$FM/public/audio" | grep -q .; then
    bad "$1: nothing is written" "$(ls -A "$FM/public/audio")"
  else
    ok "$1: nothing is written"
  fi
}

fm_run 'https://assets.mixkit.co/music/738/738.mp3\n'
check "an allowed https URL downloads, exit 0" 0 'Downloaded: public/audio/bg-music-raw.mp3'
[[ "$(cat "$FM/public/audio/bg-music-raw.mp3" 2>/dev/null)" == ID3data ]] && ok "the download lands at --out" || bad "the download lands at --out" "missing or wrong"
# The values, not just the flags: an adjacent pair, so "--proto" cannot pass on a different value.
for pair in '--proto|=https' '--max-redirs|0' '--max-filesize|52428800' '--connect-timeout|20' '--max-time|300' '-w|%{http_code} %{redirect_url}'; do
  fm_adjacent "${pair%%|*}" "${pair#*|}" && ok "curl gets ${pair%%|*} ${pair#*|}" || bad "curl gets ${pair%%|*} ${pair#*|}" "$(tr '\n' ' ' < "$TMP/fm-log")"
done
# -q first: curl reads ~/.curlrc unless -q is its first argument (line 1 of the log is "--call--").
[[ "$(sed -n 2p "$TMP/fm-log")" == -q ]] && ok "curl's first argument is -q (no ~/.curlrc)" || bad "curl's first argument is -q (no ~/.curlrc)" "$(tr '\n' ' ' < "$TMP/fm-log")"
grep -Fxq -- --globoff "$TMP/fm-log" && ok "curl gets --globoff" || bad "curl gets --globoff" "$(tr '\n' ' ' < "$TMP/fm-log")"
grep -Eq -- '^-[a-zA-Z]*f[a-zA-Z]*$' "$TMP/fm-log" && ok "curl gets -f (an HTTP error fails the call)" || bad "curl gets -f" "$(tr '\n' ' ' < "$TMP/fm-log")"
for flag in -L --location --proto-redir; do
  grep -Fxq -- "$flag" "$TMP/fm-log" && bad "curl does not get $flag (the script follows redirects itself)" "found $flag" || ok "curl does not get $flag (the script follows redirects itself)"
done
fm_every_call "one download" 1
grep -Fxq 'https://assets.mixkit.co/music/738/738.mp3' "$TMP/fm-log" && ok "curl gets the URL as one argument" || bad "curl gets the URL as one argument" "$(cat "$TMP/fm-log")"
fm_run 'https://cdn.pixabay.com/download/audio/2022/05/27/audio_1808fbf07a.mp3?filename=calm-112191.mp3'
check "a pixabay CDN URL with a query and no trailing newline downloads, exit 0" 0 'Downloaded:'

# Each refusal: exit 1, curl never runs, nothing written.
while IFS='|' read -r label content; do
  fm_run "$content"
  check "refused: $label (exit 1)" 1 "" 'Error:'
  [[ ! -s "$TMP/fm-log" ]] && ok "refused: $label: curl is not run" || bad "refused: $label: curl is not run" "$(cat "$TMP/fm-log")"
  fm_nothing_written "refused: $label"
done <<'CASES'
http, not https|http://assets.mixkit.co/music/1/1.mp3\n
a host off the list|https://evil.example/a.mp3\n
an allowed host as user info|https://cdn.pixabay.com@evil.example/a.mp3\n
an allowed host as a prefix of another|https://cdn.pixabay.com.evil.example/a.mp3\n
an allowed host as a suffix of another|https://xcdn.pixabay.com/a.mp3\n
another port|https://cdn.pixabay.com:8443/a.mp3\n
an uppercase host|https://CDN.PIXABAY.COM/a.mp3\n
a trailing dot on the host|https://cdn.pixabay.com./a.mp3\n
a dollar sign|https://cdn.pixabay.com/$(id).mp3\n
a backtick|https://cdn.pixabay.com/`id`.mp3\n
a double quote|https://cdn.pixabay.com/a".mp3\n
a single quote|https://cdn.pixabay.com/a'.mp3\n
a space|https://cdn.pixabay.com/a b.mp3\n
a semicolon|https://cdn.pixabay.com/a;b.mp3\n
two lines|https://cdn.pixabay.com/a.mp3\nhttps://cdn.pixabay.com/b.mp3\n
two trailing newlines|https://cdn.pixabay.com/a.mp3\n\n
a carriage return|https://cdn.pixabay.com/a.mp3\r\n
a NUL byte|https://cdn.pixabay.com/a\000b.mp3\n
an empty file|
CASES

# Redirect chains. Every hop is checked before it is requested.
fm_chain '302 https://files.freemusicarchive.org/x/a.mp3' '301 https://cdn.pixabay.com/y/b.mp3' '200 '
fm_run 'https://assets.mixkit.co/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "allowed -> allowed -> 200: downloads, exit 0" 0 'Downloaded:'
[[ "$(cat "$FM/public/audio/bg-music-raw.mp3" 2>/dev/null)" == ID3data ]] && ok "a followed chain lands at --out" || bad "a followed chain lands at --out" "missing or wrong"
[[ "$(cat "$TMP/fm-urls")" == "$(printf '%s\n' https://assets.mixkit.co/a.mp3 https://files.freemusicarchive.org/x/a.mp3 https://cdn.pixabay.com/y/b.mp3)" ]] \
  && ok "a followed chain requests each hop, in order" || bad "a followed chain requests each hop, in order" "$(cat "$TMP/fm-urls")"
fm_chain '302 https://evil.example/a.mp3' '200 '
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect off the list: exit 1" 1 "" 'a redirect leads off the allowed hosts'
grep -Fq evil.example "$TMP/fm-urls" && bad "a redirect off the list: the off-list URL is never requested" "$(cat "$TMP/fm-urls")" || ok "a redirect off the list: the off-list URL is never requested"
[[ "$(grep -c . "$TMP/fm-urls")" == 1 ]] && ok "a redirect off the list: curl ran once" || bad "a redirect off the list: curl ran once" "$(cat "$TMP/fm-urls")"
fm_nothing_written "a redirect off the list"
fm_chain '302 http://cdn.pixabay.com/a.mp3' '200 '
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect to http: exit 1" 1 "" 'a redirect leads off the allowed hosts'
grep -Fq 'http://' "$TMP/fm-urls" && bad "a redirect to http: it is never requested" "$(cat "$TMP/fm-urls")" || ok "a redirect to http: it is never requested"
fm_nothing_written "a redirect to http"
fm_chain '302 https://cdn.pixabay.com@evil.example/a.mp3' '200 '
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect with an allowed host as user info: exit 1" 1 "" 'a redirect leads off the allowed hosts'
grep -Fq evil.example "$TMP/fm-urls" && bad "a redirect with user info: it is never requested" "$(cat "$TMP/fm-urls")" || ok "a redirect with user info: it is never requested"
fm_nothing_written "a redirect with user info"
fm_chain '302 /relative/path.mp3' '200 '
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect with no host: exit 1" 1 "" 'a redirect leads off the allowed hosts'
fm_chain '302 ' '200 '
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect with no Location: exit 1" 1 "" 'a redirect leads off the allowed hosts'
fm_chain '302 https://cdn.pixabay.com/1' '302 https://cdn.pixabay.com/2' '302 https://cdn.pixabay.com/3' '302 https://cdn.pixabay.com/4' '302 https://cdn.pixabay.com/5' '200 '
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "5 redirects then 200: downloads, exit 0" 0 'Downloaded:'
fm_every_call "a chain of 6 calls" 6
fm_chain '302 https://cdn.pixabay.com/1' '302 https://cdn.pixabay.com/2' '302 https://cdn.pixabay.com/3' '302 https://cdn.pixabay.com/4' '302 https://cdn.pixabay.com/5' '302 https://cdn.pixabay.com/6' '200 '
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "6 redirects: exit 1" 1 "" 'more than 5 redirects'
[[ "$(grep -c . "$TMP/fm-urls")" == 6 ]] && ok "6 redirects: curl ran 6 times, not 7" || bad "6 redirects: curl ran 6 times, not 7" "$(cat "$TMP/fm-urls")"
fm_nothing_written "6 redirects"
fm_chain '302 https://cdn.pixabay.com/dl/a,b.mp3?sig=a,b;c=d&e=f%2B' '200 '
fm_run 'https://assets.mixkit.co/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect to an allowed host with a comma and ; in the path and query: downloads" 0 'Downloaded:'
grep -Fxq 'https://cdn.pixabay.com/dl/a,b.mp3?sig=a,b;c=d&e=f%2B' "$TMP/fm-urls" && ok "that redirect URL reaches curl as one argument, unchanged" || bad "that redirect URL reaches curl as one argument, unchanged" "$(cat "$TMP/fm-urls")"
# A redirect URL that holds shell syntax ($(>PWNED) has no space, so it passes the hop check) must
# arrive as one argument, byte for byte, and must never run. A script that put the hop URL into
# eval would create PWNED.
rm -f "$FM/PWNED" "$TMP/PWNED"
fm_chain '302 https://cdn.pixabay.com/dl/$(>PWNED)`>PWNED`a.mp3' '200 '
fm_run 'https://assets.mixkit.co/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect URL holding \$( ) and backticks (no space): downloads" 0 'Downloaded:'
grep -Fxq 'https://cdn.pixabay.com/dl/$(>PWNED)`>PWNED`a.mp3' "$TMP/fm-urls" && ok "that redirect URL reaches curl byte for byte" || bad "that redirect URL reaches curl byte for byte" "$(cat "$TMP/fm-urls")"
[[ ! -e "$FM/PWNED" && ! -e "$PWD/PWNED" ]] && ok "shell syntax in a redirect URL is never run (no PWNED file)" || bad "shell syntax in a redirect URL is never run (no PWNED file)" "PWNED exists"
# { } and [ ] in a hop URL are sent literally, as one request (curl would otherwise expand them).
fm_chain '302 https://cdn.pixabay.com/dl/{a,b}/[1-2].mp3' '200 '
fm_run 'https://assets.mixkit.co/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect URL with {a,b} and [1-2]: downloads" 0 'Downloaded:'
fm_every_call "a redirect URL with {a,b} and [1-2]" 2
[[ "$(grep -c . "$TMP/fm-urls")" == 2 ]] && ok "a redirect URL with {a,b} and [1-2]: exactly one more request" || bad "a redirect URL with {a,b} and [1-2]: exactly one more request" "$(cat "$TMP/fm-urls")"
grep -Fxq 'https://cdn.pixabay.com/dl/{a,b}/[1-2].mp3' "$TMP/fm-urls" && ok "a redirect URL with {a,b} and [1-2]: logged byte for byte" || bad "a redirect URL with {a,b} and [1-2]: logged byte for byte" "$(cat "$TMP/fm-urls")"
grep -Fxq -- --globoff "$TMP/fm-log" && ok "a redirect URL with {a,b} and [1-2]: --globoff is in argv" || bad "a redirect URL with {a,b} and [1-2]: --globoff is in argv" "$(tr '\n' ' ' < "$TMP/fm-log")"
fm_chain '302 https://cdn.pixabay.com/a b.mp3' '200 '
fm_run 'https://assets.mixkit.co/a.mp3\n' FAKE_CHAIN="$TMP/fm-chain"
check "a redirect URL with a space: exit 1" 1 "" 'a redirect leads off the allowed hosts'
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CODE=204
check "an answer other than 200 or a redirect: exit 1" 1 "" 'answered 204'
fm_nothing_written "an answer other than 200"
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CODE=302
check "a redirect with no URL: exit 1" 1 "" 'a redirect leads off the allowed hosts'
fm_nothing_written "a redirect with no URL"
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_CURL_RC=22
check "curl failing: exit 1" 1 "" 'download failed'
fm_nothing_written "curl failing"
fm_run 'https://cdn.pixabay.com/a.mp3\n' FAKE_BODY=
check "an empty download: exit 1" 1 "" 'download is empty'
fm_nothing_written "an empty download"
ln -s url.txt "$FM/link.txt"
run_in "$FM" env "$FMENV" FM_LOG="$TMP/fm-log" "$PRO/fetch-music.sh" --url-file link.txt --out public/audio/x.mp3
check "a symlinked URL file is refused" 1 "" 'symlink'
# --out that is a directory: refused, and nothing is dropped in or beside it.
printf 'https://cdn.pixabay.com/a.mp3\n' > "$FM/url.txt"
: > "$TMP/fm-log"
run_in "$FM" env "$FMENV" FM_LOG="$TMP/fm-log" FM_URLS="$TMP/fm-urls" FM_COUNT="$TMP/fm-count" "$PRO/fetch-music.sh" --url-file url.txt --out public/audio
check "--out that is a directory: exit 1" 1 "" 'not a regular file'
[[ ! -s "$TMP/fm-log" ]] && ok "--out that is a directory: curl is not run" || bad "--out that is a directory: curl is not run" "$(cat "$TMP/fm-log")"
[[ -z "$(ls -A "$FM/public/audio")" && "$(ls -A "$FM/public")" == audio ]] && ok "--out that is a directory: no file or hidden temp file is left in or beside it" || bad "--out that is a directory: no file or hidden temp file is left in or beside it" "$(ls -A "$FM/public" "$FM/public/audio")"
run_in "$FM" env "$FMENV" FM_LOG="$TMP/fm-log" "$PRO/fetch-music.sh" --url-file url.txt
check "no --out exits 2 with the usage" 2 "" 'Usage:'
run_in "$FM" env "$FMENV" FM_LOG="$TMP/fm-log" "$PRO/fetch-music.sh" --url-file
check "--url-file with no value exits 2" 2 "" 'Option --url-file needs a value'
echo "installs are asked for, not assumed (#371)"
# The docs and scripts are checked as a golden list of LINES, not parsed: tests/doc-commands.py
# keeps every line, wherever it sits (inside or outside a fence, in a quote, a list, HTML or an
# indented block), that has a keyword such as .sh, pip, npm, npx, curl, --install, http.server. The
# list is compared with tests/doc-commands.golden. Any difference fails: a person reads each changed
# row before the golden file is updated. A line that is not in the list cannot be missed by a parser.
GOLDEN="$HERE/doc-commands.golden"
EXTRACT="$HERE/doc-commands.py"
DC_REGEN="python3 -I plugins/demo-video/tests/doc-commands.py --write"
dc_extract() {
  python3 -I "$EXTRACT" --root "$ROOT" "$@"
}
if dc_extract > "$TMP/doc-commands.now" 2> "$TMP/doc-commands.err"; then
  if diff -u "$GOLDEN" "$TMP/doc-commands.now" > "$TMP/doc-commands.diff"; then
    ok "the shell commands in the docs and scripts match doc-commands.golden"
  else
    bad "the shell commands in the docs and scripts match doc-commands.golden" "A line that looks like a shell command or an install changed. Review every changed row against the #366/#371 rules (no untrusted text typed into a command, no --install without asking, no unpinned package), then regenerate the golden file with: $DC_REGEN   $(head -12 "$TMP/doc-commands.diff" | tr '\n' '~')"
  fi
else
  bad "the shell commands in the docs and scripts match doc-commands.golden" "the extractor failed: $(cat "$TMP/doc-commands.err")"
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
# No Markdown row that starts like a command (a script path, npx, npm, pip, python3) has --install,
# and no row is a bare --install continuation line.
bad_lines="$(awk -F'\t' '$1 ~ /\.md$/ && $2 ~ /(^|[ ])--install([ ]|$)/ && ($2 ~ /^[ ]*("\$\{CLAUDE_SKILL_DIR\}|\$ |npx|npm|pip|python3?|bash|sh |\.\/)/ || $2 ~ /^[ ]*--install/) { print }' "$GOLDEN")"
[[ -z "$bad_lines" ]] && ok "no Markdown command row in the golden file passes --install" || bad "no Markdown command row in the golden file passes --install" "$bad_lines"
# No Markdown row types text into say, or puts text after --instructions (a <placeholder> is fine).
bad_lines="$(awk -F'\t' -v q="'" '$1 ~ /\.md$/ && ($2 ~ ("(^|[^A-Za-z])say +[-\"" q "]") || $2 ~ /--instructions +[^< ]/) { print }' "$GOLDEN")"
[[ -z "$bad_lines" ]] && ok "no Markdown row in the golden file has say with text or --instructions with text" || bad "no Markdown row in the golden file has say with text or --instructions with text" "$bad_lines"
grep -Fq -- '--summary "' "$GOLDEN" && bad "no golden line has --summary \"" "found" || ok "no golden line has --summary \""
grep -F -- '--reason "' "$GOLDEN" | grep -Fv -- '--reason "404 not found"' | grep -q . && bad "no golden line has --reason \"" "found" || ok "no golden line has --reason \""
# Every http.server row is either a Python import or use inside a *.py source that binds 127.0.0.1,
# or a command with --bind 127.0.0.1.
bad_lines="$(grep -F 'http.server' "$GOLDEN" | grep -Fv -- '--bind 127.0.0.1' | grep -Ev "^[^${TAB}]*\.py${TAB}.*(import http\.server|http\.server\.SimpleHTTPRequestHandler|http\.server\.HTTPServer\(\(\"127\.0\.0\.1\")" || true)"
[[ -z "$bad_lines" ]] && ok "every http.server row in the golden file binds 127.0.0.1" || bad "every http.server row in the golden file binds 127.0.0.1" "$bad_lines"
# Positive controls: rows come from *.py and *.sh sources and from the Markdown, not only one kind.
[[ "$(grep -cE "^[^${TAB}]*\.py${TAB}" "$GOLDEN")" -ge 1 ]] && ok "the golden file has at least one row from a *.py source (positive control)" || bad "the golden file has at least one row from a *.py source (positive control)" "none"
[[ "$(grep -cE "^[^${TAB}]*\.sh${TAB}" "$GOLDEN")" -ge 1 ]] && ok "the golden file has at least one row from a *.sh source (positive control)" || bad "the golden file has at least one row from a *.sh source (positive control)" "none"
[[ "$(grep -cE "^[^${TAB}]*\.md${TAB}" "$GOLDEN")" -ge 1 ]] && ok "the golden file has at least one row from a Markdown file (positive control)" || bad "the golden file has at least one row from a Markdown file (positive control)" "none"
for f in "$SKILLS/record/SKILL.md" "$SKILLS/produce/SKILL.md"; do
  has "$(basename "$(dirname "$f")") SKILL.md says to ask the user before --install" "$f" 'Ask the user, then run again with `--install` only after they say yes'
  has "$(basename "$(dirname "$f")") SKILL.md forbids adding --install unasked" "$f" 'Never add `--install` on your own'
done
echo "narrator: text goes through a file, never the command line (#366)"
lacks "the narrator does not type text into say" "$AGENTS/product-video-narrator.md" 'say -v'
lacks "the narrator has no inline Node TTS program" "$AGENTS/product-video-narrator.md" 'import OpenAI'
lacks "the narrator puts no --instructions on the command line" "$AGENTS/product-video-narrator.md" '--instructions'
has "the narrator runs the generate-voiceover.sh path it is given" "$AGENTS/product-video-narrator.md" '"<generateVoiceover>" narration.json'
has "the narrator never passes --install" "$AGENTS/product-video-narrator.md" 'Never pass `--install` yourself'
has "produce SKILL.md passes the narrator the generate-voiceover.sh path" "$SKILLS/produce/SKILL.md" 'as `generateVoiceover`'
lacks "the music curator returns no shell command" "$AGENTS/product-video-music-curator.md" 'downloadCommand'
has "the music curator returns downloadUrl" "$AGENTS/product-video-music-curator.md" '"downloadUrl"'
has "produce SKILL.md downloads the track with fetch-music.sh" "$SKILLS/produce/SKILL.md" 'scripts/fetch-music.sh" --url-file'

# ---------------------------------------------------------------------------
echo "nothing started an install or a request"
# The stubs log each unexpected call.
if [[ -s "$STUB_LOG" ]]; then
  bad "no unexpected installer or network command was called" "$(head -3 "$STUB_LOG")"
else
  ok "no unexpected installer or network command was called"
fi

echo
echo "passed: $PASS  failed: $FAIL  skipped: $SKIPPED"
[[ "$FAIL" -eq 0 ]]
