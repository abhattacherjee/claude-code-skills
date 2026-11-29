#!/usr/bin/env bash
set -euo pipefail

# test-sync-hygiene.sh — Regression harness for sync-monorepo.sh's monorepo
# hygiene fixes (issue #74). Five defects are locked in here:
#
#   1. discover_skills() treated every top-level monorepo directory as a skill,
#      so non-skill directories (docs/, build/) entered the sync loop and
#      produced spurious "ERROR: no SKILL.md" lines. Both directory-scan sites
#      now pipe through filter_skill_candidates() — the plain scan AND the
#      `--add` branch's `existing=` scan, which is why this harness makes a
#      second sync invocation with --add.
#   2. The plugin auto-build stage built into ./build/<name> in the *caller's*
#      cwd, leaving an untracked build tree behind that the script's own
#      "Next steps: git add -A" banner would then commit. It now builds into a
#      mktemp -d stage removed by an EXIT trap.
#   3. Neither the repo's .gitignore nor the .gitignore template sync-monorepo.sh
#      writes into a freshly --init-ed monorepo listed build/.
#   4. The CHANGELOG stage read its first entry through `echo … | head -1`,
#      which takes EPIPE on a large CHANGELOG (see the fixture note below).
#   5. An empty skill list printed "Skills to sync (1):" and a bare "  - "
#      bullet, because `echo ""` still emits a newline for `wc -l` to count.
#
# The original #74 regressions were verified by reverting each fix in a
# scratch copy and pointing SYNC_SCRIPT at it. Later sections also include
# positive controls. The #94 cases require a refusal in preview before they
# exercise the same input with writes enabled.
#
#   6. All three name-emitting sites in discovery used `echo`, which consumes a
#      leading -n/-e/-E as its own option. filter_skill_candidates dropped such a
#      directory with no SKIP line — the one thing an announcing filter must not
#      do — while `--skills -n` synced nothing and still exited 0, and `--add -n`
#      into a monorepo with no skills yet emitted nothing, so the trailing
#      `grep -v '^$'` exited 1 and killed the run with an empty stderr. All three
#      now emit through `printf`, and each has its own sync run below.
#   7. `--add -n`'s fix above cured the cause (echo eating the argument) but not
#      the shape: any ADD_SKILL that reduces to nothing after comma-splitting
#      (the literal argument `,` is the simplest case) still leaves the same
#      trailing `grep -v '^$'` with nothing to match, so it still exits 1 and
#      still kills the run under `set -e` with an empty stderr. discover_skills()
#      now detects an empty combined result itself and exits with a message
#      naming the offending argument, rather than letting grep's exit code
#      propagate unexplained. `--skills ,` was checked for the same shape and
#      does not have it — with no `--add`, an empty result there is just the
#      ordinary "0 skills to sync" case (defect 5) and exits 0 by design.
#
#   8. The plugin auto-build ran prepare-plugin.sh under `>/dev/null 2>&1` and,
#      on failure, printed only "Warning: prepare-plugin.sh failed for <manifest>".
#      That was survivable while the build stage was `./build/<name>/` in the
#      caller's cwd — the partial tree stayed behind to inspect and re-run by
#      hand. Defect 2's fix moved the stage into a mktemp -d that the EXIT trap
#      deletes on every path including this one, so the child's own diagnosis
#      (e.g. "ERROR: skill source not found: …") became the only evidence that
#      ever existed, and it was the thing being discarded. It is now captured to
#      a log in the stage root — not inside the build dir, which prepare-plugin.sh
#      `rm -rf`s on entry — and echoed to stderr on failure. The run's exit status
#      on that path was a separate defect, tracked as #73 and closed below.
#   9. The .gitignore template fix (defect 3) reaches freshly --init-ed monorepos
#      only. write_file does not overwrite, so an already-published monorepo gets
#      "SKIP    .gitignore (already exists)" — indistinguishable from "already
#      correct" — and no signal that it lacks the rule. A non-fatal NOTE now says
#      so, naming the pattern to add.
#
#  10. Issue #73, both halves. A legacy manifest declares its skills as bare
#      strings ("skills": ["name"]) rather than objects, and every one of
#      prepare-plugin.sh's eight `.skills[…]` reads then died with
#      `jq: error … Cannot index string with "name"`. The manifest is now
#      normalised once into a temp copy that every read is pointed at (see
#      normalize_manifest() in _lib.sh), with MANIFEST_DIR deliberately left
#      pointing at the ORIGINAL manifest's directory — relative sources resolve
#      against it, and every manifest in use has one. sync-monorepo.sh read the
#      same shape at two sites under `2>/dev/null`, so on a legacy manifest its
#      reversion guard saw no skills and its drift check saw no first skill and
#      never rebuilt the plugin at all; both now go through
#      manifest_skill_names(). And the failure itself is now fatal: a sync whose
#      plugin auto-build fails exits 1 rather than warning and going on to
#      regenerate a catalogue describing a plugin it could not build.
#
# The named fixtures include 18 throwaway SKILLS_HOMEs. Individual regressions
# also create scratch homes and monorepos. Syncs run from a throwaway cwd with
# a gh shim. The live repo is never passed to sync-monorepo.sh or prepare-plugin.sh.
#
# Counts are `grep -oE '^[A-Z_]*(MONOREPO|SKILLS_HOME)[A-Z_]*_FIXTURE=' | sort -u`
# over this file — re-derive them the same way rather than incrementing by hand.
# Two `gh` shims: the ordinary one, and the stdin-draining one defect 11 needs.
#
# Usage:
#   ./test-sync-hygiene.sh
#   SYNC_SCRIPT=/tmp/pre-fix/sync-monorepo.sh ./test-sync-hygiene.sh   # point at a different script build
#
# Note when overriding SYNC_SCRIPT: sync-monorepo.sh sources _lib.sh and shells
# out to prepare-plugin.sh from its own directory, and resolves TEMPLATE_DIR as
# ../references relative to that directory. A copy therefore needs the whole
# skill directory around it — scripts/ *and* references/ — not just the
# scripts/ set: a scripts-only copy still runs, but degrades to
# "Warning: monorepo-readme-template.md not found" and silently stops syncing
# CONTRIBUTING.md, the PR template, and the workflow.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# plugins/skill-kit/skills/publish/ is the source of truth for these scripts and
# the skill around them, so this suite tests the files that ship.
SYNC_SCRIPT="${SYNC_SCRIPT:-$REPO_ROOT/plugins/skill-kit/skills/publish/scripts/sync-monorepo.sh}"

# The harness runs under `set -euo pipefail`, so an unusable script under test
# would die with rc=127 and no summary — unhelpful for the documented
# "point this at a pre-fix build" workflow. Fail loudly instead.
if [[ ! -f "$SYNC_SCRIPT" ]]; then
    echo "FATAL: SYNC_SCRIPT points at a nonexistent file: $SYNC_SCRIPT" >&2
    exit 1
fi
if [[ ! -x "$SYNC_SCRIPT" ]]; then
    echo "FATAL: SYNC_SCRIPT is not executable: $SYNC_SCRIPT" >&2
    exit 1
fi

# Issue #73's manifest-shape assertions drive prepare-plugin.sh directly rather
# than through a sync: the shapes under test are its input, and a sync run would
# only reach them via the auto-build stage, which reports a build failure with
# one line whatever the cause. Taken from the same directory as SYNC_SCRIPT, not
# from the repo, so a `SYNC_SCRIPT=/tmp/pre-fix/…` mutation run exercises the
# matching pre-fix child — the two scripts are edited together and testing a
# reverted parent against the current child would prove nothing.
PREPARE_SCRIPT="$(dirname "$SYNC_SCRIPT")/prepare-plugin.sh"
if [[ ! -x "$PREPARE_SCRIPT" ]]; then
    echo "FATAL: no executable prepare-plugin.sh beside SYNC_SCRIPT: $PREPARE_SCRIPT" >&2
    exit 1
fi

# Issue #78's assertions drive validate-pre-sync.sh directly — it is never
# invoked by sync-monorepo.sh, so a sync run cannot reach it. Taken from beside
# SYNC_SCRIPT for the same reason as PREPARE_SCRIPT above: it and _lib.sh (which
# it sources for skill_source_dir()) are edited together with the parent.
PRESYNC_SCRIPT="$(dirname "$SYNC_SCRIPT")/validate-pre-sync.sh"
if [[ ! -x "$PRESYNC_SCRIPT" ]]; then
    echo "FATAL: no executable validate-pre-sync.sh beside SYNC_SCRIPT: $PRESYNC_SCRIPT" >&2
    exit 1
fi

# The release path is a THIRD independent consumer of _lib.sh's extract_field,
# and the only one where the `| sed` swallow of its exit-3 guard was live: it
# reads each skill's description in its own inventory loop with nothing having
# read it earlier in the same run. Taken from beside SYNC_SCRIPT for the same
# reason as the two above.
RELEASE_SCRIPT="$(dirname "$SYNC_SCRIPT")/release-monorepo.sh"
if [[ ! -x "$RELEASE_SCRIPT" ]]; then
    echo "FATAL: no executable release-monorepo.sh beside SYNC_SCRIPT: $RELEASE_SCRIPT" >&2
    exit 1
fi

FAIL_COUNT=0

SCRATCH_DIR="$(mktemp -d)"
trap 'rm -rf "$SCRATCH_DIR"' EXIT

TODAY="$(date +%Y-%m-%d)"

# Failure diagnostics are only useful if they are readable. The CHANGELOG
# haystacks are ~154 KiB; dumping one verbatim buries the summary line and every
# other result under 900 padding entries.
render_haystack() {
    local haystack="$1"
    if [[ "${#haystack}" -le 2000 ]]; then
        printf '%s' "$haystack"
    else
        printf '<%s-byte haystack, first 2000 bytes>\n%s…' "${#haystack}" "${haystack:0:2000}"
    fi
}

assert_eq() {
    local description="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        echo "PASS: $description"
    else
        echo "FAIL: $description (expected [$expected], got [$actual])"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

assert_contains() {
    local description="$1" needle="$2" haystack="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        echo "PASS: $description"
    else
        echo "FAIL: $description (expected [$(render_haystack "$haystack")] to contain [$needle])"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

assert_not_contains() {
    local description="$1" needle="$2" haystack="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        echo "PASS: $description"
    else
        echo "FAIL: $description (expected [$(render_haystack "$haystack")] NOT to contain [$needle])"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

# Whole-line membership. Substring matching is too loose for the skill list:
# "build" is a substring of nothing here, but "docs" would match a future
# "docs-sync-on-pr" skill and quietly turn a real regression green.
#
# Herestring, not `printf … | grep -q` — the harness would otherwise carry the
# very defect it is testing for. `grep -q` exits at the first match, so on the
# ~154 KiB CHANGELOG haystack the writer takes EPIPE, and under `pipefail` the
# pipeline reports 141 even though grep matched: a present line reported ABSENT.
# A herestring is fully written before the reader starts, so there is no reader
# to race: bash materialises small content into a pipe (5.1+) and larger content
# into a temp file, but it only takes the pipe when the content fits in the pipe
# buffer, so the write completes either way before grep is exec'd.
assert_line_present() {
    local description="$1" needle="$2" haystack="$3"
    if grep -qxF -- "$needle" <<< "$haystack"; then
        echo "PASS: $description"
    else
        echo "FAIL: $description (expected a line [$needle] in [$(render_haystack "$haystack")])"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

# assert_ccs_per_clone <description> <text>: every `git clone ... "$CCS"` line in a
# generated README has its own CCS="$(mktemp -d)" line, so one block cannot lose the
# assignment while another keeps it. A clone into a fixed target (no "$CCS") is not
# counted. Needs at least one block.
assert_ccs_per_clone() {
    local description="$1" text="$2" ccs clone
    ccs="$(grep -cxF 'CCS="$(mktemp -d)"' <<< "$text" || true)"
    clone="$(grep -cE '^git clone .*"\$CCS"$' <<< "$text" || true)"
    if [[ "$ccs" -ge 1 && "$ccs" == "$clone" ]]; then
        echo "PASS: $description"
    else
        echo "FAIL: $description (CCS=\"\$(mktemp -d)\" lines: $ccs, git clone into \"\$CCS\" lines: $clone)"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

assert_line_absent() {
    local description="$1" needle="$2" haystack="$3"
    if grep -qxF -- "$needle" <<< "$haystack"; then
        echo "FAIL: $description (found line [$needle] in [$(render_haystack "$haystack")])"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    else
        echo "PASS: $description"
    fi
}

assert_file_exists() {
    local description="$1" path="$2"
    if [[ -f "$path" ]]; then
        echo "PASS: $description"
    else
        echo "FAIL: $description (no such file: $path)"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

# The bare name list printed under "Skills to sync (N):", one per line.
synced_names() {
    awk '/^Skills to sync /{f=1; next} f && /^$/{exit} f{print}' <<< "$1" \
        | sed 's/^  - //'
}

# The N the script printed in that header, so it can be compared against the
# list it actually printed underneath.
printed_skill_count() {
    sed -n 's/^Skills to sync (\([0-9]*\)):$/\1/p' <<< "$1"
}

listed_skill_count() {
    if [[ -z "$1" ]]; then
        echo 0
    else
        printf '%s\n' "$1" | wc -l | tr -d ' '
    fi
}

# The N out of the closing "Sync complete. N skills synced to <dir>" line
# (issue #81). Read this rather than substring-matching a literal "Sync
# complete. 2" — in a two-skill fixture the pre-fix formula (discovered count)
# and the post-fix formula (actually-resolved count) coincidentally agree
# whenever every discovered name resolves, so a bare literal-match assertion
# would pass against the unfixed formula too. Parsing the number out and
# comparing it against something independently derived (a catalogue row count,
# or a fixture where the two formulas are known to diverge) is what actually
# discriminates.
sync_complete_count() {
    sed -n 's/^Sync complete\. \([0-9]*\) skills synced .*/\1/p' <<< "$1"
}

# Counts SKILL catalogue rows in a generated README.md, distinguishing them
# from plugin catalogue rows in the same file. Both are `| [name](path) | ... |`
# table rows, but a skill row's link is `(./name/)` — a single path segment —
# while a plugin row's is `(./plugins/name/)` — two segments. Requiring no
# internal `/` inside the parens is what tells them apart; a plain
# `grep -c '^| \['` would double-count once a plugin table exists in the same
# README (issue #80 fixtures always trigger the demo-plugin auto-build).
skill_catalog_row_count() {
    grep -cE '^\| \[[^]]+\]\(\./[^/]+/\) \|' "$1" 2>/dev/null || true
}

# tree_digest <dir>: one hash over every path and every file's bytes.
tree_digest() {
    (
        cd "$1"
        find . -print | LC_ALL=C sort
        find . -type f -exec shasum {} + | LC_ALL=C sort
    ) | shasum | cut -d' ' -f1
}

# tree_digest_except_catalogue <dir>: tree_digest without the files catalogue.py
# owns (README.md, .claude-plugin/marketplace.json, plugins/*/README.md). Their
# paths still count, so a created or deleted catalogue file still changes it.
tree_digest_except_catalogue() {
    (
        cd "$1"
        find . -print | LC_ALL=C sort
        find . -type f ! -path ./README.md ! -path ./.claude-plugin/marketplace.json \
            ! -path './plugins/*/README.md' -exec shasum {} + | LC_ALL=C sort
    ) | shasum | cut -d' ' -f1
}

# ============================================================
# gh shim — keeps the run genuinely offline
# ============================================================
#
# `gh` calls happen per sync even with --github-user supplied: sync-monorepo.sh's
# `gh repo view <user>/<skill>` probe, once per synced skill (two for the main
# fixture: demo-skill and inrepo-skill). Historically there was a third — the
# auto-build child prepare-plugin.sh's own `gh api user` lookup — because the
# auto-build stage did not forward --github-user to it (issue #79). Now that it
# does, GITHUB_USER is always non-empty at that call site (resolve_github_user
# guarantees it before the auto-build stage runs at all), so the child never
# reaches its own gh api user fallback and the count drops to one call per
# synced skill. Both are failure-tolerant, so a non-zero stub reproduces the
# unauthenticated-CI path exactly while guaranteeing no network I/O. GH_SHIM_LOG
# records each call so the "offline" claim can be asserted rather than
# asserted-in-a-comment. The Issue #79 section below asserts the forwarding
# itself, through generated README content rather than the shim log — a shimmed
# `gh api user` always fails regardless of whether it was reached, so the log
# can prove the call happened but not what prepare-plugin.sh did as a result.
GH_SHIM_DIR="$SCRATCH_DIR/shim-bin"
GH_SHIM_LOG="$SCRATCH_DIR/gh-invocations.log"
mkdir -p "$GH_SHIM_DIR"
: > "$GH_SHIM_LOG"

cat > "$GH_SHIM_DIR/gh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$GH_SHIM_LOG"
exit 1
EOF
chmod +x "$GH_SHIM_DIR/gh"
printf '#!/bin/sh\nexit 1\n' > "$GH_SHIM_DIR/npm"
chmod +x "$GH_SHIM_DIR/npm"
export PATH="$GH_SHIM_DIR:$PATH"
export HOME="$SCRATCH_DIR/home" GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
mkdir -p "$HOME"

# prepare-plugin.sh stops with exit 1 when the plugin it assembled fails
# validate-plugin.sh (#167), and validation stays on for this harness: every
# sync fixture is a valid skill (a `metadata:` version and a "Use when:" list).
# Only nine description-scalar fixtures need a skill validate-skill.sh
# rejects: nodesc and emptydesc (no description), overcapture (an extra
# tagline: key), and blankline, crblank, crblock, crhdr, cronly and
# dashescalar (no "Use when:" list). They go through run_prepare_unvalidated,
# which takes a reason per call.
# Until #106 the whole harness exported SKILL_KIT_NO_PLUGIN_VALIDATION=1. It is
# unset here so a value in the caller's environment cannot switch it off again.
unset SKILL_KIT_NO_PLUGIN_VALIDATION

# ============================================================
# Fixtures
# ============================================================
#
#   skills-home/demo-skill/{SKILL.md,plugin-manifest.json}   the authoring source
#   skills-home/added-skill/SKILL.md                         source for the --add run only
#   monorepo/demo-skill/                                     local-source skill (positive control)
#   monorepo/inrepo-skill/SKILL.md                           in-repo-source-only skill (positive control)
#   monorepo/docs/                                           non-skill dir, must be filtered
#   monorepo/build/                                          non-skill dir, must be filtered
#   monorepo-add/                                            same shape; target of the --add run
#   monorepo-empty/docs/                                     only a non-skill dir: empty skill list
#   monorepo-dashn/-n/                                       skill dir named -n, reached by discovery
#   monorepo-skillsn/                                        empty; -n reaches it via --skills -n
#   monorepo-addn/                                           empty; -n reaches it via --add -n
#   monorepo-addcomma/                                       empty; --add , must fail loudly, not silently abort
#   skills-home-buildfail/broken-plugin/plugin-manifest.json  manifest naming a source that does not exist
#   monorepo-buildfail/                                      empty; target of the failing-auto-build run
#   monorepo-gitignore/.gitignore                            pre-existing .gitignore with no /build/ line
#   run-cwd/                                                 every sync is invoked from here
#
# Every monorepo but monorepo-gitignore/ deliberately has no .gitignore, so the
# sync CREATEs one and the embedded template is what gets asserted. That is also
# why monorepo-gitignore/ has to be a tree of its own: write_file does not
# overwrite, so the "already exists" branch — the one an already-published
# monorepo always takes — is only reachable with a file already in place.
#
# skills-home-buildfail/ is a second SKILLS_HOME rather than one more manifest in
# the shared one because the auto-build stage scans $SKILLS_HOME/*/ on every run:
# a deliberately broken manifest living there would print its failure into all
# eight other runs that share skills-home/ and leave every other assertion
# reading around it. (Runs 10-11 use their own third SKILLS_HOME, skills-home-hooks/,
# for the identical reason — see its own fixture comment below.)
#
# The two positive-control skills are not redundant: skill_source_dir() has two
# branches, and demo-skill (which exists under BOTH skills-home/ and monorepo/)
# only ever exercises the first. inrepo-skill exists in the monorepo alone, so it
# is the only fixture that reaches the `elif [[ -f "$MONOREPO_DIR/$name/SKILL.md" ]]`
# fallback. That branch is load-bearing in the real repo — in-repo-source-only
# skills (such as the three spec-* skills) have no local copy and resolve through
# it exclusively — and losing it would drop them from every sync behind a
# reassuring "SKIP (not a skill: no SKILL.md)" line. (github-board-move used to be
# one of them; it now ships inside the github-board plugin as move-card.)
#
# monorepo-add/ is a separate tree rather than a second pass over monorepo/ so
# that the --add assertions cannot be satisfied by leftovers from the first run.

SKILLS_HOME_FIXTURE="$SCRATCH_DIR/skills-home"
MONOREPO_FIXTURE="$SCRATCH_DIR/monorepo"
MONOREPO_ADD_FIXTURE="$SCRATCH_DIR/monorepo-add"
MONOREPO_EMPTY_FIXTURE="$SCRATCH_DIR/monorepo-empty"
MONOREPO_DASHN_FIXTURE="$SCRATCH_DIR/monorepo-dashn"
MONOREPO_SKILLSN_FIXTURE="$SCRATCH_DIR/monorepo-skillsn"
MONOREPO_ADDN_FIXTURE="$SCRATCH_DIR/monorepo-addn"
MONOREPO_ADDCOMMA_FIXTURE="$SCRATCH_DIR/monorepo-addcomma"

# Issue #80 (--skills resolving to zero real skills must refuse, not publish
# an empty catalogue). Three separate monorepo trees, each pre-seeded with a
# demo-skill/ directory so a first "populate" sync run (no --skills) gives it
# a real, non-empty catalogue — the whole point of these fixtures is proving
# that catalogue survives a subsequent bad --skills call, so each needs its
# own tree: sharing MONOREPO_FIXTURE would let a still-broken guard corrupt
# the state that MONOREPO_FIXTURE's own later assertions depend on.
MONOREPO_SKILLSCOMMA_FIXTURE="$SCRATCH_DIR/monorepo-skillscomma"
MONOREPO_SKILLSBAD_FIXTURE="$SCRATCH_DIR/monorepo-skillsbad"
MONOREPO_SKILLSGOOD_FIXTURE="$SCRATCH_DIR/monorepo-skillsgood"

# A dedicated SKILLS_HOME for the --skills-nosuchskill fixture only (not shared
# with SKILLS_HOME_FIXTURE): its plugin-manifest.json is added *between* the
# populate run and the guard-triggering run (see that section below) so the
# auto-build stage still has real work to do — a manifest published at
# populate time would already be built and drift-free by the second run,
# making "no AUTO-SYNCED line" true whether or not the guard actually fired.
SKILLS_HOME_SKILLSBAD_FIXTURE="$SCRATCH_DIR/skills-home-skillsbad"

SKILLS_HOME_BUILDFAIL_FIXTURE="$SCRATCH_DIR/skills-home-buildfail"
MONOREPO_BUILDFAIL_FIXTURE="$SCRATCH_DIR/monorepo-buildfail"
MONOREPO_GITIGNORE_FIXTURE="$SCRATCH_DIR/monorepo-gitignore"
RUN_CWD="$SCRATCH_DIR/run-cwd"

# Issue #77 (hooks.source) and #79 (--github-user forwarding) fixtures. A
# separate SKILLS_HOME/monorepo pair, for the same reason SKILLS_HOME_BUILDFAIL_FIXTURE
# is separate: the auto-build stage scans $SKILLS_HOME/*/plugin-manifest.json on
# every invocation, so these four manifests would otherwise print their own
# AUTO-SYNCED / ERROR lines into all eight runs above that share skills-home/
# (runs 1-7 and 9) and perturb their counts.
SKILLS_HOME_HOOKS_FIXTURE="$SCRATCH_DIR/skills-home-hooks"
MONOREPO_HOOKS_FIXTURE="$SCRATCH_DIR/monorepo-hooks"

# Issue #73 (legacy `"skills": ["name"]` manifests). A fourth SKILLS_HOME, for
# the same reason as the two above — its single manifest would otherwise print
# into every run that shares a home — holding one legacy-shape plugin driven
# through three sync runs:
#   monorepo-legacy/     runs 12 and 13, first build then forced rebuild
#   monorepo-legacyref/  run 14, the same manifest with its skill refused
SKILLS_HOME_LEGACY_FIXTURE="$SCRATCH_DIR/skills-home-legacy"
MONOREPO_LEGACY_FIXTURE="$SCRATCH_DIR/monorepo-legacy"
MONOREPO_LEGACYREF_FIXTURE="$SCRATCH_DIR/monorepo-legacyref"

# Manifests driven straight into prepare-plugin.sh. Deliberately NOT a
# SKILLS_HOME: two of them are meant to fail the build, and the auto-build stage
# scans every manifest under $SKILLS_HOME on every sync, so as a home they would
# now abort each of the fourteen sync runs above (the failure is fatal as of
# #73) instead of being read as the isolated inputs they are.
PREPARE_FIXTURE_DIR="$SCRATCH_DIR/prepare-fixtures"
PREPARE_OUT_DIR="$SCRATCH_DIR/prepare-out"

# TMPDIR for those invocations, so prepare-plugin.sh's normalised-manifest temp
# file lands somewhere this harness owns and its cleanup can be asserted rather
# than assumed. Its `mktemp "${TMPDIR:-/tmp}/plugin-manifest.XXXXXX"` honours
# TMPDIR by way of the explicit template; a bare `mktemp` on macOS would not
# (BSD mktemp can resolve _CS_DARWIN_USER_TEMP_DIR instead).
PREPARE_TMPDIR="$SCRATCH_DIR/prepare-tmpdir"

# A TMPDIR that cannot hold a file, used to prove the location above is actually
# honoured. A regular file rather than a chmod 555 directory: mode bits do not
# constrain root, and some CI containers run as root, where a permissions-based
# injection would silently stop failing and the assertion would go red for the
# wrong reason. ENOTDIR constrains everyone.
PREPARE_BAD_TMPDIR="$SCRATCH_DIR/prepare-tmpdir-not-a-directory"

# The source path the broken manifest names. Absolute, so resolve_source_path
# returns it untouched and the error text is fixed rather than carrying this
# run's scratch path — the assertion below can then match the whole line.
BROKEN_SKILL_SOURCE="/nonexistent/sync-hygiene-harness-no-such-skill-source"

# The auto-built plugin's name, carrying this run's PID. The temp-stage leak
# assertion below identifies a leaked stage by looking for this name inside it,
# so the name has to be unique to the run: with a fixed "demo-plugin", a second
# concurrent copy of this harness has an in-flight stage that looks exactly like
# a leak to the first, and the first fails. That is measured, not hypothetical —
# 10 sequential solo runs never failed, while 3 of 3 concurrent pairs did.
DEMO_PLUGIN_NAME="demo-plugin-$$"

# Issue #78 fixtures — validate-pre-sync.sh must resolve every skill through
# skill_source_dir() rather than hardcoding $SKILLS_HOME/<name>, so an
# in-repo-source-only skill (no local copy at all) is examined instead of
# silently skipped. Two monorepos, not one: the core (negative) fixture and the
# positive control need the SAME skill with DIFFERENT CHANGELOG content, and a
# single monorepo can't hold both without one run's fixture mutation
# contaminating the other.
#
#   presync-skills-home/presync-local-skill/            local-source skill (regression control)
#   presync-monorepo/presync-local-skill/                SHADOW SKILL.md + CHANGELOG (see below)
#   presync-monorepo/presync-inrepo-skill/                in-repo-source-only; CHANGELOG MISMATCHED (core, negative)
#   presync-monorepo/docs/, build/                        non-skill dirs, must enter neither count
#   presync-monorepo-pass/presync-local-skill/            same shape as above
#   presync-monorepo-pass/presync-inrepo-skill/           same skill; CHANGELOG MATCHES (positive control)
#   presync-monorepo-pass/docs/, build/                   same shape as above
#
# presync-local-skill's monorepo-side directory is deliberately NOT empty: it
# carries its own SKILL.md (a different version, 9.9.9) and its own WRONG
# CHANGELOG.md (STALE-DO-NOT-READ, matching no real version). skill_source_dir()
# is local-first, so a correct implementation resolves to presync-skills-home
# and this fixture never enters the report. A monorepo-side directory with NO
# SKILL.md would not actually exercise that precedence — a monorepo-first
# mutant's own `[[ -f … SKILL.md ]]` test would fail on an empty directory and
# fall through to the same right answer by construction, silently agreeing
# with the bug. The shadow SKILL.md gives the wrong branch something to match:
# a monorepo-first mutant resolves here instead, reads v9.9.9, checks it
# against the STALE CHANGELOG (which matches no version), and presync-local-skill
# flips PASS -> FAIL. Proven by mutation, not asserted from reading the code —
# see the fix-round section of the task report.
PRESYNC_SKILLS_HOME_FIXTURE="$SCRATCH_DIR/presync-skills-home"
PRESYNC_MONOREPO_FIXTURE="$SCRATCH_DIR/presync-monorepo"
PRESYNC_MONOREPO_PASS_FIXTURE="$SCRATCH_DIR/presync-monorepo-pass"

mkdir -p "$SKILLS_HOME_FIXTURE/demo-skill" \
         "$SKILLS_HOME_FIXTURE/added-skill" \
         "$MONOREPO_FIXTURE/demo-skill" \
         "$MONOREPO_FIXTURE/inrepo-skill" \
         "$MONOREPO_FIXTURE/docs" \
         "$MONOREPO_FIXTURE/build" \
         "$MONOREPO_ADD_FIXTURE/demo-skill" \
         "$MONOREPO_ADD_FIXTURE/inrepo-skill" \
         "$MONOREPO_ADD_FIXTURE/docs" \
         "$MONOREPO_ADD_FIXTURE/build" \
         "$MONOREPO_EMPTY_FIXTURE/docs" \
         "$SKILLS_HOME_FIXTURE/-n" \
         "$MONOREPO_DASHN_FIXTURE/-n" \
         "$MONOREPO_SKILLSN_FIXTURE" \
         "$MONOREPO_ADDN_FIXTURE" \
         "$MONOREPO_ADDCOMMA_FIXTURE" \
         "$MONOREPO_SKILLSCOMMA_FIXTURE/demo-skill" \
         "$MONOREPO_SKILLSBAD_FIXTURE/demo-skill" \
         "$MONOREPO_SKILLSGOOD_FIXTURE/demo-skill" \
         "$SKILLS_HOME_SKILLSBAD_FIXTURE/demo-skill" \
         "$SKILLS_HOME_BUILDFAIL_FIXTURE/broken-plugin" \
         "$MONOREPO_BUILDFAIL_FIXTURE" \
         "$MONOREPO_GITIGNORE_FIXTURE" \
         "$SKILLS_HOME_HOOKS_FIXTURE/hooks-none-plugin" \
         "$SKILLS_HOME_HOOKS_FIXTURE/hooks-null-plugin" \
         "$SKILLS_HOME_HOOKS_FIXTURE/hooks-empty-plugin" \
         "$SKILLS_HOME_HOOKS_FIXTURE/hooks-ok-plugin/hooks-src" \
         "$MONOREPO_HOOKS_FIXTURE" \
         "$SKILLS_HOME_LEGACY_FIXTURE/legacy-sync-plugin" \
         "$MONOREPO_LEGACY_FIXTURE" \
         "$MONOREPO_LEGACYREF_FIXTURE/legacy-sync-plugin" \
         "$PREPARE_FIXTURE_DIR/legacy-plugin" \
         "$PREPARE_FIXTURE_DIR/relsource-plugin/nested-src" \
         "$PREPARE_FIXTURE_DIR/barecmd-plugin" \
         "$PREPARE_FIXTURE_DIR/bareagent-plugin" \
         "$PREPARE_FIXTURE_DIR/objentry-plugin" \
         "$PREPARE_OUT_DIR" \
         "$PREPARE_TMPDIR" \
         "$PRESYNC_SKILLS_HOME_FIXTURE/presync-local-skill" \
         "$PRESYNC_MONOREPO_FIXTURE/presync-local-skill" \
         "$PRESYNC_MONOREPO_FIXTURE/presync-inrepo-skill" \
         "$PRESYNC_MONOREPO_FIXTURE/docs" \
         "$PRESYNC_MONOREPO_FIXTURE/build" \
         "$PRESYNC_MONOREPO_PASS_FIXTURE/presync-local-skill" \
         "$PRESYNC_MONOREPO_PASS_FIXTURE/presync-inrepo-skill" \
         "$PRESYNC_MONOREPO_PASS_FIXTURE/docs" \
         "$PRESYNC_MONOREPO_PASS_FIXTURE/build" \
         "$RUN_CWD"

cat > "$SKILLS_HOME_FIXTURE/demo-skill/SKILL.md" <<'EOF'
---
name: demo-skill
description: Throwaway fixture skill used only by the sync-hygiene regression harness. Use when: testing.
metadata:
  version: 0.1.0
---

# Demo Skill

Fixture content.
EOF

# Only ever named by `--add`; no monorepo directory exists for it beforehand,
# which is the point — the --add branch has to bring it in.
cat > "$SKILLS_HOME_FIXTURE/added-skill/SKILL.md" <<'EOF'
---
name: added-skill
description: Throwaway fixture skill used only by the sync-hygiene harness's --add invocation. Use when: testing.
metadata:
  version: 0.1.0
---

# Added Skill

Fixture content.
EOF

# A plugin-manifest.json is what triggers the auto-build stage — the stage whose
# build directory used to land in the caller's cwd. Without it, the "no build/
# left behind" assertion would pass vacuously.
cat > "$SKILLS_HOME_FIXTURE/demo-skill/plugin-manifest.json" <<EOF
{
  "name": "$DEMO_PLUGIN_NAME",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin used only by the sync-hygiene regression harness.",
  "skills": [
    {
      "name": "demo-skill",
      "source": "."
    }
  ],
  "commands": []
}
EOF

# No skills-home counterpart — this skill's only source is the monorepo itself,
# which is what forces skill_source_dir() down its in-repo branch. The sync loop
# then takes its SKILL_IN_PLACE path (source == destination, nothing to copy).
INREPO_SKILL_MD='---
name: inrepo-skill
description: Throwaway fixture skill sourced from the monorepo only — exercises skill_source_dir()'"'"'s in-repo branch. Use when: testing.
metadata:
  version: 0.1.0
---

# In-repo Skill

Fixture content.'

printf '%s\n' "$INREPO_SKILL_MD" > "$MONOREPO_FIXTURE/inrepo-skill/SKILL.md"
printf '%s\n' "$INREPO_SKILL_MD" > "$MONOREPO_ADD_FIXTURE/inrepo-skill/SKILL.md"

echo "fixture" > "$MONOREPO_FIXTURE/docs/notes.md"
echo "fixture" > "$MONOREPO_FIXTURE/build/stale-artifact.txt"
echo "fixture" > "$MONOREPO_ADD_FIXTURE/docs/notes.md"
echo "fixture" > "$MONOREPO_ADD_FIXTURE/build/stale-artifact.txt"
echo "fixture" > "$MONOREPO_EMPTY_FIXTURE/docs/notes.md"

# ------------------------------------------------------------------
# Issue #78 fixtures — validate-pre-sync.sh
# ------------------------------------------------------------------

cat > "$PRESYNC_SKILLS_HOME_FIXTURE/presync-local-skill/SKILL.md" <<'EOF'
---
name: presync-local-skill
description: Throwaway fixture — local-source skill, regression control for validate-pre-sync.sh. Use when: testing.
metadata:
  version: 1.0.0
---

# Presync Local Skill

Fixture content.
EOF

cat > "$PRESYNC_SKILLS_HOME_FIXTURE/presync-local-skill/CHANGELOG.md" <<'EOF'
## [1.0.0] - 2026-01-01

- Initial fixture version.
EOF

# No skills-home counterpart — this skill's only source is the monorepo, which
# is what forces skill_source_dir() down its in-repo branch. Same SKILL.md
# (version 2.0.0) in both monorepos; only the CHANGELOG differs below.
PRESYNC_INREPO_SKILL_MD='---
name: presync-inrepo-skill
description: Throwaway fixture — in-repo-source-only skill exercising issue #78. Use when: testing.
metadata:
  version: 2.0.0
---

# Presync In-repo Skill

Fixture content.'

printf '%s\n' "$PRESYNC_INREPO_SKILL_MD" > "$PRESYNC_MONOREPO_FIXTURE/presync-inrepo-skill/SKILL.md"
printf '%s\n' "$PRESYNC_INREPO_SKILL_MD" > "$PRESYNC_MONOREPO_PASS_FIXTURE/presync-inrepo-skill/SKILL.md"

# Core (negative) fixture: CHANGELOG exists but has no entry matching v2.0.0 —
# a version bump with no matching CHANGELOG entry, the exact failure #78 must
# catch instead of silently skipping the skill.
cat > "$PRESYNC_MONOREPO_FIXTURE/presync-inrepo-skill/CHANGELOG.md" <<'EOF'
## [1.0.0] - 2026-01-01

- Initial fixture version.
EOF

# Positive control: same skill, CHANGELOG updated to match v2.0.0. Without this,
# a rework that fails every skill unconditionally would still pass the core
# assertion above.
cat > "$PRESYNC_MONOREPO_PASS_FIXTURE/presync-inrepo-skill/CHANGELOG.md" <<'EOF'
## [2.0.0] - 2026-01-02

- Bumped version with a matching CHANGELOG entry.

## [1.0.0] - 2026-01-01

- Initial fixture version.
EOF

# Deliberately wrong, deliberately present — see the fixture-block comment
# above. A different version (9.9.9, vs. the real 1.0.0) so a monorepo-first
# resolution is distinguishable from the correct local-first one, paired with
# a CHANGELOG that cannot match ANY version. skill_source_dir() must never
# reach either file for a local-source skill.
PRESYNC_SHADOW_SKILL_MD='---
name: presync-local-skill
description: MUST NOT BE READ — shadows presync-local-skill in the monorepo so a local-first precedence violation in skill_source_dir() is distinguishable, not silently correct by construction. Use when: testing.
metadata:
  version: 9.9.9
---

# Presync Local Skill (stale monorepo shadow — must not be read)'

printf '%s\n' "$PRESYNC_SHADOW_SKILL_MD" > "$PRESYNC_MONOREPO_FIXTURE/presync-local-skill/SKILL.md"
printf '%s\n' "$PRESYNC_SHADOW_SKILL_MD" > "$PRESYNC_MONOREPO_PASS_FIXTURE/presync-local-skill/SKILL.md"
echo "STALE-DO-NOT-READ — matches no real version" > "$PRESYNC_MONOREPO_FIXTURE/presync-local-skill/CHANGELOG.md"
echo "STALE-DO-NOT-READ — matches no real version" > "$PRESYNC_MONOREPO_PASS_FIXTURE/presync-local-skill/CHANGELOG.md"

echo "fixture" > "$PRESYNC_MONOREPO_FIXTURE/docs/notes.md"
echo "fixture" > "$PRESYNC_MONOREPO_FIXTURE/build/stale-artifact.txt"
echo "fixture" > "$PRESYNC_MONOREPO_PASS_FIXTURE/docs/notes.md"
echo "fixture" > "$PRESYNC_MONOREPO_PASS_FIXTURE/build/stale-artifact.txt"

# A skill directory literally named "-n". filter_skill_candidates emits each
# surviving name on stdout, and bash's `echo` would consume this one as its
# own suppress-newline option: the name disappears from the list with no SKIP
# line either, which is the one failure mode this function exists to prevent.
# Absurd as a real skill name, cheap as a guard on a filter whose entire job is
# to not drop things silently. Isolated in its own monorepo so it cannot perturb
# the skill counts every other assertion depends on.
cat > "$SKILLS_HOME_FIXTURE/-n/SKILL.md" <<'EOF'
---
name: dash-n
description: Throwaway fixture skill in a directory named -n, guarding filter_skill_candidates against echo option-eating. Use when: testing.
metadata:
  version: 0.1.0
---

# Dash-N Skill

Fixture content.
EOF

# A manifest whose skill source does not exist, so prepare-plugin.sh exits 1
# with "  ERROR: skill source not found: <path>" on stderr. That line is the
# whole point of the fixture: it is the actionable text the auto-build used to
# throw away, and with the build stage now a mktemp -d that the EXIT trap
# removes, there is no partial build tree left to recover it from either.
# No SKILL.md beside it — the auto-build stage keys off the manifest alone, and
# this SKILLS_HOME is never used for a skill sync.
cat > "$SKILLS_HOME_BUILDFAIL_FIXTURE/broken-plugin/plugin-manifest.json" <<EOF
{
  "name": "broken-plugin-$$",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin whose skill source deliberately does not exist.",
  "skills": [
    {
      "name": "missing-skill",
      "source": "$BROKEN_SKILL_SOURCE"
    }
  ],
  "commands": []
}
EOF

# An already-published monorepo's .gitignore: plausible, and without /build/.
# The template written into a fresh monorepo cannot reach this file — write_file
# skips it — so the only thing that can tell the operator is an advisory line.
cat > "$MONOREPO_GITIGNORE_FIXTURE/.gitignore" <<'EOF'
.DS_Store
*.swp
*~
.claude/
EOF

# A deliberately oversized CHANGELOG: 157,576 bytes of extracted entry text
# (measured; ~154 KiB), well past the 64 KiB pipe buffer. Two separate defects
# key off its shape.
#
# (a) Broken pipe. The sync reads this file to decide whether today's entry
#     already exists; a `cmd | head -1` over that text makes the writer take
#     EPIPE, which a registered EXIT trap surfaces as a visible
#     "write error: Broken pipe" on stderr instead of a silent SIGPIPE death.
#     This is a write/reader race, not a threshold: measured 0/50 reproductions
#     below 64 KiB, ~53% at 84 KiB, and 10/10 at this fixture's size. A small
#     fixture cannot catch the class at all — the pipe buffer swallows the whole
#     payload and nothing ever blocks.
#
# (b) FIRST_ENTRY semantics. The top entry is a non-today release, and a
#     today-dated "— Monorepo sync" entry is buried further down. A correct
#     FIRST_ENTRY (first line only) does not match today's sync marker, so the
#     sync prepends and keeps everything. A FIRST_ENTRY that carries the whole
#     document — the plausible "just drop the pipe" simplification
#     FIRST_ENTRY="$ALL_ENTRIES" — matches the buried marker, takes the replace
#     branch, and its `count>=2` filter silently drops the top entry.
{
    echo "# Changelog"
    echo ""
    echo "## [9.9.9] - 2026-01-01"
    echo ""
    echo "### Added"
    echo ""
    echo "- Top entry. Not today-dated and not a Monorepo sync entry, so a"
    echo "  correct run must preserve it verbatim."
    echo ""
    for ((_i = 1; _i <= 900; _i++)); do
        echo "## [0.0.$_i] - 2026-01-01"
        echo ""
        echo "### Fixed"
        echo ""
        echo "- Padding entry $_i, present only to push the extracted entry text"
        echo "  past the 64 KiB pipe buffer. See the broken-pipe assertions below."
        echo ""
        if [[ "$_i" -eq 450 ]]; then
            echo "## [$TODAY] — Monorepo sync"
            echo ""
            echo "Stale sync entry, deliberately NOT the top entry. Only a"
            echo "FIRST_ENTRY that spans the whole document can see this."
            echo ""
        fi
    done
} > "$MONOREPO_FIXTURE/CHANGELOG.md"

# Four plugin manifests covering issue #77's three legal no-ops plus its one
# real error, all built in a single sync so the no-op cases can't hide behind
# each other:
#   hooks-none-plugin   — no "hooks" key at all (HOOK_COUNT stays 0)
#   hooks-null-plugin   — "hooks": {"source": null}
#   hooks-empty-plugin  — "hooks": {"source": ""}
#   hooks-ok-plugin     — "hooks": {"source": "./hooks-src"}, a real directory —
#                         the positive control: without the #77 fix (or with a
#                         fix patched to reject hooks unconditionally), this is
#                         the one manifest that would either silently drop
#                         hooks/ or fail to build at all.
for _hp in hooks-none-plugin hooks-null-plugin hooks-empty-plugin hooks-ok-plugin; do
    cat > "$SKILLS_HOME_HOOKS_FIXTURE/$_hp/SKILL.md" <<EOF
---
name: $_hp
description: Throwaway fixture skill backing the $_hp plugin manifest, used only by the sync-hygiene harness's hooks assertions. Use when: testing.
metadata:
  version: 0.1.0
---

# ${_hp}

Fixture content.
EOF
done

cat > "$SKILLS_HOME_HOOKS_FIXTURE/hooks-none-plugin/plugin-manifest.json" <<EOF
{
  "name": "hooks-none-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin with no hooks key at all — must remain a legal no-op.",
  "skills": [
    { "name": "hooks-none-plugin", "source": "." }
  ],
  "commands": []
}
EOF

cat > "$SKILLS_HOME_HOOKS_FIXTURE/hooks-null-plugin/plugin-manifest.json" <<EOF
{
  "name": "hooks-null-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin with hooks.source explicitly null — must remain a legal no-op.",
  "skills": [
    { "name": "hooks-null-plugin", "source": "." }
  ],
  "commands": [],
  "hooks": { "source": null }
}
EOF

cat > "$SKILLS_HOME_HOOKS_FIXTURE/hooks-empty-plugin/plugin-manifest.json" <<EOF
{
  "name": "hooks-empty-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin with hooks.source as an empty string — must remain a legal no-op.",
  "skills": [
    { "name": "hooks-empty-plugin", "source": "." }
  ],
  "commands": [],
  "hooks": { "source": "" }
}
EOF

cat > "$SKILLS_HOME_HOOKS_FIXTURE/hooks-ok-plugin/plugin-manifest.json" <<EOF
{
  "name": "hooks-ok-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin whose hooks.source names a real directory.",
  "skills": [
    { "name": "hooks-ok-plugin", "source": "." }
  ],
  "commands": [],
  "hooks": { "source": "./hooks-src" }
}
EOF

echo "#!/usr/bin/env bash" > "$SKILLS_HOME_HOOKS_FIXTURE/hooks-ok-plugin/hooks-src/pre-tool-use.sh"
echo "# Throwaway fixture hook, present only to prove hooks/ survives the build." \
    >> "$SKILLS_HOME_HOOKS_FIXTURE/hooks-ok-plugin/hooks-src/pre-tool-use.sh"

# ------------------------------------------------------------------
# Issue #73 fixtures — legacy `"skills": ["name"]` manifests
# ------------------------------------------------------------------
#
# The skill's directory name matches the name inside skills[]. That is not
# cosmetic: a bare string carries no source, so it normalises to source "."
# (the manifest's own directory), and sync-monorepo.sh's drift check separately
# resolves the same name through skill_source_dir(), which looks the name up as
# a directory. The one real legacy manifest on this machine
# (github-release-board-promote) has exactly this shape.

cat > "$SKILLS_HOME_LEGACY_FIXTURE/legacy-sync-plugin/SKILL.md" <<'EOF'
---
name: legacy-sync-plugin
description: Throwaway fixture skill whose plugin manifest uses the legacy bare-string skills[] form. Use when: testing.
metadata:
  version: 0.1.0
---

# legacy-sync-plugin

Fixture content.
EOF

cat > "$SKILLS_HOME_LEGACY_FIXTURE/legacy-sync-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "legacy-sync-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin declaring its skills in the legacy bare-string form.",
  "skills": ["legacy-sync-plugin"],
  "commands": []
}
EOF

# Run 14's monorepo holds a copy of the same skill at a version far ahead of the
# local source, which is the only thing that makes the reversion guard refuse it
# — and a refusal is the only way to reach the auto-build stage's
# `.skills[]?.name` read, the second of sync-monorepo.sh's two legacy-blind
# sites. Without it that site is never executed by this harness at all.
cat > "$MONOREPO_LEGACYREF_FIXTURE/legacy-sync-plugin/SKILL.md" <<'EOF'
---
name: legacy-sync-plugin
description: Throwaway fixture skill whose plugin manifest uses the legacy bare-string skills[] form. Use when: testing.
metadata:
  version: 9.9.9
---

# legacy-sync-plugin

In-repo copy, deliberately far newer than the local source so the reversion
guard refuses it.
EOF

# ------------------------------------------------------------------
# Issue #73 fixtures — manifests driven straight into prepare-plugin.sh
# ------------------------------------------------------------------
#
# legacy-plugin     bare-string skills[], and NO CHANGELOG.md beside it, so the
#                   build takes the generated-template branch — the only branch
#                   that reaches the `.skills[$i].name` read inside the CHANGELOG
#                   stage. With a CHANGELOG present that read is never executed
#                   and a fix that missed it would still look green here.
# relsource-plugin  object-form skills[] with a *relative* source that is not
#                   ".": the regression guard for MANIFEST_DIR. If MANIFEST_DIR
#                   ever follows the normalised temp copy instead of the original
#                   manifest, "./nested-src" resolves under the temp directory
#                   and this build fails outright.
# barecmd-plugin    a bare string in commands[] — not normalisable, since a
#                   command's source is a file and "." would name a directory.
# bareagent-plugin  the same for agents[]. Both halves of the guard are checked;
#                   one alone is an N-1-of-N of the guard's own two branches.
# objentry-plugin   the positive control for that guard: object-form commands[]
#                   AND agents[] must still build. Without it, a "guard" that
#                   rejected every commands[]/agents[] entry would pass both
#                   rejection assertions.

cat > "$PREPARE_FIXTURE_DIR/legacy-plugin/SKILL.md" <<'EOF'
---
name: legacy-plugin
description: LEGACY-SOURCE-MARKER — throwaway fixture skill reached only through a legacy bare-string skills[] entry. Use when: testing.
metadata:
  version: 0.1.0
---

# legacy-plugin

Fixture content.
EOF

cat > "$PREPARE_FIXTURE_DIR/legacy-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "legacy-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin declaring its skills in the legacy bare-string form.",
  "skills": ["legacy-plugin"],
  "commands": []
}
EOF

cat > "$PREPARE_FIXTURE_DIR/relsource-plugin/nested-src/SKILL.md" <<'EOF'
---
name: relsource-skill
description: RELSOURCE-MARKER — throwaway fixture skill reached only through a relative source that is not ".". Use when: testing.
metadata:
  version: 0.1.0
---

# relsource-skill

Fixture content.
EOF

cat > "$PREPARE_FIXTURE_DIR/relsource-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "relsource-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin whose only skill source is a relative subdirectory.",
  "skills": [
    { "name": "relsource-skill", "source": "./nested-src" }
  ],
  "commands": []
}
EOF

cat > "$PREPARE_FIXTURE_DIR/barecmd-plugin/SKILL.md" <<'EOF'
---
name: barecmd-plugin
description: Throwaway fixture skill backing the bare-string commands[] manifest. Use when: testing.
metadata:
  version: 0.1.0
---

# barecmd-plugin

Fixture content.
EOF

cat > "$PREPARE_FIXTURE_DIR/barecmd-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "barecmd-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin with a bare string in commands[], which is not normalisable.",
  "skills": [
    { "name": "barecmd-plugin", "source": "." }
  ],
  "commands": ["bare-command-entry"]
}
EOF

cat > "$PREPARE_FIXTURE_DIR/bareagent-plugin/SKILL.md" <<'EOF'
---
name: bareagent-plugin
description: Throwaway fixture skill backing the bare-string agents[] manifest. Use when: testing.
metadata:
  version: 0.1.0
---

# bareagent-plugin

Fixture content.
EOF

cat > "$PREPARE_FIXTURE_DIR/bareagent-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "bareagent-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin with a bare string in agents[], which is not normalisable.",
  "skills": [
    { "name": "bareagent-plugin", "source": "." }
  ],
  "commands": [],
  "agents": ["bare-agent-entry"]
}
EOF

cat > "$PREPARE_FIXTURE_DIR/objentry-plugin/SKILL.md" <<'EOF'
---
name: objentry-plugin
description: Throwaway fixture skill backing the object-form commands[]/agents[] positive control. Use when: testing.
metadata:
  version: 0.1.0
---

# objentry-plugin

Fixture content. The source directory also holds fixture-command.md and
fixture-agent.md; naming them here keeps validate-skill.sh's reference check green.
EOF

cat > "$PREPARE_FIXTURE_DIR/objentry-plugin/fixture-command.md" <<'EOF'
---
description: Throwaway fixture command, object-form. Use when: testing.
---

Fixture command body.
EOF

cat > "$PREPARE_FIXTURE_DIR/objentry-plugin/fixture-agent.md" <<'EOF'
---
name: fixture-agent
description: Throwaway fixture agent, object-form. Use when: testing.
tools: Read
---

Fixture agent body.
EOF

cat > "$PREPARE_FIXTURE_DIR/objentry-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "objentry-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin whose commands[] and agents[] are object-form and must still build.",
  "skills": [
    { "name": "objentry-plugin", "source": "." }
  ],
  "commands": [
    { "name": "fixture-command", "source": "./fixture-command.md" }
  ],
  "agents": [
    { "name": "fixture-agent", "source": "./fixture-agent.md" }
  ]
}
EOF

# ============================================================
# Sync invocations
# ============================================================
#
# Fourteen sync runs, all from the same throwaway cwd, followed by six direct
# prepare-plugin.sh invocations:
#   1. plain sync of monorepo/            — the main hygiene surface
#   2. --add added-skill on monorepo-add/ — the SECOND filter site (line ~197)
#   3. plain sync of monorepo-empty/      — the empty-skill-list branch
#   4. plain sync of monorepo-dashn/      — a -n skill reached through discovery
#   5. --skills -n on monorepo-skillsn/   — the same name, through --skills
#   6. --add -n on monorepo-addn/         — the same name, through --add
#   7. --add , on monorepo-addcomma/      — must fail loudly, not silently abort
#   8. plain sync of monorepo-buildfail/  — a failing auto-build must stay diagnosable
#   9. plain sync of monorepo-gitignore/  — a pre-existing .gitignore with no /build/
#  10. plain sync of monorepo-hooks/      — issue #77's three no-ops plus its positive control
#  11. second sync of monorepo-hooks/     — issue #77's error path, after the hooks source
#                                           is removed and the fixture's SKILL.md is bumped
#                                           to force a rebuild attempt
#  12. plain sync of monorepo-legacy/     — issue #73: a legacy bare-string manifest's
#                                           first build, through a sync
#  13. second sync of monorepo-legacy/    — the same manifest once published, so the
#                                           auto-build stage's drift read is reached
#  14. plain sync of monorepo-legacyref/  — the same manifest with its skill refused, so
#                                           the reversion-guard read is reached
#
# Run 2 exists because sync-monorepo.sh filters at two independent sites and a
# single no-`--add` invocation executes only one of them. Reverting the filter
# on the --add branch alone reproduces #74 verbatim while every run-1 assertion
# stays green.
#
# Runs 4-6 are three runs rather than one for the same reason: discover_skills()
# emits names from three independent expressions, and each one had its own copy
# of the `echo`-eats-`-n` defect. Reverting any single one leaves the other two
# green — verified, one revert at a time.
#
# Runs 7, 8, 11 and 14 are the ones expected to exit non-zero. An ADD_SKILL that reduces to
# nothing after comma-splitting (e.g. the literal argument `,`) used to leave
# the discovery pipeline's trailing `grep -v '^$'` with no line to match: it
# exited 1 and `set -e` killed the run with rc=1 and empty stderr — no
# explanation. discover_skills() now checks for that empty result itself and
# exits with a message naming the offending argument. run_sync()'s `|| rc=$?`
# already tolerates a non-zero sync, so capturing this run does not require
# touching the harness's own `set -e` posture. `--skills ,` was checked for the
# same shape and does not have it: with no `--add`, an empty result there is
# just the ordinary "0 skills to sync" case (defect 5, above) and the run exits
# 0 by design, so it gets no separate assertion.
#
# Run 8 is the only one using the second SKILLS_HOME. It is a separate run and a
# separate home so the deliberate build failure stays confined to it: the
# auto-build stage scans $SKILLS_HOME/*/plugin-manifest.json on every invocation,
# so a broken manifest in the shared home would print into all eight other runs
# that share it (runs 1-7 and 9 — runs 10-11 use the third, hooks-only, home).
#
# Run 9 is the only monorepo that starts with a .gitignore already on disk, which
# is the only way to reach write_file's "already exists" branch — the branch an
# already-published monorepo takes on every sync, and the one the template fix
# cannot reach.
#
# Run 10 exercises issue #77's three legal no-ops (hooks absent, hooks.source
# null, hooks.source "") and its one positive control (hooks.source naming a
# real directory) in a single sync, plus issue #79: this run's own generated
# READMEs — root and all four auto-built plugins' — are asserted to carry the
# --github-user value forwarded to it rather than the "USERNAME" fallback
# prepare-plugin.sh's own `gh api user` lookup produces when unauthenticated
# (the gh shim above guarantees that path is always unauthenticated).
#
# Run 11 is the only run that touches monorepo-hooks/ a second time. Between
# runs 10 and 11, hooks-ok-plugin's hooks-src/ is deleted and its SKILL.md is
# rewritten to a new version, so the auto-build stage's drift check (comparing
# SKILL.md between skills-home and the already-published monorepo copy) forces
# a rebuild attempt rather than skipping it as unchanged. That rebuild must fail
# --- a declared, non-empty hooks.source that no longer resolves to a directory
# is issue #77's actual error case, not a fourth no-op --- and the already-
# published plugins/hooks-ok-plugin/hooks/ from run 10 must survive, because
# the sync's existing rsync --delete only runs on the success branch (the same
# structure run 8's BUILDFAIL fixture already proves for a missing skill
# source). This is why the fixture needs two runs rather than one: run 10 alone
# cannot exercise the "already published, must not be deleted" half of the #77
# error case.
#
# SKILLS_HOME is an explicit first argument rather than an environment prefix on
# the call (`VAR=x run_sync …`): whether such an assignment persists past a shell
# *function* differs between bash's default and POSIX modes, and a home that
# leaked into the following run would be a silent cross-run contamination.

run_sync() {
    local skills_home="$1" monorepo="$2" stdout_log="$3" stderr_log="$4"
    shift 4
    local rc=0
    (
        cd "$RUN_CWD"
        PATH="$GH_SHIM_DIR:$PATH" \
        SKILLS_HOME="$skills_home" \
            "$SYNC_SCRIPT" --github-user harness-fixture-user "$@" "$monorepo"
    ) >"$stdout_log" 2>"$stderr_log" || rc=$?
    return "$rc"
}

# seed_top_level_skill <monorepo-dir>: gives a fixture monorepo one top-level skill.
# Since #167 sync-monorepo.sh refuses a plugin-only monorepo (plugins/*/.claude-plugin/
# plugin.json and no top-level skill directory; see "Issue #167" at the end of this
# file). A first sync into an empty directory that only auto-builds plugins leaves
# exactly that, so fixtures that sync the same monorepo a second time (the hooks
# and legacy-manifest rebuild runs) get one seed skill to stay on the old layout.
seed_top_level_skill() {
    mkdir -p "$1/seed-skill"
    cat > "$1/seed-skill/SKILL.md" <<'SEEDEOF'
---
name: seed-skill
description: Throwaway fixture skill that keeps a second sync from being refused as plugin-only (#167). Use when: testing.
metadata:
  version: 1.0.0
---

# seed-skill
SEEDEOF
}

# The init fixture publishes only to its local bare remote.
init370="$SCRATCH_DIR/public-init"
mkdir -p "$init370/bin" "$init370/home"
seed_top_level_skill "$init370/skills"
HOME="$init370/home" git config --global user.name "Fixture Author"
HOME="$init370/home" git config --global user.email fixture@example.invalid
git init -q --bare "$init370/remote.git"
cat > "$init370/bin/gh" <<'SHIM'
#!/bin/bash
{ printf '%q ' "$@"; printf '\n'; } >> "$INIT_FIXTURE/gh.log"
case "$1 $2" in
    "api user") echo fixture ;;
    "repo view") exit 1 ;;
    "repo create")
        for arg in "$@"; do
            if [[ "$arg" == --push ]]; then
                exec git push -q "$INIT_FIXTURE/remote.git" HEAD:refs/heads/fixture
            fi
        done ;;
    *) exit 1 ;;
esac
SHIM
cat > "$init370/bin/git" <<'SHIM'
#!/bin/bash
case " $* " in
    *" commit "*) echo commit >> "$INIT_FIXTURE/commit.log" ;;
    *" diff "*"--cached "*)
        printf '%s\n' "$*" >> "$INIT_FIXTURE/diff.log"
        if [[ -f "$INIT_FIXTURE/fail-diff" ]]; then
            case " $* " in
                *" --name-only "*) kind=names ;;
                *) kind=content ;;
            esac
            [[ "$kind" != "$(cat "$INIT_FIXTURE/fail-diff")" ]] || exit 2
        fi ;;
esac
exec "$INIT_REAL_GIT" "$@"
SHIM
chmod +x "$init370/bin/gh" "$init370/bin/git"
init_real_git=$(command -v git)
run_init_fixture() {
    local target="$1"
    shift
    : > "$init370/gh.log"
    : > "$init370/diff.log"
    : > "$init370/commit.log"
    init_rc=0
    ( cd "$RUN_CWD"
      PATH="$init370/bin:$PATH" HOME="$init370/home" SKILLS_HOME="$init370/skills" \
          INIT_FIXTURE="$init370" INIT_REAL_GIT="$init_real_git" \
          "$SYNC_SCRIPT" --init --add seed-skill "$@" "$target"
    ) > "$init370/out" 2> "$init370/err" || init_rc=$?
}

init_hook_pattern=$(grep '^SECRET_PATTERN=' "$REPO_ROOT/scripts/pre-commit.sh")
init_lib="$(dirname "$SYNC_SCRIPT")/_lib.sh"
assert_eq "the init scan uses the pre-commit content pattern" "$init_hook_pattern" \
    "$(sed -n 's/^[[:space:]]*\(SECRET_PATTERN=.*\)/\1/p' "$init_lib")"
assert_contains "init help explains how to resolve a scan finding" "fix or remove" "$("$SYNC_SCRIPT" --help | tr '[:upper:]' '[:lower:]')"
run_init_fixture "$init370/no-consent"
assert_eq "init requires public visibility consent" 1 "$init_rc"
assert_contains "the consent refusal names the required flag" "--public" "$(cat "$init370/err")"
assert_eq "the consent refusal leaves the destination absent" absent "$([[ -e "$init370/no-consent" ]] && echo present || echo absent)"
assert_eq "the consent refusal makes no GitHub calls" "" "$(cat "$init370/gh.log")"
run_init_fixture "$init370/preview" --dry-run
assert_eq "an init preview works without public visibility consent" 0 "$init_rc"
assert_eq "an init preview leaves the destination absent" absent "$([[ -e "$init370/preview" ]] && echo present || echo absent)"

init_repo="$init370/repo"
init_skill="$init370/skills/seed-skill"
mkdir -p "$init_skill/references"
init_sample='AK''IA''12345678''90ABCDEF'
printf '%s\n' "$init_sample" > "$init_skill/references/fixture.md"
run_init_fixture "$init_repo" --public
assert_eq "staged secret content refuses init" 1 "$init_rc"
assert_contains "the refusal identifies the content finding" "seed-skill/references/fixture.md (secret content)" "$(cat "$init370/err")"
assert_contains "the refusal explains how to resolve the finding" "fix or remove" "$(tr '[:upper:]' '[:lower:]' < "$init370/err")"
assert_eq "diagnostics keep matched content private" absent \
    "$(grep -qF "$init_sample" "$init370/out" "$init370/err" && echo present || echo absent)"
assert_eq "a refused scan leaves the repository uninitialised" absent "$([[ -e "$init_repo/.git" ]] && echo present || echo absent)"
assert_eq "a refused scan never calls git commit" "" "$(cat "$init370/commit.log")"
assert_eq "a refused scan never requests repository creation" "" "$(grep '^repo create ' "$init370/gh.log" || true)"
assert_eq "a refused scan leaves the remote empty" "" "$(git --git-dir="$init370/remote.git" for-each-ref)"

printf 'Reviewed fixture.\n' > "$init_skill/references/fixture.md"
mkdir -p "$init_repo/config"
for name in .env .env.local credentials.json serviceAccount.json cert.pem cert.key cert.p12 cert.pfx .env.local.example; do
    touch "$init_repo/config/$name"
done
run_init_fixture "$init_repo" --public
assert_eq "staged secret filenames refuse init" 1 "$init_rc"
for name in .env .env.local; do
    assert_contains "the refusal identifies $name" "config/$name (environment filename)" "$(cat "$init370/err")"
done
for name in credentials.json serviceAccount.json cert.pem cert.key cert.p12 cert.pfx; do
    assert_contains "the refusal identifies $name" "config/$name (key or credential filename)" "$(cat "$init370/err")"
done
assert_not_contains "an environment example is allowed" ".env.local.example" "$(cat "$init370/err")"
find "$init_repo/config" -type f ! -name .env.local.example -delete
for kind in names content; do
    echo "$kind" > "$init370/fail-diff"
    run_init_fixture "$init_repo" --public
    assert_eq "an unreadable $kind diff refuses init" 1 "$init_rc"
    assert_contains "the $kind diff failure explains the refusal" "could not scan" "$(cat "$init370/err")"
    assert_eq "the $kind diff failure never calls git commit" "" "$(cat "$init370/commit.log")"
    assert_eq "the $kind diff failure leaves no Git metadata" absent "$([[ -e "$init_repo/.git" ]] && echo present || echo absent)"
    assert_eq "the $kind diff failure never requests repository creation" "" "$(grep '^repo create ' "$init370/gh.log" || true)"
done
rm "$init370/fail-diff"
run_init_fixture "$init_repo" --public
assert_eq "the corrected tree can be initialised" 0 "$init_rc"
assert_eq "the retry scans the corrected tree" yes "$([[ -s "$init370/diff.log" ]] && echo yes || echo no)"
assert_contains "the clean init requests public visibility" ' --public ' "$(grep '^repo create ' "$init370/gh.log" || true)"
assert_eq "the clean init publishes the reviewed file" "Reviewed fixture." \
    "$(git --git-dir="$init370/remote.git" show refs/heads/fixture:seed-skill/references/fixture.md 2>/dev/null || true)"

# Only additions in the index count, including additions made during an edit.
init_edits="$init370/edits"
git init -q "$init_edits"
printf '%s\n' "$init_sample" "$init_sample" > "$init_edits/notes"
touch "$init_edits/old.key"
git -C "$init_edits" add -A
HOME="$init370/home" git -C "$init_edits" commit -qm baseline
printf '%s\n' "$init_sample" 'reviewed' > "$init_edits/notes"
git -C "$init_edits" rm -q old.key
git -C "$init_edits" add notes
printf 'additional line %s\n' "$init_sample" >> "$init_edits/notes"
init_scan_rc=0
init_findings=$(cd "$init_edits" && source "$init_lib" && staged_secret_hits) || init_scan_rc=$?
assert_eq "the scan accepts previously committed and unstaged content" 0 "$init_scan_rc"
assert_eq "only staged additions produce findings" "" "$init_findings"
git -C "$init_edits" add notes
init_findings=$(cd "$init_edits" && source "$init_lib" && staged_secret_hits) || true
assert_eq "the edited file reports only its path and pattern class" "notes (secret content)" "$init_findings"

# Check every source kind through both public entry points, with logs outside
# the snapshots. Each fixture has an existing build and monorepo to preserve.
check_refused_source() {
    local kind="$1" field="$2" reason="$3" root="$SCRATCH_DIR/source-$1"
    local diagnostic="${4:-source is outside the allowed roots}"
    local skills="$root/skills" repo="$root/repo" outside="$root/skills-other"
    local pack="$skills/pack" manifest="$skills/pack/plugin-manifest.json"
    local before rc mode entry source index options=()
    mkdir -p "$pack" "$outside" "$root/output" "$repo"
    printf 'Keep this build.\n' > "$root/output/previous"
    seed_top_level_skill "$skills"
    mv "$skills/seed-skill/SKILL.md" "$pack/SKILL.md"
    cp "$pack/SKILL.md" "$outside/SKILL.md"
    case "$kind" in
        skill) source="$outside" ;;
        command) source="../../skills-other/SKILL.md" ;;
        agent) source="$outside/SKILL.md" ;;
        hooks) source="$outside" ;;
        linked-file) ln -s "$outside/SKILL.md" "$pack/entry.md"; source=entry.md ;;
        linked-dir) ln -s "$outside" "$pack/entries"; source=entries ;;
        command-file|agent-file)
            printf '%s\n' '---' 'tools: Read' '---' 'Fixture entry.' > "$skills/regular.md"
            ln -s regular.md "$skills/entry.md"
            source=../entry.md ;;
        SKILL.md|LICENSE|scripts|hooks-entry)
            source=../entries
            mkdir -p "$skills/entries"
            case "$kind" in
                SKILL.md) ln -s "$pack/SKILL.md" "$skills/entries/SKILL.md" ;;
                hooks-entry) ln -s "$pack/SKILL.md" "$skills/entries/entry" ;;
                LICENSE|scripts)
                    sed 's/seed-skill/entry/g' "$pack/SKILL.md" > "$skills/entries/SKILL.md"
                    if [[ "$kind" == LICENSE ]]; then
                        ln -s SKILL.md "$skills/entries/LICENSE"
                    else
                        mkdir "$skills/entries/scripts"
                        ln -s ../SKILL.md "$skills/entries/scripts/entry"
                        ln -s entries "$skills/alias"
                        source=../alias
                    fi ;;
            esac ;;
        secret-env) printf 'Fixture entry.\n' > "$pack/.env.local"; source=.env.local ;;
        secret-pem) printf 'Fixture entry.\n' > "$pack/entry.pem"; source=entry.pem ;;
        secret-key) printf '%s\n' '---' 'tools: Read' '---' 'Fixture entry.' > "$pack/entry.key"; source=entry.key ;;
        secret-env-upper) printf 'Fixture entry.\n' > "$pack/.ENV"; source=.ENV ;;
        secret-pem-upper) printf '%s\n' '---' 'tools: Read' '---' 'Fixture entry.' > "$pack/x.PEM"; source=x.PEM ;;
        secret-env-agent) printf '%s\n' '---' 'tools: Read' '---' 'Fixture entry.' > "$pack/.env"; source=.env ;;
        git-dir|git-alias)
            mkdir -p "$pack/.git"
            cp "$pack/SKILL.md" "$pack/.git/entry.md"
            source=".git/entry.md"
            if [[ "$kind" == git-alias ]]; then
                source=".Git/entry.md"
                if [[ ! -f "$pack/$source" ]]; then
                    # A case-sensitive volume cannot reach the Git directory through .Git.
                    echo "SKIP: git-alias $field on this case-sensitive volume" | tee "$SCRATCH_DIR/$kind.skip"
                    return 0
                fi
            fi ;;
    esac
    jq -n --arg field "$field" --arg src "$source" '
        {name:"pack", version:"1.0.0", description:"Fixture plugin.",
         skills:[{name:"seed-skill", source:"."}]}
        | if $field == "hooks" then .hooks = {source:$src}
          else .[$field] += [{name:"entry", source:$src}] end
    ' > "$manifest"
    case "$field" in
        hooks) index=hooks.source ;;
        skills) index='skills[1].source' ;;
        *) index="${field}[0].source" ;;
    esac
    for mode in preview publish; do
        options=()
        if [[ "$mode" == preview ]]; then options=(--dry-run); fi
        for entry in prepare sync; do
            before=$(tree_digest "$root")
            rc=0
            if [[ "$entry" == prepare ]]; then
                SKILLS_HOME="$skills" "$PREPARE_SCRIPT" --github-user fixture --output-dir "$root/output" \
                    ${options[@]+"${options[@]}"} "$manifest" >"$SCRATCH_DIR/source.out" 2>"$SCRATCH_DIR/source.err" || rc=$?
            else
                run_sync "$skills" "$repo" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" \
                    --skills pack ${options[@]+"${options[@]}"} || rc=$?
            fi
            assert_eq "$entry $mode refuses $kind $reason" 1 "$rc"
            assert_contains "$entry $mode identifies the refused $kind field" \
                "$index: $diagnostic" "$(cat "$SCRATCH_DIR/source.err")"
            assert_eq "$entry $mode preserves all fixture files for $kind" "$before" "$(tree_digest "$root")"
        done
    done
    echo ran > "$SCRATCH_DIR/refused-$kind.ran"
}
check_refused_source skill skills "outside the allowed roots"
check_refused_source command commands "outside the allowed roots"
check_refused_source agent agents "outside the allowed roots"
check_refused_source hooks hooks "outside the allowed roots"
check_refused_source linked-file agents "outside the allowed roots"
check_refused_source linked-dir skills "outside the allowed roots"
check_refused_source git-dir commands "in a .git directory"
check_refused_source git-alias commands "in a .git directory on a case-insensitive volume"
for kind396 in git-dir git-alias; do
    if [[ -f "$SCRATCH_DIR/refused-$kind396.ran" ]] || [[ -f "$SCRATCH_DIR/$kind396.skip" ]]; then
        echo "PASS: the $kind396 check ran or reported a skip"
    else
        echo "FAIL: the $kind396 check neither ran nor reported a skip"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
done

check_refused_source command-file commands "symlinks" "refusing to copy a symlink"
check_refused_source agent-file agents "symlinks" "refusing to copy a symlink"
check_refused_source SKILL.md skills "symlinks" "refusing to copy a symlink"
check_refused_source LICENSE skills "symlinks" "refusing to copy a symlink"
check_refused_source scripts skills "symlinks" "refusing to copy a symlink"
check_refused_source hooks-entry hooks "symlinks" "refusing to copy a symlink"

check_missing_sources() {
    local mode="$1" root="$SCRATCH_DIR/missing-$1" before rc=0 kind
    shift
    mkdir -p "$root/output"
    printf 'Keep this build.\n' > "$root/output/previous"
    cat > "$root/plugin-manifest.json" <<'JSON'
{
    "name": "pack", "version": "1.0.0", "description": "Fixture plugin.",
    "skills": [{"name": "entry", "source": "missing skill"}],
    "commands": [{"name": "entry", "source": "missing command"}],
    "agents": [{"name": "entry", "source": "missing agent"}],
    "hooks": {"source": "missing hooks"}
}
JSON
    # Exercise existing paths of the wrong type as well as absent paths.
    mkdir "$root/missing agent"
    touch "$root/missing hooks"
    before=$(tree_digest "$root/output")
    "$PREPARE_SCRIPT" --github-user fixture --output-dir "$root/output" "$@" \
        "$root/plugin-manifest.json" >"$root/stdout" 2>"$root/stderr" || rc=$?
    assert_eq "prepare $mode rejects missing sources" 1 "$rc"
    for kind in skill command agent hooks; do
        assert_line_present "prepare $mode names missing $kind source" \
            "  ERROR: $kind source not found: $root/missing $kind" "$(cat "$root/stderr")"
    done
    assert_eq "prepare $mode preserves the previous build" "$before" "$(tree_digest "$root/output")"
}
check_missing_sources publish
check_missing_sources preview --dry-run

# Both copy helpers also protect callers that use them directly.
copy370="$SCRATCH_DIR/copy-backstops"
mkdir -p "$copy370/files"
touch "$copy370/regular"
ln -s ../regular "$copy370/files/entry"
for helper370 in copy_file copy_dir; do
    src370="$copy370/files"
    if [[ "$helper370" == copy_file ]]; then src370="$src370/entry"; fi
    rc370=0
    ( source "$(dirname "$SYNC_SCRIPT")/_lib.sh"; DRY_RUN=false
      "$helper370" "$src370" "$copy370/output" fixture
    ) >"$SCRATCH_DIR/source.out" 2>"$SCRATCH_DIR/source.err" || rc370=$?
    assert_eq "$helper370 refuses a symlink" 1 "$rc370"
    assert_contains "$helper370 identifies the refused copy" "Error: fixture: refusing to copy a symlink" "$(cat "$SCRATCH_DIR/source.err")"
    assert_eq "$helper370 preserves the destination" "" "$(find "$copy370" -name output)"
    rm -rf "$copy370/output"
done

# Discovery and explicit selection both check bare skills before any writes.
bare370="$SCRATCH_DIR/bare-links"
seed_top_level_skill "$bare370/skills"
cp -R "$bare370/skills/seed-skill" "$bare370/skills/z-last"
ln -s SKILL.md "$bare370/skills/z-last/LICENSE"
mkdir -p "$bare370/existing/seed-skill" "$bare370/existing/z-last"
for mode370 in discover preview init; do
    repo370="$bare370/existing"
    options370=()
    case "$mode370" in
        preview) options370=(--dry-run --skills seed-skill,z-last) ;;
        init) repo370="$bare370/new"; options370=(--init --public --add seed-skill,z-last) ;;
    esac
    before370=$(tree_digest "$bare370")
    rc370=0
    run_sync "$bare370/skills" "$repo370" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" \
        ${options370[@]+"${options370[@]}"} || rc370=$?
    assert_eq "$mode370 refuses a symlink in a selected bare skill" 1 "$rc370"
    assert_contains "$mode370 identifies the refused copy" "refusing to copy a symlink" "$(cat "$SCRATCH_DIR/source.err")"
    assert_eq "$mode370 preserves the entire fixture" "$before370" "$(tree_digest "$bare370")"
done

# A selected directory still needs a scan when its SKILL.md link is dangling.
rm "$bare370/skills/z-last/LICENSE" "$bare370/skills/z-last/SKILL.md"
ln -s missing "$bare370/skills/z-last/SKILL.md"
rc370=0
before370=$(tree_digest "$bare370")
run_sync "$bare370/skills" "$bare370/explicit" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" \
    --skills seed-skill,z-last || rc370=$?
assert_eq "a dangling SKILL.md in a selected skill is refused" 1 "$rc370"
assert_contains "the dangling file is identified as a symlink" "refusing to copy a symlink" "$(cat "$SCRATCH_DIR/source.err")"
assert_eq "a dangling SKILL.md preserves the entire fixture" "$before370" "$(tree_digest "$bare370")"

# Check the assembled plugin, top-level copy and resynced plugin separately.
ex370="$SCRATCH_DIR/publish-excludes"
seed_top_level_skill "$ex370/skills"
seed_top_level_skill "$ex370/repo"
skill370="$ex370/skills/seed-skill"
published370="$ex370/repo/plugins/pack/skills/seed-skill"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$skill370/plugin-manifest.json"
for section370 in scripts references; do
    dir370="$skill370/$section370"
    mkdir -p "$dir370/.git" "$dir370/.claude" "$dir370/node_modules" "$dir370/__pycache__"
    ln -s ../keep "$dir370/.git/entry"
    touch "$dir370/.claude/file" "$dir370/node_modules/file" "$dir370/__pycache__/file"
    touch "$dir370/.env" "$dir370/.env.local" "$dir370/sample.key" "$dir370/sample.pem" "$dir370/cache.pyc" "$dir370/.DS_Store"
    printf 'original\n' > "$dir370/keep"
done
check_publish_excludes() {
    local label="$1" skill="$2" section
    for section in scripts references; do
        assert_file_exists "$label includes the regular $section file" "$skill/$section/keep"
        assert_eq "$label omits excluded $section entries" "" \
            "$(find "$skill/$section" -mindepth 1 ! -name keep -print 2>/dev/null)"
    done
}
rc370=0
"$PREPARE_SCRIPT" --github-user fixture --output-dir "$ex370/build" "$skill370/plugin-manifest.json" \
    >"$SCRATCH_DIR/source.out" 2>"$SCRATCH_DIR/source.err" || rc370=$?
assert_eq "a build accepts a skill with excluded entries" 0 "$rc370"
check_publish_excludes "the build" "$ex370/build/skills/seed-skill"
for pass370 in publish unchanged resync references-only; do
    if [[ "$pass370" == unchanged ]]; then
        touch "$skill370/scripts/.env.second"
    elif [[ "$pass370" == resync ]]; then
        for section370 in scripts references; do
            printf 'updated fixture content\n' >> "$skill370/$section370/keep"
        done
    elif [[ "$pass370" == references-only ]]; then
        printf 'reference revision\n' >> "$skill370/references/keep"
    fi
    rc370=0
    run_sync "$ex370/skills" "$ex370/repo" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" || rc370=$?
    assert_eq "$pass370 completes with excluded entries" 0 "$rc370"
    check_publish_excludes "$pass370 top-level skill" "$ex370/repo/seed-skill"
    check_publish_excludes "$pass370 plugin" "$published370"
    if [[ "$pass370" == unchanged ]]; then
        assert_not_contains "excluded entries cause no plugin resync" "Plugin resync:" "$(cat "$SCRATCH_DIR/source.out")"
    elif [[ "$pass370" == resync ]]; then
        for section370 in scripts references; do
            assert_contains "resync updates the regular $section370 file" "updated fixture content" "$(cat "$published370/$section370/keep")"
        done
    elif [[ "$pass370" == references-only ]]; then
        assert_contains "a references-only edit reaches the published plugin" "reference revision" "$(cat "$published370/references/keep")"
    fi
done

# Use a published plugin with its skills directory linked to a fixture in the same repo.
linked370="$ex370/linked-repo"
seed_top_level_skill "$linked370"
mkdir "$linked370/plugins"
cp -R "$ex370/build" "$linked370/plugins/pack"
mv "$linked370/plugins/pack/skills" "$linked370/.decoy"
ln -s ../../.decoy "$linked370/plugins/pack/skills"
before370=$(tree_digest "$linked370")
decoy370=$(tree_digest "$linked370/.decoy")
rc370=0
run_sync "$ex370/skills" "$linked370" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" || rc370=$?
assert_eq "a linked plugin skills directory is refused" 1 "$rc370"
assert_eq "the plugin skills decoy is unchanged" "$decoy370" "$(tree_digest "$linked370/.decoy")"
assert_eq "the refused sync preserves the monorepo" "$before370" "$(tree_digest "$linked370")"

# A plugin without a manifest can resync a skill outside the selected list.
rm "$skill370/plugin-manifest.json"
mkdir "$ex370/skills/selected"
cp "$skill370/SKILL.md" "$ex370/skills/selected/SKILL.md"
ln -s keep "$skill370/scripts/linked"
before370=$(tree_digest "$ex370")
rc370=0
run_sync "$ex370/skills" "$ex370/repo" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" --skills selected || rc370=$?
assert_eq "resync refuses a symlink in a manifestless plugin source" 1 "$rc370"
assert_contains "resync identifies the refused copy" "refusing to copy a symlink" "$(cat "$SCRATCH_DIR/source.err")"
assert_eq "resync preserves the entire fixture" "$before370" "$(tree_digest "$ex370")"
rm "$skill370/scripts/linked"

mkdir -p "$ex370/repo/plugins/pack/agents" "$HOME/.claude/agents"
printf '%s\n' '---' 'tools: Read' '---' 'Fixture agent.' > "$ex370/repo/plugins/pack/agents/resync.md"
printf '\nAgent `resync`.\n' >> "$ex370/repo/plugins/pack/README.md"
ln -s "$skill370/SKILL.md" "$HOME/.claude/agents/resync.md"
before370=$(tree_digest "$ex370")
rc370=0
run_sync "$ex370/skills" "$ex370/repo" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" --skills selected || rc370=$?
assert_eq "resync refuses a symlinked agent source" 1 "$rc370"
assert_contains "resync identifies the refused agent copy" "refusing to copy a symlink" "$(cat "$SCRATCH_DIR/source.err")"
assert_eq "a refused agent preserves the entire fixture" "$before370" "$(tree_digest "$ex370")"
rm "$HOME/.claude/agents/resync.md"

# Exercise the skills home default, the two Claude file roots, and a repository
# source which the sync must also make available to its child build.
root370="$SCRATCH_DIR/allowed-sources"
skills370="$HOME/.claude/skills"
repo370="$root370/repo"
mkdir -p "$skills370/pack" "$repo370" "$HOME/.claude/commands" "$HOME/.claude/agents"
seed_top_level_skill "$skills370"
cp "$skills370/seed-skill/SKILL.md" "$skills370/pack/SKILL.md"
printf 'Fixture command.\n' > "$HOME/.claude/commands/entry.md"
printf '%s\n' '---' 'tools: Read' '---' 'Fixture agent.' > "$HOME/.claude/agents/entry.md"
printf 'Repository command.\n' > "$repo370/repo-entry.md"
jq -n --arg repo "$repo370/repo-entry.md" '
    {name:"pack", version:"1.0.0", description:"Fixture plugin.",
     skills:[{name:"seed-skill", source:"../seed-skill"}],
     commands:[{name:"local", source:"~/.claude/commands/entry.md"}, {name:"repo", source:$repo}],
     agents:[{name:"local", source:"~/.claude/agents/entry.md"}]}
' > "$skills370/pack/plugin-manifest.json"
for entry370 in prepare sync; do
    rc370=0
    if [[ "$entry370" == prepare ]]; then
        output370="$root370/build"
        ( unset SKILLS_HOME; MONOREPO_DIR="$repo370" "$PREPARE_SCRIPT" --github-user fixture \
            --output-dir "$output370" "$skills370/pack/plugin-manifest.json" ) \
            >"$SCRATCH_DIR/source.out" 2>"$SCRATCH_DIR/source.err" || rc370=$?
    else
        output370="$repo370/plugins/pack"
        ( unset MONOREPO_DIR; run_sync "$skills370" "$repo370" "$SCRATCH_DIR/source.out" "$SCRATCH_DIR/source.err" \
            --skills pack ) || rc370=$?
    fi
    assert_eq "$entry370 publishes sources in the allowed roots" 0 "$rc370"
    for file370 in skills/seed-skill/SKILL.md commands/local.md commands/repo.md agents/local.md; do
        assert_file_exists "$entry370 publishes $file370" "$output370/$file370"
    done
done

# A commands-only plugin has no first skill to supply its release notes.
mkdir -p "$root370/command-pack/null"
printf 'Release notes from another skill.\n' > "$root370/command-pack/null/CHANGELOG.md"
cp "$skills370/seed-skill/SKILL.md" "$root370/command-pack/null/SKILL.md"
printf '\n## Quick Check\n\nUsage from another skill.\n' >> "$root370/command-pack/null/SKILL.md"
jq 'del(.skills, .agents) | .commands = [.commands[0]]' "$skills370/pack/plugin-manifest.json" \
    > "$root370/command-pack/plugin-manifest.json"
rc370=0
"$PREPARE_SCRIPT" --github-user fixture --output-dir "$root370/commands-only" \
    "$root370/command-pack/plugin-manifest.json" >"$SCRATCH_DIR/source.out" 2>"$SCRATCH_DIR/source.err" || rc370=$?
assert_eq "a commands-only plugin publishes" 0 "$rc370"
assert_not_contains "a commands-only plugin omits release notes from undeclared skills" \
    "Release notes from another skill" "$(cat "$root370/commands-only/CHANGELOG.md")"
assert_not_contains "a commands-only plugin omits usage from undeclared skills" \
    "Usage from another skill" "$(cat "$root370/commands-only/README.md")"

# The auto-build stage explicitly uses this temp parent on both BSD and GNU.
# Resolve symlinks first (macOS /tmp -> private/tmp): `find` on a symlinked
# root lists nothing, which would let the cleanup assertion pass vacuously.
MKTEMP_PARENT="$(cd "${TMPDIR:-/tmp}" && pwd -P)"

# LC_ALL=C so the two snapshots are ordered identically byte-wise whatever the
# ambient locale is — `comm` requires its inputs in the collation order it
# itself uses, and a locale-dependent `sort` is the classic way to violate that.
snapshot_mktemp_parent() {
    LC_ALL=C find "$MKTEMP_PARENT" -maxdepth 1 -mindepth 1 2>/dev/null | LC_ALL=C sort
}

# Positive control: the snapshot must see a directory created in MKTEMP_PARENT.
SNAPSHOT_PROBE="$MKTEMP_PARENT/snapshot-probe.$$.$RANDOM"
mkdir "$SNAPSHOT_PROBE"
SNAPSHOT_PROBE_SEEN=missing
if snapshot_mktemp_parent | grep -xF "$SNAPSHOT_PROBE" >/dev/null; then SNAPSHOT_PROBE_SEEN=present; fi
rmdir "$SNAPSHOT_PROBE"
assert_eq "snapshot_mktemp_parent sees a directory created in MKTEMP_PARENT" present "$SNAPSHOT_PROBE_SEEN"

TMP_BEFORE="$SCRATCH_DIR/mktemp-parent.before"
TMP_AFTER="$SCRATCH_DIR/mktemp-parent.after"
snapshot_mktemp_parent > "$TMP_BEFORE"

STDOUT_LOG="$SCRATCH_DIR/sync.stdout"
STDERR_LOG="$SCRATCH_DIR/sync.stderr"
SYNC_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_FIXTURE" "$STDOUT_LOG" "$STDERR_LOG" || SYNC_RC=$?
SYNC_STDOUT="$(cat "$STDOUT_LOG")"
SYNC_STDERR="$(cat "$STDERR_LOG")"

# The "Next steps" banner follows skill-kit:publish Step 5: a branch, named paths, a PR.
# It used to print `git add -A` and a bare `git push` (#210).
assert_contains "Next steps: stage the paths the sync wrote by name (#210)" \
    'git add -- <PATH>...' "$SYNC_STDOUT"
assert_contains "Next steps: open a PR, as in skill-kit:publish Step 5 (#210)" \
    'gh pr create --base <BASE_BRANCH>' "$SYNC_STDOUT"
assert_not_contains "Next steps: no git add -A (#210)" 'git add -A' "$SYNC_STDOUT"

ADD_STDOUT_LOG="$SCRATCH_DIR/add.stdout"
ADD_STDERR_LOG="$SCRATCH_DIR/add.stderr"
ADD_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_ADD_FIXTURE" "$ADD_STDOUT_LOG" "$ADD_STDERR_LOG" --add added-skill || ADD_RC=$?
ADD_STDOUT="$(cat "$ADD_STDOUT_LOG")"

EMPTY_STDOUT_LOG="$SCRATCH_DIR/empty.stdout"
EMPTY_STDERR_LOG="$SCRATCH_DIR/empty.stderr"
EMPTY_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_EMPTY_FIXTURE" "$EMPTY_STDOUT_LOG" "$EMPTY_STDERR_LOG" || EMPTY_RC=$?
EMPTY_STDOUT="$(cat "$EMPTY_STDOUT_LOG")"

DASHN_STDOUT_LOG="$SCRATCH_DIR/dashn.stdout"
DASHN_STDERR_LOG="$SCRATCH_DIR/dashn.stderr"
DASHN_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_DASHN_FIXTURE" "$DASHN_STDOUT_LOG" "$DASHN_STDERR_LOG" || DASHN_RC=$?
DASHN_STDOUT="$(cat "$DASHN_STDOUT_LOG")"

# Runs 5 and 6: the same -n name arriving through the two paths that bypass
# discovery's filter entirely, so run 4 above cannot stand in for either.
# --skills feeds the name straight to `printf … | tr`, and --add concatenates it
# onto the comma-joined existing set — where an *empty* existing set leaves the
# bare name as the sole argument. Both went through `echo` before, which eats a
# leading -n: --skills reported "Skills to sync (0):" and synced nothing while
# still exiting 0, and --add emitted nothing at all, so its trailing `grep -v`
# exited 1 and aborted the run with an empty stderr.
SKILLSN_STDOUT_LOG="$SCRATCH_DIR/skillsn.stdout"
SKILLSN_STDERR_LOG="$SCRATCH_DIR/skillsn.stderr"
SKILLSN_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_SKILLSN_FIXTURE" "$SKILLSN_STDOUT_LOG" "$SKILLSN_STDERR_LOG" --skills -n || SKILLSN_RC=$?
SKILLSN_STDOUT="$(cat "$SKILLSN_STDOUT_LOG")"

ADDN_STDOUT_LOG="$SCRATCH_DIR/addn.stdout"
ADDN_STDERR_LOG="$SCRATCH_DIR/addn.stderr"
ADDN_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_ADDN_FIXTURE" "$ADDN_STDOUT_LOG" "$ADDN_STDERR_LOG" --add -n || ADDN_RC=$?
ADDN_STDOUT="$(cat "$ADDN_STDOUT_LOG")"

# Run 7: an ADD_SKILL that is itself nothing but separators. Expected to fail —
# see the note above run_sync's definition. Captured the same way as every
# other run so a dying `run_sync` cannot take the harness down with it.
ADDCOMMA_STDOUT_LOG="$SCRATCH_DIR/addcomma.stdout"
ADDCOMMA_STDERR_LOG="$SCRATCH_DIR/addcomma.stderr"
ADDCOMMA_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_ADDCOMMA_FIXTURE" "$ADDCOMMA_STDOUT_LOG" "$ADDCOMMA_STDERR_LOG" --add , || ADDCOMMA_RC=$?
ADDCOMMA_STDERR="$(cat "$ADDCOMMA_STDERR_LOG")"

# Run 7b: the SAME argument against a POPULATED monorepo, which is the half the
# fixture above structurally cannot reach — and the half that was broken.
#
# MONOREPO_ADDCOMMA_FIXTURE is created bare, so `--add ,` there leaves the
# combined list empty and the guard fires. The guard used to test emptiness on
# the UNION, which is empty only when the monorepo is also empty: against a
# populated one, $existing kept the union non-empty, `--add ,` contributed
# nothing, and the run completed at rc=0 with the next-steps banner — the
# operator asked to add a skill, none was added, success reported. Measured
# before the fix: rc=0 populated, rc=1 empty.
#
# The fixture was the root cause, not the guard. The existing assertion looked
# like coverage of `--add ,` while exercising only the case that already worked,
# which is why the bug survived into the commit that fixed its twin in
# validate-pre-sync.sh. A second, populated fixture is the fix; asserting harder
# against the bare one could not have caught it.
MONOREPO_ADDCOMMAPOP_FIXTURE="$SCRATCH_DIR/monorepo-addcomma-populated"
mkdir -p "$MONOREPO_ADDCOMMAPOP_FIXTURE"
ADDCOMMAPOP_SEED_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_ADDCOMMAPOP_FIXTURE" \
    "$SCRATCH_DIR/addcommapop-seed.stdout" "$SCRATCH_DIR/addcommapop-seed.stderr" \
    --add demo-skill || ADDCOMMAPOP_SEED_RC=$?
ADDCOMMAPOP_README_BEFORE="$(cat "$MONOREPO_ADDCOMMAPOP_FIXTURE/README.md" 2>/dev/null || true)"

ADDCOMMAPOP_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_ADDCOMMAPOP_FIXTURE" \
    "$SCRATCH_DIR/addcommapop.stdout" "$SCRATCH_DIR/addcommapop.stderr" \
    --add , || ADDCOMMAPOP_RC=$?
ADDCOMMAPOP_STDOUT="$(cat "$SCRATCH_DIR/addcommapop.stdout")"
ADDCOMMAPOP_STDERR="$(cat "$SCRATCH_DIR/addcommapop.stderr")"

# --add and --skills together: they're parsed independently with no mutual
# exclusion in the argument loop, and discover_skills() returns from the
# --add branch without ever reading SKILLS_LIST — but the #80 post-loop guard
# gates on SKILLS_LIST alone. Before the mutual-exclusion check, this
# combination on a monorepo with no existing skill dirs would abort correctly
# but MISDIAGNOSE it: "--skills matched no valid skills ... from: 'anything'",
# naming a flag whose value was never actually consulted. The monorepo
# argument doesn't need to exist — the rejection is at parse time, before any
# directory is ever touched.
ADDSKILLS_STDOUT_LOG="$SCRATCH_DIR/addskills-conflict.stdout"
ADDSKILLS_STDERR_LOG="$SCRATCH_DIR/addskills-conflict.stderr"
ADDSKILLS_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$SCRATCH_DIR/monorepo-addskills-conflict-unused" "$ADDSKILLS_STDOUT_LOG" "$ADDSKILLS_STDERR_LOG" --add nosuchskill --skills anything || ADDSKILLS_RC=$?
ADDSKILLS_STDERR="$(cat "$ADDSKILLS_STDERR_LOG")"

# Runs 7a-7c: issue #80 — a --skills value that resolves to zero real skills
# must refuse rather than silently republish the catalogue. Each of the three
# fixtures below is first "populated" with a genuine sync (no --skills), which
# writes a real, non-empty catalogue row for demo-skill; the populate run's own
# rc/output is not asserted on (MONOREPO_FIXTURE's identical run already covers
# that path) — it exists purely to give the guard-triggering run something to
# protect or, in the positive control, to prove it still works.
SKILLSCOMMA_POPULATE_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_SKILLSCOMMA_FIXTURE" "$SCRATCH_DIR/skillscomma-populate.stdout" "$SCRATCH_DIR/skillscomma-populate.stderr" || SKILLSCOMMA_POPULATE_RC=$?
SKILLSCOMMA_README_BEFORE="$(cat "$MONOREPO_SKILLSCOMMA_FIXTURE/README.md" 2>/dev/null || true)"
SKILLSCOMMA_ROWS_BEFORE="$(skill_catalog_row_count "$MONOREPO_SKILLSCOMMA_FIXTURE/README.md")"

SKILLSCOMMA_STDOUT_LOG="$SCRATCH_DIR/skillscomma.stdout"
SKILLSCOMMA_STDERR_LOG="$SCRATCH_DIR/skillscomma.stderr"
SKILLSCOMMA_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_SKILLSCOMMA_FIXTURE" "$SKILLSCOMMA_STDOUT_LOG" "$SKILLSCOMMA_STDERR_LOG" --skills , || SKILLSCOMMA_RC=$?
SKILLSCOMMA_STDERR="$(cat "$SKILLSCOMMA_STDERR_LOG")"
SKILLSCOMMA_README_AFTER="$(cat "$MONOREPO_SKILLSCOMMA_FIXTURE/README.md" 2>/dev/null || true)"
SKILLSCOMMA_ROWS_AFTER="$(skill_catalog_row_count "$MONOREPO_SKILLSCOMMA_FIXTURE/README.md")"

# SKILLS_HOME_SKILLSBAD_FIXTURE starts with a plain demo-skill and NO
# plugin-manifest.json, so the populate run below cannot build a plugin yet —
# the manifest is added afterwards (see below), between the populate run and
# the guard-triggering one, so the latter is the run that would attempt the
# very first build if the guard did not stop it first.
cat > "$SKILLS_HOME_SKILLSBAD_FIXTURE/demo-skill/SKILL.md" <<'EOF'
---
name: demo-skill
description: Throwaway fixture skill used only by the sync-hygiene harness's --skills-nosuchskill guard-placement assertion. Use when: testing.
metadata:
  version: 0.1.0
---

# Demo Skill

Fixture content.
EOF

SKILLSBAD_POPULATE_RC=0
run_sync "$SKILLS_HOME_SKILLSBAD_FIXTURE" "$MONOREPO_SKILLSBAD_FIXTURE" "$SCRATCH_DIR/skillsbad-populate.stdout" "$SCRATCH_DIR/skillsbad-populate.stderr" || SKILLSBAD_POPULATE_RC=$?
SKILLSBAD_README_BEFORE="$(cat "$MONOREPO_SKILLSBAD_FIXTURE/README.md" 2>/dev/null || true)"
SKILLSBAD_ROWS_BEFORE="$(skill_catalog_row_count "$MONOREPO_SKILLSBAD_FIXTURE/README.md")"

# Mutate between the populate run and the guard-triggering run: add the
# manifest now, so the second run is the first one that ever sees it. Without
# the #80 guard, this run's plugin auto-build stage would find no
# plugins/skillsbad-plugin/.claude-plugin on disk yet and attempt a real
# first build (printing "AUTO-SYNCED"), proving the "aborts before auto-build"
# assertion below is not vacuous — a manifest present since populate time
# would already be built and drift-free, making that line absent regardless
# of whether the guard fired at all.
cat > "$SKILLS_HOME_SKILLSBAD_FIXTURE/demo-skill/plugin-manifest.json" <<'EOF'
{
  "name": "skillsbad-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin used only by the sync-hygiene harness's --skills-nosuchskill guard-placement assertion.",
  "skills": [
    {
      "name": "demo-skill",
      "source": "."
    }
  ],
  "commands": []
}
EOF

SKILLSBAD_STDOUT_LOG="$SCRATCH_DIR/skillsbad.stdout"
SKILLSBAD_STDERR_LOG="$SCRATCH_DIR/skillsbad.stderr"
SKILLSBAD_RC=0
run_sync "$SKILLS_HOME_SKILLSBAD_FIXTURE" "$MONOREPO_SKILLSBAD_FIXTURE" "$SKILLSBAD_STDOUT_LOG" "$SKILLSBAD_STDERR_LOG" --skills nosuchskill || SKILLSBAD_RC=$?
SKILLSBAD_STDOUT="$(cat "$SKILLSBAD_STDOUT_LOG")"
SKILLSBAD_STDERR="$(cat "$SKILLSBAD_STDERR_LOG")"
SKILLSBAD_README_AFTER="$(cat "$MONOREPO_SKILLSBAD_FIXTURE/README.md" 2>/dev/null || true)"
SKILLSBAD_ROWS_AFTER="$(skill_catalog_row_count "$MONOREPO_SKILLSBAD_FIXTURE/README.md")"

# Positive control: without this, a guard that refuses every --skills
# invocation (not just the zero-resolving ones) would pass both checks above.
SKILLSGOOD_POPULATE_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_SKILLSGOOD_FIXTURE" "$SCRATCH_DIR/skillsgood-populate.stdout" "$SCRATCH_DIR/skillsgood-populate.stderr" || SKILLSGOOD_POPULATE_RC=$?

# Remove the README the populate run just wrote before the real test run: a
# genuine rewrite is byte-identical to the populate output, so "was the row
# written by THIS run" is not observable from content alone once the file is
# already there. Deleting it first turns the row's mere presence afterwards
# into real proof the guard-triggering run itself performed the write, rather
# than the assertion passing vacuously off populate's leftover file.
rm -f "$MONOREPO_SKILLSGOOD_FIXTURE/README.md"

SKILLSGOOD_STDOUT_LOG="$SCRATCH_DIR/skillsgood.stdout"
SKILLSGOOD_STDERR_LOG="$SCRATCH_DIR/skillsgood.stderr"
SKILLSGOOD_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_SKILLSGOOD_FIXTURE" "$SKILLSGOOD_STDOUT_LOG" "$SKILLSGOOD_STDERR_LOG" --skills demo-skill || SKILLSGOOD_RC=$?
SKILLSGOOD_STDOUT="$(cat "$SKILLSGOOD_STDOUT_LOG")"
SKILLSGOOD_README_AFTER="$(cat "$MONOREPO_SKILLSGOOD_FIXTURE/README.md" 2>/dev/null || true)"

# Run 8: the only run pointed at the second SKILLS_HOME, whose single manifest
# names a skill source that does not exist. prepare-plugin.sh exits 1, and as of
# #73 the sync surfaces the child's diagnosis and then exits 1 itself rather than
# carrying on to regenerate a catalogue describing a plugin it could not build.
BUILDFAIL_STDOUT_LOG="$SCRATCH_DIR/buildfail.stdout"
BUILDFAIL_STDERR_LOG="$SCRATCH_DIR/buildfail.stderr"
BUILDFAIL_RC=0
run_sync "$SKILLS_HOME_BUILDFAIL_FIXTURE" "$MONOREPO_BUILDFAIL_FIXTURE" "$BUILDFAIL_STDOUT_LOG" "$BUILDFAIL_STDERR_LOG" || BUILDFAIL_RC=$?
BUILDFAIL_STDOUT="$(cat "$BUILDFAIL_STDOUT_LOG")"
BUILDFAIL_STDERR="$(cat "$BUILDFAIL_STDERR_LOG")"

# Run 9: a monorepo whose .gitignore already exists and lacks /build/ — the shape
# every already-published monorepo has, and the one the embedded template can
# never reach.
GITIGNORE_STDOUT_LOG="$SCRATCH_DIR/gitignore.stdout"
GITIGNORE_STDERR_LOG="$SCRATCH_DIR/gitignore.stderr"
GITIGNORE_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_GITIGNORE_FIXTURE" "$GITIGNORE_STDOUT_LOG" "$GITIGNORE_STDERR_LOG" || GITIGNORE_RC=$?
GITIGNORE_STDOUT="$(cat "$GITIGNORE_STDOUT_LOG")"

# Run 10: the four hooks manifests, all built in one pass. --github-user is
# harness-fixture-user for every run in this file (run_sync hardcodes it); the
# README assertions below check that value, not the illustrative "probe" named
# in the issue.
HOOKS_STDOUT_LOG="$SCRATCH_DIR/hooks.stdout"
HOOKS_STDERR_LOG="$SCRATCH_DIR/hooks.stderr"
HOOKS_RC=0
seed_top_level_skill "$MONOREPO_HOOKS_FIXTURE"
run_sync "$SKILLS_HOME_HOOKS_FIXTURE" "$MONOREPO_HOOKS_FIXTURE" "$HOOKS_STDOUT_LOG" "$HOOKS_STDERR_LOG" || HOOKS_RC=$?
HOOKS_STDOUT="$(cat "$HOOKS_STDOUT_LOG")"
HOOKS_STDERR="$(cat "$HOOKS_STDERR_LOG")"

# Filesystem snapshot taken immediately after run 10, before run 11's mutation
# below removes hooks-src. Every assertion in this file runs after all eleven
# syncs, so a check against the live path on disk at that point measures
# end-of-harness state — identical to whatever run 11 leaves behind — not
# "run 10 copied hooks/". This is the one property run 10 alone can prove;
# capturing it here, mirroring how HOOKS_STDOUT/HOOKS_STDERR above are
# snapshotted per run rather than re-read live, is what keeps it distinct from
# the post-run-11 survival check below.
HOOKS_OK_HOOKS_AFTER_RUN10="ABSENT"
[[ -f "$MONOREPO_HOOKS_FIXTURE/plugins/hooks-ok-plugin/hooks/pre-tool-use.sh" ]] && HOOKS_OK_HOOKS_AFTER_RUN10="PRESENT"

# Mutate the fixture between runs 10 and 11: remove the real hooks source and
# bump the skill's SKILL.md to a new version, so the auto-build stage's drift
# check (SKILL.md diff between skills-home and the published monorepo copy)
# forces a rebuild attempt instead of skipping hooks-ok-plugin as unchanged.
# The version goes forward (0.1.0 -> 0.2.0), not backward, so this cannot trip
# the reversion guard — that guard only refuses a source that is OLDER than
# what is already published.
rm -rf "$SKILLS_HOME_HOOKS_FIXTURE/hooks-ok-plugin/hooks-src"
cat > "$SKILLS_HOME_HOOKS_FIXTURE/hooks-ok-plugin/SKILL.md" <<EOF
---
name: hooks-ok-plugin
description: Throwaway fixture skill backing the hooks-ok-plugin manifest, used only by the sync-hygiene harness's hooks assertions. Use when: testing.
metadata:
  version: 0.2.0
---

# hooks-ok-plugin

Fixture content, version-bumped to force run 11's rebuild attempt.
EOF

# Run 11: the forced rebuild, with hooks-src gone. Expected to exit 1: the child
# refuses (#77) and the sync layer treats a failed auto-build as fatal (#73). It
# is a second, independent path to that exit status from run 8's — run 8 fails on
# a missing skill source before the plugin exists at all, run 11 on a missing
# hooks source while a published copy is already on disk — so the two rc
# assertions are not duplicates of each other.
HOOKS2_STDOUT_LOG="$SCRATCH_DIR/hooks2.stdout"
HOOKS2_STDERR_LOG="$SCRATCH_DIR/hooks2.stderr"
HOOKS2_RC=0
run_sync "$SKILLS_HOME_HOOKS_FIXTURE" "$MONOREPO_HOOKS_FIXTURE" "$HOOKS2_STDOUT_LOG" "$HOOKS2_STDERR_LOG" || HOOKS2_RC=$?
HOOKS2_STDOUT="$(cat "$HOOKS2_STDOUT_LOG")"
HOOKS2_STDERR="$(cat "$HOOKS2_STDERR_LOG")"

# Run 12: the legacy manifest's first build. Nothing is published yet, so the
# auto-build stage takes its "plugin does not exist" branch and never consults
# the drift check — this run proves prepare-plugin.sh can assemble a legacy
# manifest at all, end to end through a sync.
LEGACY_STDOUT_LOG="$SCRATCH_DIR/legacy.stdout"
LEGACY_STDERR_LOG="$SCRATCH_DIR/legacy.stderr"
LEGACY_RC=0
seed_top_level_skill "$MONOREPO_LEGACY_FIXTURE"
run_sync "$SKILLS_HOME_LEGACY_FIXTURE" "$MONOREPO_LEGACY_FIXTURE" "$LEGACY_STDOUT_LOG" "$LEGACY_STDERR_LOG" || LEGACY_RC=$?
LEGACY_STDOUT="$(cat "$LEGACY_STDOUT_LOG")"

# Snapshotted here, before run 13 overwrites it: only the auto-build stage
# writes .claude-plugin/plugin.json, so its version is the one artifact that
# distinguishes "this plugin was rebuilt" from "the resync stage patched its
# SKILL.md" — and the resync stage would happily do the latter on run 13
# regardless of whether the drift check ever fired.
LEGACY_PLUGIN_JSON_AFTER_RUN12="$(cat "$MONOREPO_LEGACY_FIXTURE/plugins/legacy-sync-plugin/.claude-plugin/plugin.json" 2>/dev/null || true)"

# Mutate between runs 12 and 13: the SKILL.md version drives the drift check
# (forward, so the reversion guard cannot fire), and the manifest is what the
# rebuild — and only the rebuild — writes into plugin.json.
#
# The manifest's DESCRIPTION changes too, and it has to change *length*. The
# auto-build publishes through `rsync -a --delete`, whose default quick-check
# skips any file whose size and mtime both match the destination's. Bumping
# 0.1.0 -> 0.2.0 alone leaves plugin.json byte-for-byte the same size, so when
# runs 12 and 13 land in the same wall-clock second — measured at 3 of 5 runs —
# rsync skips it and the published plugin.json keeps run 12's content while the
# differently-sized SKILL.md beside it updates normally. The assertion below
# then reads a stale file and fails for a reason that has nothing to do with
# the drift check it is testing. A length change makes the transfer
# unconditional. (The underlying rsync behaviour is pre-existing and out of
# scope here; it only bites two builds inside one second.)
cat > "$SKILLS_HOME_LEGACY_FIXTURE/legacy-sync-plugin/SKILL.md" <<'EOF'
---
name: legacy-sync-plugin
description: Throwaway fixture skill whose plugin manifest uses the legacy bare-string skills[] form. Use when: testing.
metadata:
  version: 0.2.0
---

# legacy-sync-plugin

Fixture content, version-bumped to force run 13's rebuild.
EOF

cat > "$SKILLS_HOME_LEGACY_FIXTURE/legacy-sync-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "legacy-sync-plugin",
  "version": "0.2.0",
  "description": "Throwaway fixture plugin declaring its skills in the legacy bare-string form, REBUILT-AFTER-DRIFT-MARKER.",
  "skills": ["legacy-sync-plugin"],
  "commands": []
}
EOF

# Run 13: the same pair again, with the plugin now already published. This is
# the run that reaches sync-monorepo.sh's own legacy-blind drift read — the one
# that made the plugin silently never rebuild.
LEGACY2_STDOUT_LOG="$SCRATCH_DIR/legacy2.stdout"
LEGACY2_STDERR_LOG="$SCRATCH_DIR/legacy2.stderr"
LEGACY2_RC=0
run_sync "$SKILLS_HOME_LEGACY_FIXTURE" "$MONOREPO_LEGACY_FIXTURE" "$LEGACY2_STDOUT_LOG" "$LEGACY2_STDERR_LOG" || LEGACY2_RC=$?
LEGACY2_STDOUT="$(cat "$LEGACY2_STDOUT_LOG")"

# Run 14: the same legacy manifest against a monorepo holding a far newer copy
# of its skill, so the reversion guard refuses that skill and the auto-build
# stage reaches its `.skills[]?.name` read. Expected to exit 3 — a refusal is
# not a success — which is also why it gets its own monorepo rather than reusing
# run 12/13's.
LEGACYREF_STDOUT_LOG="$SCRATCH_DIR/legacyref.stdout"
LEGACYREF_STDERR_LOG="$SCRATCH_DIR/legacyref.stderr"
LEGACYREF_RC=0
run_sync "$SKILLS_HOME_LEGACY_FIXTURE" "$MONOREPO_LEGACYREF_FIXTURE" "$LEGACYREF_STDOUT_LOG" "$LEGACYREF_STDERR_LOG" || LEGACYREF_RC=$?
LEGACYREF_STDOUT="$(cat "$LEGACYREF_STDOUT_LOG")"

snapshot_mktemp_parent > "$TMP_AFTER"

# ============================================================
# prepare-plugin.sh invocations (issue #73's manifest shapes)
# ============================================================
#
# Driven directly, not through a sync: these are shapes of prepare-plugin.sh's
# input, and the auto-build stage collapses every build failure into one line
# regardless of cause, so a sync could not tell "rejected a bare command entry"
# from "could not find a skill source". TMPDIR is redirected into a directory
# this harness owns so the normalised-manifest temp file's cleanup is assertable.
# $4/$5 override TMPDIR and the output directory; both default to the ordinary
# ones. Further arguments are passed through to prepare-plugin.sh.
run_prepare() {
    local fixture="$1" stdout_log="$2" stderr_log="$3"
    local tmpdir="${4:-$PREPARE_TMPDIR}" outdir="${5:-$PREPARE_OUT_DIR/$fixture}"
    local rc=0
    (
        cd "$RUN_CWD"
        PATH="$GH_SHIM_DIR:$PATH" \
        TMPDIR="$tmpdir" \
            "$PREPARE_SCRIPT" \
                "${@:6}" --output-dir "$outdir" \
                --github-user harness-fixture-user \
                "$PREPARE_FIXTURE_DIR/$fixture/plugin-manifest.json"
    ) >"$stdout_log" 2>"$stderr_log" || rc=$?
    return "$rc"
}

# run_prepare_unvalidated <reason> <run_prepare args...>: run_prepare with
# SKILL_KIT_NO_PLUGIN_VALIDATION=1, for a fixture that must be a skill
# validate-skill.sh rejects. The reason is required, so each use says why.
run_prepare_unvalidated() {
    local reason="$1"
    shift
    if [[ -z "$reason" ]]; then
        echo "FATAL: run_prepare_unvalidated needs a reason" >&2
        exit 1
    fi
    ( export SKILL_KIT_NO_PLUGIN_VALIDATION=1; run_prepare "$@" )
}

PREPARE_LEGACY_RC=0
run_prepare legacy-plugin "$SCRATCH_DIR/prep-legacy.stdout" "$SCRATCH_DIR/prep-legacy.stderr" || PREPARE_LEGACY_RC=$?
PREPARE_LEGACY_STDERR="$(cat "$SCRATCH_DIR/prep-legacy.stderr")"

PREPARE_RELSOURCE_RC=0
run_prepare relsource-plugin "$SCRATCH_DIR/prep-relsource.stdout" "$SCRATCH_DIR/prep-relsource.stderr" || PREPARE_RELSOURCE_RC=$?
PREPARE_RELSOURCE_STDERR="$(cat "$SCRATCH_DIR/prep-relsource.stderr")"

PREPARE_BARECMD_RC=0
run_prepare barecmd-plugin "$SCRATCH_DIR/prep-barecmd.stdout" "$SCRATCH_DIR/prep-barecmd.stderr" || PREPARE_BARECMD_RC=$?
PREPARE_BARECMD_STDERR="$(cat "$SCRATCH_DIR/prep-barecmd.stderr")"

PREPARE_BAREAGENT_RC=0
run_prepare bareagent-plugin "$SCRATCH_DIR/prep-bareagent.stdout" "$SCRATCH_DIR/prep-bareagent.stderr" || PREPARE_BAREAGENT_RC=$?
PREPARE_BAREAGENT_STDERR="$(cat "$SCRATCH_DIR/prep-bareagent.stderr")"

PREPARE_OBJENTRY_RC=0
run_prepare objentry-plugin "$SCRATCH_DIR/prep-objentry.stdout" "$SCRATCH_DIR/prep-objentry.stderr" || PREPARE_OBJENTRY_RC=$?

# The same manifest that just built cleanly, re-run with TMPDIR pointed at a
# regular file. Reusing objentry-plugin is the point: it is known-good one line
# above, so the only thing that can make this run fail is the TMPDIR itself.
# Its output directory is a path nothing else uses, so "never created" is
# checkable — prepare-plugin.sh's mktemp runs before its `rm -rf "$OUTPUT_DIR"`,
# and a failure there must not have got as far as touching the output.
printf 'Not a directory. TMPDIR is pointed here to make mktemp fail.\n' > "$PREPARE_BAD_TMPDIR"
PREPARE_BADTMP_RC=0
run_prepare objentry-plugin "$SCRATCH_DIR/prep-badtmp.stdout" "$SCRATCH_DIR/prep-badtmp.stderr" \
    "$PREPARE_BAD_TMPDIR" "$PREPARE_OUT_DIR/badtmpdir-run" || PREPARE_BADTMP_RC=$?
PREPARE_BADTMP_STDERR="$(cat "$SCRATCH_DIR/prep-badtmp.stderr")"
PREPARE_BADTMP_OUTPUT_DIR="$([[ -e "$PREPARE_OUT_DIR/badtmpdir-run" ]] && echo PRESENT || echo ABSENT)"

# Counted after every invocation above, including the three that exit non-zero:
# the EXIT trap that removes the normalised manifest has to fire on the failure
# paths too, and a leaked file there is exactly what `rm -r` (no -f) would also
# have turned into a rewritten exit status.
PREPARE_TMPDIR_LEFTOVERS="$(find "$PREPARE_TMPDIR" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')"

# ============================================================
# Run-level controls
# ============================================================
#
# Without these, a sync that died on line 1 would satisfy every "must not
# appear" assertion below and report a clean sweep.

assert_eq "sync run exits 0 on the fixture" "0" "$SYNC_RC"
assert_eq "--add run exits 0 on the fixture" "0" "$ADD_RC"
assert_eq "empty-monorepo run exits 0 on the fixture" "0" "$EMPTY_RC"
assert_eq "dash-named-skill run exits 0 on the fixture" "0" "$DASHN_RC"
assert_eq "--skills -n run exits 0 on the fixture" "0" "$SKILLSN_RC"
assert_eq "--add -n run exits 0 on the fixture" "0" "$ADDN_RC"
assert_eq "pre-existing-.gitignore run exits 0 on the fixture" "0" "$GITIGNORE_RC"
assert_eq "hooks no-ops + positive-control run exits 0 on the fixture" "0" "$HOOKS_RC"
assert_eq "legacy-manifest first-build run exits 0 on the fixture" "0" "$LEGACY_RC"
assert_eq "legacy-manifest rebuild run exits 0 on the fixture" "0" "$LEGACY2_RC"

# A failed plugin auto-build is fatal as of #73. Both runs that produce one are
# asserted, for two independent causes — see run 11's fixture note. These two
# were the only "a failed auto-build still exits 0" assertions in this file
# (re-derived by grep, not carried over: `grep -n '_RC"$' | grep '"0"'` across
# every run, cross-checked against which runs have a failing manifest at all).
# Retiring one and not the other would have left the suite green while half the
# assertion set still encoded the behaviour #73 removed.
assert_eq "failing-auto-build run exits non-zero on the fixture (#73)" "1" "$BUILDFAIL_RC"
assert_eq "hooks forced-rebuild-failure run exits non-zero on the fixture (#73)" "1" "$HOOKS2_RC"

# Exit 3, not 1: the reversion guard refused a skill, and no build failed. This
# is the control that the fatal-build-failure change did not turn every
# unhappy-path sync into a bare exit 1.
assert_eq "legacy-manifest reversion-guard run exits 3 on the fixture" "3" "$LEGACYREF_RC"

assert_contains "control: the plugin auto-build stage actually ran" \
    "AUTO-SYNCED  plugins/$DEMO_PLUGIN_NAME/" "$SYNC_STDOUT"

# Proves the offline claim in this file's header is live rather than asserted in
# prose: if the shim ever falls off PATH, these calls go to the real gh and this
# control goes red. Should sync-monorepo.sh legitimately stop shelling out to gh
# entirely, this is the assertion that will say so.
GH_SHIM_CALLS=$(wc -l < "$GH_SHIM_LOG" | tr -d ' ')
if [[ "$GH_SHIM_CALLS" -gt 0 ]]; then
    echo "PASS: control: gh is shimmed off PATH for every sync ($GH_SHIM_CALLS call(s) intercepted)"
else
    echo "FAIL: control: gh is shimmed off PATH for every sync (shim never invoked — either gh is no longer called, or the shim is not on PATH and the run is reaching the network)"
    FAIL_COUNT=$((FAIL_COUNT + 1))
fi

# A clean run writes nothing to stderr but its own SKIP notices. Broken-pipe
# noise is worth its own assertion rather than a blanket "stderr is empty"
# check: it appears only under an EXIT trap, only on a large payload, and it
# is invisible in the exit status — the run still succeeds. This branch exists to
# remove spurious error output, so emitting a line containing "error" on every
# run would defeat its own purpose.
#
# The control immediately below is what keeps these two honest. They detect the
# defect only because the CHANGELOG stage runs at all; a fixture-path change that
# stopped the sync before it read CHANGELOG.md would turn both into silent no-ops
# that still print PASS.
assert_not_contains "no 'Broken pipe' on stderr" "Broken pipe" "$SYNC_STDERR"
assert_not_contains "no 'write error' on stderr" "write error" "$SYNC_STDERR"

assert_contains "control: the CHANGELOG stage actually ran (broken-pipe assertions are not vacuous)" \
    "SYNCED  CHANGELOG.md" "$SYNC_STDOUT"

# ============================================================
# Defect 1 — non-skill directories must not enter the sync loop
# ============================================================

SYNCED_NAMES="$(synced_names "$SYNC_STDOUT")"

assert_line_present "positive control: a local-source skill is still synced" "demo-skill" "$SYNCED_NAMES"
assert_line_present "positive control: an in-repo-source-only skill is still synced" "inrepo-skill" "$SYNCED_NAMES"

# Appearing in a printed list is not the same as being written. Without these,
# a regression that printed a correct list and then synced nothing would pass
# both positive controls above.
assert_file_exists "positive control: the local-source skill was written to disk" \
    "$MONOREPO_FIXTURE/demo-skill/SKILL.md"
assert_file_exists "positive control: the local-source skill's README was generated" \
    "$MONOREPO_FIXTURE/demo-skill/README.md"
assert_file_exists "positive control: the in-repo-source-only skill was processed (README generated)" \
    "$MONOREPO_FIXTURE/inrepo-skill/README.md"

assert_line_absent "docs/ is not in the \"Skills to sync\" list" "docs" "$SYNCED_NAMES"
assert_line_absent "build/ is not in the \"Skills to sync\" list" "build" "$SYNCED_NAMES"

# The header's count and the list under it are produced from the same variable
# but by different code paths, and only the list is checked above: a regression
# printing "Skills to sync (4):" over a correct 2-line list would otherwise pass.
assert_eq "the printed skill count matches the printed list" \
    "$(listed_skill_count "$SYNCED_NAMES")" "$(printed_skill_count "$SYNC_STDOUT")"

# The filter announces what it dropped rather than dropping it silently — a
# silent filter and a broken filter look identical from the outside.
assert_contains "docs/ is announced as skipped (not silently dropped)" \
    "SKIP (not a skill: no SKILL.md)  docs" "$SYNC_STDERR"
assert_contains "build/ is announced as skipped (not silently dropped)" \
    "SKIP (not a skill: no SKILL.md)  build" "$SYNC_STDERR"

# Both streams: the SKIP notice goes to stderr while the sync loop's ERROR lines
# go to stdout, and a regression could surface on either.
ERROR_LINES=$(printf '%s\n%s\n' "$SYNC_STDOUT" "$SYNC_STDERR" | grep 'ERROR' || true)

assert_not_contains "no ERROR line mentions docs" "docs" "$ERROR_LINES"
assert_not_contains "no ERROR line mentions build" "build" "$ERROR_LINES"

# ============================================================
# Defect 1b — the --add discovery site filters too
# ============================================================
#
# discover_skills() returns early for --add, through its own `existing=` scan.
# Everything above exercises the other site only.

ADD_SYNCED_NAMES="$(synced_names "$ADD_STDOUT")"

# Load-bearing pair: without them an --add run that died before printing its list
# would satisfy the two absence assertions trivially.
assert_line_present "--add: the added skill is synced" "added-skill" "$ADD_SYNCED_NAMES"
assert_line_present "--add: a pre-existing skill is retained" "demo-skill" "$ADD_SYNCED_NAMES"
assert_file_exists "--add: the added skill was written to disk" \
    "$MONOREPO_ADD_FIXTURE/added-skill/SKILL.md"

assert_line_absent "--add: docs/ is not in the \"Skills to sync\" list" "docs" "$ADD_SYNCED_NAMES"
assert_line_absent "--add: build/ is not in the \"Skills to sync\" list" "build" "$ADD_SYNCED_NAMES"

ADD_ERROR_LINES=$(printf '%s\n%s\n' "$ADD_STDOUT" "$(cat "$ADD_STDERR_LOG")" | grep 'ERROR' || true)
assert_not_contains "--add: no ERROR line mentions docs" "docs" "$ADD_ERROR_LINES"
assert_not_contains "--add: no ERROR line mentions build" "build" "$ADD_ERROR_LINES"

# ============================================================
# Defect 2 — the auto-build stage must not write into the caller's cwd,
#            and must not leave its temp stage behind either
# ============================================================

BUILD_IN_CWD="ABSENT"
[[ -e "$RUN_CWD/build" ]] && BUILD_IN_CWD="PRESENT"

assert_eq "no build/ left in the directory the sync was run from" "ABSENT" "$BUILD_IN_CWD"

# Moving the build out of the caller's cwd only relocates the mess unless the
# EXIT trap fires: without it every sync leaks a full plugin build tree into the
# temp directory. A stage is claimed as this run's leak only if it holds
# $DEMO_PLUGIN_NAME, which carries this run's PID — so neither a stale stage from
# an earlier run nor a *concurrent* copy of this harness (whose in-flight stage is
# alive under the same temp parent for the duration) can turn this red. A fixed
# plugin name could not distinguish those, and did not: 3 of 3 concurrent pairs
# had one side report the other's live stage as its own leak.
#
# comm's output is captured to a file rather than consumed through a process
# substitution, whose exit status is unobservable: GNU comm exits 1 on
# "input is not in sorted order", and a silently-empty read would make the leak
# assertion pass vacuously — green through failure, the one shape worth ruling
# out here. LC_ALL=C in snapshot_mktemp_parent keeps both snapshots in the byte
# order comm expects regardless of locale, so the trigger is gone too.
TMP_NEW_ENTRIES="$SCRATCH_DIR/mktemp-parent.new"
COMM_RC=0
LC_ALL=C comm -13 "$TMP_BEFORE" "$TMP_AFTER" > "$TMP_NEW_ENTRIES" || COMM_RC=$?

assert_eq "comm compared the temp-parent snapshots successfully (leak scan is not vacuous)" \
    "0" "$COMM_RC"

LEAKED_BUILD_STAGES=""
while IFS= read -r _entry; do
    [[ -z "$_entry" ]] && continue
    if [[ -d "$_entry/$DEMO_PLUGIN_NAME" ]]; then
        LEAKED_BUILD_STAGES="${LEAKED_BUILD_STAGES}${_entry} "
    fi
done < "$TMP_NEW_ENTRIES"

assert_eq "no auto-build temp stage left behind under $MKTEMP_PARENT" \
    "" "${LEAKED_BUILD_STAGES% }"

# ============================================================
# Defect 8 — a failing auto-build must stay diagnosable
# ============================================================
#
# Cleaning up the stage (above) is what made this urgent: with the partial
# ./build/<name>/ tree gone from the caller's cwd, the child's own error line is
# the only evidence a failure ever produces — and it was being sent to
# /dev/null. Asserted on that line's *content*: a line that says "failed" and
# nothing else is precisely the undiagnosable state this closes.
#
# On stderr, with the child's log: as of #73 the whole failure path is an error
# rather than a warning, so it belongs on the same stream as the diagnosis it
# introduces — an operator redirecting stdout must not lose half of it.

assert_contains "control: the auto-build failure path actually ran" \
    "ERROR: prepare-plugin.sh failed for" "$BUILDFAIL_STDERR"

assert_contains "the failing manifest is named on stderr" \
    "$SKILLS_HOME_BUILDFAIL_FIXTURE/broken-plugin/plugin-manifest.json" "$BUILDFAIL_STDERR"

assert_line_present "the failing child's own error line reaches the operator" \
    "    |   ERROR: skill source not found: $BROKEN_SKILL_SOURCE" "$BUILDFAIL_STDERR"

# The refusal summary, distinct from the per-manifest line above: it is what
# names every failing manifest in one place and explains the partial state the
# run is leaving behind.
assert_contains "the run explains its refusal to continue" \
    "Error: refusing to continue — one or more manifests could not be published." \
    "$BUILDFAIL_STDERR"
# The reason row, not just the headline: this manifest's build was ATTEMPTED and
# failed, so it must appear under "plugin build failed" and not under one of the
# two reasons that describe something else happening.
assert_contains "…naming the manifest under the reason that actually applies" \
    "plugin build failed:        $SKILLS_HOME_BUILDFAIL_FIXTURE/broken-plugin/plugin-manifest.json" \
    "$BUILDFAIL_STDERR"
assert_not_contains "…and not miscategorised as an unreadable manifest" \
    "skills[] could not be read:" "$BUILDFAIL_STDERR"
assert_contains "…with the real run's wording about what is already on disk" \
    "Skills synced before this point are already written" "$BUILDFAIL_STDERR"

# The point of exiting: the catalogue-regenerating stages must not have run.
# Asserted on the monorepo's own files rather than on log text — the root README
# is generated from the plugin table and is written on every completed sync, so
# its absence is the load-bearing evidence that the run stopped where it claimed
# to. Without this, an "exit 1" bolted onto the very end of the script would
# satisfy every other assertion in this section.
# Both artifacts are written unconditionally by a completed run. Deliberately
# NOT marketplace.json, which the script only writes when the monorepo has at
# least one published plugin — this fixture's one plugin is the one that failed,
# so marketplace.json would be absent whether the run stopped or not, and the
# assertion would pass under the un-fixed script too. (Measured: it does.)
assert_eq "a failed build stops before the root README is regenerated" "ABSENT" \
    "$([[ -f "$MONOREPO_BUILDFAIL_FIXTURE/README.md" ]] && echo PRESENT || echo ABSENT)"
assert_eq "a failed build stops before the root CHANGELOG is regenerated" "ABSENT" \
    "$([[ -f "$MONOREPO_BUILDFAIL_FIXTURE/CHANGELOG.md" ]] && echo PRESENT || echo ABSENT)"

# …and the other direction, so the two above cannot pass merely because this
# fixture never generates those files: a run that completes does write them.
assert_file_exists "positive control: a completed sync does regenerate the root README" \
    "$MONOREPO_LEGACY_FIXTURE/README.md"
assert_file_exists "positive control: a completed sync does regenerate the marketplace catalogue" \
    "$MONOREPO_LEGACY_FIXTURE/.claude-plugin/marketplace.json"

# …and that it has CONTENTS, not merely existence. The marketplace builder is
# the one list-driven loop reached through a process substitution rather than a
# here-string, and it was the last one converted to fd 3. Botching that
# conversion — `3< <(…)` back to `< <(…)`, the exact failure mode the
# install-all and CHANGELOG-inventory loops already have controls for — writes
#     "plugins": [
#     ]
# and exits 0: the marketplace catalogue silently emptied, which is #80's shape
# on the marketplace side. The assert_file_exists above stays GREEN through it,
# because the file is written, just empty; the README's plugin row is built by a
# different loop and survives, so nothing else notices either. Measured: that
# mutant passed all 279 assertions at rc=0 before this line existed. Bash does
# print "3: Bad file descriptor" to stderr, but no assertion reads that stream
# for this run.
#
# Pairs with the assert_file_exists above rather than relying on the `|| true`:
# on a missing file the substitution yields an empty haystack, and
# assert_contains on an empty haystack FAILS (`"" == *needle*` is false), so
# this is red either way. Checked directly rather than assumed — the vacuous-
# `|| true` shape bit this harness once already, but it bites assert_not_contains,
# not assert_contains.
assert_contains "…listing the plugin it built, not an empty plugins[]" \
    '"name": "legacy-sync-plugin"' \
    "$(cat "$MONOREPO_LEGACY_FIXTURE/.claude-plugin/marketplace.json" 2>/dev/null || true)"

# The other half of the control pair: proves the run took the failure branch
# rather than somehow succeeding, so the assertion above cannot be satisfied by a
# build that worked and printed the line for some unrelated reason.
assert_not_contains "a failed build is not also reported as synced" \
    "AUTO-SYNCED" "$BUILDFAIL_STDOUT"

# ============================================================
# Defect 3 — build/ must be gitignored, in both .gitignore sites
# ============================================================

# Site A: the template embedded in sync-monorepo.sh, which is what a freshly
# --init-ed monorepo receives. Fixing only the repo's own file below would leave
# every newly generated monorepo carrying the defect.
#
# The leading slash is load-bearing in the other direction from the trailing one:
# an unanchored `build/` matches at every depth, so a plugin that ever ships a
# build/ subdirectory would be silently excluded from the `git add -A` in the
# script's own Next-steps banner.
GENERATED_GITIGNORE="$(cat "$MONOREPO_FIXTURE/.gitignore" 2>/dev/null || true)"

assert_line_present "generated monorepo .gitignore anchors build/ to the root" "/build/" "$GENERATED_GITIGNORE"

# Site B: this repo's own .gitignore. Asserted through git itself rather than by
# grepping the file, so any equivalent pattern (/build/, build, …) counts.
#
# The trailing slash is load-bearing. A `build/` pattern matches directories
# only, and for a path that does not exist on disk git cannot tell that `build`
# is one — `check-ignore -q build` therefore reports NOT-IGNORED on a fresh CI
# checkout (where the untracked build tree is absent) while passing on a
# developer machine that happens to have one. `build/` states the directory-ness
# explicitly and matches in both cases.
REPO_IGNORES_BUILD="NOT-IGNORED"
if git -C "$REPO_ROOT" check-ignore -q "build/"; then
    REPO_IGNORES_BUILD="IGNORED"
fi

assert_eq "this repo's .gitignore matches build/" "IGNORED" "$REPO_IGNORES_BUILD"

# …and that it matches *only* at the root. The assertion above is anchoring-blind:
# it reads IGNORED under `/build/` and under a bare `build/` alike, so on its own
# it only catches the pattern being deleted, not the anchor being lost. The
# generated-.gitignore assertion above covers anchoring for what the script emits;
# this covers the same property for this repo's own file, which nothing else does.
# `plugins/placeholder/` is a path no plugin occupies, so no nested plugin
# .gitignore can decide the answer instead.
#
# `git check-ignore -q` exits 0 = ignored, 1 = not-ignored, 128 = error (e.g.
# bad repo path). The `&&`-into-a-string form used above for the positive
# assertion collapses 1 and 128 into the same default value here, and that
# default happens to equal this assertion's *expected* value — so a genuine
# git error would read as a clean NOT-IGNORED pass instead of failing loudly.
# Capture the literal exit status instead and assert on that, so 1 and 128
# are distinguishable. The `|| VAR=$?` form (not a bare call) is required for
# `set -e` safety: check-ignore's expected-for-this-path exit of 1 must not be
# treated as a fatal error by the harness itself.
NESTED_BUILD_RC=0
git -C "$REPO_ROOT" check-ignore -q "plugins/placeholder/build/" || NESTED_BUILD_RC=$?

assert_eq "this repo's .gitignore does NOT ignore a nested build/" "1" "$NESTED_BUILD_RC"

# ============================================================
# Defect 9 — an already-published monorepo must be told, not skipped past
# ============================================================
#
# Site A above only covers monorepos that do not have a .gitignore yet, because
# write_file does not overwrite: every monorepo that already exists — including
# this one — takes the "already exists" branch and receives the template's fix
# never. All that branch printed was a SKIP line, which reads identically whether
# the existing file carries the rule or not. A non-fatal NOTE now distinguishes
# them.

assert_contains "control: the .gitignore stage reached its \"already exists\" branch" \
    "SKIP    .gitignore (already exists)" "$GITIGNORE_STDOUT"

assert_contains "an existing .gitignore with no /build/ line is called out" \
    "NOTE: .gitignore exists but has no '/build/' line" "$GITIGNORE_STDOUT"

# …and the NOTE is conditional, not decoration. Run 1's monorepo started with no
# .gitignore, so the sync wrote the template — which carries /build/ — and there
# is nothing left to advise about. Without this, an advisory printed
# unconditionally would satisfy the assertion above just as well.
assert_not_contains "a .gitignore that carries /build/ draws no NOTE" \
    "NOTE: .gitignore" "$SYNC_STDOUT"

# ============================================================
# Defect 4 — the CHANGELOG's top entry must survive a sync
# ============================================================
#
# The broken-pipe assertions above cover the *symptom* of the old
# `echo … | head -1`. This covers what the expression is for: FIRST_ENTRY must
# be the first entry, not the whole document. The fixture's top entry is
# [9.9.9]; a today-dated sync marker sits ~450 entries below it.

SYNCED_CHANGELOG="$(cat "$MONOREPO_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"

assert_line_present "the CHANGELOG's pre-existing top entry survives the sync" \
    "## [9.9.9] - 2026-01-01" "$SYNCED_CHANGELOG"

# Control for the assertion above, and it has to be the *top* entry rather than
# merely "today's entry appears somewhere": the fixture seeds a stale today-dated
# sync entry 450 entries down, so a `grep`-anywhere form would be satisfied by
# the fixture itself and stay green even if the sync never wrote the file at all.
CHANGELOG_TOP_ENTRY="$(grep -m1 '^## \[' "$MONOREPO_FIXTURE/CHANGELOG.md" || true)"

# Known ~1-in-86,400 window: $TODAY is computed once when this harness starts and
# again inside each sync, so a run that straddles midnight compares yesterday's
# expectation against today's written entry and this goes red. Left as-is
# deliberately — the failure is loud and self-evident from the two dates in the
# message, and threading the harness's clock into the child sync would couple the
# test to an implementation detail to buy nothing but that one second.
assert_eq "the sync wrote its own entry at the top of the CHANGELOG" \
    "## [$TODAY] — Monorepo sync" "$CHANGELOG_TOP_ENTRY"

# ============================================================
# Defect 5 — an empty skill list must report zero, not one phantom
# ============================================================
#
# Newly reachable: before discovery filtered non-skill directories, docs/ kept
# the list non-empty. A monorepo holding only those now yields nothing.

assert_eq "a monorepo with no skills reports a count of 0" "0" "$(printed_skill_count "$EMPTY_STDOUT")"

# Counted on the raw block, before the "  - " prefix is stripped. Counting
# stripped names instead would be vacuous here: the phantom bullet strips down to
# an empty name, so the defect this exists to catch would still report zero.
EMPTY_LIST_LINES=$(awk '/^Skills to sync /{f=1; next} f && /^$/{exit} f{print}' <<< "$EMPTY_STDOUT" | wc -l | tr -d ' ')

assert_eq "a monorepo with no skills prints no name lines at all" "0" "$EMPTY_LIST_LINES"

PHANTOM_BULLETS=$(printf '%s\n' "$EMPTY_STDOUT" | grep -c '^  - $' || true)
assert_eq "a monorepo with no skills prints no bare \"  - \" bullet" "0" "$PHANTOM_BULLETS"

# Issue #81's blank-line guards (`[[ -z "$NAME" ]] && continue`), added to
# every here-string loop converted in that fix: `<<< ""` still feeds one
# blank line to `read`, so an empty $SKILLS_TO_SYNC reaches the main sync
# loop, the install-all loop and the skill-inventory loop with SKILL_NAME=""
# unless each one skips it. The main loop's case is the loud one — an empty
# name still resolves nothing and prints its own "no SKILL.md" ERROR at rc 0
# (verified reachable: reverting just the five guards, keeping the
# herestring conversion, and probing this exact empty-monorepo shape in
# isolation reproduces "ERROR: no SKILL.md in …/ or …/, skipping"). Nothing
# in this harness asserted against it before — the pre-existing rc-0
# assertion above survives regardless, since the blank iteration still
# `continue`s either way.
assert_not_contains "a monorepo with no skills prints no ERROR line (the #81 blank-line guards, not just the rc)" \
    "ERROR:" "$EMPTY_STDOUT"

# ============================================================
# A skill name that looks like an option must survive the filter
# ============================================================

DASHN_SYNCED_NAMES="$(synced_names "$DASHN_STDOUT")"

assert_line_present "a skill directory named -n survives filter_skill_candidates" \
    "-n" "$DASHN_SYNCED_NAMES"
assert_file_exists "the -n skill was written to disk" \
    "$MONOREPO_DASHN_FIXTURE/-n/SKILL.md"

# The other two writers of the same name list. Each is checked on both the
# printed list and disk: "Skills to sync (0):" followed by a full root-files
# sync and a clean exit 0 is exactly what the --skills defect produced, so an
# exit-status control alone would not have caught it.
SKILLSN_SYNCED_NAMES="$(synced_names "$SKILLSN_STDOUT")"
assert_line_present "--skills -n names the -n skill rather than eating it" \
    "-n" "$SKILLSN_SYNCED_NAMES"
assert_eq "--skills -n reports a count of 1, not 0" \
    "1" "$(printed_skill_count "$SKILLSN_STDOUT")"
assert_file_exists "--skills -n wrote the -n skill to disk" \
    "$MONOREPO_SKILLSN_FIXTURE/-n/SKILL.md"

ADDN_SYNCED_NAMES="$(synced_names "$ADDN_STDOUT")"
assert_line_present "--add -n into a monorepo with no existing skills names it" \
    "-n" "$ADDN_SYNCED_NAMES"
assert_file_exists "--add -n wrote the -n skill to disk" \
    "$MONOREPO_ADDN_FIXTURE/-n/SKILL.md"

# ============================================================
# --add with a separator-only argument must fail loudly, not silently
# ============================================================
#
# `--add ,` reduces to nothing after comma-splitting: with no existing skills
# in the target monorepo, there is no line left for the discovery pipeline's
# trailing `grep -v '^$'` to match, so it used to exit 1 and take the whole
# run down under `set -e` with an empty stderr — rc=1 and no clue why. The
# assertions here are about the
# run's rc and its stderr content; a failure of "no skill(s) synced" would be
# the wrong kind of green here, since the run must not silently succeed either.
assert_eq "--add , fails with a deliberate, explained exit rather than an unexplained abort" \
    "1" "$ADDCOMMA_RC"
assert_contains "--add , explains itself on stderr, naming the offending argument" \
    "Error: --add produced no skill names from: ','" "$ADDCOMMA_STDERR"

# --- The same argument against a POPULATED monorepo (run 7b). The two
# assertions above cannot reach this: their fixture is bare, so the union is
# empty and the old union-based guard fired for the wrong reason. Verified red
# against that guard — rc=0, "Sync complete. 1 skills synced", the next-steps
# banner, and no error at all, because $existing kept the union non-empty while
# `--add ,` contributed nothing. The operator asked to add a skill, none was
# added, and the run reported success. ---
assert_eq "control: the populated fixture's seed --add really did publish a catalogue" \
    "0" "$ADDCOMMAPOP_SEED_RC"
assert_eq "…with a row to protect" \
    "1" "$(skill_catalog_row_count "$MONOREPO_ADDCOMMAPOP_FIXTURE/README.md")"
assert_eq "--add , against a POPULATED monorepo refuses too, not just an empty one" \
    "1" "$ADDCOMMAPOP_RC"
assert_contains "…naming the offending argument there as well" \
    "Error: --add produced no skill names from: ','" "$ADDCOMMAPOP_STDERR"
assert_not_contains "…and never claiming the sync completed" \
    "Sync complete." "$ADDCOMMAPOP_STDOUT"
assert_eq "…leaving the published catalogue byte-identical" \
    "$ADDCOMMAPOP_README_BEFORE" \
    "$(cat "$MONOREPO_ADDCOMMAPOP_FIXTURE/README.md" 2>/dev/null || true)"

# --- `--add ""` is the same silent no-op through a shorter argument. The guard
# above lived inside `if [[ -n "$ADD_SKILL" ]]`, so an EMPTY value never reached
# it — the branch was skipped wholesale and the run came out byte-identical to
# one with no --add at all. Measured before the fix: rc=0, "Sync complete. 1
# skills synced", exactly matching a plain discovery sync on the same fixture.
# The operator passed --add, nothing was added, success reported.
#
# Gating on whether the flag was PASSED ($ADD_GIVEN) rather than on whether its
# value is non-empty is what closes it; the existing add_split guard then prints
# the message it already had. Reuses the populated fixture above because a
# refusing run writes nothing, so it cannot disturb those assertions. ---
ADDEMPTY_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_ADDCOMMAPOP_FIXTURE" \
    "$SCRATCH_DIR/addempty.stdout" "$SCRATCH_DIR/addempty.stderr" \
    --add "" || ADDEMPTY_RC=$?
ADDEMPTY_STDOUT="$(cat "$SCRATCH_DIR/addempty.stdout")"
assert_eq "--add with an EMPTY value refuses too, not just --add ," \
    "1" "$ADDEMPTY_RC"
assert_contains "…naming the empty argument" \
    "Error: --add produced no skill names from: ''" \
    "$(cat "$SCRATCH_DIR/addempty.stderr")"
assert_not_contains "…and never reporting a completed sync" \
    "Sync complete." "$ADDEMPTY_STDOUT"
assert_eq "…with the catalogue still untouched" \
    "$ADDCOMMAPOP_README_BEFORE" \
    "$(cat "$MONOREPO_ADDCOMMAPOP_FIXTURE/README.md" 2>/dev/null || true)"

# ============================================================
# --add and --skills together must be rejected, with the right diagnosis
# ============================================================
assert_eq "--add and --skills together are rejected at parse time" \
    "1" "$ADDSKILLS_RC"
assert_contains "...names the actual conflict" \
    "Error: --add and --skills are mutually exclusive" "$ADDSKILLS_STDERR"
assert_not_contains "...does not misattribute the failure to --skills, whose value --add's presence means was never consulted" \
    "matched no valid skills" "$ADDSKILLS_STDERR"

# ============================================================
# Issue #80 — a --skills value resolving to zero real skills must refuse
# rather than publish an empty (or silently unchanged-but-misleading) catalog
# ============================================================
#
# Two entry points into the same defect, differing only in how quiet they
# were: `--skills ,` resolves to zero names before the sync loop ever runs
# (caught in discover_skills() itself); `--skills nosuchskill` resolves to one
# name that then fails to find a SKILL.md inside the loop (caught by the
# post-loop SKILLS_RESOLVED_COUNT guard). Both must leave the existing
# catalogue untouched — the row count is the assertion, not the file's mere
# presence, since the destructive version of this bug also leaves a file
# behind (just an emptied one).

# Sanity: the populate step must have actually succeeded and produced a real,
# non-empty catalogue, or "the row count didn't change" would be trivially
# true of two absent files and prove nothing.
assert_eq "--skills , fixture: the populate run itself succeeded" \
    "0" "$SKILLSCOMMA_POPULATE_RC"
assert_eq "--skills , fixture: populate produced exactly one catalogue row" \
    "1" "$SKILLSCOMMA_ROWS_BEFORE"
assert_eq "--skills nosuchskill fixture: the populate run itself succeeded" \
    "0" "$SKILLSBAD_POPULATE_RC"
assert_eq "--skills nosuchskill fixture: populate produced exactly one catalogue row" \
    "1" "$SKILLSBAD_ROWS_BEFORE"
assert_eq "--skills demo-skill fixture: the populate run itself succeeded" \
    "0" "$SKILLSGOOD_POPULATE_RC"

assert_eq "--skills , fails with a deliberate, explained exit" \
    "1" "$SKILLSCOMMA_RC"
assert_contains "--skills , explains itself on stderr, naming the offending argument" \
    "Error: --skills produced no skill names from: ','" "$SKILLSCOMMA_STDERR"
assert_eq "--skills , leaves the catalogue row count unchanged" \
    "$SKILLSCOMMA_ROWS_BEFORE" "$SKILLSCOMMA_ROWS_AFTER"
assert_eq "--skills , leaves the README byte-for-byte unchanged" \
    "$SKILLSCOMMA_README_BEFORE" "$SKILLSCOMMA_README_AFTER"

assert_eq "--skills nosuchskill fails with a deliberate, explained exit" \
    "1" "$SKILLSBAD_RC"
assert_contains "--skills nosuchskill explains itself on stderr, naming the offending argument" \
    "Error: --skills matched no valid skills (no SKILL.md found) from: 'nosuchskill'" "$SKILLSBAD_STDERR"
assert_eq "--skills nosuchskill leaves the catalogue row count unchanged" \
    "$SKILLSBAD_ROWS_BEFORE" "$SKILLSBAD_ROWS_AFTER"
assert_eq "--skills nosuchskill leaves the README byte-for-byte unchanged" \
    "$SKILLSBAD_README_BEFORE" "$SKILLSBAD_README_AFTER"

# Placement proof: the guard is sited before the plugin auto-build stage, not
# just before the literal README/CHANGELOG write, so a doomed --skills call
# cannot leave plugins/ mutated on disk beside a catalogue that no longer
# describes it (see task report for the full reasoning — this mirrors #77's
# own "exit before anything is written" contract). The manifest added between
# the populate and guard-triggering runs above means this run is genuinely the
# first one that would ever attempt to build skillsbad-plugin, so "no
# AUTO-SYNCED line" is proof the guard fired before reaching that stage, not
# an accident of the plugin already being built and drift-free.
assert_not_contains "--skills nosuchskill aborts before the plugin auto-build stage" \
    "AUTO-SYNCED" "$SKILLSBAD_STDOUT"

# Positive control: --skills naming a real skill still succeeds and is synced.
assert_eq "positive control: --skills demo-skill exits 0" \
    "0" "$SKILLSGOOD_RC"
assert_line_present "positive control: --skills demo-skill names it in the synced list" \
    "demo-skill" "$(synced_names "$SKILLSGOOD_STDOUT")"
# The README is removed between the populate run and this one (below, at the
# run-7c call site) so a row's presence here is proof this run wrote it, not
# a leftover from populate — a byte-identical rewrite is otherwise
# content-indistinguishable from "the run never touched the file".
assert_contains "positive control: --skills demo-skill's catalogue row is present after the run" \
    "[demo-skill](./demo-skill/)" "$SKILLSGOOD_README_AFTER"

# ============================================================
# Issue #77 — a declared, non-empty hooks.source that does not resolve to a
# directory must error, not silently skip; the three legal no-ops must survive
# ============================================================

assert_contains "control: hooks-none-plugin was auto-built" \
    "AUTO-SYNCED  plugins/hooks-none-plugin/" "$HOOKS_STDOUT"
assert_contains "control: hooks-null-plugin was auto-built" \
    "AUTO-SYNCED  plugins/hooks-null-plugin/" "$HOOKS_STDOUT"
assert_contains "control: hooks-empty-plugin was auto-built" \
    "AUTO-SYNCED  plugins/hooks-empty-plugin/" "$HOOKS_STDOUT"
assert_contains "control: hooks-ok-plugin was auto-built" \
    "AUTO-SYNCED  plugins/hooks-ok-plugin/" "$HOOKS_STDOUT"

# The three no-op cases must not carry a hooks/ directory into the published
# plugin — there was never a real source to copy.
assert_eq "hooks-none-plugin (no hooks key) has no hooks/ dir" "ABSENT" \
    "$([[ -d "$MONOREPO_HOOKS_FIXTURE/plugins/hooks-none-plugin/hooks" ]] && echo PRESENT || echo ABSENT)"
assert_eq "hooks-null-plugin (hooks.source: null) has no hooks/ dir" "ABSENT" \
    "$([[ -d "$MONOREPO_HOOKS_FIXTURE/plugins/hooks-null-plugin/hooks" ]] && echo PRESENT || echo ABSENT)"
assert_eq "hooks-empty-plugin (hooks.source: \"\") has no hooks/ dir" "ABSENT" \
    "$([[ -d "$MONOREPO_HOOKS_FIXTURE/plugins/hooks-empty-plugin/hooks" ]] && echo PRESENT || echo ABSENT)"

# The positive control: a real hooks.source must actually land in the build.
# Without this, a fix that rejected every hooks.source unconditionally (a guard
# stuck ON) would still pass every assertion above.
#
# Checked against the HOOKS_OK_HOOKS_AFTER_RUN10 snapshot taken right after run
# 10, not by re-testing the live path here: every assertion in this file runs
# after all eleven syncs, and run 11 deliberately deletes hooks-src and forces
# a rebuild of this exact plugin. A live re-check at this point in the file
# would be byte-for-byte the same predicate as the post-run-11 survival check
# below — run 10's own positive control would be silently absorbed into run
# 11's, and reverting either fix would fail both assertions for one cause
# instead of the two the brief asks for.
assert_eq "positive control: hooks-ok-plugin's hooks/ was copied (as of run 10)" \
    "PRESENT" "$HOOKS_OK_HOOKS_AFTER_RUN10"

# None of the four no-op/positive-control builds may have errored.
HOOKS_ERROR_LINES=$(printf '%s\n%s\n' "$HOOKS_STDOUT" "$HOOKS_STDERR" | grep 'ERROR' || true)
assert_eq "no ERROR line from the run-10 hooks fixtures" "" "$HOOKS_ERROR_LINES"

# Run 11: hooks-src is gone and the SKILL.md version bump forced a rebuild
# attempt. The child must refuse — matching the skills/commands/agents
# siblings' error shape — and the sync layer must surface that refusal rather
# than reporting success.
assert_contains "control: run 11 actually attempted to rebuild hooks-ok-plugin" \
    "ERROR: prepare-plugin.sh failed for" "$HOOKS2_STDERR"
assert_line_present "the child's hooks-source error reaches the operator" \
    "    |   ERROR: hooks source not found: $SKILLS_HOME_HOOKS_FIXTURE/hooks-ok-plugin/./hooks-src" \
    "$HOOKS2_STDERR"
assert_not_contains "the failed hooks rebuild is not also reported as synced" \
    "AUTO-SYNCED  plugins/hooks-ok-plugin/" "$HOOKS2_STDOUT"

# The load-bearing assertion for #77's second half: the already-published
# plugin from run 10 must survive a failed rebuild attempt untouched, because
# the destructive `rsync --delete` only runs on the child's success branch.
# Without prepare-plugin.sh refusing first, this is exactly the shape #77
# describes: the missing source is skipped, the child reports success, and
# `rsync --delete` removes hooks/ from the published plugin.
assert_file_exists "the already-published hooks/ survives a failed rebuild attempt" \
    "$MONOREPO_HOOKS_FIXTURE/plugins/hooks-ok-plugin/hooks/pre-tool-use.sh"

# ============================================================
# Issue #79 — the auto-build stage must forward --github-user, not fall back
# to prepare-plugin.sh's own (shimmed-to-fail) `gh api user` lookup
# ============================================================
#
# Every README this run generates — the monorepo root and all four auto-built
# plugins' — must carry the value this run passed via --github-user
# (harness-fixture-user, hardcoded in run_sync) rather than the literal
# "USERNAME" prepare-plugin.sh falls back to when it resolves its own GitHub
# user and gh fails. The root README is not itself part of #79 (sync-monorepo.sh
# substitutes {{GITHUB_USER}} into it directly, independent of prepare-plugin.sh)
# but is asserted anyway per the issue's own test list, and as a control that a
# fix which broke --github-user forwarding entirely couldn't hide behind a root
# README that was never wrong to begin with.

ROOT_README_CONTENT="$(cat "$MONOREPO_HOOKS_FIXTURE/README.md" 2>/dev/null || true)"
assert_contains "root README carries the forwarded --github-user" \
    "harness-fixture-user" "$ROOT_README_CONTENT"
assert_not_contains "root README does not fall back to USERNAME" \
    "USERNAME" "$ROOT_README_CONTENT"

# Globbed rather than the hardcoded four names used to build the fixture
# (line ~532 above): a fifth manifest added to skills-home-hooks/ later must
# not be able to escape this loop by simply not being named here.
# `|| true` on the pipeline, not just the `find`: under `set -euo pipefail` (see
# this file's top), a missing plugins/ dir makes `find` exit non-zero, which
# propagates through the pipe into this assignment and kills the whole harness
# right here — no summary line, no FAIL naming what happened, and everything
# after this point (the count control below, all per-plugin README checks, and
# the authoring-source-parity section at the end) silently never runs. `|| true`
# turns that into an empty $HOOKS_PUBLISHED_PLUGINS, which the count control
# below reports as an explained "expected [4] ... got [0]" instead.
HOOKS_PUBLISHED_PLUGINS=$(find "$MONOREPO_HOOKS_FIXTURE/plugins" -maxdepth 1 -mindepth 1 -type d \
    -exec basename {} \; 2>/dev/null | LC_ALL=C sort || true)

# Control on the glob itself: without this, a run that silently built fewer
# than four plugins (or somehow more) would just iterate the loop below over
# whatever it found and still print all-PASS — the same "green through
# omission" shape the fail-first discipline in this file exists to rule out.
assert_eq "exactly the four hooks fixture plugins were published" \
    "4" "$(printf '%s\n' "$HOOKS_PUBLISHED_PLUGINS" | grep -c .)"

while IFS= read -r _hp; do
    [[ -z "$_hp" ]] && continue
    _hp_readme_path="$MONOREPO_HOOKS_FIXTURE/plugins/$_hp/README.md"
    # Checked as its own assertion, not folded into the `cat … || true` below:
    # `|| true` turns a missing file into an empty string, and an empty string
    # already satisfies assert_not_contains "USERNAME" — so a README that
    # never got written would pass that half silently. assert_contains still
    # catches it (empty can't contain "harness-fixture-user"), but only by
    # accident of which literal is being searched for; this makes the missing
    # case fail on its own, for its own reason, regardless of either literal.
    assert_file_exists "plugins/$_hp/README.md exists" "$_hp_readme_path"
    _hp_readme="$(cat "$_hp_readme_path" 2>/dev/null || true)"
    assert_contains "plugins/$_hp/README.md carries the forwarded --github-user" \
        "harness-fixture-user" "$_hp_readme"
    assert_not_contains "plugins/$_hp/README.md does not fall back to USERNAME" \
        "USERNAME" "$_hp_readme"
done <<< "$HOOKS_PUBLISHED_PLUGINS"

# ============================================================
# Issue #73 — a legacy bare-string skills[] manifest must build, and a failed
# build must stop the run
# ============================================================
#
# Before the fix, every `.skills[$i].name` / `.skills[$i].source` read in
# prepare-plugin.sh died on such a manifest with
# `jq: error … Cannot index string with "name"` (measured: rc=5, no plugin
# assembled). There are eight of those reads, so the fix normalises the manifest
# once into a temp copy and points every read at it — and this fixture is
# arranged so that all eight are actually executed. A read left un-normalised
# still errors, `set -e` still kills the child, and the rc assertion below still
# goes red: the fixture is itself the N-1-of-N detector, not a spot check.

assert_eq "a legacy bare-string skills[] manifest builds" "0" "$PREPARE_LEGACY_RC"

assert_not_contains "…without the legacy shape reaching jq" \
    "Cannot index string" "$PREPARE_LEGACY_STDERR"

assert_file_exists "the legacy manifest's skill is assembled under its declared name" \
    "$PREPARE_OUT_DIR/legacy-plugin/skills/legacy-plugin/SKILL.md"
assert_file_exists "the legacy manifest still produces a plugin manifest" \
    "$PREPARE_OUT_DIR/legacy-plugin/.claude-plugin/plugin.json"

# Content, not just existence: a bare string normalises to source ".", and the
# only proof that "." resolved against the ORIGINAL manifest's directory is that
# the description was read out of the SKILL.md that lives there. This is the
# README's Contents list — the `.skills[$i].source` read furthest from the copy
# loop, and the one a partial fix is likeliest to miss.
PREPARE_LEGACY_README="$(cat "$PREPARE_OUT_DIR/legacy-plugin/README.md" 2>/dev/null || true)"
assert_contains "the legacy skill's source resolved to the manifest's own directory" \
    "LEGACY-SOURCE-MARKER" "$PREPARE_LEGACY_README"

# The CHANGELOG stage's own `.skills[$i].name` read, reachable only on the
# generated-template branch — hence a fixture with no CHANGELOG.md beside it.
PREPARE_LEGACY_CHANGELOG="$(cat "$PREPARE_OUT_DIR/legacy-plugin/CHANGELOG.md" 2>/dev/null || true)"
assert_contains "the generated CHANGELOG names the legacy skill" \
    '- Skill: `legacy-plugin`' "$PREPARE_LEGACY_CHANGELOG"

# The MANIFEST_DIR regression guard. If MANIFEST_DIR ever follows the normalised
# temp copy, "./nested-src" resolves under the temp directory, the source is not
# found, and this build exits 1 — which is why the rc and the marker are both
# asserted: the marker alone would be satisfiable by an empty file.
assert_eq "a relative source that is not \".\" still builds" "0" "$PREPARE_RELSOURCE_RC"
assert_file_exists "the relative source's skill is assembled" \
    "$PREPARE_OUT_DIR/relsource-plugin/skills/relsource-skill/SKILL.md"
PREPARE_RELSOURCE_README="$(cat "$PREPARE_OUT_DIR/relsource-plugin/README.md" 2>/dev/null || true)"
assert_contains "the relative source resolved against the original manifest's directory" \
    "RELSOURCE-MARKER" "$PREPARE_RELSOURCE_README"

# A bare string in commands[]/agents[] names a *file* source, so "." would mean
# nothing; both are refused rather than guessed at.
assert_eq "a bare string in commands[] is refused" "1" "$PREPARE_BARECMD_RC"
assert_contains "…with a message naming the offending entry" \
    "ERROR: command entry must be an object with 'name' and 'source', not a bare string: bare-command-entry" \
    "$PREPARE_BARECMD_STDERR"
assert_contains "…and the manifest the caller actually named, not the temp copy" \
    "$PREPARE_FIXTURE_DIR/barecmd-plugin/plugin-manifest.json" "$PREPARE_BARECMD_STDERR"

assert_eq "a bare string in agents[] is refused" "1" "$PREPARE_BAREAGENT_RC"
assert_contains "…with a message naming the offending entry" \
    "ERROR: agent entry must be an object with 'name' and 'source', not a bare string: bare-agent-entry" \
    "$PREPARE_BAREAGENT_STDERR"

# Positive control for that guard: object-form commands[] and agents[] must
# still build and still be copied. Without this, a guard that rejected every
# commands[]/agents[] entry outright would pass both assertions above.
assert_eq "positive control: object-form commands[] and agents[] still build" \
    "0" "$PREPARE_OBJENTRY_RC"
assert_file_exists "positive control: an object-form command is still copied" \
    "$PREPARE_OUT_DIR/objentry-plugin/commands/fixture-command.md"
assert_file_exists "positive control: an object-form agent is still copied" \
    "$PREPARE_OUT_DIR/objentry-plugin/agents/fixture-agent.md"

# --- The normalised manifest's temp file: created where we think, then removed ---
#
# These two assertions only mean something together. A leftover count of 0 on
# its own is satisfied identically by "created and cleaned up" and by "never
# created there at all" — and "never created there" is not hypothetical: it is
# what a bare `mktemp` produces on macOS, where BSD mktemp ignores TMPDIR unless
# the template says otherwise. So the location has to be pinned first.
#
# Pinned by pointing TMPDIR at something no file can be created inside and
# requiring the run to die there. mktemp's own message carries the path, which
# is what makes this checkable without prepare-plugin.sh growing a diagnostic
# it would not otherwise need.
#
# Honest limit: this discriminates on BSD mktemp (macOS), where a bare `mktemp`
# would ignore this TMPDIR and succeed, turning the assertion red. On GNU mktemp
# (CI) both forms honour TMPDIR, so both fail and the assertion cannot tell them
# apart — it still cannot pass falsely there, it just stops being a tripwire for
# that particular simplification. The leak direction below is measured by
# mutation instead: deleting prepare-plugin.sh's EXIT trap takes the count from
# 0 to 5, which is also a second, platform-independent proof that the file is
# being created in $PREPARE_TMPDIR.
assert_eq "an unusable TMPDIR stops the run rather than relocating the temp file" \
    "1" "$PREPARE_BADTMP_RC"
assert_contains "…and mktemp's failure names the TMPDIR that was honoured" \
    "$PREPARE_BAD_TMPDIR" "$PREPARE_BADTMP_STDERR"
assert_eq "…before any output directory is created" \
    "ABSENT" "$PREPARE_BADTMP_OUTPUT_DIR"

# Positive control for the three above: the same manifest, with an ordinary
# TMPDIR, builds cleanly (asserted by PREPARE_OBJENTRY_RC and the two copied
# files above). Without that pairing, a prepare-plugin.sh that failed on every
# TMPDIR would satisfy all three.
#
# `rm -rf` rather than `rm -r` in the trap is load-bearing for a second reason
# this count cannot see — under `set -e` a trap body returning non-zero rewrites
# the script's exit status — verified separately rather than asserted here.
assert_eq "prepare-plugin.sh leaves no normalised-manifest temp file behind" \
    "0" "$PREPARE_TMPDIR_LEFTOVERS"

# --- The sync layer's own two legacy-blind reads ---
#
# Run 12: nothing published yet, so this only proves the child can build the
# manifest end to end through a sync. Run 13 is the one that reaches the drift
# read.
assert_contains "control: a legacy manifest is auto-built through a sync" \
    "AUTO-SYNCED  plugins/legacy-sync-plugin/" "$LEGACY_STDOUT"
assert_contains "the first build wrote the manifest's version into plugin.json" \
    '"version": "0.1.0"' "$LEGACY_PLUGIN_JSON_AFTER_RUN12"

# Run 13: the drift check compares the source SKILL.md against the published
# copy, and it needs the manifest's FIRST SKILL NAME to do it. On a legacy
# manifest that read errored into 2>/dev/null, leaving the name empty, the drift
# check skipped, and the plugin never rebuilt.
#
# Asserted on plugin.json rather than on the published SKILL.md: the plugin
# auto-RESYNC stage further down would have patched that SKILL.md across
# regardless of whether the drift check ever fired, so a SKILL.md assertion here
# would be green with the fix reverted. Only the auto-build stage writes
# plugin.json.
#
# Matched on the description marker, not on the version string: see the
# rsync quick-check note beside run 13's fixture mutation above. The marker is
# the part of the rebuilt manifest that changes plugin.json's *size*, so it is
# also the part that cannot be silently skipped in transit.
LEGACY_PLUGIN_JSON_AFTER_RUN13="$(cat "$MONOREPO_LEGACY_FIXTURE/plugins/legacy-sync-plugin/.claude-plugin/plugin.json" 2>/dev/null || true)"
assert_contains "a drifted legacy manifest is actually rebuilt, not silently skipped" \
    "REBUILT-AFTER-DRIFT-MARKER" "$LEGACY_PLUGIN_JSON_AFTER_RUN13"
# The other direction: run 12's snapshot must NOT already carry the marker, or
# the assertion above would be satisfied by the first build rather than the
# rebuild.
assert_not_contains "…and the marker is not something the first build already wrote" \
    "REBUILT-AFTER-DRIFT-MARKER" "$LEGACY_PLUGIN_JSON_AFTER_RUN12"
assert_contains "control: run 13 reported the rebuild" \
    "AUTO-SYNCED  plugins/legacy-sync-plugin/" "$LEGACY2_STDOUT"

# Run 14: the reversion guard refused this manifest's only skill, and the
# auto-build stage must recognise that from the manifest's skill names — the
# second legacy-blind read. Blind, it saw no skills, skipped nothing, and
# rebuilt the plugin from the stale local source the main loop had just refused.
assert_contains "a refused skill is recognised through a legacy manifest" \
    "SKIP (reversion guard)  plugins/legacy-sync-plugin  —  stale local source for: legacy-sync-plugin" \
    "$LEGACYREF_STDOUT"
assert_not_contains "…and the refused plugin is not built anyway" \
    "AUTO-SYNCED  plugins/legacy-sync-plugin/" "$LEGACYREF_STDOUT"

# ============================================================
# Issue #78 — validate-pre-sync.sh must see in-repo-source skills
# ============================================================
#
# validate-pre-sync.sh hardcoded SKILL_SRC="$SKILLS_HOME/$SKILL_NAME" and
# `continue`d whenever the local SKILL.md was absent — the same branch a
# genuine non-skill directory (docs/, build/) takes. An in-repo-source-only
# skill (no local copy at all — the three spec-* skills in the real repo, and
# github-board-move before it moved into the github-board plugin) fell into that
# branch too: never counted in TOTAL, never
# counted as a FAIL, and the run printed "Safe to sync" without ever having
# examined it. It now resolves every skill through skill_source_dir() (_lib.sh),
# the same function sync-monorepo.sh sources its own skills through, so
# discovery can never disagree with sourcing.
#
# Parses "Total: N | Pass: P | Fail: F" out of validate-pre-sync.sh's own
# summary line, not out of counting RESULTS lines: the bug was printing a green
# summary despite having examined too few skills, so the summary's own number
# is exactly what has to be checked, not a paraphrase of it.
presync_total() {
    sed -n 's/^Total: \([0-9]*\).*/\1/p' <<< "$1"
}
presync_pass() {
    sed -n 's/^Total: [0-9]* | Pass: \([0-9]*\).*/\1/p' <<< "$1"
}
presync_fail() {
    sed -n 's/^Total: [0-9]* | Pass: [0-9]* | Fail: \([0-9]*\)$/\1/p' <<< "$1"
}

# stdout and stderr captured to separate log files, same shape as run_sync()
# above — a bare command substitution captures stdout only, which is why the
# SKIP line item 4 added below was invisible to every assertion here despite
# printing correctly: it went straight through to the harness's own stderr
# instead of into a variable anything could assert against.
run_presync() {
    local skills_home="$1" monorepo="$2" stdout_log="$3" stderr_log="$4"
    shift 4
    local rc=0
    (
        cd "$RUN_CWD"
        SKILLS_HOME="$skills_home" "$PRESYNC_SCRIPT" "$@" "$monorepo"
    ) >"$stdout_log" 2>"$stderr_log" || rc=$?
    return "$rc"
}

PRESYNC_STDOUT_LOG="$SCRATCH_DIR/presync.stdout"
PRESYNC_STDERR_LOG="$SCRATCH_DIR/presync.stderr"
PRESYNC_RC=0
run_presync "$PRESYNC_SKILLS_HOME_FIXTURE" "$PRESYNC_MONOREPO_FIXTURE" "$PRESYNC_STDOUT_LOG" "$PRESYNC_STDERR_LOG" || PRESYNC_RC=$?
PRESYNC_STDOUT="$(cat "$PRESYNC_STDOUT_LOG")"
PRESYNC_STDERR="$(cat "$PRESYNC_STDERR_LOG")"

PRESYNC_PASS_STDOUT_LOG="$SCRATCH_DIR/presync-pass.stdout"
PRESYNC_PASS_STDERR_LOG="$SCRATCH_DIR/presync-pass.stderr"
PRESYNC_PASS_RC=0
run_presync "$PRESYNC_SKILLS_HOME_FIXTURE" "$PRESYNC_MONOREPO_PASS_FIXTURE" "$PRESYNC_PASS_STDOUT_LOG" "$PRESYNC_PASS_STDERR_LOG" || PRESYNC_PASS_RC=$?
PRESYNC_PASS_STDOUT="$(cat "$PRESYNC_PASS_STDOUT_LOG")"
PRESYNC_PASS_STDERR="$(cat "$PRESYNC_PASS_STDERR_LOG")"

# --- Core assertion: an in-repo-source-only skill with a mismatched CHANGELOG
# is examined and blocks the sync. Before the fix this fixture exits 0 with
# Total: 1 (presync-inrepo-skill silently omitted) — verified by hand against a
# reverted scratch copy of validate-pre-sync.sh, both loop forms restored. ---
assert_eq "issue #78 core: in-repo-source skill with mismatched CHANGELOG blocks the sync" \
    "1" "$PRESYNC_RC"
assert_contains "…and is named in the FAIL line with the right version" \
    "FAIL  presync-inrepo-skill — SKILL.md says v2.0.0 but CHANGELOG latest is v1.0.0" \
    "$PRESYNC_STDOUT"
assert_eq "…Total counts both real skills despite docs/ and build/ present" \
    "2" "$(presync_total "$PRESYNC_STDOUT")"
assert_eq "…Pass is exactly the local-source skill" "1" "$(presync_pass "$PRESYNC_STDOUT")"
assert_eq "…Fail is exactly the in-repo-source skill" "1" "$(presync_fail "$PRESYNC_STDOUT")"
assert_contains "…a local-source skill still validates exactly as before" \
    "PASS  presync-local-skill v1.0.0" "$PRESYNC_STDOUT"
assert_not_contains "…docs/ never enters the report" "docs" "$PRESYNC_STDOUT"
assert_not_contains "…build/ never enters the report" "build" "$PRESYNC_STDOUT"

# --- The stderr SKIP line added alongside item 4's fix: a non-skill directory
# is announced, not silently dropped, matching sync-monorepo.sh's
# filter_skill_candidates() message shape exactly (same string as the
# assertions against $SYNC_STDERR above — the two are distinguishable only by
# which producer's captured stream the assertion reads, never by content; a
# future assertion that merged the two logs before grepping could not tell
# them apart). Verified by hand: reverting the printf in a scratch copy leaves
# $PRESYNC_STDERR empty against this fixture, and this pair of assertions goes
# red. ---
assert_contains "the presync run announces docs/ as skipped on stderr" \
    "  SKIP (not a skill: no SKILL.md)  docs" "$PRESYNC_STDERR"
assert_contains "…and build/ too" \
    "  SKIP (not a skill: no SKILL.md)  build" "$PRESYNC_STDERR"
# Positive control: a real skill must never be named in a SKIP line. Without
# this, a regression that announced every name (including real skills) as
# skipped would still satisfy the two assertions above. Verified by hand:
# making the skip unconditional (skill_source_dir() always empty) makes both
# real skill names appear in $PRESYNC_STDERR and flips this pair red.
assert_not_contains "…a real skill (presync-local-skill) is never named in a SKIP line" \
    "SKIP (not a skill: no SKILL.md)  presync-local-skill" "$PRESYNC_STDERR"
assert_not_contains "…nor is the other real skill (presync-inrepo-skill)" \
    "SKIP (not a skill: no SKILL.md)  presync-inrepo-skill" "$PRESYNC_STDERR"

# --- Positive control: same skill, CHANGELOG updated to match v2.0.0. Without
# this, a rework that failed every skill unconditionally would still satisfy
# every assertion above — verified by hand: patching the CHANGELOG-match guard
# to `if false && grep …` (an unconditional reject) turns this fixture's Pass
# count from 2 to 0 and its exit status from 0 to 1. ---
assert_eq "positive control: a matching CHANGELOG entry exits 0" \
    "0" "$PRESYNC_PASS_RC"
assert_contains "…and the skill appears in the PASS list with the right version" \
    "PASS  presync-inrepo-skill v2.0.0" "$PRESYNC_PASS_STDOUT"
assert_eq "…Total is still 2 (docs/ and build/ still excluded)" \
    "2" "$(presync_total "$PRESYNC_PASS_STDOUT")"
assert_eq "…Pass is both skills" "2" "$(presync_pass "$PRESYNC_PASS_STDOUT")"
assert_eq "…Fail is zero" "0" "$(presync_fail "$PRESYNC_PASS_STDOUT")"
assert_contains "…\"Safe to sync\" banner prints" \
    "All skills have matching CHANGELOG entries. Safe to sync." "$PRESYNC_PASS_STDOUT"

# ------------------------------------------------------------------
# Issue #81's SIXTH site — validate-pre-sync.sh's own skill loop
# ------------------------------------------------------------------
#
# #81 is described everywhere in this file as "five sites in sync-monorepo.sh",
# and it is six: Task 3 folded the same conversion into validate-pre-sync.sh's
# loop ("fixing it here avoids two tasks editing the same loop"), and Task 5
# then built the space-name fixtures against sync-monorepo.sh's five. The fix
# crossed a file boundary; the coverage stayed with the task that owned the
# issue. Every earlier N-1-of-N on this branch was WITHIN one file — this is
# the first that crossed one, which is why six review passes went by it.
#
# Measured, not inferred: reverting ONLY validate-pre-sync.sh's loop to
# `for SKILL_NAME in $SKILLS` (leaving sync-monorepo.sh at HEAD) left this
# harness at 248 PASS / 0 FAIL. Every space-named fixture above is sync-side —
# the presync fixtures hold only presync-local-skill, presync-inrepo-skill,
# docs and build, none of them IFS-splittable — so nothing here could tell
# line-wise iteration from word-splitting for this script.
#
# A THIRD presync monorepo rather than space-named skills added to the two
# above: those fixtures' Total/Pass/Fail assertions are load-bearing for #78
# and pin exact counts, so growing them would mean rewriting #78's evidence to
# test #81's. Same reasoning that gave #78 two monorepos instead of one.
#
# Note this is the word-splitting half only. The fd-3 half of the same loop
# (defect 11) is NOT observable here: the body's only children are grep, sed
# and head, all of which read a file or an internal pipe rather than the loop's
# stdin, so no child can eat the list even when it is on stdin. The fd-3
# conversion there is defence in depth, and the f1 mutant reflects that
# honestly by going red only on the sync side.
PRESYNC_MONOREPO_SPACE_FIXTURE="$SCRATCH_DIR/presync-monorepo-space"

# Three skills, in-repo-source-only (no SKILLS_HOME counterpart), so this also
# reaches skill_source_dir()'s in-repo branch with a space-named skill:
#   "my presync skill"     v1.0.0, CHANGELOG lists only 9.9.9  -> must FAIL
#   "my passing skill"     v1.0.0, CHANGELOG lists 1.0.0       -> must PASS
#   presync-plain-skill    ordinary name, matching CHANGELOG   -> control
#
# One space-named skill on each side of the report, because "examined" has two
# possible correct outcomes and a fix that reached only one of the two lists
# would otherwise look complete. The failing one also makes the run's EXIT
# STATUS a discriminator: word-split, its three fragments each fail
# skill_source_dir(), it never enters TOTAL, and the run prints "Safe to sync"
# and exits 0 over a genuinely broken skill — #78's defect shape reached
# through #81's bug.
mkdir -p "$PRESYNC_MONOREPO_SPACE_FIXTURE/my presync skill" \
         "$PRESYNC_MONOREPO_SPACE_FIXTURE/my passing skill" \
         "$PRESYNC_MONOREPO_SPACE_FIXTURE/presync-plain-skill"

cat > "$PRESYNC_MONOREPO_SPACE_FIXTURE/my presync skill/SKILL.md" <<'EOF'
---
name: my presync skill
description: Throwaway fixture — space-named, CHANGELOG deliberately mismatched (#81, sixth site). Use when: testing.
metadata:
  version: 1.0.0
---

# My Presync Skill
EOF
cat > "$PRESYNC_MONOREPO_SPACE_FIXTURE/my presync skill/CHANGELOG.md" <<'EOF'
# Changelog

## [9.9.9] - 2026-01-01

Deliberately not 1.0.0 — this skill must be REPORTED as failing, not dropped.
EOF

cat > "$PRESYNC_MONOREPO_SPACE_FIXTURE/my passing skill/SKILL.md" <<'EOF'
---
name: my passing skill
description: Throwaway fixture — space-named, CHANGELOG matches (#81, sixth site). Use when: testing.
metadata:
  version: 1.0.0
---

# My Passing Skill
EOF
cat > "$PRESYNC_MONOREPO_SPACE_FIXTURE/my passing skill/CHANGELOG.md" <<'EOF'
# Changelog

## [1.0.0] - 2026-01-01

Matches SKILL.md — this skill must reach the PASS list under its whole name.
EOF

cat > "$PRESYNC_MONOREPO_SPACE_FIXTURE/presync-plain-skill/SKILL.md" <<'EOF'
---
name: presync-plain-skill
description: Throwaway fixture with an ordinary name — the control that survives word-splitting either way (#81, sixth site). Use when: testing.
metadata:
  version: 1.0.0
---

# Presync Plain Skill
EOF
cat > "$PRESYNC_MONOREPO_SPACE_FIXTURE/presync-plain-skill/CHANGELOG.md" <<'EOF'
# Changelog

## [1.0.0] - 2026-01-01

Matches SKILL.md.
EOF

PRESYNC_SPACE_STDOUT_LOG="$SCRATCH_DIR/presync-space.stdout"
PRESYNC_SPACE_STDERR_LOG="$SCRATCH_DIR/presync-space.stderr"
PRESYNC_SPACE_RC=0
run_presync "$PRESYNC_SKILLS_HOME_FIXTURE" "$PRESYNC_MONOREPO_SPACE_FIXTURE" \
    "$PRESYNC_SPACE_STDOUT_LOG" "$PRESYNC_SPACE_STDERR_LOG" || PRESYNC_SPACE_RC=$?
PRESYNC_SPACE_STDOUT="$(cat "$PRESYNC_SPACE_STDOUT_LOG")"
PRESYNC_SPACE_STDERR="$(cat "$PRESYNC_SPACE_STDERR_LOG")"

# --- Assertions. Verified red against a scratch build with ONLY
# validate-pre-sync.sh's loop reverted to `for SKILL_NAME in $SKILLS` and
# sync-monorepo.sh left at HEAD: Total drops 3 -> 1, Pass 2 -> 1, Fail 1 -> 0,
# the run exits 0 instead of 1, and stderr fills with "SKIP (not a skill: no
# SKILL.md)" lines for the fragments "my", "presync", "passing" and "skill". ---
assert_eq "presync: a space-named skill with a mismatched CHANGELOG makes the run exit 1" \
    "1" "$PRESYNC_SPACE_RC"
assert_eq "…all three skills are examined, not just the one whose name survives word-splitting" \
    "3" "$(presync_total "$PRESYNC_SPACE_STDOUT")"
assert_eq "…Pass is the plain skill plus the passing space-named one" \
    "2" "$(presync_pass "$PRESYNC_SPACE_STDOUT")"
assert_eq "…Fail is exactly the mismatched space-named skill" \
    "1" "$(presync_fail "$PRESYNC_SPACE_STDOUT")"

# Whole-line matches on the report rows: a substring check for "my presync
# skill" would also be satisfied by a fragment line, which is the thing under
# test. The FAIL row carries both versions, so it also proves the skill was
# actually READ (its v1.0.0 and its CHANGELOG's 9.9.9) rather than merely named.
assert_line_present "…the space-named failure is reported under its whole name, with both versions" \
    "FAIL  my presync skill — SKILL.md says v1.0.0 but CHANGELOG latest is v9.9.9" \
    "$PRESYNC_SPACE_STDOUT"
assert_line_present "…and the space-named PASS reaches the pass list under its whole name" \
    "PASS  my passing skill v1.0.0" "$PRESYNC_SPACE_STDOUT"
assert_line_present "positive control: the ordinary-named skill is unaffected either way" \
    "PASS  presync-plain-skill v1.0.0" "$PRESYNC_SPACE_STDOUT"

# The fragments must not appear anywhere, on either stream. Under the unquoted
# form each one is announced as "SKIP (not a skill: no SKILL.md)" on stderr —
# the report stays superficially tidy while the skill vanishes, so stderr is
# where the bug is loudest and is asserted directly.
for _frag in my presync passing skill; do
    assert_line_absent "…no \"$_frag\" fragment was skipped as a non-skill" \
        "  SKIP (not a skill: no SKILL.md)  $_frag" "$PRESYNC_SPACE_STDERR"
done
assert_not_contains "…and the run never claims it is safe to sync over a failing skill" \
    "Safe to sync" "$PRESYNC_SPACE_STDOUT"

# ============================================================
# Issue #81 — unquoted iteration IFS-splits any skill/plugin name containing
# a space, and the closing summary reported the discovered count rather than
# what actually resolved and synced
# ============================================================
#
# filter_skill_candidates() correctly accepts a directory named "my skill" —
# it has a valid SKILL.md — and prints it as ONE line. Five separate consumers
# of that line then re-split it on whitespace via an unquoted `for X in $LIST`:
# the main sync loop, the manifest-skill-names check inside the auto-build
# stage's reversion guard, the published-plugin catalogue loop, the
# install-all command builder, and the CHANGELOG skill-inventory builder. All
# five are now `while IFS= read -r … done <<< "$LIST"`.
#
# "Five" counts sync-monorepo.sh only. There is a SIXTH site in
# validate-pre-sync.sh, converted by the same issue but in a different task, and
# the fixtures below never covered it — see defect 17 in the header and the
# presync-space section above. Do not read "all five" here as "all of #81".
#
# The closing "Sync
# complete. N skills synced" line is also fixed: it read SKILL_COUNT
# (discovered) rather than SKILLS_RESOLVED_COUNT (actually resolved), so a
# name that failed to resolve was still counted as synced.
#
# Two fixture families, because the two scenarios need opposite outcomes for
# a same-shaped skill: SPACE_FIXTURE needs "my skill" to resolve and sync
# cleanly (proving the ordinary path is not broken by the space); SPACE_PLUGIN
# FIXTURE needs it refused by the reversion guard (proving the manifest-skill
# loop still recognises a refused name that contains a space). They cannot
# share a monorepo.

SKILLS_HOME_SPACE_FIXTURE="$SCRATCH_DIR/skills-home-space"
MONOREPO_SPACE_FIXTURE="$SCRATCH_DIR/monorepo-space"
SKILLS_HOME_SPACE_PLUGIN_FIXTURE="$SCRATCH_DIR/skills-home-space-plugin"
MONOREPO_SPACE_PLUGIN_FIXTURE="$SCRATCH_DIR/monorepo-space-plugin"
MONOREPO_MIXEDSKILLS_FIXTURE="$SCRATCH_DIR/monorepo-mixedskills"

mkdir -p "$SKILLS_HOME_SPACE_FIXTURE/my skill/scripts" \
         "$SKILLS_HOME_SPACE_FIXTURE/space-plain-skill" \
         "$MONOREPO_SPACE_FIXTURE/my skill" \
         "$MONOREPO_SPACE_FIXTURE/space-plain-skill" \
         "$SCRATCH_DIR/monorepo-space-plugin-name/plugins/my plugin/.claude-plugin" \
         "$SKILLS_HOME_SPACE_PLUGIN_FIXTURE/my skill" \
         "$MONOREPO_SPACE_PLUGIN_FIXTURE/my skill" \
         "$MONOREPO_MIXEDSKILLS_FIXTURE"

cat > "$SKILLS_HOME_SPACE_FIXTURE/my skill/SKILL.md" <<'EOF'
---
name: my skill
description: Throwaway fixture skill in a directory named with a space, guarding sync-monorepo.sh's unquoted iteration sites against IFS word-splitting (#81). Use when: testing.
metadata:
  version: 1.0.0
---

# My Skill

Fixture content.
EOF

# Proves the space-named skill's content is actually copied, not merely
# counted — a marker file distinct from SKILL.md, so the assertion below
# cannot be satisfied by the SKILL.md copy alone.
echo "SPACE-FIXTURE-SCRIPT-MARKER" > "$SKILLS_HOME_SPACE_FIXTURE/my skill/scripts/marker.sh"

cat > "$SKILLS_HOME_SPACE_FIXTURE/space-plain-skill/SKILL.md" <<'EOF'
---
name: space-plain-skill
description: Throwaway fixture skill with an ordinary name, synced alongside "my skill" as the positive control for issue #81. Use when: testing.
metadata:
  version: 1.0.0
---

# Space Plain Skill

Fixture content.
EOF

# An already-published plugin whose directory (and manifest `name`) contains a
# space. Until #190 this sat in MONOREPO_SPACE_FIXTURE and guarded
# `for PLUGIN_NAME in $PLUGINS_TO_LIST` (word-splitting dropped it from the
# catalogue). Since #190 catalogue.py refuses any plugin name that is not
# lower-case letters, digits and hyphens, so such a plugin can never be in the
# catalogue; it now sits in its own monorepo and the sync must refuse it
# before writing anything (asserted below, at site 3/5).
SPACE_PLUGIN_NAME_MONO="$SCRATCH_DIR/monorepo-space-plugin-name"
mkdir -p "$SPACE_PLUGIN_NAME_MONO/top-skill"
printf -- '---\nname: top-skill\ndescription: Fixture top-level skill. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# top-skill\n' > "$SPACE_PLUGIN_NAME_MONO/top-skill/SKILL.md"
printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$SPACE_PLUGIN_NAME_MONO/top-skill/CHANGELOG.md"
cat > "$SPACE_PLUGIN_NAME_MONO/plugins/my plugin/.claude-plugin/plugin.json" <<'EOF'
{
  "name": "my plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin with a space in its name, guarding the PLUGINS_TO_LIST catalogue loop (#81)."
}
EOF
# catalogue.py writes the plugin catalogue since #190, and a plugin with no
# README is drift it cannot fix (the sync would exit 1), so the fixture has one.
printf '# my plugin\n' > "$SPACE_PLUGIN_NAME_MONO/plugins/my plugin/README.md"

# --- The reversion-guard-in-plugin fixture: a plugin manifest whose sole
# skill has a space in its name, and IS refused. A stale local source (v1.0.0)
# alongside a newer in-repo copy (v2.0.0, below) forces the same reversion
# guard the main loop already exercises, but reached this time through the
# auto-build stage's own manifest-skill-names read.
cat > "$SKILLS_HOME_SPACE_PLUGIN_FIXTURE/my skill/SKILL.md" <<'EOF'
---
name: my skill
description: Throwaway fixture skill — stale local source, refused by the reversion guard (#81's manifest-skill-names loop). Use when: testing.
metadata:
  version: 1.0.0
---

# My Skill (stale local source)

Fixture content.
EOF

cat > "$SKILLS_HOME_SPACE_PLUGIN_FIXTURE/my skill/plugin-manifest.json" <<'EOF'
{
  "name": "space-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin whose sole skill has a space in its name.",
  "skills": [
    {
      "name": "my skill",
      "source": "."
    }
  ],
  "commands": []
}
EOF

# The monorepo's own copy is NEWER, so the reversion guard refuses to sync
# "my skill" forward from the stale local source above.
cat > "$MONOREPO_SPACE_PLUGIN_FIXTURE/my skill/SKILL.md" <<'EOF'
---
name: my skill
description: Throwaway fixture skill — the in-repo copy, newer than the local source, so the reversion guard must refuse to overwrite it. Use when: testing.
metadata:
  version: 2.0.0
---

# My Skill (in-repo, newer)

Fixture content.
EOF

SPACE_STDOUT_LOG="$SCRATCH_DIR/space.stdout"
SPACE_STDERR_LOG="$SCRATCH_DIR/space.stderr"
SPACE_RC=0
run_sync "$SKILLS_HOME_SPACE_FIXTURE" "$MONOREPO_SPACE_FIXTURE" "$SPACE_STDOUT_LOG" "$SPACE_STDERR_LOG" || SPACE_RC=$?
SPACE_STDOUT="$(cat "$SPACE_STDOUT_LOG")"

SPACE_PLUGIN_STDOUT_LOG="$SCRATCH_DIR/space-plugin.stdout"
SPACE_PLUGIN_STDERR_LOG="$SCRATCH_DIR/space-plugin.stderr"
SPACE_PLUGIN_RC=0
run_sync "$SKILLS_HOME_SPACE_PLUGIN_FIXTURE" "$MONOREPO_SPACE_PLUGIN_FIXTURE" "$SPACE_PLUGIN_STDOUT_LOG" "$SPACE_PLUGIN_STDERR_LOG" || SPACE_PLUGIN_RC=$?
SPACE_PLUGIN_STDOUT="$(cat "$SPACE_PLUGIN_STDOUT_LOG")"

# --- The arithmetic-only fixture: a --skills value with one real name and one
# that resolves to nothing, no spaces anywhere. Isolates the summary-count fix
# from the word-splitting fix — in the space fixture above, once the main
# loop is fixed, SKILL_COUNT and SKILLS_RESOLVED_COUNT happen to be numerically
# equal (every discovered, filtered name resolves), so that fixture alone
# cannot tell "uses SKILLS_RESOLVED_COUNT" apart from "still uses SKILL_COUNT".
# This one can: SKILL_COUNT is 2 either way, but only one of the two names
# ever resolves.
MIXEDSKILLS_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MONOREPO_MIXEDSKILLS_FIXTURE" \
    "$SCRATCH_DIR/mixedskills.stdout" "$SCRATCH_DIR/mixedskills.stderr" \
    --skills demo-skill,mixedskills-nosuchskill || MIXEDSKILLS_RC=$?
MIXEDSKILLS_STDOUT="$(cat "$SCRATCH_DIR/mixedskills.stdout")"

# --- Assertions: main sync loop + honest summary (site 1/5, plus the
# arithmetic fix). Verified by hand against a scratch revert of the main loop
# alone: SKILLS_TO_SYNC still lists "my skill" and "space-plain-skill" as two
# correct lines (discovery is unaffected — the bug is purely in consumption),
# but the unquoted `for` re-splits them into "my", "skill",
# "space-plain-skill"; "my" and "skill" each print a "no SKILL.md" ERROR and
# are never counted into SKILLS_RESOLVED_COUNT or given a catalogue row, while
# "space-plain-skill" still resolves normally. ---
assert_eq "space-named-skill sync exits 0 (both skills resolve and sync cleanly)" \
    "0" "$SPACE_RC"

SPACE_SYNCED_NAMES="$(synced_names "$SPACE_STDOUT")"
assert_line_present "…\"my skill\" enters the discovered list as one name (discovery was never the bug)" \
    "my skill" "$SPACE_SYNCED_NAMES"
assert_line_present "…the ordinary-named sibling is listed too" \
    "space-plain-skill" "$SPACE_SYNCED_NAMES"

assert_not_contains "no ERROR line anywhere in the run" "ERROR:" "$SPACE_STDOUT"

assert_file_exists "the space-named skill's SKILL.md was actually written to disk" \
    "$MONOREPO_SPACE_FIXTURE/my skill/SKILL.md"
assert_file_exists "…and its scripts/ directory, proving copy_dir() received the real (unsplit) source path" \
    "$MONOREPO_SPACE_FIXTURE/my skill/scripts/marker.sh"
assert_eq "…with the right content, not an empty or wrong file" \
    "SPACE-FIXTURE-SCRIPT-MARKER" "$(cat "$MONOREPO_SPACE_FIXTURE/my skill/scripts/marker.sh" 2>/dev/null || true)"

SPACE_ROW_COUNT="$(skill_catalog_row_count "$MONOREPO_SPACE_FIXTURE/README.md")"
assert_eq "the catalogue has exactly 2 skill rows — \"my\"/\"skill\" fragments never got their own wrong rows" \
    "2" "$SPACE_ROW_COUNT"
SPACE_README="$(cat "$MONOREPO_SPACE_FIXTURE/README.md" 2>/dev/null || true)"
assert_contains "…the space-named skill's own row, with the un-split name" \
    "| [my skill](./my skill/) |" "$SPACE_README"
assert_contains "…the ordinary-named skill's row is unaffected" \
    "| [space-plain-skill](./space-plain-skill/) |" "$SPACE_README"

SPACE_SUMMARY_COUNT="$(sync_complete_count "$SPACE_STDOUT")"
assert_eq "the printed summary count is the full 2 (#81 core: not the false count a half-conversion would report)" \
    "2" "$SPACE_SUMMARY_COUNT"
assert_eq "…and agrees with the catalogue row count actually written" \
    "$SPACE_ROW_COUNT" "$SPACE_SUMMARY_COUNT"

# --- Assertion: install-all commands (site 4/5). Independent of site 1 — this
# loop reads $SKILLS_TO_SYNC directly, which is unaffected by the main loop's
# own bug. Verified by hand against a scratch revert of this loop alone: the
# correct single line below is replaced by two broken fragment lines ("cp -r
# …/my ~/.claude/skills/my" and "cp -r …/skill ~/.claude/skills/skill"). ---
assert_line_present "install-all commands contain the one correct cp -r line for the space-named skill" \
    'cp -r "$CCS"/my skill ~/.claude/skills/my skill' "$SPACE_README"
assert_line_absent "…and not the broken first-word-only fragment" \
    'cp -r "$CCS"/my ~/.claude/skills/my' "$SPACE_README"
assert_line_absent "…nor the broken second-word-only fragment" \
    'cp -r "$CCS"/skill ~/.claude/skills/skill' "$SPACE_README"

# --- Assertion (#376): the printed install snippets use a fresh private dir. The
# generator strings escape `$`, so the literal CCS="$(mktemp -d)" line must reach the
# README unexpanded (an unescaped $(mktemp -d) would bake a real temp path in), and no
# fixed /tmp path may remain. ---
assert_line_present "the root README carries the literal CCS=\"\$(mktemp -d)\" line, not an expanded path (#376)" \
    'CCS="$(mktemp -d)"' "$SPACE_README"
assert_ccs_per_clone "…and every git clone block in the root README has its own CCS assignment (#376)" "$SPACE_README"
assert_not_contains "…and the root README names no fixed /tmp/ccs" "/tmp/ccs" "$SPACE_README"
assert_not_contains "…nor a fixed /tmp/claude-code-skills" "/tmp/claude-code-skills" "$SPACE_README"
SPACE_SKILL_README="$(cat "$MONOREPO_SPACE_FIXTURE/my skill/README.md" 2>/dev/null || true)"
assert_line_present "the generated per-skill README carries the literal CCS=\"\$(mktemp -d)\" line (#376)" \
    'CCS="$(mktemp -d)"' "$SPACE_SKILL_README"
assert_ccs_per_clone "…and every git clone block in the per-skill README has its own CCS assignment (#376)" "$SPACE_SKILL_README"
assert_not_contains "…and names no fixed /tmp path" "/tmp/" "$SPACE_SKILL_README"

# --- Assertion: CHANGELOG skill inventory (site 5/5). Also independent of
# site 1. Verified by hand against a scratch revert of this loop alone: both
# "my" and "skill" fail skill_source_dir() individually, so the space-named
# skill's inventory line is silently omitted (space-plain-skill's still
# appears — its own name is a single token either way). ---
SPACE_CHANGELOG="$(cat "$MONOREPO_SPACE_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"
assert_contains "the CHANGELOG skill inventory carries the space-named skill's own entry" \
    "- \`my skill\` v1.0.0" "$SPACE_CHANGELOG"

# --- Assertion: published-plugin catalogue (site 3/5). Before #190 this
# asserted the space-named plugin kept its row. catalogue.py now refuses such
# a name, so the sync must stop before its first write and say why. ---
SPACE_PLUGIN_NAME_ALL="$(tree_digest "$SPACE_PLUGIN_NAME_MONO")"
SPACE_PLUGIN_NAME_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$SPACE_PLUGIN_NAME_MONO" "$SCRATCH_DIR/space-plugin-name.stdout" "$SCRATCH_DIR/space-plugin-name.stderr" || SPACE_PLUGIN_NAME_RC=$?
assert_eq "a space-named already-published plugin stops the sync (exit 1, #190)" "1" "$SPACE_PLUGIN_NAME_RC"
assert_contains "…and says why" "name 'my plugin' is not lower-case letters, digits and hyphens" "$(cat "$SCRATCH_DIR/space-plugin-name.stderr")"
assert_eq "…and writes nothing" "$SPACE_PLUGIN_NAME_ALL" "$(tree_digest "$SPACE_PLUGIN_NAME_MONO")"

# --- Assertion: manifest-skill-names loop inside the reversion guard (site
# 2/5). Verified by hand against a scratch revert of this loop alone:
# skill_refused("my") and skill_refused("skill") are each checked instead of
# skill_refused("my skill"), neither matches, the auto-build stage's own SKIP
# line never prints, and the plugin is auto-built from the stale local source
# the reversion guard exists to protect against — "AUTO-SYNCED
# plugins/space-plugin/" appears instead.
#
# assert_line_present with the FULL exact line, not assert_contains on a
# prefix: the (already-safe, glob-based) plugin RESYNC stage further down
# prints its own, differently-worded "SKIP (reversion guard)
# plugins/space-plugin resync — …" line whenever plugins/space-plugin/
# already exists on disk — which, under a reverted site 2, it now wrongly
# does, because the auto-build stage just created it. A substring match on
# "SKIP (reversion guard)  plugins/space-plugin" is a prefix of BOTH lines and
# is satisfied by the resync stage's unrelated, correct detection even while
# the auto-build stage's own check (the thing actually under test) stayed
# broken — caught by hand: the bare assert_contains form passed against the
# site-2-reverted variant for exactly this reason before being tightened here. ---
assert_eq "space-plugin reversion-guard run exits 3 (a skill was refused)" \
    "3" "$SPACE_PLUGIN_RC"
assert_line_present "…the refused skill is named correctly, whole, on the top-level REFUSED trailer" \
    "  - my skill" "$SPACE_PLUGIN_STDOUT"
assert_line_present "the plugin auto-build stage's OWN reversion-guard check skips the refused space-named skill's plugin" \
    "  SKIP (reversion guard)  plugins/space-plugin  —  stale local source for: my skill" "$SPACE_PLUGIN_STDOUT"
assert_not_contains "the refused plugin is not built anyway" \
    "AUTO-SYNCED  plugins/space-plugin/" "$SPACE_PLUGIN_STDOUT"

# --- Assertion: review round 3's CRITICAL finding, on the same refusal
# fixture. A refused skill still keeps its catalogue row — CATALOG_ROWS is
# built from the in-repo metadata BEFORE the reversion guard's `continue`,
# deliberately, so the root README stays populated for a skill that just
# wasn't recopied this run. Round 2 wrongly pointed the README's
# {{SKILL_COUNT}} figure at SKILLS_SYNCED_COUNT (resolved minus refused),
# which undercounts the catalogue by exactly REFUSED_COUNT whenever anything
# is refused — this fixture has REFUSED_COUNT=1, SKILLS_RESOLVED_COUNT=1, so
# the wrong figure reads 0 while the catalogue still has 1 row. Verified by
# hand against the round-2 code: README said "0 reusable" above a 1-row
# table, and the CHANGELOG said "Synced 0 skills" above a bullet for `my
# skill` with no indication that entry wasn't part of the 0. Both fixed:
# README/fallback now use CATALOG_COUNT, the catalogue's own row count (it was
# SKILLS_RESOLVED_COUNT until #93), and the CHANGELOG inventory annotates refused entries so
# "Synced 0" no longer reads as contradicted by a populated list. ---
SPACE_PLUGIN_README="$(cat "$MONOREPO_SPACE_PLUGIN_FIXTURE/README.md" 2>/dev/null || true)"
SPACE_PLUGIN_CHANGELOG="$(cat "$MONOREPO_SPACE_PLUGIN_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"
SPACE_PLUGIN_ROW_COUNT="$(skill_catalog_row_count "$MONOREPO_SPACE_PLUGIN_FIXTURE/README.md")"
assert_eq "the README's {{SKILL_COUNT}} figure equals the catalogue row count even when a skill was refused" \
    "$SPACE_PLUGIN_ROW_COUNT" "$(sed -n 's/^A curated collection of \([0-9]*\) reusable.*/\1/p' <<< "$SPACE_PLUGIN_README")"
assert_contains "…concretely: the README says 1 (the refused skill's row is kept), not the synced-only 0" \
    "A curated collection of 1 reusable" "$SPACE_PLUGIN_README"
assert_contains "…while the CHANGELOG's \"Synced N skills\" correctly reports 0 (nothing was actually copied)" \
    "Synced 0 skills from local source." "$SPACE_PLUGIN_CHANGELOG"
assert_line_present "…and the refused skill's own inventory entry is annotated, not left silently contradicting \"Synced 0\"" \
    "- \`my skill\` v2.0.0 (REFUSED — stale local source, not synced this run) — Throwaway fixture skill — the in-repo copy, newer than the local source, so the reversion guard must refuse to overwrite it." \
    "$SPACE_PLUGIN_CHANGELOG"

# --- Assertion: the arithmetic fix in isolation, no spaces involved. Verified
# by hand against a scratch revert of the summary line alone (SKILL_COUNT -
# REFUSED_COUNT instead of SKILLS_RESOLVED_COUNT - REFUSED_COUNT): this run
# reports "2 skills synced" — the number of names *requested* — even though
# only demo-skill actually resolved and was copied. ---
assert_eq "mixed --skills run (one resolves, one does not) exits 0 — a partial resolution is not the #80 all-fail case" \
    "0" "$MIXEDSKILLS_RC"
assert_contains "…the unresolved name still gets its own ERROR" \
    "ERROR: no SKILL.md" "$MIXEDSKILLS_STDOUT"
assert_eq "…and the summary reports exactly the one skill that actually resolved and synced, not the two names requested" \
    "1" "$(sync_complete_count "$MIXEDSKILLS_STDOUT")"
assert_eq "…matching its single catalogue row" \
    "1" "$(skill_catalog_row_count "$MONOREPO_MIXEDSKILLS_FIXTURE/README.md")"

# --- Assertion: the fix must reach every PERSISTED past-tense count, not only
# stdout (review round 2's finding: five result-sites total — the stdout
# summary line fixed in round 1 is only one of them). Checked against this
# same mixed-skills fixture, whose catalogue row count (1) and requested name
# count (2) diverge, which is exactly what makes this a real discriminator
# rather than the coincidental-agreement trap the round-1 report already
# flagged for the space fixture. Each assertion below fails against the
# round-1 code (which still wrote SKILL_COUNT — 2 — into these two artifacts)
# and passes only once the writer uses SKILLS_SYNCED_COUNT. The README's
# {{SKILL_COUNT}}-templated line and the CHANGELOG's "Synced N skills" entry
# are both PAST-TENSE claims about what the run actually did, unlike the
# "Skills to sync (N):" line printed before the loop runs (deliberately left
# on the discovered/requested count — see the comment at its definition
# site). ---
MIXEDSKILLS_README="$(cat "$MONOREPO_MIXEDSKILLS_FIXTURE/README.md" 2>/dev/null || true)"
MIXEDSKILLS_CHANGELOG="$(cat "$MONOREPO_MIXEDSKILLS_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"
assert_contains "…the persisted README count also agrees with the catalogue, not the two names requested" \
    "A curated collection of 1 reusable" "$MIXEDSKILLS_README"
assert_contains "…and the persisted CHANGELOG \"Synced N skills\" entry agrees too" \
    "Synced 1 skills from local source." "$MIXEDSKILLS_CHANGELOG"

# --- Positive control: the ordinary (no-space, no partial-failure) fixture's
# summary line is correct and self-consistent. Without this, a rework that
# broke the arithmetic for every run (not just the space/mixed cases above)
# would still pass every #81 assertion so far. ---
SYNC_ROW_COUNT="$(skill_catalog_row_count "$MONOREPO_FIXTURE/README.md")"
assert_eq "positive control: the ordinary (no-space) fixture's summary count is correct" \
    "2" "$(sync_complete_count "$SYNC_STDOUT")"
assert_eq "…and matches its catalogue row count" \
    "$SYNC_ROW_COUNT" "$(sync_complete_count "$SYNC_STDOUT")"

# ============================================================
# Deep-review fix round (PR #91): defects introduced or left open by the
# #73/#77-#81 batch above
# ============================================================
#
#  11. THE INSTRUMENT GAP. #81 converted five `for X in $LIST` loops in
#      sync-monorepo.sh (and one in validate-pre-sync.sh) to
#      `while IFS= read -r X; do … done <<< "$LIST"`. That fixed the
#      word-splitting, and introduced a new failure mode the old `for` never
#      had: `done <<< "$LIST"` binds the list to the loop BODY's stdin, and
#      those bodies shell out to gh, rsync, cp, diff, find, jq, sed and grep.
#      Any child that reads stdin consumes the rest of the skill list, the loop
#      exits early, and the run reports success. Worse, #81's own count fix
#      makes the truncation self-consistent — {{SKILL_COUNT}} is
#      SKILLS_RESOLVED_COUNT, which counts the loop's own iterations, so the
#      catalogue, the count and the CHANGELOG inventory all agree with each
#      other while two thirds of the catalogue silently vanishes.
#
#      This harness could not see it, and that is the point of the fixture
#      below. Every existing run uses a `gh` shim that never touches stdin, so
#      the whole suite is structurally blind to the defect: the shim is the
#      instrument, and the instrument had no probe for this. DRAIN_FIXTURE
#      supplies a `gh` shim that drains stdin (`cat`) exactly as any ordinary
#      filter would, and asserts all three skills still sync. All six loops are
#      now bound to fd 3 (`read … <&3` / `done 3<<< "$LIST"`), which leaves the
#      body's stdin inherited from the caller so no child can reach the list.
#
#  12. `_MANIFEST_SKILL_NAMES=$(manifest_skill_names … 2>/dev/null || true)`
#      claimed to preserve "the pre-existing tolerance of an unreadable
#      manifest". Only half true: the base commit had TWO reads, and only one
#      was tolerant. The reversion guard's was a command substitution in a `for`
#      word-list (does not trip `set -e`); the drift check's was an ASSIGNMENT,
#      which under `set -e` aborted the run. Consolidating both onto one
#      tolerant read silently downgraded the second, on the destructive path.
#      Now recorded as a build failure and collected into _FAILED_BUILDS.
#
#  13. The collected-failure record was written AFTER a command that can abort.
#      `_BUILD_LOG` is named from the manifest's `.name`, which is free text; a
#      `/` in it makes the log redirect fail, so `sed` on the missing log fails,
#      so `set -e` kills the run before `_FAILED_BUILDS=` is ever assigned — and
#      the whole point of collecting failures (naming every broken manifest in
#      one pass) is lost, because the closing summary never prints. The
#      assignment now precedes the `sed`, and the `sed` carries `|| true`.
#
#  14. #73's bare-entry rejection landed in prepare-plugin.sh only, and the main
#      sync loop runs FIRST — so `"agents": ["x"]` killed the sync at
#      `jq -r ".agents[0].name"` with a raw `Cannot index string with "name"`
#      and rc=5, and the friendly message never printed. Now checked at both.
#
#  15. `--add <unresolvable>` against a POPULATED monorepo printed one inline
#      ERROR and exited 0 having regenerated the catalogue. #80's guard cannot
#      catch it (it fires only when *zero* names resolve, and $existing always
#      contributes resolvable ones). discover_skills() now rejects any
#      --add-contributed name with no SKILL.md, before anything is written.
#      This also closes #85, which tracked the narrower empty-monorepo case.
#
#  16. The --skills branch used `sort` where --add used `sort -u`, under a
#      comment saying it mirrored --add. `--skills alpha,alpha` synced one skill
#      twice: two stanzas, two identical catalogue rows, two identical `cp -r`
#      install lines published as instructions, and a doubled count in three
#      places, all agreeing with each other. Now `sort -u`.
#
#  17. #81 had SIX conversion sites, not five: validate-pre-sync.sh's own skill
#      loop is the sixth, and it had no coverage at all — reverting it alone to
#      `for SKILL_NAME in $SKILLS` left this harness at 248 PASS / 0 FAIL. The
#      space-name fixtures were all built sync-side. Fixed with a third presync
#      monorepo carrying space-named skills on both sides of the report; see the
#      section following the #78 assertions for why the coverage was missed and
#      why it needed its own fixture rather than growing an existing one.
#
#  18. Defect 14's guard was NON-FATAL, and its own comment's safety net did not
#      hold. It set AGENT_COUNT=0 and left the run to the auto-build stage,
#      which only invokes prepare-plugin.sh when _NEEDS_BUILD is true. An
#      already-published plugin whose manifest gains `"agents": ["x"]` without
#      its SKILL.md changing therefore printed one ERROR and exited 0 with the
#      catalogue regenerated and the declared agents silently not copied — a
#      loudness regression, since before the guard the same manifest died at jq
#      with rc=5 and wrote nothing. Now collected into _BARE_ENTRY_MANIFESTS,
#      declared before the main sync loop, and exited on through the shared
#      collected-failure gate — which also moved OUT of the
#      `[[ -x "$PREPARE_SCRIPT" ]]` block, since two of its three lists are
#      filled inside it but the third is not.
#
#  19. The collected-failure summary claimed more than happened on two of the
#      three paths it now serves: it said "plugin build failed" for a manifest
#      whose skills[] merely could not be READ (no build attempted), and
#      "Skills synced before this point are already written" under --dry-run,
#      which writes nothing. Each reason now gets its own labelled row, and the
#      --dry-run path says so explicitly.
#
# NOT covered by any assertion, and deliberately so — both are latent by
# construction, with no reachable input that triggers them today:
#   * capturing manifest_skill_names' stderr separately instead of `2>&1`, so a
#     jq diagnostic accompanying a ZERO exit cannot become a phantom skill name.
#     No such warning exists for this filter; merging a diagnostic stream into
#     data that is then read as data is unsafe by construction regardless.
#   * putting the marketplace.json loop on fd 3 like every other list-driven
#     loop. Its children (dirname, jq) do not read stdin today.
# Writing an assertion for either would mean asserting a condition the code
# cannot currently reach, which passes vacuously and reads as coverage.

SKILLS_HOME_FIXROUND_FIXTURE="$SCRATCH_DIR/skills-home-fixround"
MONOREPO_DRAIN_FIXTURE="$SCRATCH_DIR/monorepo-drain"
MONOREPO_ADDBAD_FIXTURE="$SCRATCH_DIR/monorepo-addbad"
MONOREPO_DUPSKILLS_FIXTURE="$SCRATCH_DIR/monorepo-dupskills"
SKILLS_HOME_BADMANIFEST_FIXTURE="$SCRATCH_DIR/skills-home-badmanifest"
MONOREPO_BADMANIFEST_FIXTURE="$SCRATCH_DIR/monorepo-badmanifest"
SKILLS_HOME_GOODMANIFEST_FIXTURE="$SCRATCH_DIR/skills-home-goodmanifest"
MONOREPO_GOODMANIFEST_FIXTURE="$SCRATCH_DIR/monorepo-goodmanifest"
SKILLS_HOME_BAREAGENT_FIXTURE="$SCRATCH_DIR/skills-home-bareagent"
MONOREPO_BAREAGENT_FIXTURE="$SCRATCH_DIR/monorepo-bareagent"
SKILLS_HOME_SLASHLOG_FIXTURE="$SCRATCH_DIR/skills-home-slashlog"
MONOREPO_SLASHLOG_FIXTURE="$SCRATCH_DIR/monorepo-slashlog"

# One shared SKILLS_HOME for the three manifest-free fixtures (drain, addbad,
# dupskills): with no plugin-manifest.json anywhere under it, the auto-build
# stage finds nothing in any of those runs, so they cannot print into each
# other the way a broken manifest would. The four manifest-carrying fixtures
# below each get a home of their own for exactly that reason.
mkdir -p "$SKILLS_HOME_FIXROUND_FIXTURE" \
         "$MONOREPO_DRAIN_FIXTURE" \
         "$MONOREPO_ADDBAD_FIXTURE" \
         "$MONOREPO_DUPSKILLS_FIXTURE" \
         "$SKILLS_HOME_BADMANIFEST_FIXTURE/badmanifest-skill" \
         "$MONOREPO_BADMANIFEST_FIXTURE/badmanifest-skill" \
         "$MONOREPO_BADMANIFEST_FIXTURE/plugins/badmanifest-plugin/.claude-plugin" \
         "$MONOREPO_BADMANIFEST_FIXTURE/plugins/badmanifest-plugin/skills/badmanifest-skill" \
         "$SKILLS_HOME_GOODMANIFEST_FIXTURE/goodmanifest-skill" \
         "$MONOREPO_GOODMANIFEST_FIXTURE/goodmanifest-skill" \
         "$MONOREPO_GOODMANIFEST_FIXTURE/plugins/goodmanifest-plugin/.claude-plugin" \
         "$MONOREPO_GOODMANIFEST_FIXTURE/plugins/goodmanifest-plugin/skills/goodmanifest-skill" \
         "$SKILLS_HOME_BAREAGENT_FIXTURE/bareagent-skill" \
         "$MONOREPO_BAREAGENT_FIXTURE/bareagent-skill" \
         "$SKILLS_HOME_SLASHLOG_FIXTURE/slashlog-skill" \
         "$MONOREPO_SLASHLOG_FIXTURE/slashlog-skill"

# Writes a minimal fixture SKILL.md into <dir>/<name>/, at <version>.
write_fixround_skill() {
    local dir="$1" name="$2" version="${3:-1.0.0}"
    mkdir -p "$dir/$name"
    cat > "$dir/$name/SKILL.md" <<EOF
---
name: $name
description: Throwaway fixture skill for the PR #91 deep-review fix round. Use when: testing.
metadata:
  version: $version
---

# $name

Fixture content.
EOF
}

for _fr_skill in drain-alpha drain-beta drain-gamma; do
    write_fixround_skill "$SKILLS_HOME_FIXROUND_FIXTURE" "$_fr_skill"
    write_fixround_skill "$MONOREPO_DRAIN_FIXTURE" "$_fr_skill"
done
write_fixround_skill "$SKILLS_HOME_FIXROUND_FIXTURE" addbad-skill
write_fixround_skill "$MONOREPO_ADDBAD_FIXTURE" addbad-skill
# Named by --add in the positive control below; deliberately has no directory in
# MONOREPO_ADDBAD_FIXTURE beforehand, so --add has to bring it in.
write_fixround_skill "$SKILLS_HOME_FIXROUND_FIXTURE" addbad-newcomer
write_fixround_skill "$SKILLS_HOME_FIXROUND_FIXTURE" dup-skill
write_fixround_skill "$MONOREPO_DUPSKILLS_FIXTURE" dup-skill

# ------------------------------------------------------------------
# Defect 11 — a `gh` shim that drains stdin
# ------------------------------------------------------------------
#
# The whole suite's existing shim exits without reading stdin, which is why it
# never caught this. `cat >/dev/null` is not a contrived hostile stub: it is
# what any program that treats stdin as input does, and `gh` itself reads stdin
# on several subcommands. The real `gh repo view --json url` happens not to,
# which is the only reason the shipped defect is latent rather than live.
#
# The byte counter is the instrument's own control. Post-fix the loop body's
# stdin is inherited from the caller (/dev/null on the run below), so every
# invocation must read 0 bytes; pre-fix it is the here-string carrying the
# remaining skill list, so the first invocation reads the rest of it. Asserting
# the counter — not just the skill count — is what proves the probe is wired to
# the thing under test rather than passing for an unrelated reason.
GH_DRAIN_SHIM_DIR="$SCRATCH_DIR/shim-bin-drain"
GH_DRAIN_BYTES_LOG="$SCRATCH_DIR/gh-drain-bytes.log"
mkdir -p "$GH_DRAIN_SHIM_DIR"
: > "$GH_DRAIN_BYTES_LOG"

cat > "$GH_DRAIN_SHIM_DIR/gh" <<EOF
#!/usr/bin/env bash
# wc -c on the drained stream, not a bare cat: the assertion needs to know
# HOW MUCH was consumed, and "0" is the post-fix expectation.
_drained=\$(cat | wc -c | tr -d ' ')
printf '%s\n' "\$_drained" >> "$GH_DRAIN_BYTES_LOG"
exit 1
EOF
chmod +x "$GH_DRAIN_SHIM_DIR/gh"

# Control on the shim itself: fed 4 bytes it must report 4. Without this, a shim
# broken so that it always reports 0 would make the "0 bytes drained" assertion
# below pass vacuously — the guard-stuck-ON case for the instrument.
GH_DRAIN_SELFTEST="$(printf 'abcd' | "$GH_DRAIN_SHIM_DIR/gh" x y || true; tail -1 "$GH_DRAIN_BYTES_LOG")"
assert_eq "control: the draining gh shim genuinely consumes stdin (4 bytes in, 4 reported)" \
    "4" "$GH_DRAIN_SELFTEST"
: > "$GH_DRAIN_BYTES_LOG"

# stdin from /dev/null explicitly. Two reasons: the shim would otherwise block
# on an interactive terminal, and the post-fix expectation ("every gh invocation
# reads 0 bytes") has to be pinned to a known-empty stdin rather than to
# whatever the harness inherited.
DRAIN_STDOUT_LOG="$SCRATCH_DIR/drain-stdout.log"
DRAIN_STDERR_LOG="$SCRATCH_DIR/drain-stderr.log"
DRAIN_RC=0
(
    cd "$RUN_CWD"
    PATH="$GH_DRAIN_SHIM_DIR:$PATH" \
    SKILLS_HOME="$SKILLS_HOME_FIXROUND_FIXTURE" \
        "$SYNC_SCRIPT" --github-user harness-fixture-user "$MONOREPO_DRAIN_FIXTURE"
) >"$DRAIN_STDOUT_LOG" 2>"$DRAIN_STDERR_LOG" </dev/null || DRAIN_RC=$?
DRAIN_STDOUT="$(cat "$DRAIN_STDOUT_LOG")"

# --- Assertions: defect 11. Verified red against the pre-fix build (the six
# loops on plain stdin): this run synced ONE skill, printed "Sync complete. 1
# skills synced", wrote a one-row catalogue and "A curated collection of 1
# reusable Agent Skills", and exited 0 — every figure agreeing with every other
# while two of the three skills silently vanished from the published
# catalogue. ---
assert_eq "stdin-draining gh: the sync still exits 0" "0" "$DRAIN_RC"
DRAIN_NAMES="$(synced_names "$DRAIN_STDOUT")"
assert_eq "…discovery still finds all three (the truncation is in consumption, not discovery)" \
    "3" "$(listed_skill_count "$DRAIN_NAMES")"
assert_eq "…and all three are actually synced, not just the first before gh ate the rest" \
    "3" "$(sync_complete_count "$DRAIN_STDOUT")"
for _fr_skill in drain-alpha drain-beta drain-gamma; do
    assert_contains "…the main sync loop reached $_fr_skill" \
        "--- $_fr_skill ---" "$DRAIN_STDOUT"
done
DRAIN_README="$(cat "$MONOREPO_DRAIN_FIXTURE/README.md" 2>/dev/null || true)"
assert_eq "…the published catalogue has all three rows (site 1/5: the main loop)" \
    "3" "$(skill_catalog_row_count "$MONOREPO_DRAIN_FIXTURE/README.md")"
assert_contains "…and the README count agrees with it rather than with a truncated loop" \
    "A curated collection of 3 reusable" "$DRAIN_README"
DRAIN_CHANGELOG="$(cat "$MONOREPO_DRAIN_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"
assert_contains "…and its \"Synced N skills\" figure is the full three" \
    "Synced 3 skills from local source." "$DRAIN_CHANGELOG"

# --- Positive controls on the fd-3 conversion itself, NOT fail-first probes for
# defect 11. Measured, not assumed: both of these PASS against the
# loops-on-stdin mutant, because the install-all builder (site 4/5) and the
# CHANGELOG inventory builder (site 5/5) re-read $SKILLS_TO_SYNC from scratch
# and their bodies spawn nothing that reads stdin, so a truncated main loop
# does not truncate them. What they do catch is a botched conversion of these
# two loops — `done 3<<<` without the matching `read … <&3` reads nothing at
# all and both artifacts come out empty — which is the failure mode this fix
# round could plausibly introduce at these sites. Labelled honestly rather than
# left implying a fail-first they do not have. ---
assert_line_present "control: install-all still emits the last skill's cp line after the fd-3 conversion (site 4/5)" \
    'cp -r "$CCS"/drain-gamma ~/.claude/skills/drain-gamma' "$DRAIN_README"
assert_contains "control: the CHANGELOG inventory still carries the last skill's entry (site 5/5)" \
    "- \`drain-gamma\` v1.0.0" "$DRAIN_CHANGELOG"

# The instrument assertion. Every recorded invocation must be 0 — the loop's
# list is on fd 3, so a child on stdin has nothing to reach. `sort -u` over the
# whole log rather than a tail: one non-zero invocation anywhere is a leak, and
# checking only the last would miss it.
assert_eq "…and no gh invocation could read a single byte of the skill list (all on fd 3)" \
    "0" "$(sort -u "$GH_DRAIN_BYTES_LOG" | tr '\n' ' ' | sed 's/ *$//')"
assert_eq "…with the probe actually having run (gh was invoked once per synced skill)" \
    "3" "$(wc -l < "$GH_DRAIN_BYTES_LOG" | tr -d ' ')"

# --- The loop-level `</dev/null`, isolated from the run-level one. ---
#
# The run above supplies </dev/null itself, so its zero-bytes result would hold
# even with the loop's own redirect removed — it proves the list is off stdin,
# not that the body's stdin is neutralised. This run feeds the sync a KNOWN
# NON-EMPTY stdin instead. With `done … </dev/null` on the loop the shim still
# reads 0; without it the shim reaches the caller's stdin and reads those bytes.
#
# That distinction is the point. fd 3 alone is a convention, not a barrier: it
# is inherited across exec, and a child running `<&3` consumes the list exactly
# as a stdin-reading child did — measured directly, a 4-line list driving 2
# iterations when the body read one line from fd 3. So the guarantee has two
# halves, and this asserts the half that is actually unconditional. The other
# half is not asserted: a child would have to name fd 3 deliberately, and an
# assertion for it would be testing bash's fd inheritance rather than this
# script.
: > "$GH_DRAIN_BYTES_LOG"
DRAIN_FED_RC=0
(
    cd "$RUN_CWD"
    PATH="$GH_DRAIN_SHIM_DIR:$PATH" \
    SKILLS_HOME="$SKILLS_HOME_FIXROUND_FIXTURE" \
        "$SYNC_SCRIPT" --github-user harness-fixture-user "$MONOREPO_DRAIN_FIXTURE"
) >"$SCRATCH_DIR/drain-fed-stdout.log" 2>"$SCRATCH_DIR/drain-fed-stderr.log" \
    <<< "STDIN-THE-LOOP-MUST-NOT-EXPOSE" || DRAIN_FED_RC=$?
DRAIN_FED_STDOUT="$(cat "$SCRATCH_DIR/drain-fed-stdout.log")"

assert_eq "a run given non-empty stdin still syncs every skill" \
    "0" "$DRAIN_FED_RC"
assert_eq "…all three, not a prefix" "3" "$(sync_complete_count "$DRAIN_FED_STDOUT")"
assert_eq "…and every gh invocation still read 0 bytes, so the loop's own </dev/null holds" \
    "0" "$(sort -u "$GH_DRAIN_BYTES_LOG" | tr '\n' ' ' | sed 's/ *$//')"
assert_eq "…with the probe having actually run against the fed stdin" \
    "3" "$(wc -l < "$GH_DRAIN_BYTES_LOG" | tr -d ' ')"

# ------------------------------------------------------------------
# Defects 15 + 16 — --add resolvability, --skills de-duplication
# ------------------------------------------------------------------

# Seed run: an ordinary sync, so the fixture has a real published catalogue for
# the refused --add below to be shown NOT to have disturbed. Without the seed
# there is no README, and "the catalogue is untouched" would hold vacuously.
ADDBAD_SEED_RC=0
run_sync "$SKILLS_HOME_FIXROUND_FIXTURE" "$MONOREPO_ADDBAD_FIXTURE" \
    "$SCRATCH_DIR/addbad-seed-stdout.log" "$SCRATCH_DIR/addbad-seed-stderr.log" || ADDBAD_SEED_RC=$?
assert_eq "control: the addbad fixture's seed sync succeeds and publishes a catalogue" \
    "0" "$ADDBAD_SEED_RC"
ADDBAD_README_BEFORE="$(cat "$MONOREPO_ADDBAD_FIXTURE/README.md" 2>/dev/null || true)"
ADDBAD_CHANGELOG_BEFORE="$(cat "$MONOREPO_ADDBAD_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"
assert_eq "…with exactly one skill row to protect" \
    "1" "$(skill_catalog_row_count "$MONOREPO_ADDBAD_FIXTURE/README.md")"

ADDBAD_RC=0
run_sync "$SKILLS_HOME_FIXROUND_FIXTURE" "$MONOREPO_ADDBAD_FIXTURE" \
    "$SCRATCH_DIR/addbad-stdout.log" "$SCRATCH_DIR/addbad-stderr.log" \
    --add nosuchskill || ADDBAD_RC=$?
ADDBAD_STDERR="$(cat "$SCRATCH_DIR/addbad-stderr.log")"

# --- Assertions: defect 15. Verified red against the pre-fix build: rc=0, the
# only complaint a single inline "  ERROR: no SKILL.md in …" from the sync loop,
# and the README/CHANGELOG/marketplace all regenerated regardless. ---
assert_eq "--add with an unresolvable name against a POPULATED monorepo now fails" \
    "1" "$ADDBAD_RC"
assert_contains "…naming the offending argument, not just reporting a count" \
    "--add named skills with no SKILL.md: nosuchskill" "$ADDBAD_STDERR"
assert_contains "…and saying where it looked" \
    "Looked under $SKILLS_HOME_FIXROUND_FIXTURE/<name>/" "$ADDBAD_STDERR"
assert_eq "…with the published catalogue left byte-identical, not republished" \
    "$ADDBAD_README_BEFORE" "$(cat "$MONOREPO_ADDBAD_FIXTURE/README.md" 2>/dev/null || true)"
assert_eq "…and the CHANGELOG likewise untouched" \
    "$ADDBAD_CHANGELOG_BEFORE" "$(cat "$MONOREPO_ADDBAD_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"

# --- Positive control: a guard that refused EVERY --add would satisfy every
# assertion above. A real skill must still come in, and the catalogue must grow
# to two rows. This also covers the comma-split path — a one-line
# skill_source_dir "$ADD_SKILL" test would look for a skill literally named
# "addbad-newcomer,addbad-skill" and refuse this legitimate call. ---
ADDGOOD_RC=0
run_sync "$SKILLS_HOME_FIXROUND_FIXTURE" "$MONOREPO_ADDBAD_FIXTURE" \
    "$SCRATCH_DIR/addgood-stdout.log" "$SCRATCH_DIR/addgood-stderr.log" \
    --add addbad-newcomer,addbad-skill || ADDGOOD_RC=$?
assert_eq "positive control: --add with resolvable comma-separated names still succeeds" \
    "0" "$ADDGOOD_RC"
assert_eq "…and the catalogue grew to two rows" \
    "2" "$(skill_catalog_row_count "$MONOREPO_ADDBAD_FIXTURE/README.md")"
assert_file_exists "…with the newcomer actually copied in" \
    "$MONOREPO_ADDBAD_FIXTURE/addbad-newcomer/SKILL.md"

DUPSKILLS_RC=0
run_sync "$SKILLS_HOME_FIXROUND_FIXTURE" "$MONOREPO_DUPSKILLS_FIXTURE" \
    "$SCRATCH_DIR/dupskills-stdout.log" "$SCRATCH_DIR/dupskills-stderr.log" \
    --skills dup-skill,dup-skill || DUPSKILLS_RC=$?
DUPSKILLS_STDOUT="$(cat "$SCRATCH_DIR/dupskills-stdout.log")"
DUPSKILLS_README="$(cat "$MONOREPO_DUPSKILLS_FIXTURE/README.md" 2>/dev/null || true)"
DUPSKILLS_CHANGELOG="$(cat "$MONOREPO_DUPSKILLS_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"

# --- Assertions: defect 16. Verified red against the pre-fix build (`sort`
# without -u): "Skills to sync (2):", two "--- dup-skill ---" stanzas, "Sync
# complete. 2 skills synced", two identical catalogue rows, "A curated
# collection of 2 reusable", "Synced 2 skills" and two identical `cp -r` lines
# — one skill counted twice everywhere, consistently. ---
assert_eq "--skills with a repeated name still exits 0" "0" "$DUPSKILLS_RC"
assert_eq "…de-duplicated to one name in the plan line, matching the --add branch" \
    "1" "$(printed_skill_count "$DUPSKILLS_STDOUT")"
assert_eq "…one name in the plan list" \
    "1" "$(listed_skill_count "$(synced_names "$DUPSKILLS_STDOUT")")"
assert_eq "…synced once, not twice" "1" "$(sync_complete_count "$DUPSKILLS_STDOUT")"
assert_eq "…with a single catalogue row rather than a duplicated one" \
    "1" "$(skill_catalog_row_count "$MONOREPO_DUPSKILLS_FIXTURE/README.md")"
assert_contains "…and the README count is 1" \
    "A curated collection of 1 reusable" "$DUPSKILLS_README"
assert_contains "…and the CHANGELOG count is 1" \
    "Synced 1 skills from local source." "$DUPSKILLS_CHANGELOG"
assert_eq "…and exactly one install-all cp line is published as an instruction" \
    "1" "$(grep -cxF 'cp -r "$CCS"/dup-skill ~/.claude/skills/dup-skill' <<< "$DUPSKILLS_README" || true)"

# ------------------------------------------------------------------
# Defect 12 — an unreadable skills[] must not be swallowed
# ------------------------------------------------------------------
#
# The plugin is ALREADY PUBLISHED under plugins/, which is what makes this
# fixture discriminate. With the plugin absent, `[[ ! -d "$_PLUGIN_DST/
# .claude-plugin" ]]` sets _NEEDS_BUILD=true regardless of the failed read,
# prepare-plugin.sh runs, fails on the same manifest and is collected — so the
# pre-fix run exits 1 too and the fixture proves nothing. Published, the drift
# check is the ONLY thing that can set _NEEDS_BUILD, its _FIRST_SKILL comes from
# the swallowed read, and the pre-fix run therefore never attempts a build at
# all: rc=0, not one ERROR line anywhere, catalogue regenerated.
cat > "$SKILLS_HOME_BADMANIFEST_FIXTURE/badmanifest-skill/SKILL.md" <<'EOF'
---
name: badmanifest-skill
description: Throwaway fixture skill whose manifest declares skills[] as a number (#73; harness defect 12). Use when: testing.
metadata:
  version: 2.0.0
---

# Bad Manifest Skill
EOF
cp "$SKILLS_HOME_BADMANIFEST_FIXTURE/badmanifest-skill/SKILL.md" \
   "$MONOREPO_BADMANIFEST_FIXTURE/badmanifest-skill/SKILL.md"

# `[123]`, not `["name"]`: a bare STRING is the legacy form #73 normalises and
# manifest_skill_names() handles it deliberately. A number has no normalisation,
# so `.name` on it is the type error that makes jq exit 5 — while the `.name`
# read further up the stage succeeds on the same file, so nothing earlier
# catches it.
cat > "$SKILLS_HOME_BADMANIFEST_FIXTURE/badmanifest-skill/plugin-manifest.json" <<'EOF'
{
  "name": "badmanifest-plugin",
  "version": "2.0.0",
  "description": "Throwaway fixture plugin whose skills[] holds a number (#73; harness defect 12).",
  "skills": [123],
  "commands": []
}
EOF

# The stale published copy the drift check would want to rebuild (v1.0.0 against
# the source's v2.0.0).
cat > "$MONOREPO_BADMANIFEST_FIXTURE/plugins/badmanifest-plugin/.claude-plugin/plugin.json" <<'EOF'
{
  "name": "badmanifest-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin, already published and stale."
}
EOF
cat > "$MONOREPO_BADMANIFEST_FIXTURE/plugins/badmanifest-plugin/skills/badmanifest-skill/SKILL.md" <<'EOF'
---
name: badmanifest-skill
description: STALE published copy — a correct drift check wants to rebuild this. Use when: testing.
metadata:
  version: 1.0.0
---

# Bad Manifest Skill (stale)
EOF

BADMANIFEST_RC=0
run_sync "$SKILLS_HOME_BADMANIFEST_FIXTURE" "$MONOREPO_BADMANIFEST_FIXTURE" \
    "$SCRATCH_DIR/badmanifest-stdout.log" "$SCRATCH_DIR/badmanifest-stderr.log" || BADMANIFEST_RC=$?
BADMANIFEST_STDERR="$(cat "$SCRATCH_DIR/badmanifest-stderr.log")"
BADMANIFEST_MANIFEST="$SKILLS_HOME_BADMANIFEST_FIXTURE/badmanifest-skill/plugin-manifest.json"

# --- Assertions: defect 12. Verified red against the pre-fix build: rc=0, the
# combined output contained no "ERROR" at all, and README.md was regenerated. ---
assert_eq "a manifest whose skills[] cannot be read fails the run instead of being skipped" \
    "1" "$BADMANIFEST_RC"
# Since the #195 review (C-001) the manifest pass that runs before the first
# write catches this shape, so the messages are that pass's, not the
# auto-build stage's "cannot read skills[]" (which stays as a backstop).
assert_contains "…naming the manifest" \
    "Error: $BADMANIFEST_MANIFEST: a skills[] entry is number, not a name or an object" "$BADMANIFEST_STDERR"
assert_contains "…and saying nothing was changed" \
    "Fix the manifest and re-run. Nothing was changed." "$BADMANIFEST_STDERR"
assert_not_contains "…and is NOT reported as a build failure, since no build was attempted" \
    "plugin build failed:" "$BADMANIFEST_STDERR"
assert_eq "…with the catalogue deliberately NOT regenerated on the way out" \
    "false" "$([[ -f "$MONOREPO_BADMANIFEST_FIXTURE/README.md" ]] && echo true || echo false)"

# --- Positive control: the identical fixture shape with a WELL-FORMED skills[].
# Without it, a change that failed every run carrying an already-published
# plugin would satisfy every assertion above. ---
cat > "$SKILLS_HOME_GOODMANIFEST_FIXTURE/goodmanifest-skill/SKILL.md" <<'EOF'
---
name: goodmanifest-skill
description: Throwaway fixture skill — positive control for #73, harness defect 12; well-formed manifest. Use when: testing.
metadata:
  version: 2.0.0
---

# Good Manifest Skill

The source directory also holds agents-src/control-agent.md; naming it here keeps
validate-skill.sh's reference check green.
EOF
cp "$SKILLS_HOME_GOODMANIFEST_FIXTURE/goodmanifest-skill/SKILL.md" \
   "$MONOREPO_GOODMANIFEST_FIXTURE/goodmanifest-skill/SKILL.md"
cat > "$SKILLS_HOME_GOODMANIFEST_FIXTURE/goodmanifest-skill/plugin-manifest.json" <<'EOF'
{
  "name": "goodmanifest-plugin",
  "version": "2.0.0",
  "description": "Throwaway fixture plugin, well-formed (#73, harness defect 12 positive control).",
  "skills": [
    {
      "name": "goodmanifest-skill",
      "source": "."
    }
  ],
  "agents": [
    {
      "name": "control-agent",
      "source": "./agents-src/control-agent.md"
    }
  ],
  "commands": []
}
EOF

# A WELL-FORMED agents[] entry, so defect 14's guard has something it must NOT
# reject. Without an agents[] here the guard could be stuck permanently ON and
# every assertion in this file would still pass — measured, not assumed: a
# mutant with `_BARE_AGENTS="always-on-control"` (fires on every manifest,
# suppressing all agent copying) produced 246 PASS / 0 FAIL before this fixture
# existed.
mkdir -p "$SKILLS_HOME_GOODMANIFEST_FIXTURE/goodmanifest-skill/agents-src"
cat > "$SKILLS_HOME_GOODMANIFEST_FIXTURE/goodmanifest-skill/agents-src/control-agent.md" <<'EOF'
---
name: control-agent
description: Throwaway fixture agent — proves a well-formed agents[] entry is still copied (#73, harness defect 14 positive control). Use when: testing.
tools: Read
---

GOODMANIFEST-AGENT-MARKER
EOF
cat > "$MONOREPO_GOODMANIFEST_FIXTURE/plugins/goodmanifest-plugin/.claude-plugin/plugin.json" <<'EOF'
{
  "name": "goodmanifest-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin, already published and stale."
}
EOF
cat > "$MONOREPO_GOODMANIFEST_FIXTURE/plugins/goodmanifest-plugin/skills/goodmanifest-skill/SKILL.md" <<'EOF'
---
name: goodmanifest-skill
description: STALE published copy — the drift check must rebuild this. Use when: testing.
metadata:
  version: 1.0.0
---

# Good Manifest Skill (stale)
EOF

GOODMANIFEST_RC=0
run_sync "$SKILLS_HOME_GOODMANIFEST_FIXTURE" "$MONOREPO_GOODMANIFEST_FIXTURE" \
    "$SCRATCH_DIR/goodmanifest-stdout.log" "$SCRATCH_DIR/goodmanifest-stderr.log" || GOODMANIFEST_RC=$?
GOODMANIFEST_STDOUT="$(cat "$SCRATCH_DIR/goodmanifest-stdout.log")"
# Both streams. The bare-agent ERROR goes to stderr, so a control that reads
# stdout alone passes no matter what the guard does — which is exactly what
# happened: the stdout-only form of the assertion below was green against the
# guard-stuck-ON mutant.
GOODMANIFEST_BOTH="$(cat "$SCRATCH_DIR/goodmanifest-stdout.log" "$SCRATCH_DIR/goodmanifest-stderr.log")"
assert_eq "positive control: the same shape with a well-formed skills[] still exits 0" \
    "0" "$GOODMANIFEST_RC"
assert_contains "…the drift check still fires and the stale published plugin is rebuilt" \
    "AUTO-SYNCED  plugins/goodmanifest-plugin/" "$GOODMANIFEST_STDOUT"
assert_contains "…the read that now reports failure still succeeds silently here" \
    "goodmanifest-skill" "$(cat "$MONOREPO_GOODMANIFEST_FIXTURE/plugins/goodmanifest-plugin/skills/goodmanifest-skill/SKILL.md" 2>/dev/null || true)"
assert_contains "…and the published copy is no longer the stale v1.0.0" \
    "version: 2.0.0" "$(cat "$MONOREPO_GOODMANIFEST_FIXTURE/plugins/goodmanifest-plugin/skills/goodmanifest-skill/SKILL.md" 2>/dev/null || true)"

# ------------------------------------------------------------------
# Defect 14 — bare agents[] entry must not kill the main sync loop
# ------------------------------------------------------------------
cat > "$SKILLS_HOME_BAREAGENT_FIXTURE/bareagent-skill/SKILL.md" <<'EOF'
---
name: bareagent-skill
description: Throwaway fixture skill whose manifest declares a bare-string agent (#73; harness defect 14). Use when: testing.
metadata:
  version: 1.0.0
---

# Bare Agent Skill
EOF
cp "$SKILLS_HOME_BAREAGENT_FIXTURE/bareagent-skill/SKILL.md" \
   "$MONOREPO_BAREAGENT_FIXTURE/bareagent-skill/SKILL.md"
cat > "$SKILLS_HOME_BAREAGENT_FIXTURE/bareagent-skill/plugin-manifest.json" <<'EOF'
{
  "name": "bareagent-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin with a bare-string agents[] entry (#73; harness defect 14).",
  "skills": [
    {
      "name": "bareagent-skill",
      "source": "."
    }
  ],
  "agents": ["not-an-object"],
  "commands": []
}
EOF

BAREAGENT_RC=0
run_sync "$SKILLS_HOME_BAREAGENT_FIXTURE" "$MONOREPO_BAREAGENT_FIXTURE" \
    "$SCRATCH_DIR/bareagent-stdout.log" "$SCRATCH_DIR/bareagent-stderr.log" || BAREAGENT_RC=$?
BAREAGENT_BOTH="$(cat "$SCRATCH_DIR/bareagent-stdout.log" "$SCRATCH_DIR/bareagent-stderr.log")"

# --- Assertions: defect 14. Verified red against the pre-fix build: the main
# sync loop died at `jq -r ".agents[0].name"` with rc=5 and a raw
# `jq: error (…): Cannot index string with "name"` as the only output, having
# never reached the auto-build stage where prepare-plugin.sh's friendly message
# lives. ---
assert_eq "a bare-string agents[] entry gives the documented exit-1 failure, not jq's rc=5" \
    "1" "$BAREAGENT_RC"
assert_contains "…with the same actionable message prepare-plugin.sh gives, from the loop that meets it first" \
    "ERROR: agent entry must be an object with 'name' and 'source', not a bare string: not-an-object" \
    "$BAREAGENT_BOTH"
assert_not_contains "…and no raw jq type error reaching the operator" \
    "Cannot index string with string \"name\"" "$BAREAGENT_BOTH"
assert_contains "…reported under its own reason, not as a build failure" \
    "bare-string agents[] entry: $SKILLS_HOME_BAREAGENT_FIXTURE/bareagent-skill/plugin-manifest.json" \
    "$BAREAGENT_BOTH"

# ------------------------------------------------------------------
# Defect 18 — the bare-agents guard must be fatal even when NO BUILD RUNS
# ------------------------------------------------------------------
#
# The first version of defect 14's guard set AGENT_COUNT=0 and left the run to
# the auto-build stage, on the stated grounds that "the very next stage runs
# prepare-plugin.sh against this same manifest, which exits 1 on it". That is
# false whenever the build does not run at all — prepare-plugin.sh is invoked
# only when _NEEDS_BUILD is true.
#
# This fixture is that case, and it is the NATURAL one: an already-published
# plugin gains `"agents": ["x"]` in its manifest while its SKILL.md is untouched,
# which is how anyone would add an agent to an existing plugin, in exactly the
# legacy bare-string form #73 exists to tolerate. The drift check compares
# SKILL.md versions, finds them identical, and never builds. Reproduced against
# the guard's first version: one ERROR line, "Sync complete. 1 skills synced",
# README/CHANGELOG/marketplace all regenerated, declared agents silently not
# copied, and rc=0 — a loudness REGRESSION, since before the guard existed the
# same manifest died at jq with rc=5 and wrote nothing.
#
# Three further paths `continue` before the build stage and would have bypassed
# the claimed net identically: the standalone-marketplace skip, the --add-plugin
# skip, and the shadowed-manifest skip. The published copy below is byte-identical
# to the source, which is what pins _NEEDS_BUILD false.
SKILLS_HOME_BAREPUB_FIXTURE="$SCRATCH_DIR/skills-home-barepub"
MONOREPO_BAREPUB_FIXTURE="$SCRATCH_DIR/monorepo-barepub"
mkdir -p "$SKILLS_HOME_BAREPUB_FIXTURE/barepub-skill" \
         "$MONOREPO_BAREPUB_FIXTURE/barepub-skill" \
         "$MONOREPO_BAREPUB_FIXTURE/plugins/barepub-plugin/.claude-plugin" \
         "$MONOREPO_BAREPUB_FIXTURE/plugins/barepub-plugin/skills/barepub-skill"

BAREPUB_SKILL_MD='---
name: barepub-skill
description: Throwaway fixture — already-published plugin whose manifest gains a bare agents[] entry (harness defect 18). Use when: testing.
metadata:
  version: 1.0.0
---

# Barepub Skill'
printf '%s\n' "$BAREPUB_SKILL_MD" > "$SKILLS_HOME_BAREPUB_FIXTURE/barepub-skill/SKILL.md"
printf '%s\n' "$BAREPUB_SKILL_MD" > "$MONOREPO_BAREPUB_FIXTURE/barepub-skill/SKILL.md"
# Identical to the source: the drift check finds nothing, so no build is run and
# the auto-build stage never sees this manifest at all.
printf '%s\n' "$BAREPUB_SKILL_MD" > "$MONOREPO_BAREPUB_FIXTURE/plugins/barepub-plugin/skills/barepub-skill/SKILL.md"
cat > "$MONOREPO_BAREPUB_FIXTURE/plugins/barepub-plugin/.claude-plugin/plugin.json" <<'EOF'
{
  "name": "barepub-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin, already published and up to date."
}
EOF
cat > "$SKILLS_HOME_BAREPUB_FIXTURE/barepub-skill/plugin-manifest.json" <<'EOF'
{
  "name": "barepub-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin whose agents[] gained a bare string (harness defect 18).",
  "skills": [
    {
      "name": "barepub-skill",
      "source": "."
    }
  ],
  "agents": ["late-added-agent"],
  "commands": []
}
EOF

BAREPUB_RC=0
run_sync "$SKILLS_HOME_BAREPUB_FIXTURE" "$MONOREPO_BAREPUB_FIXTURE" \
    "$SCRATCH_DIR/barepub-stdout.log" "$SCRATCH_DIR/barepub-stderr.log" || BAREPUB_RC=$?
BAREPUB_STDOUT="$(cat "$SCRATCH_DIR/barepub-stdout.log")"
BAREPUB_STDERR="$(cat "$SCRATCH_DIR/barepub-stderr.log")"

# --- Assertions: defect 18. Verified red against the guard's first version
# (AGENT_COUNT=0 with no record kept): rc=0, "Sync complete. 1 skills synced",
# and README.md regenerated. ---
assert_eq "a bare agents[] entry is fatal even when the drift check runs no build" \
    "1" "$BAREPUB_RC"
assert_contains "…the per-manifest ERROR still names the offending entry" \
    "ERROR: agent entry must be an object with 'name' and 'source', not a bare string: late-added-agent" \
    "$BAREPUB_STDERR"
assert_contains "…and it reaches the collected-failure summary under its own reason" \
    "bare-string agents[] entry: $SKILLS_HOME_BAREPUB_FIXTURE/barepub-skill/plugin-manifest.json" \
    "$BAREPUB_STDERR"
assert_not_contains "…not miscategorised as a build failure, since no build ran" \
    "plugin build failed:" "$BAREPUB_STDERR"
assert_eq "…with the catalogue NOT regenerated on the way out" \
    "false" "$([[ -f "$MONOREPO_BAREPUB_FIXTURE/README.md" ]] && echo true || echo false)"
assert_not_contains "…and no \"Sync complete\" line claiming the run succeeded" \
    "Sync complete." "$BAREPUB_STDOUT"

# ------------------------------------------------------------------
# Defect 19 — the refusal summary must not claim work a --dry-run did not do
# ------------------------------------------------------------------
#
# The summary printed "plugin build failed" and "Skills synced before this point
# are already written" on every path it served. Under --dry-run over a manifest
# with an unreadable skills[], both are false: no build was attempted (the
# failure was a READ) and --dry-run wrote nothing at all. In a change set whose
# theme is that a message must not claim more than happened, that one did.
BADMANIFEST_DRYRUN_RC=0
run_sync "$SKILLS_HOME_BADMANIFEST_FIXTURE" "$MONOREPO_BADMANIFEST_FIXTURE" \
    "$SCRATCH_DIR/dryrun-stdout.log" "$SCRATCH_DIR/dryrun-stderr.log" \
    --dry-run || BADMANIFEST_DRYRUN_RC=$?
DRYRUN_STDERR="$(cat "$SCRATCH_DIR/dryrun-stderr.log")"

assert_eq "--dry-run over an unreadable manifest still refuses (the read happens either way)" \
    "1" "$BADMANIFEST_DRYRUN_RC"
assert_contains "…saying plainly that nothing was written" \
    "Nothing was changed." "$DRYRUN_STDERR"
assert_not_contains "…and not repeating the real run's \"already written\" claim" \
    "Skills synced before this point are already written" "$DRYRUN_STDERR"
assert_not_contains "…nor calling a read failure a build failure" \
    "plugin build failed:" "$DRYRUN_STDERR"

# --- Positive control: the goodmanifest fixture carries a WELL-FORMED agents[]
# entry, so a guard stuck ON is caught two ways — no ERROR may be printed on
# either stream, and the agent must actually reach the monorepo. The file
# assertion is the load-bearing half: the guard sets AGENT_COUNT=0, so a
# stuck-ON guard silently copies no agents at all while printing its ERROR to
# stderr where a stdout-only check never looks. ---
assert_not_contains "positive control: a well-formed agents[] entry draws no bare-string ERROR (both streams)" \
    "must be an object with 'name' and 'source'" "$GOODMANIFEST_BOTH"
assert_file_exists "…and the agent is actually copied into the monorepo, so the guard cannot be stuck ON" \
    "$MONOREPO_GOODMANIFEST_FIXTURE/goodmanifest-skill/agents/control-agent.md"
assert_contains "…with its real content, not an empty file" \
    "GOODMANIFEST-AGENT-MARKER" \
    "$(cat "$MONOREPO_GOODMANIFEST_FIXTURE/goodmanifest-skill/agents/control-agent.md" 2>/dev/null || true)"

# ------------------------------------------------------------------
# Defect 13 — a failure reading the build log must not hide the build failure
# ------------------------------------------------------------------
# A slash in the plugin name used to cause the log failure. Since #94 those
# names stop in preflight. Use a valid name, a missing source and a failing
# log reader so the collected-failure summary still gets exercised.
cat > "$SKILLS_HOME_SLASHLOG_FIXTURE/slashlog-skill/SKILL.md" <<'EOF'
---
name: slashlog-skill
description: Throwaway fixture skill for a build whose log cannot be read. Use when: testing.
metadata:
  version: 1.0.0
---

# Slash Log Skill
EOF
cp "$SKILLS_HOME_SLASHLOG_FIXTURE/slashlog-skill/SKILL.md" \
   "$MONOREPO_SLASHLOG_FIXTURE/slashlog-skill/SKILL.md"
cat > "$SKILLS_HOME_SLASHLOG_FIXTURE/slashlog-skill/plugin-manifest.json" <<'EOF'
{
  "name": "slashlog-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture for build failure reporting.",
  "skills": [
    {
      "name": "slashlog-skill",
      "source": "./missing-source"
    }
  ],
  "commands": []
}
EOF

SLASHLOG_RC=0
mkdir -p "$SCRATCH_DIR/slashlog-bin"
cat > "$SCRATCH_DIR/slashlog-bin/sed" <<'EOF'
#!/bin/sh
case "${2:-}" in
    */slashlog-plugin.log) echo 'fixture: cannot read build log' >&2; exit 1 ;;
esac
exec "$REAL_SED" "$@"
EOF
chmod +x "$SCRATCH_DIR/slashlog-bin/sed"
(
    REAL_SED=$(command -v sed)
    export REAL_SED PATH="$SCRATCH_DIR/slashlog-bin:$PATH"
    run_sync "$SKILLS_HOME_SLASHLOG_FIXTURE" "$MONOREPO_SLASHLOG_FIXTURE" \
        "$SCRATCH_DIR/slashlog-stdout.log" "$SCRATCH_DIR/slashlog-stderr.log"
) || SLASHLOG_RC=$?
SLASHLOG_STDERR="$(cat "$SCRATCH_DIR/slashlog-stderr.log")"
SLASHLOG_MANIFEST="$SKILLS_HOME_SLASHLOG_FIXTURE/slashlog-skill/plugin-manifest.json"

assert_eq "a plugin build with an unreadable log still ends the run at exit 1" \
    "1" "$SLASHLOG_RC"
assert_contains "the log reader failed" "fixture: cannot read build log" "$SLASHLOG_STDERR"
assert_contains "…the per-manifest failure line still prints" \
    "ERROR: prepare-plugin.sh failed for $SLASHLOG_MANIFEST" "$SLASHLOG_STDERR"
assert_contains "…and the collected-failure summary survives the sed that cannot read its own log" \
    "plugin build failed:        $SLASHLOG_MANIFEST" "$SLASHLOG_STDERR"

# ============================================================
# Adversarial round (#91 R1): incompleteness in the issues this PR closes
# ============================================================
#
#  20. #77's fatal `else` covered one of two branches. It is nested inside
#      `[[ -n "$HOOKS_SRC" ]] && [[ != null ]]`, so it only ever caught a source
#      that was PRESENT and unresolvable. A `hooks` object with no `source` KEY
#      — the plausible typo `{"src": "./hooks"}` — makes `.hooks.source` yield
#      null, fails that test, and fell off the end with no else: exit 0, no
#      hooks copied, `--- Hooks ---` printed anyway so the log read as if they
#      had been, and `rsync -a --delete` then removed the published hooks/.
#      `.hooks | has("source")` separates the two intents jq collapses into one
#      null: `{"source": null}` and `{"source": ""}` stay legal no-ops (a
#      deliberate design decision, not an oversight), while a missing key is
#      refused. The header now prints only for a branch that does something.
#
#  21. #79 forwarded --github-user and not --author, on the same command line.
#      `--author "Jane Doe"` put "Jane Doe" in the monorepo LICENSE and
#      marketplace owner.name, and "Abhishek" in every auto-built plugin's own
#      LICENSE — #79's "one run, two identities" verbatim, in a distributed MIT
#      licence. prepare-plugin.sh accepts exactly four flags; three are now
#      forwarded and --dry-run deliberately is not, because the child is never
#      invoked under --dry-run at all.
#
#  22. #78 fixed skill RESOLUTION but not DISCOVERY: validate-pre-sync.sh still
#      enumerated the monorepo only, so a skill living solely in $SKILLS_HOME
#      was structurally invisible — which is every `sync-monorepo.sh --add
#      <new-skill>`, the highest-risk case for the mismatch this gate exists to
#      catch. It now accepts `--add`, mirroring the sync flag whose shape it
#      cannot otherwise see. Named skills are unioned in rather than
#      enumerating all of $SKILLS_HOME: a gate that fails on unrelated local
#      work is a gate people stop running.
#
#  23. `--add` round-tripped the machine-discovered list through a comma-joined
#      string, which is lossy for a directory name containing a comma — the
#      same "names are unconstrained free text" premise #81 rests on. Only the
#      user-typed value is comma-split now.
#
#  24. #37/#102: _lib.sh's extract_field read `description:` as raw text, so the
#      generated plugin README carried whatever YAML syntax the author had
#      written — a bare `>-` for a folded scalar, literal `\"` for a
#      double-quoted one, and (unfiled) a plain scalar's leading quote eaten by
#      an unconditional strip. One awk parser now decodes every scalar style.

# ------------------------------------------------------------------
# Defect 20 — a hooks object with no source key
# ------------------------------------------------------------------
mkdir -p "$PREPARE_FIXTURE_DIR/hookstypo-plugin" "$PREPARE_FIXTURE_DIR/hooksnull-plugin"

cat > "$PREPARE_FIXTURE_DIR/hookstypo-plugin/SKILL.md" <<'EOF'
---
name: hookstypo-plugin
description: Throwaway fixture — manifest declares hooks with a misspelled key (harness defect 20). Use when: testing.
metadata:
  version: 0.1.0
---

# hookstypo-plugin
EOF
cat > "$PREPARE_FIXTURE_DIR/hookstypo-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "hookstypo-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture whose hooks object misspells 'source' (harness defect 20).",
  "skills": [{ "name": "hookstypo-plugin", "source": "." }],
  "hooks": { "src": "./hooks" },
  "commands": []
}
EOF

# The control that keeps #77's deliberate no-ops intact: an EXPLICIT null source
# is "no hooks, on purpose" and must still build cleanly. Without this, a fix
# that simply errored on any falsy hooks source would satisfy every assertion
# below while reversing a design decision.
cat > "$PREPARE_FIXTURE_DIR/hooksnull-plugin/SKILL.md" <<'EOF'
---
name: hooksnull-plugin
description: Throwaway fixture — hooks.source explicitly null, a deliberate no-op (harness defect 20 control). Use when: testing.
metadata:
  version: 0.1.0
---

# hooksnull-plugin
EOF
cat > "$PREPARE_FIXTURE_DIR/hooksnull-plugin/plugin-manifest.json" <<'EOF'
{
  "name": "hooksnull-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture with an explicitly null hooks source (harness defect 20 control).",
  "skills": [{ "name": "hooksnull-plugin", "source": "." }],
  "hooks": { "source": null },
  "commands": []
}
EOF

HOOKSTYPO_RC=0
run_prepare hookstypo-plugin "$SCRATCH_DIR/hookstypo.stdout" "$SCRATCH_DIR/hookstypo.stderr" || HOOKSTYPO_RC=$?
HOOKSTYPO_STDOUT="$(cat "$SCRATCH_DIR/hookstypo.stdout")"
HOOKSTYPO_STDERR="$(cat "$SCRATCH_DIR/hookstypo.stderr")"

# --- Verified red against the pre-fix build: rc=0, "--- Hooks ---" present,
# no ERROR anywhere, and a plugin assembled with no hooks/ that rsync --delete
# would then strip from the published copy. ---
assert_eq "a hooks object with no 'source' key is refused, not silently skipped" \
    "1" "$HOOKSTYPO_RC"
assert_contains "…naming the malformed value so the typo is visible" \
    "ERROR: 'hooks' is declared but carries no 'source' key: {\"src\":\"./hooks\"}" \
    "$HOOKSTYPO_STDERR"
assert_contains "…and pointing at the deliberate way to say \"no hooks\"" \
    'Use {"source": null} to declare "no hooks" deliberately.' "$HOOKSTYPO_STDERR"
assert_not_contains "…with no \"--- Hooks ---\" header for a branch that copied nothing" \
    "--- Hooks ---" "$HOOKSTYPO_STDOUT"

HOOKSNULL_RC=0
run_prepare hooksnull-plugin "$SCRATCH_DIR/hooksnull.stdout" "$SCRATCH_DIR/hooksnull.stderr" || HOOKSNULL_RC=$?
HOOKSNULL_STDOUT="$(cat "$SCRATCH_DIR/hooksnull.stdout")"
assert_eq "control: an EXPLICIT null hooks source stays a legal no-op and still builds" \
    "0" "$HOOKSNULL_RC"
assert_not_contains "…drawing no missing-source error" \
    "carries no 'source' key" "$(cat "$SCRATCH_DIR/hooksnull.stderr")"
assert_not_contains "…and printing no Hooks header either, since it copied nothing" \
    "--- Hooks ---" "$HOOKSNULL_STDOUT"
assert_file_exists "…while still producing a plugin" \
    "$PREPARE_OUT_DIR/hooksnull-plugin/.claude-plugin/plugin.json"

# ------------------------------------------------------------------
# Defect 21 — --author must reach the auto-built plugin's LICENSE
# ------------------------------------------------------------------
#
# Asserted on the two LICENSEs written by DIFFERENT writers: the monorepo's is
# written by sync-monorepo.sh directly, the plugin's by prepare-plugin.sh as a
# child. Only the second could disagree, so asserting the first alone would
# pass against the unfixed build.
SKILLS_HOME_AUTHOR_FIXTURE="$SCRATCH_DIR/skills-home-author"
MONOREPO_AUTHOR_FIXTURE="$SCRATCH_DIR/monorepo-author"
mkdir -p "$SKILLS_HOME_AUTHOR_FIXTURE/author-skill" "$MONOREPO_AUTHOR_FIXTURE"
cat > "$SKILLS_HOME_AUTHOR_FIXTURE/author-skill/SKILL.md" <<'EOF'
---
name: author-skill
description: Throwaway fixture backing the --author forwarding check (harness defect 21). Use when: testing.
metadata:
  version: 1.0.0
---

# Author Skill
EOF
cat > "$SKILLS_HOME_AUTHOR_FIXTURE/author-skill/plugin-manifest.json" <<'EOF'
{
  "name": "author-plugin",
  "version": "1.0.0",
  "description": "Throwaway fixture plugin for the --author forwarding check (harness defect 21).",
  "skills": [{ "name": "author-skill", "source": "." }],
  "commands": []
}
EOF

AUTHOR_RC=0
(
    cd "$RUN_CWD"
    PATH="$GH_DRAIN_SHIM_DIR:$PATH" \
    SKILLS_HOME="$SKILLS_HOME_AUTHOR_FIXTURE" \
        "$SYNC_SCRIPT" --github-user harness-fixture-user \
                       --author "Harness Author" "$MONOREPO_AUTHOR_FIXTURE"
) >"$SCRATCH_DIR/author-stdout.log" 2>"$SCRATCH_DIR/author-stderr.log" </dev/null || AUTHOR_RC=$?

# --- Verified red against the pre-fix build: the monorepo LICENSE said
# "Harness Author" while the plugin's said "Abhishek" — one run, two identities,
# in a distributed MIT licence. ---
assert_eq "the --author run completes" "0" "$AUTHOR_RC"
assert_contains "the monorepo LICENSE carries the requested author (the parent's own writer)" \
    "Harness Author" "$(cat "$MONOREPO_AUTHOR_FIXTURE/LICENSE" 2>/dev/null || true)"
assert_contains "…and so does the auto-built plugin's LICENSE, written by the child" \
    "Harness Author" \
    "$(cat "$MONOREPO_AUTHOR_FIXTURE/plugins/author-plugin/LICENSE" 2>/dev/null || true)"
assert_not_contains "…with no trace of prepare-plugin.sh's hardcoded default" \
    "Abhishek" "$(cat "$MONOREPO_AUTHOR_FIXTURE/plugins/author-plugin/LICENSE" 2>/dev/null || true)"

# ------------------------------------------------------------------
# Defect 22 — validate-pre-sync.sh must be able to see an --add target
# ------------------------------------------------------------------
PRESYNC_ADD_HOME_FIXTURE="$SCRATCH_DIR/presync-add-home"
PRESYNC_ADD_MONOREPO_FIXTURE="$SCRATCH_DIR/presync-add-monorepo"
mkdir -p "$PRESYNC_ADD_HOME_FIXTURE/presync-brandnew" \
         "$PRESYNC_ADD_HOME_FIXTURE/presync-addok" \
         "$PRESYNC_ADD_HOME_FIXTURE/presync-onrepo" \
         "$PRESYNC_ADD_MONOREPO_FIXTURE/presync-onrepo"

# In $SKILLS_HOME only, and MISMATCHED: v2.0.0 against a CHANGELOG topping out
# at 1.0.0. This is exactly what `sync-monorepo.sh --add presync-brandnew`
# would publish.
cat > "$PRESYNC_ADD_HOME_FIXTURE/presync-brandnew/SKILL.md" <<'EOF'
---
name: presync-brandnew
description: Throwaway fixture — home-only skill with a mismatched CHANGELOG (harness defect 22). Use when: testing.
metadata:
  version: 2.0.0
---

# Presync Brandnew
EOF
cat > "$PRESYNC_ADD_HOME_FIXTURE/presync-brandnew/CHANGELOG.md" <<'EOF'
# Changelog

## [1.0.0] - 2026-01-01

Deliberately older than SKILL.md — this must be REPORTED, not skipped.
EOF

# Same shape, CHANGELOG matching: the control that catches a --add which fails
# everything it is handed.
cat > "$PRESYNC_ADD_HOME_FIXTURE/presync-addok/SKILL.md" <<'EOF'
---
name: presync-addok
description: Throwaway fixture — home-only skill whose CHANGELOG matches (harness defect 22 control). Use when: testing.
metadata:
  version: 1.0.0
---

# Presync Addok
EOF
cat > "$PRESYNC_ADD_HOME_FIXTURE/presync-addok/CHANGELOG.md" <<'EOF'
# Changelog

## [1.0.0] - 2026-01-01

Matches SKILL.md.
EOF

PRESYNC_ONREPO_MD='---
name: presync-onrepo
description: Throwaway fixture — already in the monorepo, enumerated with or without --add. Use when: testing.
metadata:
  version: 1.0.0
---

# Presync Onrepo'
printf '%s\n' "$PRESYNC_ONREPO_MD" > "$PRESYNC_ADD_HOME_FIXTURE/presync-onrepo/SKILL.md"
printf '%s\n' "$PRESYNC_ONREPO_MD" > "$PRESYNC_ADD_MONOREPO_FIXTURE/presync-onrepo/SKILL.md"
cat > "$PRESYNC_ADD_HOME_FIXTURE/presync-onrepo/CHANGELOG.md" <<'EOF'
# Changelog

## [1.0.0] - 2026-01-01

Matches SKILL.md.
EOF

PRESYNC_NOADD_RC=0
run_presync "$PRESYNC_ADD_HOME_FIXTURE" "$PRESYNC_ADD_MONOREPO_FIXTURE" \
    "$SCRATCH_DIR/presync-noadd.stdout" "$SCRATCH_DIR/presync-noadd.stderr" || PRESYNC_NOADD_RC=$?
PRESYNC_NOADD_STDOUT="$(cat "$SCRATCH_DIR/presync-noadd.stdout")"

# Baseline: WITHOUT --add the home-only skills are correctly out of scope. This
# is not the defect — a discovery-driven sync would not touch them either — and
# asserting it pins that the fix is opt-in rather than a blanket widening.
assert_eq "without --add, only the monorepo's own skills are enumerated" \
    "1" "$(presync_total "$PRESYNC_NOADD_STDOUT")"
assert_eq "…and that run is clean" "0" "$PRESYNC_NOADD_RC"

PRESYNC_ADD_RC=0
run_presync "$PRESYNC_ADD_HOME_FIXTURE" "$PRESYNC_ADD_MONOREPO_FIXTURE" \
    "$SCRATCH_DIR/presync-add.stdout" "$SCRATCH_DIR/presync-add.stderr" \
    --add presync-brandnew || PRESYNC_ADD_RC=$?
PRESYNC_ADD_STDOUT="$(cat "$SCRATCH_DIR/presync-add.stdout")"

# --- Verified red against the pre-fix build, which had no --add at all:
# "Total: 1 | Pass: 1 | Fail: 0 … Safe to sync." at rc=0, immediately before
# `sync-monorepo.sh --add presync-brandnew` published the mismatch. ---
assert_eq "--add lets the gate see a skill that is not in the monorepo yet" \
    "1" "$PRESYNC_ADD_RC"
assert_eq "…enumerating it alongside the monorepo's own" \
    "2" "$(presync_total "$PRESYNC_ADD_STDOUT")"
assert_line_present "…and reporting its version/CHANGELOG mismatch by name" \
    "FAIL  presync-brandnew — SKILL.md says v2.0.0 but CHANGELOG latest is v1.0.0" \
    "$PRESYNC_ADD_STDOUT"
assert_not_contains "…so the \"Safe to sync\" banner does not print over it" \
    "Safe to sync" "$PRESYNC_ADD_STDOUT"

PRESYNC_ADDOK_RC=0
run_presync "$PRESYNC_ADD_HOME_FIXTURE" "$PRESYNC_ADD_MONOREPO_FIXTURE" \
    "$SCRATCH_DIR/presync-addok.stdout" "$SCRATCH_DIR/presync-addok.stderr" \
    --add presync-addok || PRESYNC_ADDOK_RC=$?
assert_eq "control: --add of a skill whose CHANGELOG matches still exits 0" \
    "0" "$PRESYNC_ADDOK_RC"
assert_eq "…with both skills examined" \
    "2" "$(presync_total "$(cat "$SCRATCH_DIR/presync-addok.stdout")")"

# `--add ,` must fail loudly rather than degrade to a no-op. The emptiness test
# is on the ADD-contributed names, not the union: a union test looks equivalent
# and is not, because the monorepo scan keeps the union non-empty. Caught in
# this fix's own first draft, where `--add ,` silently validated nothing extra
# and still printed "Safe to sync".
PRESYNC_ADDCOMMA_RC=0
run_presync "$PRESYNC_ADD_HOME_FIXTURE" "$PRESYNC_ADD_MONOREPO_FIXTURE" \
    "$SCRATCH_DIR/presync-addcomma.stdout" "$SCRATCH_DIR/presync-addcomma.stderr" \
    --add , || PRESYNC_ADDCOMMA_RC=$?
assert_eq "--add with only separators is a usage error, not a silent no-op" \
    "2" "$PRESYNC_ADDCOMMA_RC"
assert_contains "…naming the offending argument" \
    "Error: --add produced no skill names from: ','" \
    "$(cat "$SCRATCH_DIR/presync-addcomma.stderr")"

# Same for an EMPTY value, which the `-n "$ADD_SKILLS"` gate skipped wholesale:
# the run came out identical to one with no --add, "Total: 1", rc=0.
#
# rc IS a valid discriminator on THIS fixture, unlike a naive one: the baseline
# run above asserts rc=0 / Total 1 and the control asserts rc=0 / Total 2, so
# every skill here genuinely passes validation and rc=0 is reachable. On a
# fixture whose skills lack CHANGELOGs, validate-pre-sync returns 1 for every
# case including the controls, and an rc assertion would pass for the wrong
# reason. Total is asserted alongside rc for the same reason.
PRESYNC_ADDEMPTY_RC=0
run_presync "$PRESYNC_ADD_HOME_FIXTURE" "$PRESYNC_ADD_MONOREPO_FIXTURE" \
    "$SCRATCH_DIR/presync-addempty.stdout" "$SCRATCH_DIR/presync-addempty.stderr" \
    --add "" || PRESYNC_ADDEMPTY_RC=$?
PRESYNC_ADDEMPTY_STDOUT="$(cat "$SCRATCH_DIR/presync-addempty.stdout")"
assert_eq "--add with an EMPTY value is a usage error here too" \
    "2" "$PRESYNC_ADDEMPTY_RC"
assert_contains "…naming the empty argument" \
    "Error: --add produced no skill names from: ''" \
    "$(cat "$SCRATCH_DIR/presync-addempty.stderr")"
assert_eq "…and producing no report, rather than one identical to a no-flag run" \
    "" "$(presync_total "$PRESYNC_ADDEMPTY_STDOUT")"

# ------------------------------------------------------------------
# Defect 24 — the report is DATA, not a printf format string
# ------------------------------------------------------------------
#
# `printf "$RESULTS"` interpreted the accumulated report as a format string, so
# a skill directory named `pct%s-skill` was reported as `pct-skill` — the `%s`
# consumed as a conversion, and the operator told a directory name that does
# not exist on disk. Pre-existing, but #78 tripled what flows through here by
# making in-repo-source skills reportable at all. `printf '%b'` keeps the `\n`
# expansion the RESULTS strings rely on and stops interpreting data as format.
#
# Its own monorepo, because every presync fixture above pins exact Total counts
# and adding a fourth skill to any of them would mean rewriting another
# defect's evidence to carry this one.
PRESYNC_PCT_HOME_FIXTURE="$SCRATCH_DIR/presync-pct-home"
PRESYNC_PCT_MONOREPO_FIXTURE="$SCRATCH_DIR/presync-pct-monorepo"
mkdir -p "$PRESYNC_PCT_HOME_FIXTURE/pct%s-skill" "$PRESYNC_PCT_MONOREPO_FIXTURE/pct%s-skill"
PCT_SKILL_MD='---
name: pct%s-skill
description: Throwaway fixture whose directory name contains a printf conversion (harness defect 24). Use when: testing.
metadata:
  version: 1.0.0
---

# Pct Skill'
printf '%s\n' "$PCT_SKILL_MD" > "$PRESYNC_PCT_HOME_FIXTURE/pct%s-skill/SKILL.md"
printf '%s\n' "$PCT_SKILL_MD" > "$PRESYNC_PCT_MONOREPO_FIXTURE/pct%s-skill/SKILL.md"
cat > "$PRESYNC_PCT_HOME_FIXTURE/pct%s-skill/CHANGELOG.md" <<'EOF'
# Changelog

## [1.0.0] - 2026-01-01

Matches SKILL.md.
EOF

PRESYNC_PCT_RC=0
run_presync "$PRESYNC_PCT_HOME_FIXTURE" "$PRESYNC_PCT_MONOREPO_FIXTURE" \
    "$SCRATCH_DIR/presync-pct.stdout" "$SCRATCH_DIR/presync-pct.stderr" || PRESYNC_PCT_RC=$?
PRESYNC_PCT_STDOUT="$(cat "$SCRATCH_DIR/presync-pct.stdout")"

# --- Verified red against the pre-fix build: `PASS  pct-skill v1.0.0`. ---
assert_eq "a skill whose name contains a printf conversion validates cleanly" \
    "0" "$PRESYNC_PCT_RC"
assert_line_present "…and is reported under its real on-disk name" \
    "PASS  pct%s-skill v1.0.0" "$PRESYNC_PCT_STDOUT"
assert_not_contains "…not with the conversion silently consumed" \
    "PASS  pct-skill" "$PRESYNC_PCT_STDOUT"

# ------------------------------------------------------------------
# Defect 23 — a comma in a DISCOVERED directory name
# ------------------------------------------------------------------
#
# The --add branch joined the discovered list with `tr '\n' ','` and split it
# back apart, so a directory legitimately named `alpha,beta` became two names,
# neither of which resolves. The new per-name --add guard cannot catch it: it
# checks only $ADD_SKILL-contributed names and trusts the discovered list by
# construction — correctly, since that list was intact until the join mangled it.
SKILLS_HOME_COMMA_FIXTURE="$SCRATCH_DIR/skills-home-comma"
MONOREPO_COMMA_FIXTURE="$SCRATCH_DIR/monorepo-comma"
mkdir -p "$SKILLS_HOME_COMMA_FIXTURE/alpha,beta" \
         "$SKILLS_HOME_COMMA_FIXTURE/comma-newcomer" \
         "$MONOREPO_COMMA_FIXTURE/alpha,beta"
COMMA_SKILL_MD='---
name: alpha,beta
description: Throwaway fixture skill whose directory name contains a comma (harness defect 23). Use when: testing.
metadata:
  version: 1.0.0
---

# Alpha,Beta'
printf '%s\n' "$COMMA_SKILL_MD" > "$SKILLS_HOME_COMMA_FIXTURE/alpha,beta/SKILL.md"
printf '%s\n' "$COMMA_SKILL_MD" > "$MONOREPO_COMMA_FIXTURE/alpha,beta/SKILL.md"
cat > "$SKILLS_HOME_COMMA_FIXTURE/comma-newcomer/SKILL.md" <<'EOF'
---
name: comma-newcomer
description: Throwaway fixture skill brought in by --add alongside a comma-named sibling (harness defect 23). Use when: testing.
metadata:
  version: 1.0.0
---

# Comma Newcomer
EOF

COMMA_RC=0
run_sync "$SKILLS_HOME_COMMA_FIXTURE" "$MONOREPO_COMMA_FIXTURE" \
    "$SCRATCH_DIR/comma-stdout.log" "$SCRATCH_DIR/comma-stderr.log" \
    --add comma-newcomer || COMMA_RC=$?
COMMA_STDOUT="$(cat "$SCRATCH_DIR/comma-stdout.log")"
COMMA_README="$(cat "$MONOREPO_COMMA_FIXTURE/README.md" 2>/dev/null || true)"

# --- Verified red against the pre-fix build: "Skills to sync (4)" listing
# alpha / beta / comma-newcomer, two "no SKILL.md" ERRORs, "Sync complete. 2",
# a 2-row catalogue, and `alpha,beta/` still on disk but absent from the
# published catalogue at rc=0. ---
assert_eq "--add alongside a comma-named skill exits 0" "0" "$COMMA_RC"
assert_line_present "…the comma-named skill survives discovery as ONE name" \
    "alpha,beta" "$(synced_names "$COMMA_STDOUT")"
assert_line_absent "…not split into a bogus first fragment" \
    "alpha" "$(synced_names "$COMMA_STDOUT")"
assert_line_absent "…nor a bogus second fragment" \
    "beta" "$(synced_names "$COMMA_STDOUT")"
assert_not_contains "…and no name fails to resolve" "ERROR: no SKILL.md" "$COMMA_STDOUT"
assert_eq "…both skills are synced, not just the --add target" \
    "2" "$(sync_complete_count "$COMMA_STDOUT")"
assert_eq "…with both catalogue rows written" \
    "2" "$(skill_catalog_row_count "$MONOREPO_COMMA_FIXTURE/README.md")"
assert_contains "…including the comma-named skill's own row, whole" \
    "| [alpha,beta](./alpha,beta/) |" "$COMMA_README"

# ------------------------------------------------------------------
# Defect 24 — YAML scalar styles leaking into the generated README
# ------------------------------------------------------------------
#
# One fixture plugin per scalar style, each built by the real prepare-plugin.sh.
# The description is read at two INDEPENDENT sites — FULL_DESC feeds
# "## What It Does" (prepare-plugin.sh:420/522) and SDESC feeds the "### Skills"
# list (prepare-plugin.sh:462/466) — so both are asserted; a partial fix that
# closed one read would otherwise pass.
#
# Every style is asserted in BOTH directions. A negative alone
# (assert_not_contains ">-") is satisfied identically by a working parser and by
# one that returns the empty string, so each style also carries a positive
# control: a distinctive ALL-CAPS marker that can only appear in the README if
# the scalar was decoded correctly.
#
# The bare-row assertions are the guard for prepare-plugin.sh:464/504
# (`[[ -n "$SDESC_SHORT" && "$SDESC_SHORT" != "." ]]`): on an empty parse those
# take the else branch and emit `- \`name\`` with no description at all — a
# silent degradation nothing else in this suite catches. Asserting the row whole,
# em-dash and text included, is what makes an empty parse fail rather than pass
# quietly.
# Each "## What It Does" paragraph is asserted with assert_line_present on the
# BARE paragraph text, not assert_contains. The skills-row needle
# (`- \`name\` — <text>`) contains the paragraph needle as a byte-for-byte
# substring, so an assert_contains for the paragraph is SUBSUMED by the row
# assertion beside it: deleting the whole "## What It Does" section (e.g.
# FULL_DESC="" at prepare-plugin.sh:420) left every one of them green. The bare
# line only ever appears under that heading, and the heading itself is asserted
# separately per fixture.
mkdir -p "$PREPARE_FIXTURE_DIR/foldedscalar-plugin" \
         "$PREPARE_FIXTURE_DIR/dquotescalar-plugin" \
         "$PREPARE_FIXTURE_DIR/squotescalar-plugin" \
         "$PREPARE_FIXTURE_DIR/plainscalar-plugin" \
         "$PREPARE_FIXTURE_DIR/plainregress-plugin" \
         "$PREPARE_FIXTURE_DIR/litscalar-plugin" \
         "$PREPARE_FIXTURE_DIR/overcapture-plugin" \
         "$PREPARE_FIXTURE_DIR/bareblock-plugin" \
         "$PREPARE_FIXTURE_DIR/plusblock-plugin" \
         "$PREPARE_FIXTURE_DIR/chompindent-plugin" \
         "$PREPARE_FIXTURE_DIR/dquoteplain-plugin" \
         "$PREPARE_FIXTURE_DIR/escwsscalar-plugin" \
         "$PREPARE_FIXTURE_DIR/trailws-plugin" \
         "$PREPARE_FIXTURE_DIR/pctscalar-plugin" \
         "$PREPARE_FIXTURE_DIR/nodesc-plugin" \
         "$PREPARE_FIXTURE_DIR/emptydesc-plugin" \
         "$PREPARE_FIXTURE_DIR/dashescalar-plugin" \
         "$PREPARE_FIXTURE_DIR/badblock-plugin" \
         "$PREPARE_FIXTURE_DIR/blankline-plugin" \
         "$PREPARE_FIXTURE_DIR/dblspace-plugin" \
         "$PREPARE_FIXTURE_DIR/dblspaceesc-plugin" \
         "$PREPARE_FIXTURE_DIR/crbyte-plugin" \
         "$PREPARE_FIXTURE_DIR/crquote-plugin" \
         "$PREPARE_FIXTURE_DIR/crblock-plugin" \
         "$PREPARE_FIXTURE_DIR/crhdr-plugin" \
         "$PREPARE_FIXTURE_DIR/cronly-plugin" \
         "$PREPARE_FIXTURE_DIR/crblank-plugin"

# #37: a folded block scalar carries no text on its key line.
cat > "$PREPARE_FIXTURE_DIR/foldedscalar-plugin/SKILL.md" <<'EOF'
---
name: foldedscalar-skill
description: >-
  FOLDED-SCALAR-MARKER — a description written as a folded block scalar that
  spans two source lines. Use when: (1) the generator folds it into one line.
metadata:
  version: 0.1.0
---

# foldedscalar-skill
EOF

# #102: a double-quoted scalar whose internal quotes are backslash-escaped.
cat > "$PREPARE_FIXTURE_DIR/dquotescalar-plugin/SKILL.md" <<'EOF'
---
name: dquotescalar-skill
description: "DQUOTE-SCALAR-MARKER — phrases like \"review this\" and \"converge to zero\" must survive intact. Use when: (1) the generator decodes a double-quoted scalar."
metadata:
  version: 0.1.0
---

# dquotescalar-skill
EOF

# The third scalar style. YAML's only single-quote escape is a doubled quote,
# which the old reader never collapsed because it only ever stripped the outer
# pair.
cat > "$PREPARE_FIXTURE_DIR/squotescalar-plugin/SKILL.md" <<'EOF'
---
name: squotescalar-skill
description: 'SQUOTE-SCALAR-MARKER — it''s a single-quoted scalar, kept whole. Use when: (1) the doubled quote collapses to one.'
metadata:
  version: 0.1.0
---

# squotescalar-skill
EOF

# The unfiled defect: a PLAIN scalar that merely opens with a quote. The old
# `s/^["']//` fired unconditionally and ate it. Note the correct output CONTAINS
# the mangled output as a substring, so this one is asserted on whole lines —
# assert_not_contains would go red against the fix as well as against the bug.
cat > "$PREPARE_FIXTURE_DIR/plainscalar-plugin/SKILL.md" <<'EOF'
---
name: plainscalar-skill
description: "PLAIN-OPENQUOTE-MARKER" stays whole when the scalar is plain. Use when: (1) nothing is stripped.
metadata:
  version: 0.1.0
---

# plainscalar-skill
EOF

# Regression control, and deliberately NOT a fail-first assertion: an ordinary
# plain scalar must read identically before and after the parser swap. It passes
# against both builds by design — that is what "unchanged" means — so it is the
# one fixture here whose green result proves nothing about the fix and
# everything about what the fix did not disturb.
#
# It is NOT the representative shape, though. Census of the 44 SKILL.md files in
# this repo: 40 double-quoted, 4 plain, 0 block, 0 single-quoted. The
# representative regression control is therefore `dquoteplain` below — an
# escape-free double-quoted scalar, the shape 38 of those 40 use. (An earlier
# version of this comment claimed "42 of the 44 descriptions in this repo are
# this shape". 42 is the number that extract byte-identically across the parser
# swap, which is a different measurement entirely.)
cat > "$PREPARE_FIXTURE_DIR/plainregress-plugin/SKILL.md" <<'EOF'
---
name: plainregress-skill
description: PLAINREGRESS-MARKER — an ordinary plain scalar with no quoting at all. Use when: (1) plain-scalar output is unchanged.
metadata:
  version: 0.1.0
---

# plainregress-skill
EOF

# A LITERAL block scalar. Previously uncovered entirely, so the `|` arm of the
# parser had zero tests: only `>` was exercised. The parser folds `|` to spaces
# exactly like `>` — deliberately, because extract_field must never return more
# than one line (its value is spliced into a Markdown table row at
# sync-monorepo.sh:604) — so the whole description must arrive as ONE line, and
# is asserted with assert_line_present on the entire row for that reason.
cat > "$PREPARE_FIXTURE_DIR/litscalar-plugin/SKILL.md" <<'EOF'
---
name: litscalar-skill
description: |-
  LITERAL-SCALAR-MARKER — a description written as a literal block scalar whose
  two source lines must still arrive as one. Use when: (1) a literal block folds
  to spaces rather than preserving its newline.
metadata:
  version: 0.1.0
---

# litscalar-skill
EOF

# Block-scalar OVER-CAPTURE. Deleting the terminator in _lib.sh
# (`if (line ~ /^[^ \t]/) break`) left the whole suite green, because every
# other block fixture carries a "Use when:" clause and short_desc truncates
# there — cutting off the over-captured tail before any assertion could see it.
# So: no "Use when:" anywhere in this description, and a SIBLING frontmatter key
# immediately after it whose value is a sentinel that can only reach the README
# by over-capture. `version:` alone would not do — its text ("version: 0.1.0")
# is unremarkable enough to slip past a reader scanning the README.
cat > "$PREPARE_FIXTURE_DIR/overcapture-plugin/SKILL.md" <<'EOF'
---
name: overcapture-skill
description: >-
  OVERCAPTURE-MARKER — a folded description deliberately written with no
  use-when clause, so nothing downstream trims an over-captured tail before the
  assertions see it.
tagline: OVERCAPTURE-SENTINEL
metadata:
  version: 0.1.0
---

# overcapture-skill
EOF

# A BLANK LINE inside a block scalar. Deleting _lib.sh's blank-line skip
# (`if (line ~ /^[ \t]*$/) continue`) left the whole suite green, because every
# other block fixture is a run of ADJACENT non-blank lines and so never executes
# that branch at all. Without the skip the blank line is trimmed to "" and still
# joined with a separator, so the two paragraphs come back with a DOUBLE space
# between them.
#
# Asserted as a whole row for that reason: a substring check on either side of
# the join passes unchanged on the mutant, and only the full line — which
# contains the join — distinguishes them. No "Use when:" clause anywhere, so
# short_desc cannot truncate the value before the join is visible.
cat > "$PREPARE_FIXTURE_DIR/blankline-plugin/SKILL.md" <<'EOF'
---
name: blankline-skill
description: >-
  BLANKLINE-MARKER — a folded description whose first paragraph ends here.

  And whose second paragraph follows a blank line, which must be dropped rather
  than folded in as an extra separator.
metadata:
  version: 0.1.0
---

# blankline-skill
EOF

# The remaining legal block headers. The block-scalar regex was ~90% untested:
# narrowing it all the way to /^>-$/ passed green, because `>-` was the only
# header any fixture used. A bare `>`, a keep indicator `>+`, and chomping
# written BEFORE the indentation indicator (`>-2`, which YAML permits and the
# first version of this parser rejected — returning the literal ">-2", issue
# #37's own failure surviving inside issue #37's fix).
cat > "$PREPARE_FIXTURE_DIR/bareblock-plugin/SKILL.md" <<'EOF'
---
name: bareblock-skill
description: >
  BAREBLOCK-MARKER — a folded scalar whose header carries no chomping and no
  indentation indicator. Use when: (1) the bare header parses.
metadata:
  version: 0.1.0
---

# bareblock-skill
EOF

cat > "$PREPARE_FIXTURE_DIR/plusblock-plugin/SKILL.md" <<'EOF'
---
name: plusblock-skill
description: >+
  PLUSBLOCK-MARKER — a folded scalar carrying the keep chomping indicator. Use
  when: (1) the keep indicator parses.
metadata:
  version: 0.1.0
---

# plusblock-skill
EOF

cat > "$PREPARE_FIXTURE_DIR/chompindent-plugin/SKILL.md" <<'EOF'
---
name: chompindent-skill
description: >-2
  CHOMPINDENT-MARKER — a folded scalar whose header writes chomping before the
  indentation indicator. Use when: (1) chomping-before-indentation parses.
metadata:
  version: 0.1.0
---

# chompindent-skill
EOF

# The REPRESENTATIVE double-quoted shape: no escapes at all. 40 of the 44
# SKILL.md descriptions in this repo are double-quoted and only 2 of those carry
# an internal \", so the dquotescalar fixture above — the \" one — guards two
# files while leaving the other 38 unguarded. Asserted byte-identical: the outer
# quotes come off and nothing else changes.
cat > "$PREPARE_FIXTURE_DIR/dquoteplain-plugin/SKILL.md" <<'EOF'
---
name: dquoteplain-skill
description: "DQUOTEPLAIN-MARKER — an escape-free double-quoted description, the shape 38 of the 40 double-quoted SKILL.md files in this repo use. Use when: (1) the outer quotes come off and nothing else changes."
metadata:
  version: 0.1.0
---

# dquoteplain-skill
EOF

# Whitespace ESCAPES inside a double-quoted scalar. `\n`, `\t` and `\r` decode
# to a SPACE, never to the control character: extract_field must never return
# more than one line, because sync-monorepo.sh:604 splices the value into a
# Markdown table row and a tab or newline there produces a broken table at exit
# 0. Runs of spaces so created are collapsed, which is what the `\n\n` below
# pins. Asserted as whole lines: a control character would split the row in two
# and neither half would match.
cat > "$PREPARE_FIXTURE_DIR/escwsscalar-plugin/SKILL.md" <<'EOF'
---
name: escwsscalar-skill
description: "ESCWS-MARKER — a double-quoted description carrying a\nnewline escape, a\ttab escape and a\n\ndoubled newline escape, every one of which must decode to a single space. Use when: (1) the description stays on one line."
metadata:
  version: 0.1.0
---

# escwsscalar-skill
EOF

# TRAILING WHITESPACE after the closing quote. `sub(/[ \t]+$/, "", val)` in
# extract_field is load-bearing and was untested: deleting it survived the whole
# suite. Without the trim the last character is a space, not a quote, so the
# `f == DQ && l == DQ` test fails and the value falls through to the plain-scalar
# path — keeping BOTH outer quotes and every internal \" verbatim.
#
# Written with printf rather than a heredoc so that the one byte under test — a
# trailing space — cannot be silently deleted by a whitespace-trimming editor,
# lint hook, or reviewer.
TRAILWS_DESC_LINE='description: "TRAILWS-MARKER — a double-quoted description carrying a \"nested\" quoted phrase, written with one trailing space after its closing quote. Use when: (1) the trailing space is trimmed before the quote test."'
printf '%s\n%s\n%s \n%s\n%s\n\n%s\n' \
    '---' 'name: trailws-skill' "$TRAILWS_DESC_LINE" "$(printf 'metadata:\n  version: 0.1.0')" '---' \
    '# trailws-skill' > "$PREPARE_FIXTURE_DIR/trailws-plugin/SKILL.md"

# A `%` in the description, including a bare printf conversion. Pins the
# `printf "%s\n", val` in extract_field and the `printf '%s\n'` in short_desc
# against a reintroduced `print val` / `printf val`, which would consume it.
cat > "$PREPARE_FIXTURE_DIR/pctscalar-plugin/SKILL.md" <<'EOF'
---
name: pctscalar-skill
description: PCTSCALAR-MARKER — a plain description that is 100% printf conversions, %s included. Use when: (1) a percent is data, not a format.
metadata:
  version: 0.1.0
---

# pctscalar-skill
EOF

# No `description` key at all: extract_field must return nothing, and
# prepare-plugin.sh must then emit the descriptionless fallback row and omit
# "## What It Does" entirely rather than writing an empty section.
cat > "$PREPARE_FIXTURE_DIR/nodesc-plugin/SKILL.md" <<'EOF'
---
name: nodesc-skill
metadata:
  version: 0.1.0
---

# nodesc-skill
EOF

# A `description:` key with no value — a different code path from the absent
# key: the field IS found, and the value is the empty string, which must not
# match the block-scalar header regex on its way out.
cat > "$PREPARE_FIXTURE_DIR/emptydesc-plugin/SKILL.md" <<'EOF'
---
name: emptydesc-skill
description:
metadata:
  version: 0.1.0
---

# emptydesc-skill
EOF

# A description that bash's `echo` builtin would eat as an option. This pins the
# echo -> printf change in short_desc().
#
# The description is the bare string `-e`, with no ALL-CAPS marker, because
# nothing longer discriminates: bash's echo consumes an argument only when the
# WHOLE argument is option-shaped, so `echo "-e FOO"` prints `-e FOO` intact and
# a marker-carrying fixture would pass against the buggy build too. Measured, not
# assumed. With `echo`, short_desc returns empty and the row degrades to the
# descriptionless fallback; with printf it returns `-e`.
cat > "$PREPARE_FIXTURE_DIR/dashescalar-plugin/SKILL.md" <<'EOF'
---
name: dashescalar-skill
description: -e
metadata:
  version: 0.1.0
---

# dashescalar-skill
EOF

# An UNRECOGNIZED block-scalar header. `>10` is not legal YAML — the indentation
# indicator is a single digit — and the header regex was FAILING OPEN on it:
# measured, `description: >10` returned the literal `[>10]` and `>--` returned
# `[>--]`, i.e. the block indicator became the description. That is issue #37's
# failure mode, arrived at from a third direction, and it is silent.
#
# extract_field now writes a diagnostic to stderr and exits 3. This is the ONLY
# fixture in this section whose build must FAIL: under `set -eu` the exit
# propagates out of prepare-plugin.sh's primary `FULL_DESC=$(extract_field …)`
# read (prepare-plugin.sh:420) and kills the build, which is the intended
# contract — a description the reader cannot decode must stop the build rather
# than become a corrupt artifact at exit 0. rc is asserted as exactly 3 rather
# than "non-zero" so that an unrelated crash cannot satisfy it.
cat > "$PREPARE_FIXTURE_DIR/badblock-plugin/SKILL.md" <<'EOF'
---
name: badblock-skill
description: >10
  BADBLOCK-MARKER — the continuation text under an illegal block header, which
  must never reach the README because the build stops first.
metadata:
  version: 0.1.0
---

# badblock-skill
EOF

# A DELIBERATE double space, with no escape anywhere in the value. The decoded
# whitespace collapse must not touch it. This is the control for the fixture
# below: on its own it passes under both the old flag-based collapse and the new
# sentinel-based one, which is precisely why it cannot be the only arm.
cat > "$PREPARE_FIXTURE_DIR/dblspace-plugin/SKILL.md" <<'EOF'
---
name: dblspace-skill
description: "DBLSPACE-MARKER — the cost is  100  USD and stays that way. Use when: (1) no escape appears anywhere in the value."
metadata:
  version: 0.1.0
---

# dblspace-skill
EOF

# The same deliberate double space, with a `\t` escape added at the END. The
# earlier implementation set a `sawws` flag and then collapsed every run of
# spaces in the whole value, which made the rewrite NON-LOCAL: measured,
# "Cost:  100  USD." kept its double spaces but "Cost:  100  USD.\tNote." had its
# BEGINNING silently reformatted because a tab appeared at the end. The collapse
# now acts only on the whitespace the decode introduced, so the double spaces
# survive and only the tab becomes a space.
#
# This fixture is the discriminator; the one above is the regression control.
cat > "$PREPARE_FIXTURE_DIR/dblspaceesc-plugin/SKILL.md" <<'EOF'
---
name: dblspaceesc-skill
description: "DBLESC-MARKER — the cost is  100  USD and stays that way,\teven with a tab escape at the far END of the value. Use when: (1) the collapse is local to the decoded whitespace."
metadata:
  version: 0.1.0
---

# dblspaceesc-skill
EOF

# A LITERAL carriage return byte in the source line. CR is not a YAML escape, so
# nothing in the parser had any reason to touch it and it travelled straight
# into the value — and thence into a Markdown table cell (sync-monorepo.sh:604)
# and a list item, where a bare CR corrupts the row. It is now mapped to a space
# as each frontmatter line is COLLECTED, and again at emit().
#
# This fixture puts the byte MID-VALUE in a PLAIN scalar, which is the one
# position where the emit()-only scrub was already sufficient — nothing between
# the read and emit() looks at the middle of a plain value. That is why it stayed
# green while #102 was live, and it is kept as the control for the five fixtures
# below, which put CR in the positions that actually decide something.
#
# Written with printf rather than a heredoc for the same reason as the trailws
# fixture: the one byte under test must not be silently normalised away by an
# editor, lint hook, or reviewer.
CRBYTE_DESC_LINE="$(printf 'description: CRBYTE-MARKER — a plain description carrying a literal carriage return byte right here:\rand ordinary text after it. Use when: (1) the byte is replaced with a space.')"
printf '%s\n%s\n%s\n%s\n%s\n\n%s\n' \
    '---' 'name: crbyte-skill' "$CRBYTE_DESC_LINE" "$(printf 'metadata:\n  version: 0.1.0')" '---' \
    '# crbyte-skill' > "$PREPARE_FIXTURE_DIR/crbyte-plugin/SKILL.md"

# --- CR in the positions that DECIDE something (#102 reopened) -------------
#
# extract_field used to scrub CR/VT/FF only at emit(), which is the single OUTPUT
# point — true, and exactly why it read as sufficient. It runs LAST. Every step
# that depends on those bytes being gone runs FIRST, and every one of them
# matches only [ \t]. The five fixtures below are one per decision CR defeats;
# the mid-value crbyte fixture above reaches none of them.
#
# All five are built with printf so the CR bytes survive the file being written,
# read, linted and reviewed. The `---` fences are deliberately LF-terminated:
# the frontmatter delimiter test is an exact `$0 == "---"` compare that runs
# before the collection rule, so CRLF fences would make every field read back
# EMPTY and none of these fixtures would exercise the parser at all. That is a
# separate (fail-empty, not fail-corrupt) gap, named in _lib.sh and not fixed
# here.

# 1. The DIRECT #102 regression. A double-quoted scalar carrying \" escapes, on a
#    CRLF-terminated line. `sub(/[ \t]+$/,"",val)` does not match CR, so the last
#    character of val stayed a CR, the `f == DQ && l == DQ` closing-quote test
#    failed, and the value fell through to the plain-scalar path keeping BOTH
#    outer quotes and every internal \" — the exact artifact #102 was filed for,
#    reproduced inside its own fix. Measured on the pre-fix build:
#    ["CRQUOTE-MARKER … like \"review this\" …" ] with a trailing space.
CRQUOTE_DESC_LINE='description: "CRQUOTE-MARKER — phrases like \"review this\" and \"converge to zero\" must survive a CRLF line ending. Use when: (1) the CR is scrubbed before the closing-quote test runs."'
printf '%s\n%s\n' '---' 'name: crquote-skill' > "$PREPARE_FIXTURE_DIR/crquote-plugin/SKILL.md"
printf '%s\r\n' "$CRQUOTE_DESC_LINE" >> "$PREPARE_FIXTURE_DIR/crquote-plugin/SKILL.md"
printf '%s\n%s\n\n%s\n' "$(printf 'metadata:\n  version: 0.1.0')" '---' '# crquote-skill' \
    >> "$PREPARE_FIXTURE_DIR/crquote-plugin/SKILL.md"

# 2. A block scalar whose BODY lines are CRLF-terminated (header left clean, so
#    this fixture isolates the join). The body trim `sub(/[ \t]+$/,"",line)`
#    leaves the CR, so every join came back DOUBLE-spaced and the value ended in
#    a stray space. Asserted as a whole row for the same reason as blankline: a
#    substring check on either side of a join cannot see the join.
printf '%s\n%s\n%s\n' '---' 'name: crblock-skill' 'description: >-' \
    > "$PREPARE_FIXTURE_DIR/crblock-plugin/SKILL.md"
printf '  %s\r\n' \
    'CRBLOCK-MARKER — a folded description whose source lines are CRLF-terminated.' \
    'Each join between them must be a single space, never two.' \
    'And the value must not end in a stray space either.' \
    >> "$PREPARE_FIXTURE_DIR/crblock-plugin/SKILL.md"
printf '%s\n%s\n\n%s\n' "$(printf 'metadata:\n  version: 0.1.0')" '---' '# crblock-skill' \
    >> "$PREPARE_FIXTURE_DIR/crblock-plugin/SKILL.md"

# 3. The block HEADER line itself CRLF-terminated — a legal `>-` that arrives as
#    ">-\r". The trailing trim does not strip CR, so the header-grammar guard
#    rejected it and extract_field exited 3: a perfectly legal CRLF SKILL.md
#    ABORTING the build with "unrecognized block-scalar header for description:
#    >-". Fail-closed rather than corrupt, but wrong, and invisible from the
#    other fixtures because none of them puts a CR on the key line.
printf '%s\n%s\n' '---' 'name: crhdr-skill' > "$PREPARE_FIXTURE_DIR/crhdr-plugin/SKILL.md"
printf '%s\r\n' 'description: >-' >> "$PREPARE_FIXTURE_DIR/crhdr-plugin/SKILL.md"
printf '  %s\n' \
    'CRHDR-MARKER — a folded description whose block header line is CRLF-terminated.' \
    'A legal header must stay legal with a CR on the end of it.' \
    >> "$PREPARE_FIXTURE_DIR/crhdr-plugin/SKILL.md"
printf '%s\n%s\n\n%s\n' "$(printf 'metadata:\n  version: 0.1.0')" '---' '# crhdr-skill' \
    >> "$PREPARE_FIXTURE_DIR/crhdr-plugin/SKILL.md"

# 4. An INDENTED body line holding nothing but a CR. `line ~ /^[ \t]*$/` is false
#    for it, so the blank-line skip did not fire: it became a CONTENT line,
#    trimmed to a bare CR, joined with separators on both sides (THREE spaces at
#    the join once emit() mapped it) and — the part no row assertion would
#    catch — it incremented nlines, which is the count the `|`-fold stderr note
#    reports. Hence both a whole-row assertion AND an assertion on the count.
printf '%s\n%s\n%s\n' '---' 'name: cronly-skill' 'description: |-' \
    > "$PREPARE_FIXTURE_DIR/cronly-plugin/SKILL.md"
printf '  %s\n' \
    'CRONLY-MARKER — a literal block whose paragraph break is an indented line holding nothing but a carriage return.' \
    >> "$PREPARE_FIXTURE_DIR/cronly-plugin/SKILL.md"
printf '  \r\n' >> "$PREPARE_FIXTURE_DIR/cronly-plugin/SKILL.md"
printf '  %s\n' \
    'That line must be skipped as blank rather than folded in as content.' \
    >> "$PREPARE_FIXTURE_DIR/cronly-plugin/SKILL.md"
printf '%s\n%s\n\n%s\n' "$(printf 'metadata:\n  version: 0.1.0')" '---' '# cronly-skill' \
    >> "$PREPARE_FIXTURE_DIR/cronly-plugin/SKILL.md"

# 5. A BARE CR-only body line — the shape a real CRLF file's paragraph break
#    actually has. `line ~ /^[^ \t]/` MATCHES a leading CR, so the block
#    TERMINATED there and everything after the blank line was silently dropped:
#    measured, the second paragraph vanished from the README entirely at exit 0.
#    Distinct from fixture 4 (indented, over-captured) — same byte, opposite
#    failure — and the more severe of the two, since a truncation leaves a
#    plausible-looking description behind.
printf '%s\n%s\n%s\n' '---' 'name: crblank-skill' 'description: >-' \
    > "$PREPARE_FIXTURE_DIR/crblank-plugin/SKILL.md"
printf '  %s\n' \
    'CRBLANK-MARKER — a folded description whose paragraph break is a bare carriage-return-only line.' \
    >> "$PREPARE_FIXTURE_DIR/crblank-plugin/SKILL.md"
printf '\r\n' >> "$PREPARE_FIXTURE_DIR/crblank-plugin/SKILL.md"
printf '  %s\n' \
    'This second paragraph must survive, because a bare CR line used to end the block.' \
    >> "$PREPARE_FIXTURE_DIR/crblank-plugin/SKILL.md"
printf '%s\n%s\n\n%s\n' "$(printf 'metadata:\n  version: 0.1.0')" '---' '# crblank-skill' \
    >> "$PREPARE_FIXTURE_DIR/crblank-plugin/SKILL.md"

for _sc in foldedscalar dquotescalar squotescalar plainscalar plainregress \
           litscalar overcapture bareblock plusblock chompindent dquoteplain \
           escwsscalar trailws pctscalar nodesc emptydesc dashescalar \
           badblock blankline dblspace dblspaceesc crbyte \
           crquote crblock crhdr cronly crblank; do
    cat > "$PREPARE_FIXTURE_DIR/$_sc-plugin/plugin-manifest.json" <<EOF
{
  "name": "$_sc-plugin",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin exercising one YAML description scalar style (harness defect 24).",
  "skills": [ { "name": "$_sc-skill", "source": "." } ],
  "commands": []
}
EOF
done

SCALAR_FOLDED_RC=0
run_prepare foldedscalar-plugin "$SCRATCH_DIR/scalar-folded.stdout" \
    "$SCRATCH_DIR/scalar-folded.stderr" || SCALAR_FOLDED_RC=$?
SCALAR_FOLDED_README="$(cat "$PREPARE_OUT_DIR/foldedscalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_DQUOTE_RC=0
run_prepare dquotescalar-plugin "$SCRATCH_DIR/scalar-dquote.stdout" \
    "$SCRATCH_DIR/scalar-dquote.stderr" || SCALAR_DQUOTE_RC=$?
SCALAR_DQUOTE_README="$(cat "$PREPARE_OUT_DIR/dquotescalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_SQUOTE_RC=0
run_prepare squotescalar-plugin "$SCRATCH_DIR/scalar-squote.stdout" \
    "$SCRATCH_DIR/scalar-squote.stderr" || SCALAR_SQUOTE_RC=$?
SCALAR_SQUOTE_README="$(cat "$PREPARE_OUT_DIR/squotescalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_PLAIN_RC=0
run_prepare plainscalar-plugin "$SCRATCH_DIR/scalar-plain.stdout" \
    "$SCRATCH_DIR/scalar-plain.stderr" || SCALAR_PLAIN_RC=$?
SCALAR_PLAIN_README="$(cat "$PREPARE_OUT_DIR/plainscalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_REGRESS_RC=0
run_prepare plainregress-plugin "$SCRATCH_DIR/scalar-regress.stdout" \
    "$SCRATCH_DIR/scalar-regress.stderr" || SCALAR_REGRESS_RC=$?
SCALAR_REGRESS_README="$(cat "$PREPARE_OUT_DIR/plainregress-plugin/README.md" 2>/dev/null || true)"

SCALAR_LITERAL_RC=0
run_prepare litscalar-plugin "$SCRATCH_DIR/scalar-literal.stdout" \
    "$SCRATCH_DIR/scalar-literal.stderr" || SCALAR_LITERAL_RC=$?
SCALAR_LITERAL_README="$(cat "$PREPARE_OUT_DIR/litscalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_OVERCAP_RC=0
run_prepare_unvalidated "the fixture needs a non-standard tagline: key after its block, and has no 'Use when:' list" \
    overcapture-plugin "$SCRATCH_DIR/scalar-overcap.stdout" \
    "$SCRATCH_DIR/scalar-overcap.stderr" || SCALAR_OVERCAP_RC=$?
SCALAR_OVERCAP_README="$(cat "$PREPARE_OUT_DIR/overcapture-plugin/README.md" 2>/dev/null || true)"

SCALAR_BAREBLOCK_RC=0
run_prepare bareblock-plugin "$SCRATCH_DIR/scalar-bareblock.stdout" \
    "$SCRATCH_DIR/scalar-bareblock.stderr" || SCALAR_BAREBLOCK_RC=$?
SCALAR_BAREBLOCK_README="$(cat "$PREPARE_OUT_DIR/bareblock-plugin/README.md" 2>/dev/null || true)"

SCALAR_PLUSBLOCK_RC=0
run_prepare plusblock-plugin "$SCRATCH_DIR/scalar-plusblock.stdout" \
    "$SCRATCH_DIR/scalar-plusblock.stderr" || SCALAR_PLUSBLOCK_RC=$?
SCALAR_PLUSBLOCK_README="$(cat "$PREPARE_OUT_DIR/plusblock-plugin/README.md" 2>/dev/null || true)"

SCALAR_CHOMPIND_RC=0
run_prepare chompindent-plugin "$SCRATCH_DIR/scalar-chompind.stdout" \
    "$SCRATCH_DIR/scalar-chompind.stderr" || SCALAR_CHOMPIND_RC=$?
SCALAR_CHOMPIND_README="$(cat "$PREPARE_OUT_DIR/chompindent-plugin/README.md" 2>/dev/null || true)"

SCALAR_DQPLAIN_RC=0
run_prepare dquoteplain-plugin "$SCRATCH_DIR/scalar-dqplain.stdout" \
    "$SCRATCH_DIR/scalar-dqplain.stderr" || SCALAR_DQPLAIN_RC=$?
SCALAR_DQPLAIN_README="$(cat "$PREPARE_OUT_DIR/dquoteplain-plugin/README.md" 2>/dev/null || true)"

SCALAR_ESCWS_RC=0
run_prepare escwsscalar-plugin "$SCRATCH_DIR/scalar-escws.stdout" \
    "$SCRATCH_DIR/scalar-escws.stderr" || SCALAR_ESCWS_RC=$?
SCALAR_ESCWS_README="$(cat "$PREPARE_OUT_DIR/escwsscalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_TRAILWS_RC=0
run_prepare trailws-plugin "$SCRATCH_DIR/scalar-trailws.stdout" \
    "$SCRATCH_DIR/scalar-trailws.stderr" || SCALAR_TRAILWS_RC=$?
SCALAR_TRAILWS_README="$(cat "$PREPARE_OUT_DIR/trailws-plugin/README.md" 2>/dev/null || true)"

SCALAR_PCT_RC=0
run_prepare pctscalar-plugin "$SCRATCH_DIR/scalar-pct.stdout" \
    "$SCRATCH_DIR/scalar-pct.stderr" || SCALAR_PCT_RC=$?
SCALAR_PCT_README="$(cat "$PREPARE_OUT_DIR/pctscalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_NODESC_RC=0
run_prepare_unvalidated "the fixture has no description, which validate-skill.sh requires" \
    nodesc-plugin "$SCRATCH_DIR/scalar-nodesc.stdout" \
    "$SCRATCH_DIR/scalar-nodesc.stderr" || SCALAR_NODESC_RC=$?
SCALAR_NODESC_README="$(cat "$PREPARE_OUT_DIR/nodesc-plugin/README.md" 2>/dev/null || true)"

SCALAR_EMPTYDESC_RC=0
run_prepare_unvalidated "the description is empty, which validate-skill.sh rejects" \
    emptydesc-plugin "$SCRATCH_DIR/scalar-emptydesc.stdout" \
    "$SCRATCH_DIR/scalar-emptydesc.stderr" || SCALAR_EMPTYDESC_RC=$?
SCALAR_EMPTYDESC_README="$(cat "$PREPARE_OUT_DIR/emptydesc-plugin/README.md" 2>/dev/null || true)"

SCALAR_DASHE_RC=0
run_prepare_unvalidated "the description style under test has no 'Use when:' list, which validate-skill.sh requires" \
    dashescalar-plugin "$SCRATCH_DIR/scalar-dashe.stdout" \
    "$SCRATCH_DIR/scalar-dashe.stderr" || SCALAR_DASHE_RC=$?
SCALAR_DASHE_README="$(cat "$PREPARE_OUT_DIR/dashescalar-plugin/README.md" 2>/dev/null || true)"

SCALAR_BADBLOCK_RC=0
run_prepare badblock-plugin "$SCRATCH_DIR/scalar-badblock.stdout" \
    "$SCRATCH_DIR/scalar-badblock.stderr" || SCALAR_BADBLOCK_RC=$?
SCALAR_BADBLOCK_STDERR="$(cat "$SCRATCH_DIR/scalar-badblock.stderr")"
SCALAR_BADBLOCK_README="$(cat "$PREPARE_OUT_DIR/badblock-plugin/README.md" 2>/dev/null || true)"

SCALAR_BLANKLINE_RC=0
run_prepare_unvalidated "the description style under test has no 'Use when:' list, which validate-skill.sh requires" \
    blankline-plugin "$SCRATCH_DIR/scalar-blankline.stdout" \
    "$SCRATCH_DIR/scalar-blankline.stderr" || SCALAR_BLANKLINE_RC=$?
SCALAR_BLANKLINE_README="$(cat "$PREPARE_OUT_DIR/blankline-plugin/README.md" 2>/dev/null || true)"

SCALAR_DBLSPACE_RC=0
run_prepare dblspace-plugin "$SCRATCH_DIR/scalar-dblspace.stdout" \
    "$SCRATCH_DIR/scalar-dblspace.stderr" || SCALAR_DBLSPACE_RC=$?
SCALAR_DBLSPACE_README="$(cat "$PREPARE_OUT_DIR/dblspace-plugin/README.md" 2>/dev/null || true)"
assert_line_present "the generated plugin README carries the literal CCS=\"\$(mktemp -d)\" line (#376)" \
    'CCS="$(mktemp -d)"' "$SCALAR_DBLSPACE_README"
assert_ccs_per_clone "…and every git clone block in the plugin README (install and uninstall) has its own CCS assignment (#376)" "$SCALAR_DBLSPACE_README"
assert_not_contains "…and names no fixed /tmp/ccs" "/tmp/ccs" "$SCALAR_DBLSPACE_README"

SCALAR_DBLESC_RC=0
run_prepare dblspaceesc-plugin "$SCRATCH_DIR/scalar-dblesc.stdout" \
    "$SCRATCH_DIR/scalar-dblesc.stderr" || SCALAR_DBLESC_RC=$?
SCALAR_DBLESC_README="$(cat "$PREPARE_OUT_DIR/dblspaceesc-plugin/README.md" 2>/dev/null || true)"

SCALAR_CRBYTE_RC=0
run_prepare crbyte-plugin "$SCRATCH_DIR/scalar-crbyte.stdout" \
    "$SCRATCH_DIR/scalar-crbyte.stderr" || SCALAR_CRBYTE_RC=$?
SCALAR_CRBYTE_README="$(cat "$PREPARE_OUT_DIR/crbyte-plugin/README.md" 2>/dev/null || true)"

SCALAR_CRQUOTE_RC=0
run_prepare crquote-plugin "$SCRATCH_DIR/scalar-crquote.stdout" \
    "$SCRATCH_DIR/scalar-crquote.stderr" || SCALAR_CRQUOTE_RC=$?
SCALAR_CRQUOTE_README="$(cat "$PREPARE_OUT_DIR/crquote-plugin/README.md" 2>/dev/null || true)"

SCALAR_CRBLOCK_RC=0
run_prepare_unvalidated "the description style under test has no 'Use when:' list, which validate-skill.sh requires" \
    crblock-plugin "$SCRATCH_DIR/scalar-crblock.stdout" \
    "$SCRATCH_DIR/scalar-crblock.stderr" || SCALAR_CRBLOCK_RC=$?
SCALAR_CRBLOCK_README="$(cat "$PREPARE_OUT_DIR/crblock-plugin/README.md" 2>/dev/null || true)"

# rc and stderr are read for this one, not just the README: on the pre-fix build
# extract_field exited 3 on a CRLF-terminated `>-` header, so the failure was an
# aborted run, not a wrong string.
SCALAR_CRHDR_RC=0
run_prepare_unvalidated "the description style under test has no 'Use when:' list, which validate-skill.sh requires" \
    crhdr-plugin "$SCRATCH_DIR/scalar-crhdr.stdout" \
    "$SCRATCH_DIR/scalar-crhdr.stderr" || SCALAR_CRHDR_RC=$?
SCALAR_CRHDR_README="$(cat "$PREPARE_OUT_DIR/crhdr-plugin/README.md" 2>/dev/null || true)"
SCALAR_CRHDR_STDERR="$(cat "$SCRATCH_DIR/scalar-crhdr.stderr")"

SCALAR_CRONLY_RC=0
run_prepare_unvalidated "the description style under test has no 'Use when:' list, which validate-skill.sh requires" \
    cronly-plugin "$SCRATCH_DIR/scalar-cronly.stdout" \
    "$SCRATCH_DIR/scalar-cronly.stderr" || SCALAR_CRONLY_RC=$?
SCALAR_CRONLY_README="$(cat "$PREPARE_OUT_DIR/cronly-plugin/README.md" 2>/dev/null || true)"
SCALAR_CRONLY_STDERR="$(cat "$SCRATCH_DIR/scalar-cronly.stderr")"

SCALAR_CRBLANK_RC=0
run_prepare_unvalidated "the description style under test has no 'Use when:' list, which validate-skill.sh requires" \
    crblank-plugin "$SCRATCH_DIR/scalar-crblank.stdout" \
    "$SCRATCH_DIR/scalar-crblank.stderr" || SCALAR_CRBLANK_RC=$?
SCALAR_CRBLANK_README="$(cat "$PREPARE_OUT_DIR/crblank-plugin/README.md" 2>/dev/null || true)"

# The literal-block fold is deliberate but it can change meaning, so it now
# announces itself. Both stderr logs are read: the `|` one to prove the note is
# emitted, the `>` one to prove it is not emitted for a folded scalar, where
# folding is exactly what the author asked for.
SCALAR_LITERAL_STDERR="$(cat "$SCRATCH_DIR/scalar-literal.stderr")"
SCALAR_FOLDED_STDERR="$(cat "$SCRATCH_DIR/scalar-folded.stderr")"

# --- Verified red against the pre-fix build: the folded README's "What It Does"
# read ">-" and its skills row was "- `foldedscalar-skill` — >-"; the
# double-quoted and single-quoted READMEs carried \" and '' verbatim; and the
# plain-scalar row had lost its leading quote. All five builds exited 0 both
# before and after, so rc is a run-level control here, not the discriminator. ---

assert_eq "the folded-scalar fixture builds" "0" "$SCALAR_FOLDED_RC"
assert_eq "the double-quoted-scalar fixture builds" "0" "$SCALAR_DQUOTE_RC"
assert_eq "the single-quoted-scalar fixture builds" "0" "$SCALAR_SQUOTE_RC"
assert_eq "the plain-open-quote fixture builds" "0" "$SCALAR_PLAIN_RC"
assert_eq "the plain-scalar regression fixture builds" "0" "$SCALAR_REGRESS_RC"
assert_eq "the literal-block-scalar fixture builds" "0" "$SCALAR_LITERAL_RC"
assert_eq "the block-over-capture fixture builds" "0" "$SCALAR_OVERCAP_RC"
assert_eq "the bare-> block fixture builds" "0" "$SCALAR_BAREBLOCK_RC"
assert_eq "the >+ block fixture builds" "0" "$SCALAR_PLUSBLOCK_RC"
assert_eq "the >-2 chomping-before-indentation fixture builds" "0" "$SCALAR_CHOMPIND_RC"
assert_eq "the escape-free double-quoted fixture builds" "0" "$SCALAR_DQPLAIN_RC"
assert_eq "the whitespace-escape fixture builds" "0" "$SCALAR_ESCWS_RC"
assert_eq "the trailing-whitespace fixture builds" "0" "$SCALAR_TRAILWS_RC"
assert_eq "the percent-in-description fixture builds" "0" "$SCALAR_PCT_RC"
assert_eq "the absent-description fixture builds" "0" "$SCALAR_NODESC_RC"
assert_eq "the empty-description fixture builds" "0" "$SCALAR_EMPTYDESC_RC"
assert_eq "the echo-option description fixture builds" "0" "$SCALAR_DASHE_RC"
assert_eq "the blank-line-in-block fixture builds" "0" "$SCALAR_BLANKLINE_RC"
assert_eq "the deliberate-double-space fixture builds" "0" "$SCALAR_DBLSPACE_RC"
assert_eq "the double-space-plus-escape fixture builds" "0" "$SCALAR_DBLESC_RC"
assert_eq "the literal-CR-byte fixture builds" "0" "$SCALAR_CRBYTE_RC"

# --- #37, folded ---
assert_contains "the folded fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_FOLDED_README"
assert_line_present "a folded description is folded into the README's What It Does" \
    "FOLDED-SCALAR-MARKER — a description written as a folded block scalar that spans two source lines." \
    "$SCALAR_FOLDED_README"
assert_line_present "…and its Use when: clause is split out into bullets" \
    "- the generator folds it into one line." \
    "$SCALAR_FOLDED_README"
assert_line_present "…and into its skills row, whole" \
    '- `foldedscalar-skill` — FOLDED-SCALAR-MARKER — a description written as a folded block scalar that spans two source lines.' \
    "$SCALAR_FOLDED_README"
assert_not_contains "…with no raw block-scalar indicator left anywhere in the README" \
    ">-" "$SCALAR_FOLDED_README"
assert_line_absent "…and the skills row is not the descriptionless fallback" \
    '- `foldedscalar-skill`' "$SCALAR_FOLDED_README"

# --- #102, double-quoted ---
assert_contains "the double-quoted fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_DQUOTE_README"
assert_line_present "a double-quoted description reaches What It Does unescaped" \
    'DQUOTE-SCALAR-MARKER — phrases like "review this" and "converge to zero" must survive intact.' \
    "$SCALAR_DQUOTE_README"
assert_line_present "…and its skills row, whole" \
    '- `dquotescalar-skill` — DQUOTE-SCALAR-MARKER — phrases like "review this" and "converge to zero" must survive intact.' \
    "$SCALAR_DQUOTE_README"
assert_not_contains "…with no literal backslash-quote sequence surviving" \
    '\"' "$SCALAR_DQUOTE_README"
assert_line_absent "…and the skills row is not the descriptionless fallback" \
    '- `dquotescalar-skill`' "$SCALAR_DQUOTE_README"

# --- single-quoted ---
assert_contains "the single-quoted fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_SQUOTE_README"
assert_line_present "a single-quoted description reaches What It Does with '' collapsed" \
    "SQUOTE-SCALAR-MARKER — it's a single-quoted scalar, kept whole." \
    "$SCALAR_SQUOTE_README"
assert_line_present "…and its skills row, whole" \
    "- \`squotescalar-skill\` — SQUOTE-SCALAR-MARKER — it's a single-quoted scalar, kept whole." \
    "$SCALAR_SQUOTE_README"
assert_not_contains "…with no doubled single quote surviving" \
    "it''s" "$SCALAR_SQUOTE_README"
assert_line_absent "…and the skills row is not the descriptionless fallback" \
    '- `squotescalar-skill`' "$SCALAR_SQUOTE_README"

# --- unfiled: a plain scalar that opens with a quote ---
assert_contains "the plain-open-quote fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_PLAIN_README"
assert_line_present "a plain scalar opening with a quote keeps it in What It Does" \
    '"PLAIN-OPENQUOTE-MARKER" stays whole when the scalar is plain.' \
    "$SCALAR_PLAIN_README"
assert_line_present "…and its skills row keeps it too" \
    '- `plainscalar-skill` — "PLAIN-OPENQUOTE-MARKER" stays whole when the scalar is plain.' \
    "$SCALAR_PLAIN_README"
assert_line_absent "…not the row an unconditional leading-quote strip produces" \
    '- `plainscalar-skill` — PLAIN-OPENQUOTE-MARKER" stays whole when the scalar is plain.' \
    "$SCALAR_PLAIN_README"
assert_line_absent "…and not the descriptionless fallback either" \
    '- `plainscalar-skill`' "$SCALAR_PLAIN_README"

# --- regression control (green before AND after the fix, by design) ---
assert_contains "the plain-scalar control fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_REGRESS_README"
assert_line_present "control: an ordinary plain scalar is unchanged in What It Does" \
    "PLAINREGRESS-MARKER — an ordinary plain scalar with no quoting at all." \
    "$SCALAR_REGRESS_README"
assert_line_present "control: …and unchanged in its skills row" \
    '- `plainregress-skill` — PLAINREGRESS-MARKER — an ordinary plain scalar with no quoting at all.' \
    "$SCALAR_REGRESS_README"
assert_line_absent "control: …and never degraded to the descriptionless fallback" \
    '- `plainregress-skill`' "$SCALAR_REGRESS_README"

# --- literal block scalar: the `|` arm, previously untested ---
#
# The row is asserted as a WHOLE LINE, which is the point of the fixture: if the
# parser preserved the literal newline the way YAML says it should, the row
# would be two lines and neither would match.
assert_contains "the literal-block fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_LITERAL_README"
assert_line_present "a literal block scalar arrives in What It Does as ONE line" \
    "LITERAL-SCALAR-MARKER — a description written as a literal block scalar whose two source lines must still arrive as one." \
    "$SCALAR_LITERAL_README"
assert_line_present "…and its skills row is one whole line, not two" \
    '- `litscalar-skill` — LITERAL-SCALAR-MARKER — a description written as a literal block scalar whose two source lines must still arrive as one.' \
    "$SCALAR_LITERAL_README"
assert_not_contains "…with no raw literal-block indicator left anywhere in the README" \
    "|-" "$SCALAR_LITERAL_README"
assert_line_absent "…and the skills row is not the descriptionless fallback" \
    '- `litscalar-skill`' "$SCALAR_LITERAL_README"

# --- block over-capture: the terminator at _lib.sh's `if (line ~ /^[^ \t]/) break` ---
assert_contains "the over-capture fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_OVERCAP_README"
assert_line_present "a block scalar with no Use when: still reads correctly" \
    "OVERCAPTURE-MARKER — a folded description deliberately written with no use-when clause, so nothing downstream trims an over-captured tail before the assertions see it." \
    "$SCALAR_OVERCAP_README"
assert_line_present "…and its skills row is exactly the description, nothing after it" \
    '- `overcapture-skill` — OVERCAPTURE-MARKER — a folded description deliberately written with no use-when clause, so nothing downstream trims an over-captured tail before the assertions see it.' \
    "$SCALAR_OVERCAP_README"
assert_not_contains "…and the sibling frontmatter key after the block is NOT swallowed into it" \
    "OVERCAPTURE-SENTINEL" "$SCALAR_OVERCAP_README"

# --- the rest of the legal block headers ---
assert_contains "the bare-> fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_BAREBLOCK_README"
assert_line_present "a bare > header parses as a block scalar" \
    "BAREBLOCK-MARKER — a folded scalar whose header carries no chomping and no indentation indicator." \
    "$SCALAR_BAREBLOCK_README"
assert_line_present "…and reaches its skills row" \
    '- `bareblock-skill` — BAREBLOCK-MARKER — a folded scalar whose header carries no chomping and no indentation indicator.' \
    "$SCALAR_BAREBLOCK_README"
assert_line_absent "…rather than leaking the bare indicator as the description" \
    '- `bareblock-skill` — >' "$SCALAR_BAREBLOCK_README"

assert_contains "the >+ fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_PLUSBLOCK_README"
assert_line_present "a >+ keep indicator parses as a block scalar" \
    "PLUSBLOCK-MARKER — a folded scalar carrying the keep chomping indicator." \
    "$SCALAR_PLUSBLOCK_README"
assert_line_present "…and reaches its skills row" \
    '- `plusblock-skill` — PLUSBLOCK-MARKER — a folded scalar carrying the keep chomping indicator.' \
    "$SCALAR_PLUSBLOCK_README"
assert_not_contains "…with no raw >+ indicator left anywhere in the README" \
    ">+" "$SCALAR_PLUSBLOCK_README"

# `>-2` is chomping written BEFORE the indentation indicator, which YAML permits
# and the first version of this parser rejected — returning the literal ">-2",
# i.e. issue #37's own failure mode reproduced inside issue #37's fix.
assert_contains "the >-2 fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_CHOMPIND_README"
assert_line_present "chomping written before the indentation indicator parses" \
    "CHOMPINDENT-MARKER — a folded scalar whose header writes chomping before the indentation indicator." \
    "$SCALAR_CHOMPIND_README"
assert_line_present "…and reaches its skills row" \
    '- `chompindent-skill` — CHOMPINDENT-MARKER — a folded scalar whose header writes chomping before the indentation indicator.' \
    "$SCALAR_CHOMPIND_README"
assert_not_contains "…with no raw >-2 indicator left anywhere in the README" \
    ">-2" "$SCALAR_CHOMPIND_README"

# --- the representative double-quoted shape: no escapes at all ---
assert_contains "the escape-free double-quoted fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_DQPLAIN_README"
assert_line_present "an escape-free double-quoted description survives byte-identically" \
    "DQUOTEPLAIN-MARKER — an escape-free double-quoted description, the shape 38 of the 40 double-quoted SKILL.md files in this repo use." \
    "$SCALAR_DQPLAIN_README"
assert_line_present "…and reaches its skills row byte-identically" \
    '- `dquoteplain-skill` — DQUOTEPLAIN-MARKER — an escape-free double-quoted description, the shape 38 of the 40 double-quoted SKILL.md files in this repo use.' \
    "$SCALAR_DQPLAIN_README"
assert_not_contains "…with the outer quotes stripped, not carried through" \
    '"DQUOTEPLAIN-MARKER' "$SCALAR_DQPLAIN_README"

# --- whitespace escapes inside a double-quoted scalar ---
assert_contains "the whitespace-escape fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_ESCWS_README"
assert_line_present "\\n, \\t and \\r decode to a space, keeping the value on ONE line" \
    "ESCWS-MARKER — a double-quoted description carrying a newline escape, a tab escape and a doubled newline escape, every one of which must decode to a single space." \
    "$SCALAR_ESCWS_README"
assert_line_present "…and the skills row is that one line, whole" \
    '- `escwsscalar-skill` — ESCWS-MARKER — a double-quoted description carrying a newline escape, a tab escape and a doubled newline escape, every one of which must decode to a single space.' \
    "$SCALAR_ESCWS_README"
assert_not_contains "…with no undecoded escape sequence surviving" \
    '\n' "$SCALAR_ESCWS_README"

# --- trailing whitespace after the closing quote ---
#
# Without extract_field's `sub(/[ \t]+$/, "", val)` the last character is a space
# rather than a quote, the same-quote-at-both-ends test fails, and the value
# falls through to the plain path with BOTH quotes and every \" intact.
assert_contains "the trailing-whitespace fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_TRAILWS_README"
assert_line_present "a trailing space after the closing quote is trimmed before the quote test" \
    'TRAILWS-MARKER — a double-quoted description carrying a "nested" quoted phrase, written with one trailing space after its closing quote.' \
    "$SCALAR_TRAILWS_README"
assert_line_present "…and the skills row is the decoded value, not the raw quoted one" \
    '- `trailws-skill` — TRAILWS-MARKER — a double-quoted description carrying a "nested" quoted phrase, written with one trailing space after its closing quote.' \
    "$SCALAR_TRAILWS_README"
assert_not_contains "…with no literal backslash-quote sequence surviving" \
    '\"' "$SCALAR_TRAILWS_README"

# --- a percent sign in the description ---
assert_contains "the percent fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_PCT_README"
assert_line_present "a description containing printf conversions is emitted as data" \
    "PCTSCALAR-MARKER — a plain description that is 100% printf conversions, %s included." \
    "$SCALAR_PCT_README"
assert_line_present "…and reaches its skills row with the conversions intact" \
    '- `pctscalar-skill` — PCTSCALAR-MARKER — a plain description that is 100% printf conversions, %s included.' \
    "$SCALAR_PCT_README"

# --- no description key, and a description key with no value ---
#
# Both must reach the descriptionless fallback rather than emitting an empty
# "## What It Does" section or a dangling em-dash in the skills row.
assert_line_present "a skill with no description key gets the descriptionless row" \
    '- `nodesc-skill`' "$SCALAR_NODESC_README"
assert_not_contains "…and no empty What It Does section" \
    "## What It Does" "$SCALAR_NODESC_README"
assert_line_present 'a bare `description:` with no value gets the descriptionless row' \
    '- `emptydesc-skill`' "$SCALAR_EMPTYDESC_README"
assert_not_contains "…and no empty What It Does section either" \
    "## What It Does" "$SCALAR_EMPTYDESC_README"

# --- a description bash's echo would eat as an option ---
#
# Deliberately the bare string `-e`: bash's echo consumes an argument only when
# the WHOLE argument is option-shaped, so `echo "-e FOO"` prints `-e FOO` intact
# and a marker-carrying fixture would pass against the echo-based build too.
assert_contains "the echo-option fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_DASHE_README"
assert_line_present "a description of exactly -e is not eaten as an echo option" \
    "-e" "$SCALAR_DASHE_README"
assert_line_present "…and reaches its skills row" \
    '- `dashescalar-skill` — -e' "$SCALAR_DASHE_README"
assert_line_absent "…rather than degrading to the descriptionless fallback" \
    '- `dashescalar-skill`' "$SCALAR_DASHE_README"

# --- an unrecognized block-scalar header must FAIL, not fall through ---
#
# The only fixture in this section whose build is required to fail. Three
# assertions, because each on its own is satisfiable by the wrong thing: rc
# alone is satisfied by any crash, the stderr message alone is satisfied by a
# build that printed the diagnostic and carried on, and the README assertion
# alone is satisfied by a build that never ran. rc is pinned to exactly 3 —
# extract_field's own code, propagated out of prepare-plugin.sh by `set -eu` —
# rather than to "non-zero".
assert_eq "an unrecognized block-scalar header fails the build with extract_field's own rc" \
    "3" "$SCALAR_BADBLOCK_RC"
assert_contains "…and says so on stderr, naming the field and the header" \
    "unrecognized block-scalar header for description: >10" "$SCALAR_BADBLOCK_STDERR"
assert_eq "…and no README is produced for it" "" "$SCALAR_BADBLOCK_README"

# ------------------------------------------------------------------
# The exit-3 guard on the SYNC and RELEASE paths, not just run_prepare
# ------------------------------------------------------------------
#
# The badblock fixture above reaches exactly ONE of extract_field's ten call
# sites — prepare-plugin.sh:420 — and `exit 3` does three different things
# across the rest (see the caller table in _lib.sh's header comment):
#
#   ABORTS      bare `X=$(extract_field …)`: prepare-plugin.sh:420,
#               prepare-skill-repo.sh:69/70, sync-monorepo.sh:579/580 and :1633,
#               sync-individual-repos.sh:219/220, release-monorepo.sh:172
#   SUPPRESSED  `2>/dev/null || echo ""`: prepare-plugin.sh:462/481/502
#
# sync-monorepo.sh:1633 and release-monorepo.sh:172 used to be a THIRD group:
# `X=$(extract_field … | sed 's/\. Use when:.*//')`. A pipeline's rc is its last
# command's, and no script here sets `pipefail`, so exit 3 arrived as rc 0 with
# an empty description — a description-less inventory row at exit 0, which is
# the fail-open shape the guard exists to remove. Both are now two statements
# (extract, then short_desc); `X=$(short_desc "$(extract_field …)")` was
# measured and does NOT work, because the assignment takes the outer
# substitution's rc and discards the inner 3.
#
# Three runs, because each covers something the others cannot:
#
#   S1 sync of a GOOD skill whose description carries a "Use when:" clause.
#      This is the only assertion that can see sync-monorepo.sh:1633 at all: a
#      bad header can never reach that line, because the same script's main loop
#      reads every description at 579/580 first and aborts there. What it pins
#      is the OUTPUT of the rewrite — short_desc keeps the sentence's period
#      (`s/\. Use when:.*/\./`) where the deleted inline sed dropped it
#      (`s/\. Use when:.*//`) — and that the CHANGELOG inventory row and the
#      README catalogue row are now the same text, built by the same function.
#   S2 sync of a BAD-header skill: the fail-closed contract on the sync path,
#      at sync-monorepo.sh:579/580.
#   R  release of a BAD-header skill: the fail-closed contract at
#      release-monorepo.sh:172, the site where the swallow was actually live.
#
# Each fixture gets its own SKILLS_HOME and its own monorepo: a deliberately
# undecodable SKILL.md in a shared home would abort every other run that shares
# it, and the sync's auto-build stage scans $SKILLS_HOME/*/plugin-manifest.json
# on every invocation. None of these fixtures carries a manifest, so no plugin
# is built for them.

SKILLS_HOME_USEWHEN_FIXTURE="$SCRATCH_DIR/skills-home-usewhen"
MONOREPO_USEWHEN_FIXTURE="$SCRATCH_DIR/monorepo-usewhen"
SKILLS_HOME_BADHDR_FIXTURE="$SCRATCH_DIR/skills-home-badhdr"
MONOREPO_BADHDR_FIXTURE="$SCRATCH_DIR/monorepo-badhdr"
mkdir -p "$SKILLS_HOME_USEWHEN_FIXTURE/usewhen-skill" "$MONOREPO_USEWHEN_FIXTURE" \
         "$SKILLS_HOME_BADHDR_FIXTURE/badhdr-skill" "$MONOREPO_BADHDR_FIXTURE"

cat > "$SKILLS_HOME_USEWHEN_FIXTURE/usewhen-skill/SKILL.md" <<'EOF'
---
name: usewhen-skill
description: USEWHEN-MARKER — a throwaway fixture whose description carries a use-when clause, so short_desc actually truncates. Use when: (1) the trailing period is preserved.
version: 1.0.0
---

# usewhen-skill
EOF

cat > "$SKILLS_HOME_BADHDR_FIXTURE/badhdr-skill/SKILL.md" <<'EOF'
---
name: badhdr-skill
description: >10
  BADHDR-MARKER — the continuation text under an illegal block header, which
  must never reach a catalogue row, a CHANGELOG inventory row or a README,
  because the sync stops first.
version: 1.0.0
---

# badhdr-skill
EOF

# `--skills <name>`, not a bare sync: default discovery walks the MONOREPO for
# existing skill directories, so a skill that exists only under SKILLS_HOME is
# invisible to it and the run would exit 0 having synced nothing — a green
# assertion set proving nothing. --skills takes the name straight through to
# skill_source_dir(), which resolves it local-first out of SKILLS_HOME.
USEWHEN_RC=0
run_sync "$SKILLS_HOME_USEWHEN_FIXTURE" "$MONOREPO_USEWHEN_FIXTURE" \
    "$SCRATCH_DIR/usewhen.stdout" "$SCRATCH_DIR/usewhen.stderr" \
    --skills usewhen-skill || USEWHEN_RC=$?
USEWHEN_README="$(cat "$MONOREPO_USEWHEN_FIXTURE/README.md" 2>/dev/null || true)"
USEWHEN_CHANGELOG="$(cat "$MONOREPO_USEWHEN_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"

BADHDR_RC=0
run_sync "$SKILLS_HOME_BADHDR_FIXTURE" "$MONOREPO_BADHDR_FIXTURE" \
    "$SCRATCH_DIR/badhdr.stdout" "$SCRATCH_DIR/badhdr.stderr" \
    --skills badhdr-skill || BADHDR_RC=$?
BADHDR_STDERR="$(cat "$SCRATCH_DIR/badhdr.stderr")"
BADHDR_README="$(cat "$MONOREPO_BADHDR_FIXTURE/README.md" 2>/dev/null || true)"
BADHDR_CHANGELOG="$(cat "$MONOREPO_BADHDR_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"

# --- S1: the rewritten inventory read at sync-monorepo.sh:1633 ---
#
# Verified red against a scratch revert of that one line to the pipeline form:
# the inventory row came back as "…so short_desc actually truncates" with no
# terminating period, so both the whole-line assertion and the "same text as the
# catalogue row" assertion failed while the run still exited 0.
assert_eq "the use-when sync run exits 0 on the fixture" "0" "$USEWHEN_RC"
assert_contains "control: the use-when skill reached the catalogue at all" \
    "USEWHEN-MARKER" "$USEWHEN_README"
assert_line_present "the CHANGELOG inventory row is built by short_desc, period included" \
    '- `usewhen-skill` v1.0.0 — USEWHEN-MARKER — a throwaway fixture whose description carries a use-when clause, so short_desc actually truncates.' \
    "$USEWHEN_CHANGELOG"
# A real comparison of the two artifacts, not two independent needles. An
# earlier draft asserted a literal catalogue-cell substring and called it
# "byte-identical to the catalogue row": that needle lives entirely on the
# catalogue side (built by short_desc at sync-monorepo.sh:582, which the
# pipeline defect never touched), so it stayed green under a revert of the
# inventory read and the assertion's own name was the only thing claiming a
# comparison had happened. Extracting both cells and comparing them is the
# claim the name makes. The control above it is what stops the comparison
# passing vacuously on two empty strings.
USEWHEN_CATALOGUE_DESC="$(sed -n 's/^| \[usewhen-skill\](\.\/usewhen-skill\/) | 1\.0\.0 | \(.*\) | .* |$/\1/p' <<< "$USEWHEN_README")"
USEWHEN_INVENTORY_DESC="$(sed -n 's/^- `usewhen-skill` v1\.0\.0 — //p' <<< "$USEWHEN_CHANGELOG")"
assert_contains "control: the catalogue cell was extracted, so the comparison below is not two empty strings" \
    "USEWHEN-MARKER" "$USEWHEN_CATALOGUE_DESC"
assert_eq "…and the inventory description is byte-identical to it — one short_desc, not two seds" \
    "$USEWHEN_CATALOGUE_DESC" "$USEWHEN_INVENTORY_DESC"

# --- S2: the fail-closed contract on the sync path ---
#
# rc is pinned to exactly 3 — extract_field's own code, propagated out of
# sync-monorepo.sh's main loop by `set -eu` — rather than to "non-zero", so an
# unrelated crash cannot satisfy it. The artifact assertions are not redundant
# with it: a build that printed the diagnostic and carried on would satisfy the
# stderr assertion alone, and a run that never started would satisfy the
# artifact assertions alone.
assert_eq "a bad block header aborts the SYNC path with extract_field's own rc" \
    "3" "$BADHDR_RC"
assert_contains "…naming the field and the header on stderr" \
    "unrecognized block-scalar header for description: >10" "$BADHDR_STDERR"
assert_not_contains "…and no catalogue row is published for it" \
    "badhdr-skill" "$BADHDR_README"
assert_not_contains "…nor the raw block indicator as its description" \
    "BADHDR-MARKER" "$BADHDR_README"
assert_not_contains "…and no CHANGELOG inventory row either" \
    "badhdr-skill" "$BADHDR_CHANGELOG"

# --- R: the fail-closed contract on the RELEASE path ---
#
# release-monorepo.sh:172 is the site where the swallow was LIVE — it is the
# first and only description read in that script, so nothing aborts ahead of it.
# Pre-fix, a monorepo containing one undecodable SKILL.md produced a release
# CHANGELOG entry and a git tag body carrying "- `badrel-skill` v1.0.0 — " with
# an empty description, at exit 0.
#
# Not --dry-run: the dry run prints only "WOULD UPDATE CHANGELOG.md" and never
# emits SKILL_INVENTORY, so it cannot distinguish an empty description from a
# correct one. The real run writes CHANGELOG.md before it commits, so the file
# on disk is the evidence. Release pushes go to a local bare repository.
RELEASE_GOOD_FIXTURE="$SCRATCH_DIR/release-good"
RELEASE_BAD_FIXTURE="$SCRATCH_DIR/release-bad"

# `git init` + `symbolic-ref`, not `git init -b main`: -b needs git 2.28+.
# commit.gpgsign is forced off — a developer with global signing on would
# otherwise fail the fixture commit for reasons that have nothing to do with
# what is under test. release-monorepo.sh refuses to run on a dirty tree, so
# everything must be committed before it is invoked.
init_release_fixture() {
    local dir="$1"
    git -C "$dir" init -q
    git -C "$dir" symbolic-ref HEAD refs/heads/main
    git -C "$dir" config user.name "Harness Fixture"
    git -C "$dir" config user.email "harness@example.invalid"
    git -C "$dir" config commit.gpgsign false
    git -C "$dir" add -A
    git -C "$dir" commit -q -m "feat: release fixture baseline"
    git init -q --bare "$dir.remote.git"
    git -C "$dir" remote add origin "$dir.remote.git"
    git -C "$dir" push -q origin main
}

run_release() {
    local monorepo="$1" stdout_log="$2" stderr_log="$3"
    shift 3
    local rc=0
    (
        cd "$RUN_CWD"
        PATH="$GH_SHIM_DIR:$PATH" \
            "$RELEASE_SCRIPT" --github-user harness-fixture-user "$@" "$monorepo"
    ) >"$stdout_log" 2>"$stderr_log" || rc=$?
    return "$rc"
}

RELEASE_BASE_CHANGELOG='# Changelog

## [0.0.0] - 2026-01-01

Baseline entry, so the header/entry split has something to work with.
'

mkdir -p "$RELEASE_GOOD_FIXTURE/relgood-skill" "$RELEASE_BAD_FIXTURE/badrel-skill"
printf '%s' "$RELEASE_BASE_CHANGELOG" > "$RELEASE_GOOD_FIXTURE/CHANGELOG.md"
printf '%s' "$RELEASE_BASE_CHANGELOG" > "$RELEASE_BAD_FIXTURE/CHANGELOG.md"
cat > "$RELEASE_GOOD_FIXTURE/relgood-skill/SKILL.md" <<'EOF'
---
name: relgood-skill
description: RELGOOD-MARKER — a throwaway release fixture whose description carries a use-when clause. Use when: (1) the release inventory keeps the period.
version: 1.0.0
---

# relgood-skill
EOF
cat > "$RELEASE_BAD_FIXTURE/badrel-skill/SKILL.md" <<'EOF'
---
name: badrel-skill
description: >10
  BADREL-MARKER — the continuation text under an illegal block header, which
  must never reach a release CHANGELOG entry because the release stops first.
version: 1.0.0
---

# badrel-skill
EOF
init_release_fixture "$RELEASE_GOOD_FIXTURE"
init_release_fixture "$RELEASE_BAD_FIXTURE"

RELEASE_GOOD_RC=0
run_release "$RELEASE_GOOD_FIXTURE" "$SCRATCH_DIR/release-good.stdout" \
    "$SCRATCH_DIR/release-good.stderr" patch || RELEASE_GOOD_RC=$?
RELEASE_GOOD_CHANGELOG="$(cat "$RELEASE_GOOD_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"

RELEASE_BAD_RC=0
run_release "$RELEASE_BAD_FIXTURE" "$SCRATCH_DIR/release-bad.stdout" \
    "$SCRATCH_DIR/release-bad.stderr" patch || RELEASE_BAD_RC=$?
RELEASE_BAD_STDERR="$(cat "$SCRATCH_DIR/release-bad.stderr")"
RELEASE_BAD_CHANGELOG="$(cat "$RELEASE_BAD_FIXTURE/CHANGELOG.md" 2>/dev/null || true)"

# The positive control. Without it the two "no entry was written" assertions
# below are satisfied by a release script that cannot run at all in this
# harness — a missing git binary, a refused dirty tree, an argument change.
assert_contains "control: the release path writes a versioned CHANGELOG entry on a good fixture" \
    "## [0.0.1]" "$RELEASE_GOOD_CHANGELOG"
assert_line_present "…whose inventory row is built by short_desc, period included" \
    '- `relgood-skill` v1.0.0 — RELGOOD-MARKER — a throwaway release fixture whose description carries a use-when clause.' \
    "$RELEASE_GOOD_CHANGELOG"

assert_eq "a bad block header aborts the RELEASE path with extract_field's own rc" \
    "3" "$RELEASE_BAD_RC"
assert_contains "…naming the field and the header on stderr" \
    "unrecognized block-scalar header for description: >10" "$RELEASE_BAD_STDERR"
assert_not_contains "…and no versioned CHANGELOG entry is written at all" \
    "## [0.0.1]" "$RELEASE_BAD_CHANGELOG"
assert_not_contains "…so no description-less inventory row can be published" \
    'badrel-skill' "$RELEASE_BAD_CHANGELOG"

# --- a blank line inside a block scalar ---
#
# The guard for _lib.sh's `if (line ~ /^[ \t]*$/) continue`, which had NO
# coverage: deleting it left all 434 assertions green, because every other block
# fixture is a run of adjacent non-blank lines. Verified red against that mutant
# — both whole-row assertions failed and the double-space negative fired, with
# the README reading "…ends here.  And whose second paragraph…".
assert_contains "the blank-line-in-block fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_BLANKLINE_README"
assert_line_present "a blank line inside a block scalar is dropped, not folded in as a separator" \
    "BLANKLINE-MARKER — a folded description whose first paragraph ends here. And whose second paragraph follows a blank line, which must be dropped rather than folded in as an extra separator." \
    "$SCALAR_BLANKLINE_README"
assert_line_present "…and its skills row is that one line, join included" \
    '- `blankline-skill` — BLANKLINE-MARKER — a folded description whose first paragraph ends here. And whose second paragraph follows a blank line, which must be dropped rather than folded in as an extra separator.' \
    "$SCALAR_BLANKLINE_README"
assert_not_contains "…with no doubled separator at the join the blank line sat on" \
    "ends here.  And whose" "$SCALAR_BLANKLINE_README"

# --- the collapse of decoded whitespace is LOCAL ---
#
# The pair is the point. The no-escape fixture is green under both the old
# flag-based collapse and the new sentinel-based one; only the second fixture
# discriminates, because under the old implementation a single `\t` at the END
# of the value collapsed every run of spaces in the whole string — including the
# ones at the beginning, which no escape went anywhere near.
assert_contains "the deliberate-double-space fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_DBLSPACE_README"
assert_line_present "a deliberate double space survives when no escape is present" \
    "DBLSPACE-MARKER — the cost is  100  USD and stays that way." \
    "$SCALAR_DBLSPACE_README"
assert_line_present "…and reaches its skills row unreformatted" \
    '- `dblspace-skill` — DBLSPACE-MARKER — the cost is  100  USD and stays that way.' \
    "$SCALAR_DBLSPACE_README"
assert_not_contains "…with no single-spaced rewrite of it anywhere in the README" \
    "the cost is 100 USD" "$SCALAR_DBLSPACE_README"

assert_contains "the double-space-plus-escape fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_DBLESC_README"
assert_line_present "a deliberate double space survives an escape elsewhere in the value" \
    "DBLESC-MARKER — the cost is  100  USD and stays that way, even with a tab escape at the far END of the value." \
    "$SCALAR_DBLESC_README"
assert_line_present "…and reaches its skills row with only the tab collapsed" \
    '- `dblspaceesc-skill` — DBLESC-MARKER — the cost is  100  USD and stays that way, even with a tab escape at the far END of the value.' \
    "$SCALAR_DBLESC_README"
assert_not_contains "…and the beginning of the value is NOT reformatted by an escape at the end" \
    "the cost is 100 USD" "$SCALAR_DBLESC_README"
assert_not_contains "…with the tab escape itself decoded, not carried through" \
    '\t' "$SCALAR_DBLESC_README"

# --- a literal CR byte in the source line ---
assert_contains "the literal-CR fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_CRBYTE_README"
assert_line_present "a literal carriage return byte becomes a space" \
    "CRBYTE-MARKER — a plain description carrying a literal carriage return byte right here: and ordinary text after it." \
    "$SCALAR_CRBYTE_README"
assert_line_present "…and its skills row is one whole line with the byte replaced" \
    '- `crbyte-skill` — CRBYTE-MARKER — a plain description carrying a literal carriage return byte right here: and ordinary text after it.' \
    "$SCALAR_CRBYTE_README"
assert_not_contains "…with no raw CR byte anywhere in the README" \
    "$(printf '\r')" "$SCALAR_CRBYTE_README"

# --- CR in the positions that DECIDE something (#102 reopened) ---
#
# The crbyte fixture above is the control: it puts the byte mid-value in a plain
# scalar, the one place nothing between the read and emit() inspects, and it
# stayed green through the entire life of this defect. Each block below puts CR
# where a [ \t]-only test reads it.
#
# Mutation-verified against an emit()-only scrub (the entry gsub reverted, the
# emit() gsub kept — i.e. the shipped-and-defective shape): 17 of these 23 red,
# spread over all five fixtures (5 + 3 + 3 + 4 + 2). The six that stay green are
# the rc/section-heading controls, which are there so an empty or never-run
# parse cannot satisfy the block by doing nothing. Against the same mutant the
# 455 assertions that predate this block red ZERO, the crbyte control included —
# which is why a green suite shipped #102.

# 1. #102's direct regression: closing-quote test defeated by a trailing CR.
assert_eq "a CRLF-terminated double-quoted description does not fail the build" \
    "0" "$SCALAR_CRQUOTE_RC"
assert_contains "the CRLF-quoted fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_CRQUOTE_README"
assert_not_contains "a CRLF line ending does not leave \\\" escapes in the README" \
    '\"' "$SCALAR_CRQUOTE_README"
assert_not_contains "…nor the outer quote pair the closing-quote test failed to strip" \
    '"CRQUOTE-MARKER' "$SCALAR_CRQUOTE_README"
assert_line_present "…and the unescaped text arrives whole" \
    'CRQUOTE-MARKER — phrases like "review this" and "converge to zero" must survive a CRLF line ending.' \
    "$SCALAR_CRQUOTE_README"
# The TAIL of the value, asserted separately: the paragraph above is the value
# truncated at "Use when:", so on its own it cannot show that the CR at the very
# END of the line was handled. The pre-fix build put the unstripped closing
# quote right here.
assert_line_present "…and the use-when tail keeps no stray closing quote from the CR" \
    '- the CR is scrubbed before the closing-quote test runs.' \
    "$SCALAR_CRQUOTE_README"
assert_line_present "…and its skills row is that one line, quotes decoded" \
    '- `crquote-skill` — CRQUOTE-MARKER — phrases like "review this" and "converge to zero" must survive a CRLF line ending.' \
    "$SCALAR_CRQUOTE_README"

# 2. CRLF body lines: the trim leaves the CR, so every join doubles.
assert_eq "a block scalar with CRLF body lines does not fail the build" \
    "0" "$SCALAR_CRBLOCK_RC"
assert_contains "the CRLF-body block fixture gets a What It Does section at all" \
    "## What It Does" "$SCALAR_CRBLOCK_README"
assert_line_present "CRLF-terminated block body lines join with single spaces" \
    'CRBLOCK-MARKER — a folded description whose source lines are CRLF-terminated. Each join between them must be a single space, never two. And the value must not end in a stray space either.' \
    "$SCALAR_CRBLOCK_README"
assert_line_present "…and the same whole line reaches its skills row" \
    '- `crblock-skill` — CRBLOCK-MARKER — a folded description whose source lines are CRLF-terminated. Each join between them must be a single space, never two. And the value must not end in a stray space either.' \
    "$SCALAR_CRBLOCK_README"
assert_not_contains "…with no doubled separator at either join" \
    "CRLF-terminated.  Each" "$SCALAR_CRBLOCK_README"

# 3. A CRLF-terminated block HEADER used to abort the build at rc 3.
assert_eq "a CRLF-terminated \`>-\` header is still a legal header" \
    "0" "$SCALAR_CRHDR_RC"
assert_not_contains "…and is not reported as an unrecognized block-scalar header" \
    "unrecognized block-scalar header" "$SCALAR_CRHDR_STDERR"
assert_line_present "…and its block body is folded and reaches the skills row" \
    '- `crhdr-skill` — CRHDR-MARKER — a folded description whose block header line is CRLF-terminated. A legal header must stay legal with a CR on the end of it.' \
    "$SCALAR_CRHDR_README"

# 4. An indented CR-only body line: over-captured as content, and counted.
assert_eq "an indented CR-only body line does not fail the build" \
    "0" "$SCALAR_CRONLY_RC"
assert_line_present "an indented CR-only body line is skipped as blank, not folded in" \
    'CRONLY-MARKER — a literal block whose paragraph break is an indented line holding nothing but a carriage return. That line must be skipped as blank rather than folded in as content.' \
    "$SCALAR_CRONLY_README"
assert_not_contains "…leaving no three-space join where it sat" \
    "carriage return.   That line" "$SCALAR_CRONLY_README"
# The row assertion alone cannot see the count: nlines drives the |-fold note,
# and an over-captured blank line inflates it without changing any other output.
assert_contains "…and is not counted as one of the folded lines" \
    "description is a literal (|) block scalar of 2 lines" "$SCALAR_CRONLY_STDERR"
assert_not_contains "…so the fold note does not report the phantom third line" \
    "block scalar of 3 lines" "$SCALAR_CRONLY_STDERR"

# 5. A bare CR-only body line used to TERMINATE the block, silently.
assert_eq "a bare CR-only body line does not fail the build" \
    "0" "$SCALAR_CRBLANK_RC"
assert_line_present "a bare CR-only body line ends a paragraph, not the block" \
    'CRBLANK-MARKER — a folded description whose paragraph break is a bare carriage-return-only line. This second paragraph must survive, because a bare CR line used to end the block.' \
    "$SCALAR_CRBLANK_README"
assert_line_present "…and the whole value, both paragraphs, reaches the skills row" \
    '- `crblank-skill` — CRBLANK-MARKER — a folded description whose paragraph break is a bare carriage-return-only line. This second paragraph must survive, because a bare CR line used to end the block.' \
    "$SCALAR_CRBLANK_README"

# --- folding a literal block is announced ---
#
# Folding `|` is correct here (the single-line contract) but it can change
# meaning, and it used to do so in complete silence. The `>` arm is asserted
# too: for a folded scalar the fold is what the author asked for, so a note
# there would be noise, and without this arm a note emitted unconditionally
# would pass.
assert_contains "folding a multi-line literal (|) block is announced on stderr" \
    "is a literal (|) block scalar of 3 lines" "$SCALAR_LITERAL_STDERR"
assert_contains "…naming the field, and suggesting > instead" \
    "description is a literal (|) block scalar" "$SCALAR_LITERAL_STDERR"
assert_not_contains "…and a folded (>) scalar is NOT announced, since folding is what it asked for" \
    "block scalar of" "$SCALAR_FOLDED_STDERR"

# --- standalone plugins: skipped on a plain sync, refused by --add-plugin ---
#
# obsidian-brain and git-flow ship from their own marketplaces. A plain sync must
# skip a manifest with either name, and --add-plugin must refuse either name
# before it writes anything. Against the e9d53b9 script, the obsidian-brain
# plain-sync skip and the --add-plugin refusals fail. The git-flow plain-sync
# skip and the ordinary-plugin positive control pass there too; they guard
# against over-reach, not against the old bug. Against b389895, the git-flow
# README note and the spelling and build-dir-name bypasses fail.
STANDALONE_SKILLS_HOME="$SCRATCH_DIR/skills-home-standalone"
STANDALONE_MONOREPO="$SCRATCH_DIR/monorepo-standalone"
mkdir -p "$STANDALONE_SKILLS_HOME/obsidian-brain" "$STANDALONE_MONOREPO"
cat > "$STANDALONE_SKILLS_HOME/obsidian-brain/SKILL.md" <<'EOF'
---
name: obsidian-brain
description: Throwaway fixture skill backing a standalone-plugin manifest.
version: 0.1.0
---

# obsidian-brain

Fixture content.
EOF
cat > "$STANDALONE_SKILLS_HOME/obsidian-brain/plugin-manifest.json" <<'EOF'
{
  "name": "obsidian-brain",
  "version": "0.1.0",
  "description": "Throwaway fixture plugin; must be skipped as standalone.",
  "skills": [
    { "name": "obsidian-brain", "source": "." }
  ],
  "commands": []
}
EOF
STANDALONE_RC=0
run_sync "$STANDALONE_SKILLS_HOME" "$STANDALONE_MONOREPO" "$SCRATCH_DIR/standalone.stdout" "$SCRATCH_DIR/standalone.stderr" || STANDALONE_RC=$?
assert_eq "plain sync with an obsidian-brain manifest exits 0" "0" "$STANDALONE_RC"
assert_contains "…and says it skipped obsidian-brain as standalone" \
    "SKIP (standalone marketplace: abhattacherjee/obsidian-brain)  obsidian-brain" "$(cat "$SCRATCH_DIR/standalone.stdout")"
assert_eq "…and writes no plugins/obsidian-brain" "ABSENT" \
    "$([[ -e "$STANDALONE_MONOREPO/plugins/obsidian-brain" ]] && echo PRESENT || echo ABSENT)"

# Same shape for git-flow: a plain sync skips it too.
mkdir -p "$STANDALONE_SKILLS_HOME/git-flow"
cat > "$STANDALONE_SKILLS_HOME/git-flow/SKILL.md" <<'GFEOF'
---
name: git-flow
description: Throwaway fixture skill backing a standalone-plugin manifest.
version: 0.1.0
---

# git-flow

Fixture content.
GFEOF
sed 's/obsidian-brain/git-flow/g' "$STANDALONE_SKILLS_HOME/obsidian-brain/plugin-manifest.json" \
    > "$STANDALONE_SKILLS_HOME/git-flow/plugin-manifest.json"
GF_MONOREPO="$SCRATCH_DIR/monorepo-standalone-gf"
mkdir -p "$GF_MONOREPO"
GF_RC=0
run_sync "$STANDALONE_SKILLS_HOME" "$GF_MONOREPO" "$SCRATCH_DIR/standalone-gf.stdout" "$SCRATCH_DIR/standalone-gf.stderr" || GF_RC=$?
assert_eq "plain sync with a git-flow manifest exits 0" "0" "$GF_RC"
assert_contains "…and says it skipped git-flow as standalone" \
    "SKIP (standalone marketplace: abhattacherjee/git-flow)  git-flow" "$(cat "$SCRATCH_DIR/standalone-gf.stdout")"
assert_eq "…and writes no plugins/git-flow" "ABSENT" \
    "$([[ -e "$GF_MONOREPO/plugins/git-flow" ]] && echo PRESENT || echo ABSENT)"

# The regenerated root README carries one install note per standalone plugin,
# generated from STANDALONE_PLUGINS (repo abhattacherjee/<name>, marketplace
# <name>-repo).
for _sp in git-flow obsidian-brain; do
    assert_line_present "the regenerated README has the install note for $_sp" \
        "$_sp is not in this marketplace. It installs from its own: \`/plugin marketplace add abhattacherjee/$_sp\`, then \`/plugin install $_sp@$_sp-repo\`." \
        "$(cat "$MONOREPO_FIXTURE/README.md" 2>/dev/null || true)"
done

for _sp in obsidian-brain git-flow; do
    # A valid-looking build dir, so a missing guard would copy it instead of
    # failing on "build directory not found".
    mkdir -p "$RUN_CWD/build/$_sp/.claude-plugin"
    echo "{\"name\": \"$_sp\", \"version\": \"0.1.0\"}" > "$RUN_CWD/build/$_sp/.claude-plugin/plugin.json"
    _sp_mono="$SCRATCH_DIR/monorepo-addplugin-$_sp"
    mkdir -p "$_sp_mono"
    _sp_rc=0
    run_sync "$SKILLS_HOME_FIXTURE" "$_sp_mono" "$SCRATCH_DIR/addplugin-$_sp.stdout" "$SCRATCH_DIR/addplugin-$_sp.stderr" \
        --add-plugin "$_sp" || _sp_rc=$?
    assert_eq "--add-plugin $_sp exits 1" "1" "$_sp_rc"
    assert_contains "…and names the reason on stderr" \
        "$_sp ships from its own marketplace; not adding it to this monorepo" "$(cat "$SCRATCH_DIR/addplugin-$_sp.stderr")"
    assert_eq "…and creates no plugins/$_sp in the target" "ABSENT" \
        "$([[ -e "$_sp_mono/plugins/$_sp" ]] && echo PRESENT || echo ABSENT)"
    rm -rf "$RUN_CWD/build/$_sp"
done

# Bypass attempts: other spellings of a standalone name, and a build dir with a
# different name whose plugin.json says it is a standalone plugin. Each must
# exit non-zero, write nothing under plugins/, and add no marketplace entry.
_bypass_case() {
    # $1 label, $2 --add-plugin value, $3 build dir (relative to RUN_CWD), $4 plugin.json name
    local label="$1" value="$2" bdir="$3" bname="$4"
    local mono="$SCRATCH_DIR/monorepo-bypass-$label" rc=0
    mkdir -p "$mono/.claude-plugin"
    echo '{"name": "bypass-fixture", "plugins": []}' > "$mono/.claude-plugin/marketplace.json"
    mkdir -p "$RUN_CWD/$bdir/.claude-plugin"
    echo "{\"name\": \"$bname\", \"version\": \"0.1.0\"}" > "$RUN_CWD/$bdir/.claude-plugin/plugin.json"
    run_sync "$SKILLS_HOME_FIXTURE" "$mono" "$SCRATCH_DIR/bypass-$label.stdout" "$SCRATCH_DIR/bypass-$label.stderr" \
        --add-plugin "$value" || rc=$?
    assert_eq "--add-plugin $value ($label) exits 1" "1" "$rc"
    # The fixture home auto-builds its own plugins, so check the names in play,
    # not an empty plugins/ dir.
    assert_eq "…and creates no plugins/ dir for it" "ABSENT" \
        "$([[ -e "$mono/plugins/$value" || -e "$mono/plugins/${value%/}" || -e "$mono/plugins/$(printf %s "$bname" | tr '[:upper:]' '[:lower:]')" ]] && echo PRESENT || echo ABSENT)"
    assert_not_contains "…and adds no standalone marketplace entry" \
        "$bname" "$(cat "$mono/.claude-plugin/marketplace.json")"
    rm -rf "$RUN_CWD/$bdir"
}
_bypass_case trailing-slash "obsidian-brain/" "build/obsidian-brain" "obsidian-brain"
_bypass_case uppercase "Obsidian-Brain" "build/Obsidian-Brain" "obsidian-brain"
_bypass_case renamed-build-dir "ob2" "build/ob2" "obsidian-brain"
_bypass_case renamed-build-dir-mixed-case-name "gf2" "build/gf2" "Git-Flow"

# Positive control: --add-plugin for a non-standalone plugin is not refused.
mkdir -p "$RUN_CWD/build/ordinary-plugin/.claude-plugin"
# A description and a README: catalogue.py (#190) refuses a plugin.json with no
# description (exit 2) and reports a plugin with no README as drift (exit 1).
echo '{"name": "ordinary-plugin", "version": "0.1.0", "description": "fixture"}' > "$RUN_CWD/build/ordinary-plugin/.claude-plugin/plugin.json"
printf '# ordinary-plugin\n' > "$RUN_CWD/build/ordinary-plugin/README.md"
ORD_MONO="$SCRATCH_DIR/monorepo-addplugin-ordinary"
mkdir -p "$ORD_MONO"
ORD_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$ORD_MONO" "$SCRATCH_DIR/addplugin-ord.stdout" "$SCRATCH_DIR/addplugin-ord.stderr" \
    --add-plugin ordinary-plugin || ORD_RC=$?
assert_eq "control: --add-plugin ordinary-plugin exits 0" "0" "$ORD_RC"
# #167: an empty directory is not a plugin-only monorepo, so it is not refused.
# The run also reaches the empty-skill-list printing that defect 5 fixed.
assert_eq "…into an empty directory, which is not plugin-only (#167), with 0 skills listed" "0" \
    "$(printed_skill_count "$(cat "$SCRATCH_DIR/addplugin-ord.stdout")")"
assert_not_contains "…and prints no bare \"  - \" bullet" \
    "$(printf '\n  - \n')" "$(cat "$SCRATCH_DIR/addplugin-ord.stdout")"
assert_eq "control: …and copies plugins/ordinary-plugin" "PRESENT" \
    "$([[ -f "$ORD_MONO/plugins/ordinary-plugin/.claude-plugin/plugin.json" ]] && echo PRESENT || echo ABSENT)"
rm -rf "$RUN_CWD/build/ordinary-plugin"

# ============================================================
# Issue #190 — a plugin-only monorepo is synced: validate, then the catalogue
# ============================================================
#
# The bare top-level skill directories are deleted; skills live under
# plugins/<group>/skills/<name>/. #167 made both scripts refuse such a monorepo
# in every mode, because the old flow found no skills there and still rewrote
# README.md, CHANGELOG.md, the marketplace catalogue and the CI workflow. #190
# replaces that refusal with a plugin-only mode: validate every plugin, then
# catalogue.py writes the README table, marketplace.json and the plugin README
# meta lines. Nothing else is written. --skills, --add and --init are refused.

# The #167 fixture, kept as it was: README with no catalogue markers. The
# later cases also use it, and it is never synced into.
NOSKILL_MONO="$SCRATCH_DIR/monorepo-noskills"
mkdir -p "$NOSKILL_MONO/plugins/pg/.claude-plugin" "$NOSKILL_MONO/plugins/pg/skills/inner" "$NOSKILL_MONO/docs" \
         "$NOSKILL_MONO/.claude-plugin" "$NOSKILL_MONO/.github/workflows"
echo '{"name": "pg", "version": "1.0.0", "description": "fixture"}' > "$NOSKILL_MONO/plugins/pg/.claude-plugin/plugin.json"
printf -- '---\nname: inner\ndescription: Fixture skill inside a plugin. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# inner\n' \
    > "$NOSKILL_MONO/plugins/pg/skills/inner/SKILL.md"
echo "fixture" > "$NOSKILL_MONO/docs/notes.md"
printf '# Fixture monorepo\n\n39 skills in 23 plugins. Deprecated: old-plugin.\n' > "$NOSKILL_MONO/README.md"
printf '# Changelog\n\n## [Unreleased]\n\n- NOSKILL-CHANGELOG-MARKER\n' > "$NOSKILL_MONO/CHANGELOG.md"
echo '{"name": "fixture-marketplace", "plugins": [{"name": "pg", "source": "./plugins/pg"}]}' \
    > "$NOSKILL_MONO/.claude-plugin/marketplace.json"
cp "$REPO_ROOT/.github/workflows/validate-skill.yml" "$NOSKILL_MONO/.github/workflows/validate-skill.yml"
git -C "$NOSKILL_MONO" init -q
NOSKILL_DIGEST="$(tree_digest "$NOSKILL_MONO")"

# PO_BASE: the same plugin-only shape, ready for catalogue.py: README markers and
# an install line, a plugin README that names its skill, and a marketplace
# with an owner and metadata (kept as they are by a sync).
PO_BASE="$SCRATCH_DIR/monorepo-po-base"
cp -R "$NOSKILL_MONO" "$PO_BASE"
printf '# Fixture monorepo\n\nPO-INTRO-MARKER\n\n<!-- catalogue:start -->\n<!-- catalogue:end -->\n\n/plugin install PLUGIN_NAME@fixture-marketplace\n' > "$PO_BASE/README.md"
printf '# pg\n\nThe `inner` skill.\n' > "$PO_BASE/plugins/pg/README.md"
printf '{\n  "name": "fixture-marketplace",\n  "owner": {"name": "Fixture Owner"},\n  "metadata": {"description": "d", "version": "2026.01.01"},\n  "plugins": []\n}\n' \
    > "$PO_BASE/.claude-plugin/marketplace.json"

# po_fixture <name>: a fresh copy of PO_BASE; prints its path.
po_fixture() {
    local d="$SCRATCH_DIR/monorepo-po-$1"
    cp -R "$PO_BASE" "$d"
    printf '%s\n' "$d"
}

# po_sync <fixture> <label> [sync args…]: sets PO_RC, PO_OUT, PO_ERR.
po_sync() {
    local mono="$1" label="$2"
    shift 2
    PO_RC=0
    run_sync "$SKILLS_HOME_FIXTURE" "$mono" "$SCRATCH_DIR/po-$label.stdout" "$SCRATCH_DIR/po-$label.stderr" "$@" || PO_RC=$?
    PO_OUT="$(cat "$SCRATCH_DIR/po-$label.stdout")"
    PO_ERR="$(cat "$SCRATCH_DIR/po-$label.stderr")"
}

PG_ROW='| [pg](./plugins/pg/) | 1.0.0 | 1 | 0 | fixture |'

# 1. Plain sync writes only the catalogue.
PO1="$(po_fixture plain)"
PO1_REST="$(tree_digest_except_catalogue "$PO1")"
po_sync "$PO1" plain
assert_eq "plain sync on a plugin-only monorepo exits 0 (#190)" "0" "$PO_RC"
assert_line_present "…and writes the plugin's row into the README table" "$PG_ROW" "$(cat "$PO1/README.md")"
assert_contains "…and keeps the README text outside the markers" "PO-INTRO-MARKER" "$(cat "$PO1/README.md")"
assert_eq "…and lists the plugin in marketplace.json" "pg ./plugins/pg 1.0.0 fixture" \
    "$(jq -r '.plugins[] | "\(.name) \(.source) \(.version) \(.description)"' "$PO1/.claude-plugin/marketplace.json" 2>/dev/null || echo NOT-JSON)"
assert_eq "…and keeps the marketplace owner and metadata (metadata.version unchanged)" '{"name":"Fixture Owner"} 2026.01.01' \
    "$(jq -c '.owner' "$PO1/.claude-plugin/marketplace.json" 2>/dev/null) $(jq -r '.metadata.version' "$PO1/.claude-plugin/marketplace.json" 2>/dev/null)"
assert_line_present "…and writes the plugin README meta line" '**Version:** 1.0.0 · **1** skill · **0** agents · **0** commands' \
    "$(cat "$PO1/plugins/pg/README.md")"
assert_eq "…and every other file is byte-identical (CHANGELOG, workflow, docs; none created)" "$PO1_REST" "$(tree_digest_except_catalogue "$PO1")"
for _f in scripts CONTRIBUTING.md LICENSE .gitignore .github/PULL_REQUEST_TEMPLATE.md; do
    assert_eq "…and creates no $_f" "ABSENT" "$([[ -e "$PO1/$_f" ]] && echo PRESENT || echo ABSENT)"
done
assert_contains "…and says it validated the plugin" "PASS  plugins/pg" "$PO_OUT"
PO1_ALL="$(tree_digest "$PO1")"
po_sync "$PO1" plain-again
assert_eq "a second plain sync exits 0" "0" "$PO_RC"
assert_eq "…and changes nothing" "$PO1_ALL" "$(tree_digest "$PO1")"

# 2. --dry-run validates and checks, writes nothing.
PO2="$(po_fixture dryrun)"
PO2_ALL="$(tree_digest "$PO2")"
po_sync "$PO2" dryrun --dry-run
assert_eq "--dry-run on a plugin-only monorepo exits 0 (#190)" "0" "$PO_RC"
assert_contains "…and prints the drift catalogue.py --check found" "README.md: row pg: missing" "$PO_OUT"
assert_eq "…and every file is byte-identical" "$PO2_ALL" "$(tree_digest "$PO2")"

# 3. --skills, --add and --init are refused, with nothing written.
_po_refused() {
    local label="$1" want="$2" mono
    shift 2
    mono="$(po_fixture "refuse-$label")"
    local before
    before="$(tree_digest "$mono")"
    po_sync "$mono" "refuse-$label" "$@"
    assert_eq "$label on a plugin-only monorepo exits 1 (#190)" "1" "$PO_RC"
    assert_contains "…$label: says why" "$want" "$PO_ERR"
    assert_eq "…$label: every file is byte-identical" "$before" "$(tree_digest "$mono")"
}
_po_refused skills "--skills: plugin-only monorepo has no top-level skills; edit plugins/<group>/skills/<name>/ and run sync" --skills demo-skill
_po_refused add "--add: plugin-only monorepo has no top-level skills; edit plugins/<group>/skills/<name>/ and run sync" --add demo-skill
_po_refused init "--init: the monorepo is already initialised (it has plugins/)" --init --public
_po_refused init-with-skills "--skills: plugin-only monorepo has no top-level skills" --init --public --skills demo-skill

# 4. A plugin that fails validation blocks every write.
PO4="$(po_fixture invalid)"
mkdir -p "$PO4/plugins/pbad/.claude-plugin" "$PO4/plugins/pbad/skills/nouse"
echo '{"name": "pbad", "version": "1.0.0", "description": "bad fixture"}' > "$PO4/plugins/pbad/.claude-plugin/plugin.json"
printf -- '---\nname: nouse\ndescription: Fixture skill with no trigger list.\nmetadata:\n  version: 1.0.0\n---\n\n# nouse\n' > "$PO4/plugins/pbad/skills/nouse/SKILL.md"
printf '# pbad\n\n`nouse`\n' > "$PO4/plugins/pbad/README.md"
PO4_ALL="$(tree_digest "$PO4")"
po_sync "$PO4" invalid
assert_eq "a plugin that fails validate-plugin.sh stops a plain sync (exit 1)" "1" "$PO_RC"
assert_contains "…and names the plugin" "plugins/pbad" "$PO_ERR"
assert_eq "…and nothing is written" "$PO4_ALL" "$(tree_digest "$PO4")"
po_sync "$PO4" invalid-dry --dry-run
assert_eq "…and stops a --dry-run too" "1" "$PO_RC"
# A plugin directory with no plugin.json fails validation too (never skipped).
PO4B="$(po_fixture stray)"
mkdir -p "$PO4B/plugins/stray/skills"
PO4B_ALL="$(tree_digest "$PO4B")"
po_sync "$PO4B" stray
assert_eq "a plugins/ directory with no plugin.json stops a sync (exit 1)" "1" "$PO_RC"
assert_contains "…and names it" "plugins/stray" "$PO_ERR"
assert_contains "…with validate-plugin.sh's own reason, so validation (not the catalogue) stopped it" \
    ".claude-plugin/plugin.json not found" "$PO_OUT"
assert_eq "…and nothing is written" "$PO4B_ALL" "$(tree_digest "$PO4B")"

# 4b. catalogue.py cannot run (no markers): exit 1, nothing written.
PO4C="$SCRATCH_DIR/monorepo-po-nomarkers"
cp -R "$NOSKILL_MONO" "$PO4C"
PO4C_ALL="$(tree_digest "$PO4C")"
po_sync "$PO4C" nomarkers
assert_eq "a README with no catalogue markers stops a sync (exit 1)" "1" "$PO_RC"
assert_contains "…and says what is missing" "needs exactly one <!-- catalogue:start -->" "$PO_ERR"
assert_eq "…and nothing is written" "$PO4C_ALL" "$(tree_digest "$PO4C")"

# 4c. Drift a write cannot fix (a skill the plugin README does not name): the
# catalogue is written, the run exits 1 and lists what needs a hand edit.
PO4D="$(po_fixture unnamed)"
printf '# pg\n\nNo skill named here.\n' > "$PO4D/plugins/pg/README.md"
po_sync "$PO4D" unnamed
assert_eq "drift that needs a hand edit exits 1" "1" "$PO_RC"
assert_contains "…and says so" "catalogue written; these need a hand edit:" "$PO_ERR"
assert_contains "…naming the drift" "plugins/pg/README.md: does not name skill inner" "$PO_ERR"
assert_line_present "…after writing what it could" "$PG_ROW" "$(cat "$PO4D/README.md")"
po_sync "$PO4D" unnamed-again
assert_eq "the same drift on a second run (catalogue already written) exits 1" "1" "$PO_RC"
assert_not_contains "…and does not claim it wrote the catalogue (F14)" "catalogue written" "$PO_ERR"
assert_contains "…and says nothing needed writing" "the catalogue is up to date; these need a hand edit:" "$PO_ERR"

# 5. --add-plugin copies ./build/<n>/ after validating it, then writes the catalogue.
PO5="$(po_fixture addplugin)"
mkdir -p "$RUN_CWD/build/po-added/.claude-plugin" "$RUN_CWD/build/po-added/skills/added-skill"
echo '{"name": "po-added", "version": "0.2.0", "description": "added fixture"}' > "$RUN_CWD/build/po-added/.claude-plugin/plugin.json"
printf -- '---\nname: added-skill\ndescription: Fixture skill. Use when: testing.\nmetadata:\n  version: 0.2.0\n---\n\n# added-skill\n' \
    > "$RUN_CWD/build/po-added/skills/added-skill/SKILL.md"
printf '# po-added\n\n`added-skill`\n' > "$RUN_CWD/build/po-added/README.md"
po_sync "$PO5" addplugin --add-plugin po-added
assert_eq "--add-plugin on a plugin-only monorepo exits 0 (#190)" "0" "$PO_RC"
assert_file_exists "…and copies the plugin" "$PO5/plugins/po-added/skills/added-skill/SKILL.md"
assert_line_present "…and writes its row" '| [po-added](./plugins/po-added/) | 0.2.0 | 1 | 0 | added fixture |' "$(cat "$PO5/README.md")"
assert_eq "…and its marketplace entry" "0.2.0" \
    "$(jq -r '.plugins[] | select(.name == "po-added") | .version' "$PO5/.claude-plugin/marketplace.json" 2>/dev/null || echo NOT-JSON)"
PO5B="$(po_fixture addplugin-dry)"
PO5B_ALL="$(tree_digest "$PO5B")"
po_sync "$PO5B" addplugin-dry --dry-run --add-plugin po-added
assert_eq "--dry-run --add-plugin exits 0" "0" "$PO_RC"
assert_contains "…and says what it would copy" "WOULD COPY  plugins/po-added/" "$PO_OUT"
assert_eq "…and writes nothing" "$PO5B_ALL" "$(tree_digest "$PO5B")"
# catalogue.py is checked before the copy, so a catalogue that cannot be
# written stops --add-plugin with the build not copied either.
PO5D="$SCRATCH_DIR/monorepo-po-addplugin-nomarkers"
cp -R "$NOSKILL_MONO" "$PO5D"
PO5D_ALL="$(tree_digest "$PO5D")"
po_sync "$PO5D" addplugin-nomarkers --add-plugin po-added
assert_eq "--add-plugin when catalogue.py cannot run exits 1" "1" "$PO_RC"
assert_eq "…and does not copy the plugin (nothing written)" "$PO5D_ALL" "$(tree_digest "$PO5D")"
# F2: the build is checked by catalogue.py (in a staging copy) before it is
# copied, in a real run and in --dry-run.
_po_build_refused() {
    local label="$1" want="$2" mono before
    mono="$(po_fixture "addplugin-$label")"
    before="$(tree_digest "$mono")"
    po_sync "$mono" "addplugin-$label" --add-plugin po-added
    assert_eq "--add-plugin of a build catalogue.py refuses ($label) exits 1" "1" "$PO_RC"
    assert_contains "…$label: says why" "$want" "$PO_ERR"
    assert_eq "…$label: and copies nothing" "$before" "$(tree_digest "$mono")"
    mono="$(po_fixture "addplugin-$label-dry")"
    before="$(tree_digest "$mono")"
    po_sync "$mono" "addplugin-$label-dry" --dry-run --add-plugin po-added
    assert_eq "…$label: --dry-run --add-plugin exits 1 too, not clean" "1" "$PO_RC"
    assert_eq "…$label: --dry-run writes nothing" "$before" "$(tree_digest "$mono")"
}
cp "$RUN_CWD/build/po-added/.claude-plugin/plugin.json" "$SCRATCH_DIR/po-added-plugin.json"
echo '{"name": "po-added", "version": "0.2.0", "description": "a | b"}' > "$RUN_CWD/build/po-added/.claude-plugin/plugin.json"
_po_build_refused pipe "description contains '|'"
cp "$SCRATCH_DIR/po-added-plugin.json" "$RUN_CWD/build/po-added/.claude-plugin/plugin.json"
mv "$RUN_CWD/build/po-added/README.md" "$SCRATCH_DIR/po-added-README.md"
ln -s "$SCRATCH_DIR/po-added-README.md" "$RUN_CWD/build/po-added/README.md"
_po_build_refused symlink "build/po-added holds a symlink"
rm "$RUN_CWD/build/po-added/README.md"; mv "$SCRATCH_DIR/po-added-README.md" "$RUN_CWD/build/po-added/README.md"
echo '{"name": "po-other", "version": "0.2.0", "description": "added fixture"}' > "$RUN_CWD/build/po-added/.claude-plugin/plugin.json"
_po_build_refused name-mismatch "is the po-other plugin, not po-added"
cp "$SCRATCH_DIR/po-added-plugin.json" "$RUN_CWD/build/po-added/.claude-plugin/plugin.json"
# A dry run that adds a good build reports the catalogue the copy would need.
PO5E="$(po_fixture addplugin-dry-drift)"
po_sync "$PO5E" addplugin-dry-drift --dry-run --add-plugin po-added
assert_contains "--dry-run --add-plugin checks the catalogue with the build in it" "README.md: row po-added: missing" "$PO_OUT"
printf -- '---\nname: added-skill\ndescription: No trigger list.\nmetadata:\n  version: 0.2.0\n---\n\n# added-skill\n' \
    > "$RUN_CWD/build/po-added/skills/added-skill/SKILL.md"
PO5C="$(po_fixture addplugin-bad)"
PO5C_ALL="$(tree_digest "$PO5C")"
po_sync "$PO5C" addplugin-bad --add-plugin po-added
assert_eq "--add-plugin of a build that fails validation exits 1" "1" "$PO_RC"
assert_contains "…and names the build" "build/po-added" "$PO_ERR"
assert_eq "…and writes nothing" "$PO5C_ALL" "$(tree_digest "$PO5C")"
rm -rf "$RUN_CWD/build/po-added"

# 6. --json prints one JSON object on stdout.
PO6="$(po_fixture json)"
po_sync "$PO6" json --json
assert_eq "--json plain sync exits 0" "0" "$PO_RC"
assert_eq "…and stdout is the JSON object: layout, validated, catalogue written" "plugin-only 1 written" \
    "$(jq -r '"\(.layout) \(.validated) \(.catalogue)"' <<< "$PO_OUT" 2>/dev/null || echo NOT-JSON)"
po_sync "$PO6" json-again --json
assert_eq "…a second run reports catalogue clean" "clean" "$(jq -r '.catalogue' <<< "$PO_OUT" 2>/dev/null || echo NOT-JSON)"
PO6T="$(po_fixture json-two)"
mkdir -p "$PO6T/plugins/ph/.claude-plugin" "$PO6T/plugins/ph/skills/hs"
echo '{"name": "ph", "version": "1.0.0", "description": "second fixture"}' > "$PO6T/plugins/ph/.claude-plugin/plugin.json"
printf -- '---\nname: hs\ndescription: Fixture skill. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# hs\n' > "$PO6T/plugins/ph/skills/hs/SKILL.md"
printf '# ph\n\n`hs`\n' > "$PO6T/plugins/ph/README.md"
po_sync "$PO6T" json-two --json
assert_eq "--json counts both plugins it validated (T7)" "0 2" "$PO_RC $(jq -r '.validated' <<< "$PO_OUT" 2>/dev/null || echo NOT-JSON)"
PO6B="$(po_fixture json-dry)"
po_sync "$PO6B" json-dry --json --dry-run
assert_eq "…--dry-run --json on drift reports catalogue drift (exit 0)" "0 drift" \
    "$PO_RC $(jq -r '.catalogue' <<< "$PO_OUT" 2>/dev/null || echo NOT-JSON)"
PO6C="$(po_fixture json-refused)"
po_sync "$PO6C" json-refused --json --init --public
assert_eq "…a refused --json run exits 1 with an error in the JSON" "1 plugin-only" \
    "$PO_RC $(jq -r 'select(.error != null) | .layout' <<< "$PO_OUT" 2>/dev/null || echo NOT-JSON)"
assert_eq "…and catalogue not-run" "not-run" "$(jq -r '.catalogue' <<< "$PO_OUT" 2>/dev/null || echo NOT-JSON)"
# F13: refusals that happen before the plugin-only mode starts still print the JSON object.
PO6D="$(po_fixture json-standalone)"
po_sync "$PO6D" json-standalone --json --add-plugin git-flow
assert_eq "--json --add-plugin of a standalone plugin exits 1 with a JSON error (F13)" "1 not-run" \
    "$PO_RC $(jq -r 'select(.error != null) | .catalogue' <<< "$PO_OUT" 2>/dev/null || echo NOT-JSON)"
# --json is for the plugin-only layout only; anywhere else it is refused up front.
JSON_MIXED="$SCRATCH_DIR/monorepo-json-mixed"
mkdir -p "$JSON_MIXED"
po_sync "$JSON_MIXED" json-mixed --json --skills demo-skill
assert_eq "--json on a monorepo that is not plugin-only exits 1" "1" "$PO_RC"
assert_contains "…and says so" "--json is only supported for a plugin-only monorepo" "$PO_ERR"
assert_eq "…and writes nothing" "" "$(ls -A "$JSON_MIXED")"

# 7. A top-level SYMLINK to a directory that holds a SKILL.md is not a candidate:
# discovery (find -type d) skips symlinks, so this is still plugin-only (#167
# review C-001), and a sync writes only the catalogue.
SYM_MONO="$(po_fixture symlink)"
SYM_EXTERNAL="$SCRATCH_DIR/symlink-external/foo"
mkdir -p "$SYM_EXTERNAL"
printf -- '---\nname: foo\ndescription: External skill reached by a symlink. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# foo\n' \
    > "$SYM_EXTERNAL/SKILL.md"
ln -s "$SYM_EXTERNAL" "$SYM_MONO/foo"
SYM_REST="$(tree_digest_except_catalogue "$SYM_MONO")"
SYM_EXT_DIGEST="$(tree_digest "$SCRATCH_DIR/symlink-external")"
po_sync "$SYM_MONO" symlink
assert_eq "a plugin-only monorepo with a top-level skill symlink syncs as plugin-only (exit 0)" "0" "$PO_RC"
assert_line_present "…and writes the catalogue" "$PG_ROW" "$(cat "$SYM_MONO/README.md")"
assert_eq "…and nothing else" "$SYM_REST" "$(tree_digest_except_catalogue "$SYM_MONO")"
assert_eq "…and the symlinked skill is untouched" "$SYM_EXT_DIGEST" "$(tree_digest "$SCRATCH_DIR/symlink-external")"

# 8. validate-pre-sync.sh on a plugin-only monorepo: every plugin, then catalogue.py --check.
presync_run() {
    local out="$1" err="$2" rc=0
    shift 2
    ( cd "$RUN_CWD"; SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$PRESYNC_SCRIPT" "$@" ) >"$out" 2>"$err" || rc=$?
    return "$rc"
}
PRE_CLEAN="$(po_fixture pre-clean)"
po_sync "$PRE_CLEAN" pre-clean-write
PRE_CLEAN_ALL="$(tree_digest "$PRE_CLEAN")"
PRE_RC=0
presync_run "$SCRATCH_DIR/pre-clean.stdout" "$SCRATCH_DIR/pre-clean.stderr" "$PRE_CLEAN" || PRE_RC=$?
assert_eq "validate-pre-sync.sh on a clean plugin-only monorepo exits 0 (#190)" "0" "$PRE_RC"
assert_contains "…and says it is safe to sync" "Safe to sync" "$(cat "$SCRATCH_DIR/pre-clean.stdout")"
assert_eq "…and changes no file" "$PRE_CLEAN_ALL" "$(tree_digest "$PRE_CLEAN")"
PRE_RC=0
presync_run "$SCRATCH_DIR/pre-cleanj.stdout" "$SCRATCH_DIR/pre-cleanj.stderr" "$PRE_CLEAN" --json || PRE_RC=$?
assert_eq "…--json keeps its shape and adds the layout" "0 plugin-only 1 1 0 clean" \
    "$PRE_RC $(jq -r '"\(.layout) \(.total) \(.pass) \(.fail) \(.catalogue)"' < "$SCRATCH_DIR/pre-cleanj.stdout" 2>/dev/null || echo NOT-JSON)"
PRE_DRIFT="$(po_fixture pre-drift)"
PRE_RC=0
presync_run "$SCRATCH_DIR/pre-drift.stdout" "$SCRATCH_DIR/pre-drift.stderr" "$PRE_DRIFT" || PRE_RC=$?
assert_eq "validate-pre-sync.sh on catalogue drift exits 1" "1" "$PRE_RC"
assert_contains "…and prints the drift line" "README.md: row pg: missing" "$(cat "$SCRATCH_DIR/pre-drift.stdout")"
assert_not_contains "…and never says \"Safe to sync\"" "Safe to sync" "$(cat "$SCRATCH_DIR/pre-drift.stdout")"
# T5: the catalogue is made clean first, so only the failing plugin can make it exit 1.
PRE_INV="$SCRATCH_DIR/monorepo-pre-invalid"
cp -R "$PO4" "$PRE_INV"
python3 "$(dirname "$SYNC_SCRIPT")/catalogue.py" "$PRE_INV" >/dev/null 2>&1 || true
PRE_INV_CHECK=0
python3 "$(dirname "$SYNC_SCRIPT")/catalogue.py" --check "$PRE_INV" >/dev/null 2>&1 || PRE_INV_CHECK=$?
assert_eq "control: that fixture's catalogue is clean" "0" "$PRE_INV_CHECK"
PRE_RC=0
presync_run "$SCRATCH_DIR/pre-invalid.stdout" "$SCRATCH_DIR/pre-invalid.stderr" "$PRE_INV" || PRE_RC=$?
assert_eq "validate-pre-sync.sh with a plugin that fails validation exits 1" "1" "$PRE_RC"
assert_contains "…and names it" "FAIL  plugins/pbad" "$(cat "$SCRATCH_DIR/pre-invalid.stdout")"
assert_contains "…while the catalogue is clean" "catalogue.py --check: clean" "$(cat "$SCRATCH_DIR/pre-invalid.stdout")"
PRE_RC=0
presync_run "$SCRATCH_DIR/pre-nomark.stdout" "$SCRATCH_DIR/pre-nomark.stderr" "$NOSKILL_MONO" || PRE_RC=$?
assert_eq "validate-pre-sync.sh when catalogue.py cannot run (no markers) exits 1" "1" "$PRE_RC"
assert_eq "…the #167 fixture is unchanged" "$NOSKILL_DIGEST" "$(tree_digest "$NOSKILL_MONO")"
PRE_RC=0
presync_run "$SCRATCH_DIR/pre-add.stdout" "$SCRATCH_DIR/pre-add.stderr" --add demo-skill "$PRE_CLEAN" || PRE_RC=$?
assert_eq "validate-pre-sync.sh --add on a plugin-only monorepo is refused (exit 1)" "1" "$PRE_RC"
assert_contains "…and says why" "plugin-only monorepo has no top-level skills" "$(cat "$SCRATCH_DIR/pre-add.stderr")"
assert_eq "…and no validate-pre-sync.sh run changed a file" "$PRE_CLEAN_ALL" "$(tree_digest "$PRE_CLEAN")"

# 9. A missing standalone-plugins.txt stops the sync before anything runs.
NOSTAND_DIR="$SCRATCH_DIR/publish-no-standalone"
cp -R "$(dirname "$(dirname "$SYNC_SCRIPT")")" "$NOSTAND_DIR"
rm "$NOSTAND_DIR/scripts/standalone-plugins.txt"
PO9="$(po_fixture nostandalone)"
PO9_ALL="$(tree_digest "$PO9")"
PO_RC=0
( cd "$RUN_CWD"; PATH="$GH_SHIM_DIR:$PATH" SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$NOSTAND_DIR/scripts/sync-monorepo.sh" --github-user harness-fixture-user "$PO9" ) \
    >"$SCRATCH_DIR/po-nostand.stdout" 2>"$SCRATCH_DIR/po-nostand.stderr" || PO_RC=$?
assert_eq "sync-monorepo.sh with no standalone-plugins.txt exits 1" "1" "$PO_RC"
assert_contains "…and names the file" "standalone-plugins.txt" "$(cat "$SCRATCH_DIR/po-nostand.stderr")"
# catalogue.py would also stop on the missing file; this pins the earlier stop
# in sync-monorepo.sh itself, before the plugin-only mode starts.
assert_eq "…and stops before the plugin-only mode starts (stdout empty)" "" "$(cat "$SCRATCH_DIR/po-nostand.stdout")"
assert_eq "…and writes nothing" "$PO9_ALL" "$(tree_digest "$PO9")"

# F1: an unreadable standalone-plugins.txt is an error, never an empty list.
UNREAD_DIR="$SCRATCH_DIR/publish-unreadable-standalone"
cp -R "$(dirname "$(dirname "$SYNC_SCRIPT")")" "$UNREAD_DIR"
chmod 000 "$UNREAD_DIR/scripts/standalone-plugins.txt"
_unread_case() {
    local label="$1" mono before rc=0
    shift
    mono="$(po_fixture "unread-$label")"
    # A new, empty monorepo: the old code went on with an empty list there and
    # planned the copy of a standalone plugin (exit 0).
    if [[ "$label" == new-* ]]; then
        mono="$SCRATCH_DIR/monorepo-unread-$label-empty"
        mkdir -p "$mono"
    fi
    # A mixed-layout variant (a top-level skill too): there the old code went
    # on with an empty list and planned the copy of a standalone plugin.
    if [[ "$label" == mixed-* ]]; then
        mkdir -p "$mono/mixed-top"
        printf -- '---\nname: mixed-top\ndescription: Fixture top-level skill. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# mixed-top\n' > "$mono/mixed-top/SKILL.md"
        printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$mono/mixed-top/CHANGELOG.md"
    fi
    before="$(tree_digest "$mono")"
    ( cd "$RUN_CWD"; PATH="$GH_SHIM_DIR:$PATH" SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$UNREAD_DIR/scripts/sync-monorepo.sh" --github-user harness-fixture-user "$@" "$mono" ) \
        >"$SCRATCH_DIR/unread-$label.stdout" 2>"$SCRATCH_DIR/unread-$label.stderr" || rc=$?
    assert_eq "an unreadable standalone-plugins.txt stops sync $label (exit 1, F1)" "1" "$rc"
    assert_contains "…$label: names the file" "standalone-plugins.txt" "$(cat "$SCRATCH_DIR/unread-$label.stderr")"
    assert_eq "…$label: writes nothing" "$before" "$(tree_digest "$mono")"
}
mkdir -p "$RUN_CWD/build/git-flow/.claude-plugin" "$RUN_CWD/build/git-flow/skills/gf"
echo '{"name": "git-flow", "version": "1.0.0", "description": "standalone fixture"}' > "$RUN_CWD/build/git-flow/.claude-plugin/plugin.json"
printf -- '---\nname: gf\ndescription: Fixture skill. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# gf\n' > "$RUN_CWD/build/git-flow/skills/gf/SKILL.md"
printf '# git-flow\n\n`gf`\n' > "$RUN_CWD/build/git-flow/README.md"
_unread_case plain
_unread_case add-plugin-git-flow-dry --dry-run --add-plugin git-flow
_unread_case add-plugin-git-flow --add-plugin git-flow
_unread_case mixed-add-plugin-git-flow-dry --dry-run --add-plugin git-flow
_unread_case new-add-plugin-git-flow-dry --dry-run --add-plugin git-flow
_unread_case json --json
rm -rf "$RUN_CWD/build/git-flow"
assert_eq "…--json: still prints the JSON error object (F13)" "not-run" \
    "$(jq -r 'select(.error != null) | .catalogue' < "$SCRATCH_DIR/unread-json.stdout" 2>/dev/null || echo NOT-JSON)"
UNREAD_PRE_RC=0
( cd "$RUN_CWD"; SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$UNREAD_DIR/scripts/validate-pre-sync.sh" "$PRE_CLEAN" ) \
    >"$SCRATCH_DIR/unread-pre.stdout" 2>"$SCRATCH_DIR/unread-pre.stderr" || UNREAD_PRE_RC=$?
assert_eq "validate-pre-sync.sh with an unreadable standalone-plugins.txt exits 1" "1" "$UNREAD_PRE_RC"
assert_contains "…and names the file" "standalone-plugins.txt" "$(cat "$SCRATCH_DIR/unread-pre.stderr")"
chmod 644 "$UNREAD_DIR/scripts/standalone-plugins.txt"

# C-002: a CRLF standalone list is read the same way catalogue.py reads it.
CRLF_DIR="$SCRATCH_DIR/publish-crlf-standalone"
cp -R "$(dirname "$(dirname "$SYNC_SCRIPT")")" "$CRLF_DIR"
printf '# Standalone plugins\r\ngit-flow\r\n  obsidian-brain  \r\n' > "$CRLF_DIR/scripts/standalone-plugins.txt"
mkdir -p "$RUN_CWD/build/git-flow/.claude-plugin"
echo '{"name": "git-flow", "version": "1.0.0", "description": "standalone fixture"}' > "$RUN_CWD/build/git-flow/.claude-plugin/plugin.json"
CRLF_MONO="$SCRATCH_DIR/monorepo-crlf-empty"
mkdir -p "$CRLF_MONO"
CRLF_RC=0
( cd "$RUN_CWD"; PATH="$GH_SHIM_DIR:$PATH" SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$CRLF_DIR/scripts/sync-monorepo.sh" --github-user harness-fixture-user --dry-run --add-plugin git-flow "$CRLF_MONO" ) \
    >"$SCRATCH_DIR/crlf.stdout" 2>"$SCRATCH_DIR/crlf.stderr" || CRLF_RC=$?
assert_eq "a CRLF standalone list still refuses --add-plugin git-flow (exit 1, C-002)" "1" "$CRLF_RC"
assert_contains "…as a standalone plugin" "git-flow ships from its own marketplace" "$(cat "$SCRATCH_DIR/crlf.stderr")"
printf 'git-flow # ships elsewhere\n' > "$CRLF_DIR/scripts/standalone-plugins.txt"
BADLINE_RC=0
( cd "$RUN_CWD"; PATH="$GH_SHIM_DIR:$PATH" SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$CRLF_DIR/scripts/sync-monorepo.sh" --github-user harness-fixture-user --dry-run "$CRLF_MONO" ) \
    >"$SCRATCH_DIR/badline.stdout" 2>"$SCRATCH_DIR/badline.stderr" || BADLINE_RC=$?
assert_eq "a standalone list line that is not one plugin name stops the sync (exit 1)" "1" "$BADLINE_RC"
assert_contains "…naming the line" "line 1: 'git-flow # ships elsewhere' is not a plugin name" "$(cat "$SCRATCH_DIR/badline.stderr")"
rm -rf "$RUN_CWD/build/git-flow"

# X-001: --add-plugin never writes through a symlink. A plugins/<name> (or the
# --add-plugin destination) that is a symlink to a directory outside the repo
# is refused before anything is copied, in plugin-only and mixed layouts, in a
# real run and in --dry-run; the outside directory is left byte-identical.
mkdir -p "$RUN_CWD/build/po-added/.claude-plugin" "$RUN_CWD/build/po-added/skills/added-skill"
echo '{"name": "po-added", "version": "0.2.0", "description": "added fixture"}' > "$RUN_CWD/build/po-added/.claude-plugin/plugin.json"
printf -- '---\nname: added-skill\ndescription: Fixture skill. Use when: testing.\nmetadata:\n  version: 0.2.0\n---\n\n# added-skill\n' > "$RUN_CWD/build/po-added/skills/added-skill/SKILL.md"
printf '# po-added\n\n`added-skill`\n' > "$RUN_CWD/build/po-added/README.md"
_decoy_case() {
    local label="$1" layout="$2" link="$3" mono decoy before_mono before_decoy rc=0
    shift 3
    mono="$(po_fixture "decoy-$label")"
    if [[ "$layout" == mixed ]]; then
        mkdir -p "$mono/mixed-top"
        printf -- '---\nname: mixed-top\ndescription: Fixture top-level skill. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# mixed-top\n' > "$mono/mixed-top/SKILL.md"
        printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$mono/mixed-top/CHANGELOG.md"
    fi
    decoy="$SCRATCH_DIR/decoy-$label"
    mkdir -p "$decoy/sub"
    echo "SENTINEL" > "$decoy/SENTINEL.txt"; echo "x" > "$decoy/sub/keep.txt"
    ln -s "$decoy" "$mono/plugins/$link"
    before_mono="$(tree_digest "$mono")"; before_decoy="$(tree_digest "$decoy")"
    po_sync "$mono" "decoy-$label" "$@"
    assert_eq "a symlinked plugins/$link stops the sync ($label, exit 1, X-001)" "1" "$PO_RC"
    assert_contains "…$label: says why" "plugins/$link is a symlink; refusing to write through it" "$PO_ERR"
    assert_eq "…$label: the directory behind the link is byte-identical" "$before_decoy" "$(tree_digest "$decoy")"
    assert_eq "…$label: the monorepo is byte-identical" "$before_mono" "$(tree_digest "$mono")"
}
_decoy_case po-dest-dry plugin-only po-added --dry-run --add-plugin po-added
_decoy_case po-dest plugin-only po-added --add-plugin po-added
_decoy_case po-other-dry plugin-only other --dry-run --add-plugin po-added
_decoy_case mixed-dest-dry mixed po-added --dry-run --add-plugin po-added
_decoy_case mixed-dest mixed po-added --add-plugin po-added
_decoy_case mixed-other mixed other --add-plugin po-added
# Preview also refuses a link inside an existing plugin.
PO_DEEP="$(po_fixture deep-link)"
DEEP_DECOY="$SCRATCH_DIR/decoy-deep"; mkdir -p "$DEEP_DECOY"; echo SENTINEL > "$DEEP_DECOY/SENTINEL.txt"
ln -s "$DEEP_DECOY" "$PO_DEEP/plugins/pg/linked"
PO_DEEP_ALL="$(tree_digest "$PO_DEEP")"; DEEP_DECOY_ALL="$(tree_digest "$DEEP_DECOY")"
po_sync "$PO_DEEP" deep-link --dry-run --add-plugin po-added
assert_eq "a symlink inside a plugin stops --dry-run --add-plugin (exit 1)" "1" "$PO_RC"
assert_contains "…and identifies the linked entry" "plugins/pg/linked is a symlink" "$PO_ERR"
assert_eq "…and the directory behind it is byte-identical" "$DEEP_DECOY_ALL" "$(tree_digest "$DEEP_DECOY")"
assert_eq "…and so is the monorepo" "$PO_DEEP_ALL" "$(tree_digest "$PO_DEEP")"
# A symlinked plugins/<standalone> is skipped by catalogue.py, so the mixed
# layout's own check at the start is what stops it.
_decoy_case mixed-standalone mixed git-flow --dry-run
# The build directory itself may not be a symlink either.
BUILD_REAL="$SCRATCH_DIR/build-real-po-linked"
cp -R "$RUN_CWD/build/po-added" "$BUILD_REAL"
ln -s "$BUILD_REAL" "$RUN_CWD/build/po-linked"
echo '{"name": "po-linked", "version": "0.2.0", "description": "linked fixture"}' > "$BUILD_REAL/.claude-plugin/plugin.json"
PO_LB="$(po_fixture linked-build)"; PO_LB_ALL="$(tree_digest "$PO_LB")"
po_sync "$PO_LB" linked-build --add-plugin po-linked
assert_eq "a symlinked ./build/<name> is refused (exit 1)" "1" "$PO_RC"
assert_contains "…and says why" "build/po-linked is a symlink; refusing to copy through it" "$PO_ERR"
assert_eq "…and writes nothing" "$PO_LB_ALL" "$(tree_digest "$PO_LB")"
rm "$RUN_CWD/build/po-linked"
rm -rf "$RUN_CWD/build/po-added"

# F11: a catalogue.py that crashes (exit 1 with a traceback) is "cannot run", not drift.
CRASH_DIR="$SCRATCH_DIR/publish-crashing-catalogue"
cp -R "$(dirname "$(dirname "$SYNC_SCRIPT")")" "$CRASH_DIR"
printf 'import no_such_module_for_190\n' > "$CRASH_DIR/scripts/catalogue.py"
PO11="$(po_fixture crash)"
PO11_ALL="$(tree_digest "$PO11")"
_crash_sync() {
    local label="$1" rc=0
    shift
    ( cd "$RUN_CWD"; PATH="$GH_SHIM_DIR:$PATH" SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$CRASH_DIR/scripts/sync-monorepo.sh" --github-user harness-fixture-user "$@" "$PO11" ) \
        >"$SCRATCH_DIR/crash-$label.stdout" 2>"$SCRATCH_DIR/crash-$label.stderr" || rc=$?
    CRASH_RC=$rc
}
_crash_sync dry --dry-run
assert_eq "--dry-run with a crashing catalogue.py exits 1, not 0 (F11)" "1" "$CRASH_RC"
assert_contains "…and says catalogue.py cannot run" "catalogue.py cannot run" "$(cat "$SCRATCH_DIR/crash-dry.stderr")"
_crash_sync plain
assert_eq "a plain sync with a crashing catalogue.py exits 1" "1" "$CRASH_RC"
assert_not_contains "…and does not report it as drift" "need a hand edit" "$(cat "$SCRATCH_DIR/crash-plain.stderr")"
assert_eq "…and writes nothing" "$PO11_ALL" "$(tree_digest "$PO11")"
CRASH_PRE_RC=0
( cd "$RUN_CWD"; SKILLS_HOME="$SKILLS_HOME_FIXTURE" "$CRASH_DIR/scripts/validate-pre-sync.sh" --json "$PRE_CLEAN" ) \
    >"$SCRATCH_DIR/crash-pre.stdout" 2>"$SCRATCH_DIR/crash-pre.stderr" || CRASH_PRE_RC=$?
assert_eq "validate-pre-sync.sh with a crashing catalogue.py: exit 1, catalogue error" "1 error" \
    "$CRASH_PRE_RC $(jq -r '.catalogue' < "$SCRATCH_DIR/crash-pre.stdout" 2>/dev/null || echo NOT-JSON)"

# Controls: the plugin-only rule is about layout, not about whether skills were named.
# A new empty directory with --skills still runs (a consumer monorepo built this way).
NOSKILL_NAMED_MONO="$SCRATCH_DIR/monorepo-noskills-named"
mkdir -p "$NOSKILL_NAMED_MONO"
NOSKILL_NAMED_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$NOSKILL_NAMED_MONO" "$SCRATCH_DIR/noskill-named.stdout" "$SCRATCH_DIR/noskill-named.stderr" \
    --skills demo-skill || NOSKILL_NAMED_RC=$?
assert_eq "control: --skills demo-skill into an empty directory still runs" "0" "$NOSKILL_NAMED_RC"
assert_not_contains "…and is not refused" "plugin-only monorepo" "$(cat "$SCRATCH_DIR/noskill-named.stderr")"
assert_file_exists "…and writes the skill at the top level" "$NOSKILL_NAMED_MONO/demo-skill/SKILL.md"
# The CONTRIBUTING.md it writes must describe that layout, not plugins/ only.
assert_contains "…and its CONTRIBUTING.md says to add a skill at the repo root" \
    'Create a new directory at the repo root (e.g., `my-skill/`)' "$(cat "$NOSKILL_NAMED_MONO/CONTRIBUTING.md" 2>/dev/null || true)"
assert_contains "…and where a plugin skill goes" \
    'A skill that ships inside a plugin goes at `plugins/<plugin>/skills/<name>/` instead' "$(cat "$NOSKILL_NAMED_MONO/CONTRIBUTING.md" 2>/dev/null || true)"

# A monorepo with a top-level skill AND plugins/ is not plugin-only: discovery runs.
MIXED_MONO="$SCRATCH_DIR/monorepo-mixed"
mkdir -p "$MIXED_MONO/plugins/pg/.claude-plugin" "$MIXED_MONO/mixed-top"
echo '{"name": "pg", "version": "1.0.0", "description": "fixture"}' > "$MIXED_MONO/plugins/pg/.claude-plugin/plugin.json"
printf '# pg\n' > "$MIXED_MONO/plugins/pg/README.md"
printf -- '---\nname: mixed-top\ndescription: Fixture top-level skill. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# mixed-top\n' \
    > "$MIXED_MONO/mixed-top/SKILL.md"
printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$MIXED_MONO/mixed-top/CHANGELOG.md"
MIXED_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MIXED_MONO" "$SCRATCH_DIR/mixed.stdout" "$SCRATCH_DIR/mixed.stderr" --dry-run || MIXED_RC=$?
assert_eq "control: discovery on a monorepo with a top-level skill and plugins/ runs" "0" "$MIXED_RC"
assert_line_present "…and lists the top-level skill" "  - mixed-top" "$(cat "$SCRATCH_DIR/mixed.stdout")"

# Mixed layout: marketplace.json is written by catalogue.py now. The old
# string-built JSON broke on a description holding a quote or a backslash.
MIXED_Q="$SCRATCH_DIR/monorepo-mixed-quotes"
cp -R "$MIXED_MONO" "$MIXED_Q"
python3 -c 'import json,sys; json.dump({"name": "pg", "version": "1.0.0", "description": "Say \"hi\" to C:\\dir."}, open(sys.argv[1], "w"))' \
    "$MIXED_Q/plugins/pg/.claude-plugin/plugin.json"
MIXED_Q_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MIXED_Q" "$SCRATCH_DIR/mixed-q.stdout" "$SCRATCH_DIR/mixed-q.stderr" || MIXED_Q_RC=$?
assert_eq "mixed-layout sync with a quote and a backslash in a plugin description exits 0" "0" "$MIXED_Q_RC"
assert_eq "…and marketplace.json is valid JSON holding that description" 'Say "hi" to C:\dir.' \
    "$(jq -r '.plugins[] | select(.name == "pg") | .description' "$MIXED_Q/.claude-plugin/marketplace.json" 2>/dev/null || echo NOT-JSON)"
assert_contains "…and the README plugin table sits between the catalogue markers" \
    "$(printf '<!-- catalogue:start -->\n| Plugin | Version | Skills | Commands | Description |')" "$(cat "$MIXED_Q/README.md" 2>/dev/null || true)"
assert_file_exists "…and catalogue.py is copied into the monorepo's scripts/" "$MIXED_Q/scripts/catalogue.py"
assert_file_exists "…with standalone-plugins.txt beside it" "$MIXED_Q/scripts/standalone-plugins.txt"
MIXED_Q_CHECK_RC=0
python3 "$MIXED_Q/scripts/catalogue.py" --check "$MIXED_Q" >"$SCRATCH_DIR/mixed-q-check.out" 2>&1 || MIXED_Q_CHECK_RC=$?
assert_eq "…and the copied catalogue.py --check is clean on the result" "0" "$MIXED_Q_CHECK_RC"
assert_contains "…and the synced workflow runs the catalogue check only when plugins/ exists (F15)" \
    'if [ -d plugins ]; then python3 scripts/catalogue.py --check .; fi' "$(cat "$MIXED_Q/.github/workflows/validate-skill.yml" 2>/dev/null || true)"

# F3: in a mixed layout a plugin catalogue.py refuses stops the sync before its
# first write, in a real run and in --dry-run.
MIXED_BAD="$SCRATCH_DIR/monorepo-mixed-badplugin"
cp -R "$MIXED_MONO" "$MIXED_BAD"
echo '{"name": "pg", "version": "1.0.0", "description": "a | b"}' > "$MIXED_BAD/plugins/pg/.claude-plugin/plugin.json"
MIXED_BAD_ALL="$(tree_digest "$MIXED_BAD")"
for _mb in dry plain; do
    MIXED_BAD_RC=0
    if [[ "$_mb" == dry ]]; then _mb_args=(--dry-run); else _mb_args=(); fi
    run_sync "$SKILLS_HOME_FIXTURE" "$MIXED_BAD" "$SCRATCH_DIR/mixed-bad-$_mb.stdout" "$SCRATCH_DIR/mixed-bad-$_mb.stderr" ${_mb_args[@]+"${_mb_args[@]}"} || MIXED_BAD_RC=$?
    assert_eq "mixed layout ($_mb) with a plugin catalogue.py refuses exits 1 (F3)" "1" "$MIXED_BAD_RC"
    assert_contains "…$_mb: says why" "description contains '|'" "$(cat "$SCRATCH_DIR/mixed-bad-$_mb.stderr")"
    assert_eq "…$_mb: and nothing was written" "$MIXED_BAD_ALL" "$(tree_digest "$MIXED_BAD")"
done

# X-002: a malformed marketplace.json in a mixed layout stops the sync before
# its first write, in a real run and in --dry-run.
MIXED_BADM="$SCRATCH_DIR/monorepo-mixed-badmarket"
cp -R "$MIXED_MONO" "$MIXED_BADM"
mkdir -p "$MIXED_BADM/.claude-plugin"
printf '{\n' > "$MIXED_BADM/.claude-plugin/marketplace.json"
MIXED_BADM_ALL="$(tree_digest "$MIXED_BADM")"
for _mb in dry plain; do
    MIXED_BADM_RC=0
    if [[ "$_mb" == dry ]]; then _mb_args=(--dry-run); else _mb_args=(); fi
    run_sync "$SKILLS_HOME_FIXTURE" "$MIXED_BADM" "$SCRATCH_DIR/mixed-badm-$_mb.stdout" "$SCRATCH_DIR/mixed-badm-$_mb.stderr" ${_mb_args[@]+"${_mb_args[@]}"} || MIXED_BADM_RC=$?
    assert_eq "mixed layout ($_mb) with a malformed marketplace.json exits 1 (X-002)" "1" "$MIXED_BADM_RC"
    assert_contains "…$_mb: names the file" ".claude-plugin/marketplace.json" "$(cat "$SCRATCH_DIR/mixed-badm-$_mb.stderr")"
    assert_eq "…$_mb: and nothing was written" "$MIXED_BADM_ALL" "$(tree_digest "$MIXED_BADM")"
done

# F3: catalogue drift that needs a hand edit does not hide a REFUSED skill (exit 3).
REF_HOME="$SCRATCH_DIR/skills-home-refused-cat"
REF_MONO="$SCRATCH_DIR/monorepo-refused-cat"
mkdir -p "$REF_HOME/rs" "$REF_MONO/rs" "$REF_MONO/plugins/pg/.claude-plugin"
printf -- '---\nname: rs\ndescription: Stale local copy. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# rs\n' > "$REF_HOME/rs/SKILL.md"
printf -- '---\nname: rs\ndescription: Newer in-repo copy. Use when: testing.\nmetadata:\n  version: 2.0.0\n---\n\n# rs\n' > "$REF_MONO/rs/SKILL.md"
printf '# Changelog\n\n## [2.0.0] - 2026-01-01\n\n- Newer.\n' > "$REF_MONO/rs/CHANGELOG.md"
echo '{"name": "pg", "version": "1.0.0", "description": "fixture"}' > "$REF_MONO/plugins/pg/.claude-plugin/plugin.json"
REF_RC=0
run_sync "$REF_HOME" "$REF_MONO" "$SCRATCH_DIR/refused-cat.stdout" "$SCRATCH_DIR/refused-cat.stderr" || REF_RC=$?
assert_eq "a refused skill and catalogue hand-edit drift together exit 3, not 1" "3" "$REF_RC"
assert_contains "…and the REFUSED summary prints" "REFUSED 1 skill(s)" "$(cat "$SCRATCH_DIR/refused-cat.stdout")"
assert_contains "…and so does the catalogue drift" "plugins/pg/README.md: missing" "$(cat "$SCRATCH_DIR/refused-cat.stderr")"
# A catalogue failure in the mixed layout is not swallowed: a plugin with no
# README is drift catalogue.py cannot fix, so the sync exits 1 and says so.
MIXED_NR="$SCRATCH_DIR/monorepo-mixed-noreadme"
cp -R "$MIXED_MONO" "$MIXED_NR"
rm "$MIXED_NR/plugins/pg/README.md"
MIXED_NR_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MIXED_NR" "$SCRATCH_DIR/mixed-nr.stdout" "$SCRATCH_DIR/mixed-nr.stderr" || MIXED_NR_RC=$?
assert_eq "mixed-layout sync with a plugin that has no README exits 1" "1" "$MIXED_NR_RC"
assert_contains "…and says the catalogue was written but needs a hand edit" "catalogue written; these need a hand edit:" "$(cat "$SCRATCH_DIR/mixed-nr.stderr")"
assert_contains "…and names it as needing a hand edit" "plugins/pg/README.md: missing" "$(cat "$SCRATCH_DIR/mixed-nr.stderr")"
# …and a catalogue that cannot run (a plugin.json with no description) is exit 1 too.
MIXED_ND="$SCRATCH_DIR/monorepo-mixed-nodesc"
cp -R "$MIXED_MONO" "$MIXED_ND"
echo '{"name": "pg", "version": "1.0.0"}' > "$MIXED_ND/plugins/pg/.claude-plugin/plugin.json"
MIXED_ND_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$MIXED_ND" "$SCRATCH_DIR/mixed-nd.stdout" "$SCRATCH_DIR/mixed-nd.stderr" || MIXED_ND_RC=$?
assert_eq "mixed-layout sync when catalogue.py cannot run exits 1" "1" "$MIXED_ND_RC"
assert_contains "…and says why" "'description' missing or empty" "$(cat "$SCRATCH_DIR/mixed-nd.stderr")"

# --init with no skill named: there is no default set any more (the old one named
# deleted skills). Refused before the directory is created.
INIT_NEW_MONO="$SCRATCH_DIR/monorepo-init-new"
INIT_NEW_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$INIT_NEW_MONO" "$SCRATCH_DIR/init-new.stdout" "$SCRATCH_DIR/init-new.stderr" --init --public || INIT_NEW_RC=$?
assert_eq "--init with no --skills or --add exits 1" "1" "$INIT_NEW_RC"
assert_contains "…and says to name the skills" "--init needs the skills to publish, named with --skills or --add" "$(cat "$SCRATCH_DIR/init-new.stderr")"
assert_eq "…and does not create the directory" "ABSENT" "$([[ -e "$INIT_NEW_MONO" ]] && echo PRESENT || echo ABSENT)"
NODIR_RC=0
run_sync "$SKILLS_HOME_FIXTURE" "$INIT_NEW_MONO" "$SCRATCH_DIR/nodir.stdout" "$SCRATCH_DIR/nodir.stderr" || NODIR_RC=$?
assert_eq "a monorepo directory that does not exist, with no skill named, exits 1" "1" "$NODIR_RC"
assert_eq "…and is not created" "ABSENT" "$([[ -e "$INIT_NEW_MONO" ]] && echo PRESENT || echo ABSENT)"

# Controls: validate-pre-sync.sh on layouts that are not plugin-only.
MIXED_PRE_RC=0
presync_run "$SCRATCH_DIR/mixed-pre.stdout" "$SCRATCH_DIR/mixed-pre.stderr" "$MIXED_MONO" || MIXED_PRE_RC=$?
assert_eq "control: validate-pre-sync.sh on a monorepo with a top-level skill and plugins/ passes" "0" "$MIXED_PRE_RC"
assert_contains "…and checks the top-level skill" "PASS  mixed-top v1.0.0" "$(cat "$SCRATCH_DIR/mixed-pre.stdout")"
EMPTY_PRE_MONO="$SCRATCH_DIR/monorepo-presync-empty"
mkdir -p "$EMPTY_PRE_MONO"
EMPTY_PRE_RC=0
presync_run "$SCRATCH_DIR/empty-pre.stdout" "$SCRATCH_DIR/empty-pre.stderr" --add no-such-skill "$EMPTY_PRE_MONO" || EMPTY_PRE_RC=$?
assert_eq "control: --add of an unresolvable name into an empty directory reports, as its help says (rc 0)" "0" "$EMPTY_PRE_RC"
assert_not_contains "…and is not refused as plugin-only" "plugin-only monorepo" "$(cat "$SCRATCH_DIR/empty-pre.stderr")"

# prepare-plugin.sh fails closed on a plugin that fails validate-plugin.sh (#167).
# It used to run the validator with `|| true`, print "Plugin assembled" and exit 0.
mkdir -p "$PREPARE_FIXTURE_DIR/validate-good" "$PREPARE_FIXTURE_DIR/validate-bad"
printf -- '---\nname: validate-good\ndescription: Fixture skill that passes validate-skill.sh. Use when: testing prepare-plugin.sh validation.\nmetadata:\n  version: 0.1.0\n---\n\n# validate-good\n' \
    > "$PREPARE_FIXTURE_DIR/validate-good/SKILL.md"
printf -- '---\nname: validate-bad\ndescription: Fixture skill with no trigger list.\nversion: 0.1.0\n---\n\n# validate-bad\n' \
    > "$PREPARE_FIXTURE_DIR/validate-bad/SKILL.md"
for _v in good bad; do
    printf '{"name": "validate-%s", "version": "0.1.0", "description": "Fixture plugin for prepare-plugin.sh validation.", "skills": [{"name": "validate-%s", "source": "."}], "commands": []}\n' \
        "$_v" "$_v" > "$PREPARE_FIXTURE_DIR/validate-$_v/plugin-manifest.json"
done
_prep_validated() {
    local v="$1" rc=0
    (
        cd "$RUN_CWD"
        env -u SKILL_KIT_NO_PLUGIN_VALIDATION PATH="$GH_SHIM_DIR:$PATH" TMPDIR="$PREPARE_TMPDIR" \
            "$PREPARE_SCRIPT" --output-dir "$PREPARE_OUT_DIR/validate-$v" --github-user harness-fixture-user \
            "$PREPARE_FIXTURE_DIR/validate-$v/plugin-manifest.json"
    ) >"$SCRATCH_DIR/prep-validate-$v.stdout" 2>"$SCRATCH_DIR/prep-validate-$v.stderr" || rc=$?
    return "$rc"
}
PREP_VBAD_RC=0
_prep_validated bad || PREP_VBAD_RC=$?
assert_eq "prepare-plugin.sh exits 1 when the assembled plugin fails validate-plugin.sh (#167)" "1" "$PREP_VBAD_RC"
assert_contains "…and says so" "fails validation (see the FAIL lines above)" "$(cat "$SCRATCH_DIR/prep-validate-bad.stderr")"
assert_not_contains "…and does not print \"Plugin assembled\"" "Plugin assembled" "$(cat "$SCRATCH_DIR/prep-validate-bad.stdout")"
PREP_VGOOD_RC=0
_prep_validated good || PREP_VGOOD_RC=$?
assert_eq "control: prepare-plugin.sh with a valid skill still exits 0 with validation on" "0" "$PREP_VGOOD_RC"
assert_contains "…and ran the validator" "--- Validation ---" "$(cat "$SCRATCH_DIR/prep-validate-good.stdout")"

# release-monorepo.sh counts skills in both layouts (#167)
#
# A top-level <name>/SKILL.md (what sync-monorepo.sh writes into a consumer
# monorepo) and a plugins/<group>/skills/<name>/SKILL.md (this repo) are both
# skills. A plugin skill is listed as <group>:<name>, so two plugins' skills
# with the same short name stay apart. Zero skills is refused: the release used
# to go out with "Skills: 0" and an empty inventory at exit 0.
NOSKILL_REL="$SCRATCH_DIR/release-plugin-only"
mkdir -p "$NOSKILL_REL/plugins/pg/.claude-plugin" "$NOSKILL_REL/plugins/pg/skills/inner" "$NOSKILL_REL/plugins/pg/skills/second" \
         "$NOSKILL_REL/plugins/pg/skills/inner/references/deep/skills/x" "$NOSKILL_REL/plugins/pg/other/y"
printf '%s' "$RELEASE_BASE_CHANGELOG" > "$NOSKILL_REL/CHANGELOG.md"
echo '{"name": "pg", "version": "1.0.0", "description": "fixture"}' > "$NOSKILL_REL/plugins/pg/.claude-plugin/plugin.json"
for _sk in inner second; do
    printf -- '---\nname: %s\ndescription: RELPLUG-%s-MARKER fixture skill. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# %s\n' \
        "$_sk" "$_sk" "$_sk" > "$NOSKILL_REL/plugins/pg/skills/$_sk/SKILL.md"
done
# A SKILL.md nested deeper inside a skill is a reference, not a skill: it must not be counted.
echo "# nested" > "$NOSKILL_REL/plugins/pg/skills/inner/references/deep/skills/x/SKILL.md"
# Same depth as a plugin skill but not under skills/: pins the -path filter.
echo "# not a skill" > "$NOSKILL_REL/plugins/pg/other/y/SKILL.md"
init_release_fixture "$NOSKILL_REL"
NOSKILL_REL_RC=0
run_release "$NOSKILL_REL" "$SCRATCH_DIR/release-plugin-only.stdout" "$SCRATCH_DIR/release-plugin-only.stderr" patch || NOSKILL_REL_RC=$?
assert_line_present "release-monorepo.sh counts the plugin skills, not zero (#167)" \
    "Skills:          2" "$(cat "$SCRATCH_DIR/release-plugin-only.stdout")"
assert_contains "…and lists them in the CHANGELOG inventory as plugin:skill" \
    '- `pg:second` v1.0.0 — RELPLUG-second-MARKER fixture skill.' "$(cat "$NOSKILL_REL/CHANGELOG.md" 2>/dev/null || true)"
assert_not_contains "…without the nested reference SKILL.md" ':x` v' "$(cat "$NOSKILL_REL/CHANGELOG.md" 2>/dev/null || true)"
assert_not_contains "…or a SKILL.md at skill depth outside skills/" ':y` v' "$(cat "$NOSKILL_REL/CHANGELOG.md" 2>/dev/null || true)"

# Both layouts in one monorepo, and the same short name in two plugins.
BOTH_REL="$SCRATCH_DIR/release-both-layouts"
mkdir -p "$BOTH_REL/topskill" "$BOTH_REL/plugins/pa/skills/create" "$BOTH_REL/plugins/pb/skills/create" "$BOTH_REL/docs"
printf '%s' "$RELEASE_BASE_CHANGELOG" > "$BOTH_REL/CHANGELOG.md"
echo "# docs" > "$BOTH_REL/docs/notes.md"
for _p in topskill plugins/pa/skills/create plugins/pb/skills/create; do
    printf -- '---\nname: x\ndescription: RELBOTH fixture skill at %s. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# x\n' \
        "$_p" > "$BOTH_REL/$_p/SKILL.md"
done
init_release_fixture "$BOTH_REL"
run_release "$BOTH_REL" "$SCRATCH_DIR/release-both.stdout" "$SCRATCH_DIR/release-both.stderr" patch || true
BOTH_CL="$(cat "$BOTH_REL/CHANGELOG.md" 2>/dev/null || true)"
assert_line_present "release-monorepo.sh counts top-level and plugin skills together (#167)" \
    "Skills:          3" "$(cat "$SCRATCH_DIR/release-both.stdout")"
assert_contains "…lists the top-level skill by its bare name" '- `topskill` v1.0.0 — RELBOTH fixture skill at topskill.' "$BOTH_CL"
assert_contains "…and the two plugin skills named create apart" '- `pa:create` v1.0.0 — RELBOTH fixture skill at plugins/pa/skills/create.' "$BOTH_CL"
assert_contains "…(the second one)" '- `pb:create` v1.0.0 — RELBOTH fixture skill at plugins/pb/skills/create.' "$BOTH_CL"
assert_contains "…with the count in the inventory heading" "### Skill Inventory (3 skills)" "$BOTH_CL"

# Zero skills: refused before anything is written.
ZERO_REL="$SCRATCH_DIR/release-zero"
mkdir -p "$ZERO_REL/docs" "$ZERO_REL/plugins/pg/.claude-plugin"
printf '%s' "$RELEASE_BASE_CHANGELOG" > "$ZERO_REL/CHANGELOG.md"
echo "# docs" > "$ZERO_REL/docs/notes.md"
echo '{"name": "pg", "version": "1.0.0", "description": "fixture"}' > "$ZERO_REL/plugins/pg/.claude-plugin/plugin.json"
init_release_fixture "$ZERO_REL"
ZERO_REL_RC=0
run_release "$ZERO_REL" "$SCRATCH_DIR/release-zero.stdout" "$SCRATCH_DIR/release-zero.stderr" patch || ZERO_REL_RC=$?
assert_eq "release-monorepo.sh with no skill in either layout exits 1 (#167)" "1" "$ZERO_REL_RC"
assert_contains "…and says why" "no skills found in $ZERO_REL" "$(cat "$SCRATCH_DIR/release-zero.stderr")"
assert_eq "…and leaves CHANGELOG.md alone" "$(printf '%s' "$RELEASE_BASE_CHANGELOG" | shasum)" "$(shasum < "$ZERO_REL/CHANGELOG.md")"
assert_eq "…and creates no tag" "" "$(git -C "$ZERO_REL" tag -l)"

# ============================================================
# Issue #92 — drift checks resolve plugin skills through the manifest source
# ============================================================
#
# prepare-plugin.sh finds a plugin's skills through each skills[] entry's
# "source". The auto-build drift check and the plugin resync used to look the
# skill NAME up as a directory instead (skill_source_dir). When the name and the
# source directory differ, as in custom-statusline's manifest (skill
# install-statusline, source the custom-statusline directory), they found
# nothing and the plugin was never rebuilt or resynced, with no output at all.
#
# Fixture: a manifest in my-statusline/ declaring skill install-statusline with
# source "." (the spec-creator style). Run 1 publishes it. Run 2 edits only
# SKILL.md, which the auto-build drift check reads. Run 3 edits only scripts/
# and CHANGELOG.md, which only the plugin resync reads.
N92_HOME="$SCRATCH_DIR/skills-home-n92"
N92_MONO="$SCRATCH_DIR/monorepo-n92"
N92_SRC="$N92_HOME/my-statusline"
N92_PUB="$N92_MONO/plugins/my-statusline"
mkdir -p "$N92_SRC/scripts" "$N92_MONO"
seed_top_level_skill "$N92_MONO"
printf -- '---\nname: install-statusline\ndescription: Fixture skill whose plugin manifest names it differently from its directory. Use when: testing issue 92.\nmetadata:\n  version: 1.0.0\n---\n\n# install-statusline\n\nFirst body.\n' \
    > "$N92_SRC/SKILL.md"
printf '#!/usr/bin/env bash\necho first\n' > "$N92_SRC/scripts/helper.sh"
printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$N92_SRC/CHANGELOG.md"
cat > "$N92_SRC/plugin-manifest.json" <<'EOF'
{
  "name": "my-statusline",
  "version": "1.0.0",
  "description": "Fixture plugin whose skill name differs from its source directory.",
  "skills": [{"name": "install-statusline", "source": "."}],
  "commands": []
}
EOF
N92_RC=0
run_sync "$N92_HOME" "$N92_MONO" "$SCRATCH_DIR/n92-1.stdout" "$SCRATCH_DIR/n92-1.stderr" || N92_RC=$?
assert_eq "control: first sync of a manifest whose skill name differs from its directory exits 0 (#92)" "0" "$N92_RC"
assert_file_exists "…and publishes the skill under its manifest name" "$N92_PUB/skills/install-statusline/SKILL.md"

# Run 2: SKILL.md only. The edit changes the file's length, so rsync's
# size-and-mtime quick check cannot skip it (see run 13's note above).
printf '\nN92-SKILLMD-EDIT-MARKER, a longer second body.\n' >> "$N92_SRC/SKILL.md"
N92_RC=0
run_sync "$N92_HOME" "$N92_MONO" "$SCRATCH_DIR/n92-2.stdout" "$SCRATCH_DIR/n92-2.stderr" || N92_RC=$?
assert_eq "a SKILL.md edit to a renamed plugin skill syncs at exit 0 (#92)" "0" "$N92_RC"
assert_contains "…and the auto-build drift check rebuilds the plugin" \
    "--- Auto-build plugin: my-statusline ---" "$(cat "$SCRATCH_DIR/n92-2.stdout")"
assert_contains "…so the published SKILL.md holds the edit" \
    "N92-SKILLMD-EDIT-MARKER" "$(cat "$N92_PUB/skills/install-statusline/SKILL.md" 2>/dev/null || true)"

# Runs 3a and 3b: scripts/ only, then CHANGELOG.md only. SKILL.md matches, so
# the auto-build stage does not fire and only the resync can carry these. Two
# runs, because the resync stops checking at the first drift it finds: with
# both edited at once, a broken scripts/ check would hide behind the CHANGELOG
# one (#92 review).
printf '#!/usr/bin/env bash\necho N92-SCRIPT-EDIT-MARKER\n' > "$N92_SRC/scripts/helper.sh"
N92_RC=0
run_sync "$N92_HOME" "$N92_MONO" "$SCRATCH_DIR/n92-3a.stdout" "$SCRATCH_DIR/n92-3a.stderr" || N92_RC=$?
N92_OUT3="$(cat "$SCRATCH_DIR/n92-3a.stdout")"
assert_eq "a scripts/ edit to a renamed plugin skill syncs at exit 0 (#92)" "0" "$N92_RC"
assert_not_contains "…without an auto-build (SKILL.md did not change)" "Auto-build plugin: my-statusline" "$N92_OUT3"
assert_contains "…and the plugin resync picks it up" "--- Plugin resync: my-statusline ---" "$N92_OUT3"
assert_contains "…copying scripts/" "N92-SCRIPT-EDIT-MARKER" \
    "$(cat "$N92_PUB/skills/install-statusline/scripts/helper.sh" 2>/dev/null || true)"
printf '# Changelog\n\n## [1.0.1] - 2026-01-02\n\n- N92-CHANGELOG-EDIT-MARKER.\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$N92_SRC/CHANGELOG.md"
N92_RC=0
run_sync "$N92_HOME" "$N92_MONO" "$SCRATCH_DIR/n92-3b.stdout" "$SCRATCH_DIR/n92-3b.stderr" || N92_RC=$?
N92_OUT3="$(cat "$SCRATCH_DIR/n92-3b.stdout")"
assert_eq "a CHANGELOG-only edit to a renamed plugin skill syncs at exit 0 (#92)" "0" "$N92_RC"
assert_contains "…and the plugin resync picks it up" "--- Plugin resync: my-statusline ---" "$N92_OUT3"
assert_contains "…copying the skill CHANGELOG" "N92-CHANGELOG-EDIT-MARKER" \
    "$(cat "$N92_PUB/skills/install-statusline/CHANGELOG.md" 2>/dev/null || true)"
assert_contains "…and the plugin-root CHANGELOG" "N92-CHANGELOG-EDIT-MARKER" \
    "$(cat "$N92_PUB/CHANGELOG.md" 2>/dev/null || true)"

# Run 4: the reversion guard must see the source directory, not just the skill
# name. The monorepo now holds a top-level my-statusline far newer than the
# local one, so the main loop refuses my-statusline. The plugin is built from
# that same stale directory, so it must be refused too. Before #92 this case
# was safe only because the drift check could not see the plugin at all.
mkdir -p "$N92_MONO/my-statusline"
printf -- '---\nname: my-statusline\ndescription: In-repo copy, far newer than the local one. Use when: testing issue 92.\nmetadata:\n  version: 9.9.9\n---\n\n# my-statusline\n' \
    > "$N92_MONO/my-statusline/SKILL.md"
printf '\nN92-STALE-EDIT-MARKER\n' >> "$N92_SRC/SKILL.md"
N92_RC=0
run_sync "$N92_HOME" "$N92_MONO" "$SCRATCH_DIR/n92-4.stdout" "$SCRATCH_DIR/n92-4.stderr" || N92_RC=$?
N92_OUT4="$(cat "$SCRATCH_DIR/n92-4.stdout")"
assert_eq "a refused source directory exits 3 (#92)" "3" "$N92_RC"
assert_contains "…and the plugin built from it is skipped by the reversion guard" \
    "SKIP (reversion guard)  plugins/my-statusline  —  stale local source for: install-statusline (source my-statusline)" "$N92_OUT4"
assert_contains "…and by the resync" "SKIP (reversion guard)  plugins/my-statusline resync" "$N92_OUT4"
assert_not_contains "…so the stale edit is not published" "N92-STALE-EDIT-MARKER" \
    "$(cat "$N92_PUB/skills/install-statusline/SKILL.md" 2>/dev/null || true)"

# The plugin-root CHANGELOG comes from the manifest's FIRST skill, as
# prepare-plugin.sh builds it. The resync used to take the first skill
# directory by name, so a manifest listing zeta before alpha had alpha's
# CHANGELOG copied over the root one whenever alpha drifted.
N92Z_HOME="$SCRATCH_DIR/skills-home-n92-zeta"
N92Z_MONO="$SCRATCH_DIR/monorepo-n92-zeta"
mkdir -p "$N92Z_HOME/zeta-pack/zeta" "$N92Z_HOME/zeta-pack/alpha" "$N92Z_MONO"
seed_top_level_skill "$N92Z_MONO"
for _z in zeta alpha; do
    printf -- '---\nname: %s\ndescription: Fixture skill in a two-skill plugin. Use when: testing issue 92.\nmetadata:\n  version: 1.0.0\n---\n\n# %s\n' \
        "$_z" "$_z" > "$N92Z_HOME/zeta-pack/$_z/SKILL.md"
    printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- %s first.\n' "$_z" > "$N92Z_HOME/zeta-pack/$_z/CHANGELOG.md"
done
printf '{"name": "zeta-pack", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "zeta", "source": "./zeta"}, {"name": "alpha", "source": "./alpha"}], "commands": []}\n' \
    > "$N92Z_HOME/zeta-pack/plugin-manifest.json"
N92Z_RC=0
run_sync "$N92Z_HOME" "$N92Z_MONO" "$SCRATCH_DIR/n92z-1.stdout" "$SCRATCH_DIR/n92z-1.stderr" || N92Z_RC=$?
assert_eq "control: a two-skill plugin listing zeta first publishes (#92)" "0" "$N92Z_RC"
assert_eq "…with zeta's CHANGELOG as the plugin-root one" \
    "$(cat "$N92Z_HOME/zeta-pack/zeta/CHANGELOG.md")" "$(cat "$N92Z_MONO/plugins/zeta-pack/CHANGELOG.md" 2>/dev/null || true)"
printf '# Changelog\n\n## [1.0.1] - 2026-01-02\n\n- N92-ALPHA-CHANGELOG-MARKER.\n\n## [1.0.0] - 2026-01-01\n\n- alpha first.\n' \
    > "$N92Z_HOME/zeta-pack/alpha/CHANGELOG.md"
N92Z_RC=0
run_sync "$N92Z_HOME" "$N92Z_MONO" "$SCRATCH_DIR/n92z-2.stdout" "$SCRATCH_DIR/n92z-2.stderr" || N92Z_RC=$?
assert_eq "an edit to the second skill's CHANGELOG syncs at exit 0 (#92)" "0" "$N92Z_RC"
assert_contains "…and the resync copies it to that skill" "N92-ALPHA-CHANGELOG-MARKER" \
    "$(cat "$N92Z_MONO/plugins/zeta-pack/skills/alpha/CHANGELOG.md" 2>/dev/null || true)"
assert_eq "…but the plugin-root CHANGELOG stays the first skill's" \
    "$(cat "$N92Z_HOME/zeta-pack/zeta/CHANGELOG.md")" "$(cat "$N92Z_MONO/plugins/zeta-pack/CHANGELOG.md" 2>/dev/null || true)"

# A published plugin whose declared skill source does not resolve is an error,
# before anything is written, in a real run and in --dry-run. Name == directory
# here on purpose: the old lookup by name found ghost/ and compared the plugin
# against it, whatever the manifest said.
N92G_HOME="$SCRATCH_DIR/skills-home-n92-ghost"
N92G_MONO="$SCRATCH_DIR/monorepo-n92-ghost"
mkdir -p "$N92G_HOME/ghost" "$N92G_MONO"
seed_top_level_skill "$N92G_MONO"
printf -- '---\nname: ghost\ndescription: Fixture skill whose manifest source later stops resolving. Use when: testing issue 92.\nmetadata:\n  version: 1.0.0\n---\n\n# ghost\n' \
    > "$N92G_HOME/ghost/SKILL.md"
printf '{"name": "ghost", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "ghost", "source": "."}], "commands": []}\n' \
    > "$N92G_HOME/ghost/plugin-manifest.json"
N92G_RC=0
run_sync "$N92G_HOME" "$N92G_MONO" "$SCRATCH_DIR/n92g-1.stdout" "$SCRATCH_DIR/n92g-1.stderr" || N92G_RC=$?
assert_eq "control: the ghost plugin publishes while its source resolves (#92)" "0" "$N92G_RC"
assert_file_exists "…and is on disk" "$N92G_MONO/plugins/ghost/skills/ghost/SKILL.md"
printf '{"name": "ghost", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "ghost", "source": "./gone"}], "commands": []}\n' \
    > "$N92G_HOME/ghost/plugin-manifest.json"
# An edit to the old source too, so a run that wrongly went on would have
# something to write, and "nothing was written" can fail.
printf '\nN92-GHOST-EDIT, a longer body.\n' >> "$N92G_HOME/ghost/SKILL.md"
N92G_DIGEST="$(tree_digest "$N92G_MONO")"
for _n92 in dry plain; do
    if [[ "$_n92" == dry ]]; then _n92_args=(--dry-run); else _n92_args=(); fi
    N92G_RC=0
    run_sync "$N92G_HOME" "$N92G_MONO" "$SCRATCH_DIR/n92g-$_n92.stdout" "$SCRATCH_DIR/n92g-$_n92.stderr" ${_n92_args[@]+"${_n92_args[@]}"} || N92G_RC=$?
    assert_eq "a published plugin whose skill source does not resolve exits 1 ($_n92, #92)" "1" "$N92G_RC"
    assert_contains "…naming the manifest and the source ($_n92)" \
        "Error: $N92G_HOME/ghost/plugin-manifest.json: skill source ./gone does not resolve" \
        "$(cat "$SCRATCH_DIR/n92g-$_n92.stderr")"
    assert_eq "…and nothing was written ($_n92)" "$N92G_DIGEST" "$(tree_digest "$N92G_MONO")"
done

# ============================================================
# Issue #93 — --skills re-syncs a subset but keeps the full catalogue
# ============================================================
#
# `--skills alpha` used to rebuild the README catalogue from alpha alone: beta
# and gamma stayed on disk but lost their rows, the "N reusable Agent Skills"
# count and their install-all lines, and the README agreed with itself, so
# nothing flagged it. Fixture: three skills synced fully, then alpha edited and
# re-synced on its own. The template's generic install example has a fourth
# 'cp -r "$CCS"/SKILL_NAME' line, so the install-all count
# below matches the three names only.
N93_HOME="$SCRATCH_DIR/skills-home-n93"
N93_MONO="$SCRATCH_DIR/monorepo-n93"
mkdir -p "$N93_MONO"
write_n93_skill() {
    mkdir -p "$N93_HOME/$1"
    printf -- '---\nname: %s\ndescription: %s Use when: testing issue 93.\nmetadata:\n  version: %s\n---\n\n# %s\n' \
        "$1" "$3" "$2" "$1" > "$N93_HOME/$1/SKILL.md"
}
for _s in alpha beta gamma; do write_n93_skill "$_s" 1.0.0 "The $_s fixture skill."; done
N93_RC=0
run_sync "$N93_HOME" "$N93_MONO" "$SCRATCH_DIR/n93-0.stdout" "$SCRATCH_DIR/n93-0.stderr" --add alpha,beta,gamma || N93_RC=$?
assert_eq "control: the three-skill fixture syncs (#93)" "0" "$N93_RC"
N93_RC=0
run_sync "$N93_HOME" "$N93_MONO" "$SCRATCH_DIR/n93-1.stdout" "$SCRATCH_DIR/n93-1.stderr" || N93_RC=$?
assert_eq "control: a full sync of it exits 0 (#93)" "0" "$N93_RC"
N93_README_FULL="$(cat "$N93_MONO/README.md")"
assert_eq "control: the full sync lists 3 catalogue rows" "3" "$(skill_catalog_row_count "$N93_MONO/README.md")"

write_n93_skill alpha 1.1.0 "The alpha fixture skill, N93-ALPHA-EDIT-MARKER."
N93_RC=0
run_sync "$N93_HOME" "$N93_MONO" "$SCRATCH_DIR/n93-2.stdout" "$SCRATCH_DIR/n93-2.stderr" --skills alpha || N93_RC=$?
N93_README="$(cat "$N93_MONO/README.md")"
assert_eq "--skills alpha after a full sync exits 0 (#93)" "0" "$N93_RC"
assert_eq "…and the catalogue still has 3 rows" "3" "$(skill_catalog_row_count "$N93_MONO/README.md")"
assert_contains "…and the count still reads 3" "A curated collection of 3 reusable" "$N93_README"
assert_eq "…and the install-all block still has 3 lines" "3" \
    "$(grep -cE '^cp -r "\$CCS"/(alpha|beta|gamma) ' "$N93_MONO/README.md" || true)"
for _s in beta gamma; do
    assert_eq "…and $_s's row is byte-identical to the full sync's" \
        "$(grep -F "| [$_s](./$_s/) |" <<< "$N93_README_FULL")" "$(grep -F "| [$_s](./$_s/) |" <<< "$N93_README" || true)"
done
assert_line_present "…and alpha's row carries the edit" \
    "| [alpha](./alpha/) | 1.1.0 | The alpha fixture skill, N93-ALPHA-EDIT-MARKER. | — |" "$N93_README"
assert_contains "…in alphabetical order, as a full sync writes it" \
    "$(printf '| [alpha](./alpha/) | 1.1.0 | The alpha fixture skill, N93-ALPHA-EDIT-MARKER. | — |\n| [beta](./beta/)')" "$N93_README"
assert_contains "…and only alpha was synced this run" "Synced 1 skills from local source." \
    "$(cat "$N93_MONO/CHANGELOG.md")"

# The whole README a --skills run writes is the one a full sync writes. Gamma
# sorts last, so a --skills gamma run that kept the order rows were added in
# (gamma, then the others) would differ.
N93_RC=0
run_sync "$N93_HOME" "$N93_MONO" "$SCRATCH_DIR/n93-full2.stdout" "$SCRATCH_DIR/n93-full2.stderr" || N93_RC=$?
assert_eq "control: a full sync after the alpha edit exits 0 (#93)" "0" "$N93_RC"
assert_eq "…and writes the README the --skills alpha run wrote" "$N93_README" "$(cat "$N93_MONO/README.md")"
N93_RC=0
run_sync "$N93_HOME" "$N93_MONO" "$SCRATCH_DIR/n93-gamma.stdout" "$SCRATCH_DIR/n93-gamma.stderr" --skills gamma || N93_RC=$?
assert_eq "--skills gamma exits 0 (#93)" "0" "$N93_RC"
assert_eq "…and writes the same README as a full sync, rows in name order" "$N93_README" "$(cat "$N93_MONO/README.md")"

# --skills with a name that is not on disk: no phantom row or install line, and
# naming nothing real is still refused with exit 1 and no write (#80).
N93_RC=0
run_sync "$N93_HOME" "$N93_MONO" "$SCRATCH_DIR/n93-3.stdout" "$SCRATCH_DIR/n93-3.stderr" --skills alpha,nosuch93 || N93_RC=$?
assert_eq "--skills alpha,nosuch93 still syncs alpha at exit 0 (#93)" "0" "$N93_RC"
assert_eq "…with 3 catalogue rows" "3" "$(skill_catalog_row_count "$N93_MONO/README.md")"
assert_not_contains "…and no row or install line for the missing name" "nosuch93" "$(cat "$N93_MONO/README.md")"
N93_DIGEST="$(tree_digest "$N93_MONO")"
N93_RC=0
run_sync "$N93_HOME" "$N93_MONO" "$SCRATCH_DIR/n93-4.stdout" "$SCRATCH_DIR/n93-4.stderr" --skills nosuch93 || N93_RC=$?
assert_eq "--skills naming only a missing skill is still refused with exit 1 (#93)" "1" "$N93_RC"
assert_eq "…and writes nothing" "$N93_DIGEST" "$(tree_digest "$N93_MONO")"

# ============================================================
# Issue #106 — no <placeholder> prose in generated plugin READMEs
# ============================================================
#
# prepare-plugin.sh copies a few SKILL.md sections (Quick Check or Quick
# Reference, Prerequisites, See Also) into the plugin README. Two defects put
# template text such as https://github.com/<github-user>/<skill-name> there:
#   1. extract_section and extract_headings also matched "## " lines inside
#      fenced code blocks. skill-kit:publish's SKILL.md (was skill-publishing's) shows a "## See Also"
#      template inside a ```markdown block, before its real See Also, so the
#      template and the "### Step 4" block after it became the README's See Also.
#   2. A section whose prose holds a <placeholder> was copied as is.
# A section with a placeholder in its prose is now left out, with a note on
# stderr. Placeholders inside fenced blocks and inline code are legitimate
# (usage lines such as `tool <monorepo-dir>`) and stay.

# (a) skill-kit:publish's own SKILL.md (was skill-publishing's), the case the issue was found on.
mkdir -p "$PREPARE_FIXTURE_DIR/n106pub-plugin"
cp "$REPO_ROOT/plugins/skill-kit/skills/publish/SKILL.md" "$PREPARE_FIXTURE_DIR/n106pub-plugin/SKILL.md"
printf '{"name": "n106pub-plugin", "version": "1.0.0", "description": "Fixture plugin built from skill-kit publish SKILL.md.", "skills": [{"name": "publish", "source": "."}], "commands": []}\n' \
    > "$PREPARE_FIXTURE_DIR/n106pub-plugin/plugin-manifest.json"
# Precondition: the copy still has the shape this case is about, a "## See
# Also" inside a ```markdown block ahead of the real one. If the file ever
# changes, this says so instead of the assertions below passing for nothing.
assert_eq "precondition: skill-kit:publish's SKILL.md has two \"## See Also\" lines" "2" \
    "$(grep -c '^## See Also$' "$PREPARE_FIXTURE_DIR/n106pub-plugin/SKILL.md" || true)"
assert_contains "precondition: …the first inside a \`\`\`markdown block" \
    "$(printf '```markdown\n## See Also')" "$(cat "$PREPARE_FIXTURE_DIR/n106pub-plugin/SKILL.md")"
N106_RC=0
run_prepare n106pub-plugin "$SCRATCH_DIR/n106pub.stdout" "$SCRATCH_DIR/n106pub.stderr" || N106_RC=$?
N106_README="$(cat "$PREPARE_OUT_DIR/n106pub-plugin/README.md" 2>/dev/null || true)"
assert_eq "prepare-plugin.sh builds skill-kit:publish's SKILL.md (#106)" "0" "$N106_RC"
# Only the positive control below catches a fence regression: the three negative
# asserts also pass without the fence check, because the placeholder rule drops
# the wrongly matched section anyway.
assert_not_contains "…with no <github-user> in the README" "<github-user>" "$N106_README"
assert_not_contains "…and no <skill-name>" "<skill-name>" "$N106_README"
assert_not_contains "…and no template block pulled in after a fenced heading" "### Step 4: Initialize Git and Push" "$N106_README"
assert_contains "positive control: the README has the real See Also section" \
    "$(printf '## See Also\n\n- `skill-kit:author` — how to structure and write skills (the content)')" "$N106_README"
assert_contains "positive control: and the Quick Reference block as Usage" \
    '"${CLAUDE_SKILL_DIR}/scripts/validate-pre-sync.sh" "<MONOREPO_DIR>"' "$N106_README"

# (b) three sections: a placeholder in prose, a placeholder only in code, none.
mkdir -p "$PREPARE_FIXTURE_DIR/n106mix-plugin"
cat > "$PREPARE_FIXTURE_DIR/n106mix-plugin/SKILL.md" <<'EOF'
---
name: n106mix
description: Fixture skill with one section per placeholder case. Use when: testing issue 106.
metadata:
  version: 1.0.0
---

# n106mix

## Quick Check

Run `n106-tool <monorepo-dir>` first. N106-CODE-ONLY-MARKER.

```bash
## N106 fenced comment, not a heading
n106-tool --check <monorepo-dir>
```

~~~text
n106-tool --list <monorepo-dir>
~~~

````text
```
## N106 inner heading in a long fence
still code: <long-fence-inner>
````

```text
~~~
## N106 inner heading after tildes
still code: <tilde-inner>
```

## Prerequisites

The account must exist; see https://github.com/<user>/<repo> for setup. N106-PROSE-MARKER.

## See Also

- Plain link: https://example.com/n106-plain, press <kbd>Enter</kbd>. N106-PLAIN-MARKER.
EOF
printf '{"name": "n106mix-plugin", "version": "1.0.0", "description": "Fixture plugin for the placeholder cases.", "skills": [{"name": "n106mix", "source": "."}], "commands": []}\n' \
    > "$PREPARE_FIXTURE_DIR/n106mix-plugin/plugin-manifest.json"
N106_RC=0
run_prepare n106mix-plugin "$SCRATCH_DIR/n106mix.stdout" "$SCRATCH_DIR/n106mix.stderr" || N106_RC=$?
N106_README="$(cat "$PREPARE_OUT_DIR/n106mix-plugin/README.md" 2>/dev/null || true)"
assert_eq "prepare-plugin.sh builds the three-case fixture (#106)" "0" "$N106_RC"
assert_not_contains "a section with a placeholder in prose is dropped" "N106-PROSE-MARKER" "$N106_README"
assert_not_contains "…with no Prerequisites heading left behind" "## Prerequisites" "$N106_README"
assert_line_present "…and a note says so on stderr" \
    'dropped section "Prerequisites": placeholder <user> in prose' "$(cat "$SCRATCH_DIR/n106mix.stderr")"
assert_contains "positive control: a placeholder only in a fenced block and inline code stays" \
    "$(printf '## Usage\n\nRun `n106-tool <monorepo-dir>` first. N106-CODE-ONLY-MARKER.\n\n```bash\n## N106 fenced comment, not a heading\nn106-tool --check <monorepo-dir>\n```\n\n~~~text\nn106-tool --list <monorepo-dir>\n~~~\n\n````text\n```\n## N106 inner heading in a long fence\nstill code: <long-fence-inner>\n````\n\n```text\n~~~\n## N106 inner heading after tildes\nstill code: <tilde-inner>\n```')" "$N106_README"
assert_not_contains "…and a \"## \" line inside a fence is not a Key Feature" "**N106 fenced comment" "$N106_README"
assert_not_contains "…nor one after a shorter fence line inside a longer fence" "**N106 inner heading in a long fence" "$N106_README"
assert_not_contains "…nor one after a fence line of the other character" "**N106 inner heading after tildes" "$N106_README"
assert_contains "positive control: a plain section with an HTML tag stays verbatim" \
    "$(printf '## See Also\n\n- Plain link: https://example.com/n106-plain, press <kbd>Enter</kbd>. N106-PLAIN-MARKER.')" "$N106_README"
assert_eq "…and only the one section is reported" "1" "$(grep -c '^dropped section' "$SCRATCH_DIR/n106mix.stderr" || true)"

# (c) every extracted section has a placeholder in prose: the README still has
# its heading, description and contents.
mkdir -p "$PREPARE_FIXTURE_DIR/n106all-plugin"
cat > "$PREPARE_FIXTURE_DIR/n106all-plugin/SKILL.md" <<'EOF'
---
name: n106all
description: Fixture skill whose every extracted section has a placeholder. Use when: testing issue 106.
metadata:
  version: 1.0.0
---

# n106all

## Quick Check

Point it at <your-repo>.

## Prerequisites

Install <tool-name> first.

## See Also

- https://github.com/<github-user>/n106all
EOF
printf '{"name": "n106all-plugin", "version": "1.0.0", "description": "N106-ALL-PLUGIN-DESCRIPTION.", "skills": [{"name": "n106all", "source": "."}], "commands": []}\n' \
    > "$PREPARE_FIXTURE_DIR/n106all-plugin/plugin-manifest.json"
N106_RC=0
run_prepare n106all-plugin "$SCRATCH_DIR/n106all.stdout" "$SCRATCH_DIR/n106all.stderr" || N106_RC=$?
N106_README="$(cat "$PREPARE_OUT_DIR/n106all-plugin/README.md" 2>/dev/null || true)"
assert_eq "prepare-plugin.sh builds a skill whose every section has a placeholder (#106)" "0" "$N106_RC"
assert_eq "…and drops all three" "3" "$(grep -c '^dropped section' "$SCRATCH_DIR/n106all.stderr" || true)"
assert_contains "…but the README keeps its heading and description" \
    "$(printf '# n106all-plugin\n\nN106-ALL-PLUGIN-DESCRIPTION.')" "$N106_README"
assert_contains "…and its What It Does and Contents" "- \`n106all\` — Fixture skill whose every extracted section has a placeholder." "$N106_README"
assert_not_contains "…with no placeholder left" "<github-user>" "$N106_README"

# (d) The placeholder check itself failing (perl broken for it) stops the build
# rather than publishing the section unchecked. The fake perl fails only for
# the placeholder check's script, so extract_section still works.
N106_FAKEPERL="$SCRATCH_DIR/fake-perl-bin"
mkdir -p "$N106_FAKEPERL"
cat > "$N106_FAKEPERL/perl" <<EOF
#!/usr/bin/env bash
case "\$*" in *"qw(a abbr"*) exit 2 ;; esac
exec "$(command -v perl)" "\$@"
EOF
chmod +x "$N106_FAKEPERL/perl"
N106_RC=0
( PATH="$N106_FAKEPERL:$PATH"; run_prepare n106mix-plugin "$SCRATCH_DIR/n106fail.stdout" "$SCRATCH_DIR/n106fail.stderr" \
    "$PREPARE_TMPDIR" "$PREPARE_OUT_DIR/n106fail-plugin" ) || N106_RC=$?
assert_eq "a placeholder check that fails stops prepare-plugin.sh with exit 1 (#106)" "1" "$N106_RC"
assert_contains "…and says which section it could not check" \
    'Error: could not check section "Quick Check"' "$(cat "$SCRATCH_DIR/n106fail.stderr")"
assert_eq "…and writes no README" "ABSENT" \
    "$([[ -f "$PREPARE_OUT_DIR/n106fail-plugin/README.md" ]] && echo PRESENT || echo ABSENT)"

# Through a sync: the auto-build shows the child's log only on failure, so the
# note is passed on when the generated README is published, and not when an
# existing README is kept.
N106S_HOME="$SCRATCH_DIR/skills-home-n106"
N106S_MONO="$SCRATCH_DIR/monorepo-n106"
mkdir -p "$N106S_HOME/n106sync" "$N106S_MONO"
seed_top_level_skill "$N106S_MONO"
printf -- '---\nname: n106sync\ndescription: Fixture skill with a placeholder in See Also. Use when: testing issue 106.\nmetadata:\n  version: 1.0.0\n---\n\n# n106sync\n\n## See Also\n\n- https://github.com/<github-user>/n106sync\n' \
    > "$N106S_HOME/n106sync/SKILL.md"
printf '{"name": "n106sync", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "n106sync", "source": "."}], "commands": []}\n' \
    > "$N106S_HOME/n106sync/plugin-manifest.json"
N106S_RC=0
run_sync "$N106S_HOME" "$N106S_MONO" "$SCRATCH_DIR/n106s-1.stdout" "$SCRATCH_DIR/n106s-1.stderr" || N106S_RC=$?
assert_eq "a sync that builds a plugin with a placeholder section exits 0 (#106)" "0" "$N106S_RC"
assert_line_present "…and passes the dropped-section note on" \
    '    NOTE: dropped section "See Also": placeholder <github-user> in prose' "$(cat "$SCRATCH_DIR/n106s-1.stdout")"
assert_not_contains "…and the published README has no placeholder" "<github-user>" \
    "$(cat "$N106S_MONO/plugins/n106sync/README.md" 2>/dev/null || true)"
printf '\nA longer body, so the rebuild is not skipped.\n' >> "$N106S_HOME/n106sync/SKILL.md"
N106S_RC=0
run_sync "$N106S_HOME" "$N106S_MONO" "$SCRATCH_DIR/n106s-2.stdout" "$SCRATCH_DIR/n106s-2.stderr" || N106S_RC=$?
assert_contains "control: the rebuild keeps the existing README" "(README preserved)" "$(cat "$SCRATCH_DIR/n106s-2.stdout")"
assert_not_contains "…and so prints no note about a README it did not publish" "dropped section" "$(cat "$SCRATCH_DIR/n106s-2.stdout")"

# ============================================================
# Plugin validation stays on (#106 acceptance, #190 follow-up)
# ============================================================
# The harness used to export SKILL_KIT_NO_PLUGIN_VALIDATION=1 for every case.
# Now only run_prepare_unvalidated sets it, so ordinary builds are validated.
assert_contains "an ordinary prepare-plugin.sh build in this harness runs validation" \
    "--- Validation ---" "$(cat "$SCRATCH_DIR/prep-legacy.stdout")"
assert_not_contains "…and does not skip it" "Validation skipped" "$(cat "$SCRATCH_DIR/prep-legacy.stdout")"
assert_contains "control: run_prepare_unvalidated does skip it, and says so" \
    "--- Validation skipped (SKILL_KIT_NO_PLUGIN_VALIDATION=1) ---" "$(cat "$SCRATCH_DIR/scalar-nodesc.stdout")"

# ============================================================
# PR #195 review, round 1 — #92, #93 and #106 follow-ups
# ============================================================

# --- #92: a two-skill plugin, one skill built from a refused, renamed source
# directory, the other (not first) renamed skill drifting. The drifting one is
# resynced; the refused one is not.
R195P_HOME="$SCRATCH_DIR/skills-home-r195-pack"
R195P_MONO="$SCRATCH_DIR/monorepo-r195-pack"
mkdir -p "$R195P_HOME/pack" "$R195P_HOME/one-dir" "$R195P_HOME/two-dir" "$R195P_MONO"
seed_top_level_skill "$R195P_MONO"
for _p in one-dir:uno two-dir:dos; do
    _d=${_p%%:*}; _n=${_p##*:}
    printf -- '---\nname: %s\ndescription: Probe skill. Use when: testing issue 92.\nmetadata:\n  version: 1.0.0\n---\n\n# %s\n' "$_n" "$_n" > "$R195P_HOME/$_d/SKILL.md"
    printf '# Changelog\n\n## [1.0.0] - 2026-01-01\n\n- First.\n' > "$R195P_HOME/$_d/CHANGELOG.md"
done
printf '{"name": "pack", "version": "1.0.0", "description": "Probe.", "skills": [{"name": "uno", "source": "../one-dir"}, {"name": "dos", "source": "../two-dir"}], "commands": []}\n' \
    > "$R195P_HOME/pack/plugin-manifest.json"
R195_RC=0
run_sync "$R195P_HOME" "$R195P_MONO" "$SCRATCH_DIR/r195p-1.stdout" "$SCRATCH_DIR/r195p-1.stderr" || R195_RC=$?
assert_eq "control: a two-skill plugin with renamed sources publishes (#92)" "0" "$R195_RC"
assert_file_exists "…with uno under its manifest name" "$R195P_MONO/plugins/pack/skills/uno/SKILL.md"
mkdir -p "$R195P_MONO/one-dir"
printf -- '---\nname: uno\ndescription: In-repo copy, far newer. Use when: testing issue 92.\nmetadata:\n  version: 9.9.9\n---\n\n# uno\n' > "$R195P_MONO/one-dir/SKILL.md"
printf '\nR195-STALE-MARKER, a longer body.\n' >> "$R195P_HOME/one-dir/SKILL.md"
printf '\nR195-DOS-EDIT, a longer body.\n' >> "$R195P_HOME/two-dir/SKILL.md"
R195_RC=0
run_sync "$R195P_HOME" "$R195P_MONO" "$SCRATCH_DIR/r195p-2.stdout" "$SCRATCH_DIR/r195p-2.stderr" || R195_RC=$?
assert_eq "…a refused source directory exits 3" "3" "$R195_RC"
assert_contains "…the second skill's edit is resynced" "R195-DOS-EDIT" \
    "$(cat "$R195P_MONO/plugins/pack/skills/dos/SKILL.md" 2>/dev/null || true)"
assert_not_contains "…and the refused first skill's stale edit is not" "R195-STALE-MARKER" \
    "$(cat "$R195P_MONO/plugins/pack/skills/uno/SKILL.md" 2>/dev/null || true)"

# --- #92 review K1: a published plugin whose manifest entry has no string
# source (an object, an array, or no source at all) or no name, a null entry,
# or a skills value that is not an array, is an error before anything is
# written. It used to be skipped, and the plugin was then
# checked against $SKILLS_HOME/<name>, which is #92 again.
R195K_HOME="$SCRATCH_DIR/skills-home-r195-k1"
R195K_MONO="$SCRATCH_DIR/monorepo-r195-k1"
mkdir -p "$R195K_HOME/k1src" "$R195K_MONO"
seed_top_level_skill "$R195K_MONO"
printf -- '---\nname: k1skill\ndescription: Fixture skill for bad manifest entries. Use when: testing issue 92.\nmetadata:\n  version: 1.0.0\n---\n\n# k1skill\n' \
    > "$R195K_HOME/k1src/SKILL.md"
R195K_GOOD='{"name": "k1src", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "k1skill", "source": "."}], "commands": []}'
printf '%s\n' "$R195K_GOOD" > "$R195K_HOME/k1src/plugin-manifest.json"
R195_RC=0
run_sync "$R195K_HOME" "$R195K_MONO" "$SCRATCH_DIR/r195k-0.stdout" "$SCRATCH_DIR/r195k-0.stderr" || R195_RC=$?
assert_eq "control: the k1 plugin publishes (#92 review)" "0" "$R195_RC"
printf '\nR195-K1-EDIT, a longer body.\n' >> "$R195K_HOME/k1src/SKILL.md"
R195K_DIGEST="$(tree_digest "$R195K_MONO")"
for _k in 'object:.skills[0].source = {"path": "."}' 'array:.skills[0].source = ["."]' \
          'nosource:.skills[0] |= del(.source)' 'noname:.skills[0] |= del(.name)' \
          'nullentry:.skills = [null]' 'skillsobject:.skills = {"a": {"name": "k1skill", "source": "."}}'; do
    _kn=${_k%%:*}; _kf=${_k#*:}
    jq "$_kf" <<< "$R195K_GOOD" > "$R195K_HOME/k1src/plugin-manifest.json"
    R195_RC=0
    run_sync "$R195K_HOME" "$R195K_MONO" "$SCRATCH_DIR/r195k-$_kn.stdout" "$SCRATCH_DIR/r195k-$_kn.stderr" || R195_RC=$?
    assert_eq "a published plugin whose skills[] cannot be read exits 1 ($_kn)" "1" "$R195_RC"
    assert_contains "…naming the manifest ($_kn)" \
        "Error: $R195K_HOME/k1src/plugin-manifest.json: " "$(cat "$SCRATCH_DIR/r195k-$_kn.stderr")"
    assert_eq "…and nothing was written ($_kn)" "$R195K_DIGEST" "$(tree_digest "$R195K_MONO")"
done

# --- #92 review K4: a manifest that is not a JSON object stops the run before
# anything is written, with jq's own message. It used to abort with exit 5 and
# an empty stderr, after the skills were written.
for _k in published unpublished; do
    _kh="$SCRATCH_DIR/skills-home-r195-k4-$_k"
    _km="$SCRATCH_DIR/monorepo-r195-k4-$_k"
    cp -R "$R195K_HOME" "$_kh"
    printf '%s\n' "$R195K_GOOD" > "$_kh/k1src/plugin-manifest.json"
    if [[ "$_k" == published ]]; then cp -R "$R195K_MONO" "$_km"; else mkdir -p "$_km"; seed_top_level_skill "$_km"; fi
    # A second top-level skill with a local edit, so a run that went on would write.
    mkdir -p "$_kh/seed-skill"
    sed 's/^# seed-skill$/# seed-skill, edited locally/' "$_km/seed-skill/SKILL.md" > "$_kh/seed-skill/SKILL.md"
    printf '{"name": "k1src", ' > "$_kh/k1src/plugin-manifest.json"
    _kd="$(tree_digest "$_km")"
    R195_RC=0
    run_sync "$_kh" "$_km" "$SCRATCH_DIR/r195k4-$_k.stdout" "$SCRATCH_DIR/r195k4-$_k.stderr" || R195_RC=$?
    assert_eq "a manifest that is not valid JSON exits 1 ($_k, #92 review)" "1" "$R195_RC"
    assert_contains "…naming it ($_k)" "Error: $_kh/k1src/plugin-manifest.json is not valid JSON:" "$(cat "$SCRATCH_DIR/r195k4-$_k.stderr")"
    assert_contains "…with jq's message ($_k)" "Unfinished JSON term" "$(cat "$SCRATCH_DIR/r195k4-$_k.stderr")"
    assert_eq "…and nothing was written ($_k)" "$_kd" "$(tree_digest "$_km")"
done
printf '[]\n' > "$SCRATCH_DIR/skills-home-r195-k4-published/k1src/plugin-manifest.json"
R195_RC=0
run_sync "$SCRATCH_DIR/skills-home-r195-k4-published" "$SCRATCH_DIR/monorepo-r195-k4-published" \
    "$SCRATCH_DIR/r195k4-array.stdout" "$SCRATCH_DIR/r195k4-array.stderr" || R195_RC=$?
assert_eq "a manifest that is JSON but not an object exits 1 (#92 review)" "1" "$R195_RC"
assert_contains "…and says so" "plugin-manifest.json is not a JSON object" "$(cat "$SCRATCH_DIR/r195k4-array.stderr")"

# --- #92 review K1: a skill directory still under plugins/<p>/skills/ after
# the manifest stopped listing it is not resynced from an unrelated
# $SKILLS_HOME/<name>; the run says it skipped it.
R195U_HOME="$SCRATCH_DIR/skills-home-r195-undeclared"
R195U_MONO="$SCRATCH_DIR/monorepo-r195-undeclared"
mkdir -p "$R195U_HOME/upack/ua" "$R195U_HOME/upack/ub" "$R195U_MONO"
seed_top_level_skill "$R195U_MONO"
for _u in ua ub; do
    printf -- '---\nname: %s\ndescription: Fixture skill. Use when: testing issue 92.\nmetadata:\n  version: 1.0.0\n---\n\n# %s\n' "$_u" "$_u" > "$R195U_HOME/upack/$_u/SKILL.md"
done
printf '{"name": "upack", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "ua", "source": "./ua"}, {"name": "ub", "source": "./ub"}], "commands": []}\n' \
    > "$R195U_HOME/upack/plugin-manifest.json"
R195_RC=0
run_sync "$R195U_HOME" "$R195U_MONO" "$SCRATCH_DIR/r195u-1.stdout" "$SCRATCH_DIR/r195u-1.stderr" || R195_RC=$?
assert_eq "control: a two-skill plugin publishes (#92 review)" "0" "$R195_RC"
printf '{"name": "upack", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "ua", "source": "./ua"}], "commands": []}\n' \
    > "$R195U_HOME/upack/plugin-manifest.json"
mkdir -p "$R195U_HOME/ub"
printf -- '---\nname: ub\ndescription: An unrelated local skill that happens to be named ub. Use when: testing.\nmetadata:\n  version: 1.0.0\n---\n\n# ub\n\nR195-UNRELATED-MARKER\n' > "$R195U_HOME/ub/SKILL.md"
R195_RC=0
run_sync "$R195U_HOME" "$R195U_MONO" "$SCRATCH_DIR/r195u-2.stdout" "$SCRATCH_DIR/r195u-2.stderr" || R195_RC=$?
assert_eq "a plugin skill its manifest no longer lists does not fail the sync" "0" "$R195_RC"
assert_contains "…but is reported" "WARNING: plugins/upack/skills/ub/ is not in the plugin's manifest; not resynced" \
    "$(cat "$SCRATCH_DIR/r195u-2.stdout")"
assert_not_contains "…and is not resynced from an unrelated \$SKILLS_HOME/ub" "R195-UNRELATED-MARKER" \
    "$(cat "$R195U_MONO/plugins/upack/skills/ub/SKILL.md" 2>/dev/null || true)"

# --- #92 review K3: a source that is a symlink, with another name, to a refused
# $SKILLS_HOME/<X> is refused too.
R195L_HOME="$SCRATCH_DIR/skills-home-r195-link"
R195L_MONO="$SCRATCH_DIR/monorepo-r195-link"
mkdir -p "$R195L_HOME/xs" "$R195L_HOME/lnkpack" "$R195L_MONO"
seed_top_level_skill "$R195L_MONO"
ln -s "$R195L_HOME/xs" "$R195L_HOME/lnk"
printf -- '---\nname: lnkskill\ndescription: Fixture skill reached through a symlink. Use when: testing issue 92.\nmetadata:\n  version: 1.0.0\n---\n\n# lnkskill\n' > "$R195L_HOME/xs/SKILL.md"
printf '{"name": "lnkpack", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "lnkskill", "source": "../lnk"}], "commands": []}\n' \
    > "$R195L_HOME/lnkpack/plugin-manifest.json"
R195_RC=0
run_sync "$R195L_HOME" "$R195L_MONO" "$SCRATCH_DIR/r195l-1.stdout" "$SCRATCH_DIR/r195l-1.stderr" || R195_RC=$?
assert_eq "control: a plugin whose source is a symlink publishes (#92 review)" "0" "$R195_RC"
mkdir -p "$R195L_MONO/xs"
printf -- '---\nname: xs\ndescription: In-repo copy, far newer. Use when: testing.\nmetadata:\n  version: 9.9.9\n---\n\n# xs\n' > "$R195L_MONO/xs/SKILL.md"
printf '\nR195-LINK-STALE-MARKER, a longer body.\n' >> "$R195L_HOME/xs/SKILL.md"
R195_RC=0
run_sync "$R195L_HOME" "$R195L_MONO" "$SCRATCH_DIR/r195l-2.stdout" "$SCRATCH_DIR/r195l-2.stderr" || R195_RC=$?
assert_eq "…a refused directory reached through the symlink exits 3" "3" "$R195_RC"
assert_contains "…and the plugin is skipped by the reversion guard" \
    "SKIP (reversion guard)  plugins/lnkpack  —  stale local source for: lnkskill (source xs)" "$(cat "$SCRATCH_DIR/r195l-2.stdout")"
assert_not_contains "…so the stale edit is not published" "R195-LINK-STALE-MARKER" \
    "$(cat "$R195L_MONO/plugins/lnkpack/skills/lnkskill/SKILL.md" 2>/dev/null || true)"

# --- #93 review K6 and K7: three skills; beta has a repo, which only a working
# gh can see.
R195C_HOME="$SCRATCH_DIR/skills-home-r195-cat"
R195C_MONO="$SCRATCH_DIR/monorepo-r195-cat"
R195C_GH="$SCRATCH_DIR/shim-beta-repo"
mkdir -p "$R195C_MONO" "$R195C_GH"
for _s in alpha beta gamma; do
    mkdir -p "$R195C_HOME/$_s"
    printf -- '---\nname: %s\ndescription: The %s fixture skill. Use when: testing issue 93.\nmetadata:\n  version: 1.0.0\n---\n\n# %s\n' "$_s" "$_s" "$_s" > "$R195C_HOME/$_s/SKILL.md"
done
cat > "$R195C_GH/gh" <<'EOF'
#!/usr/bin/env bash
[[ "$1 $2 $3" == "repo view harness-fixture-user/beta" ]] && exit 0
exit 1
EOF
chmod +x "$R195C_GH/gh"
# The full sync runs with a gh that finds beta's repo; the --skills runs below
# use the harness shim, where every gh call fails.
R195_RC=0
( cd "$RUN_CWD"; PATH="$R195C_GH:$PATH" SKILLS_HOME="$R195C_HOME" \
    "$SYNC_SCRIPT" --github-user harness-fixture-user --add alpha,beta,gamma "$R195C_MONO" ) \
    >"$SCRATCH_DIR/r195c-0.stdout" 2>"$SCRATCH_DIR/r195c-0.stderr" </dev/null || R195_RC=$?
assert_eq "control: the three-skill fixture syncs with a working gh (#93 review)" "0" "$R195_RC"
assert_line_present "control: …and beta's row links its repo" \
    "| [beta](./beta/) | 1.0.0 | The beta fixture skill. | [repo](https://github.com/harness-fixture-user/beta) |" \
    "$(cat "$R195C_MONO/README.md")"
R195_RC=0
run_sync "$R195C_HOME" "$R195C_MONO" "$SCRATCH_DIR/r195c-1.stdout" "$SCRATCH_DIR/r195c-1.stderr" --skills alpha || R195_RC=$?
assert_eq "--skills alpha with gh failing exits 0 (#93 review)" "0" "$R195_RC"
assert_line_present "…and beta keeps its repo link from the existing row" \
    "| [beta](./beta/) | 1.0.0 | The beta fixture skill. | [repo](https://github.com/harness-fixture-user/beta) |" \
    "$(cat "$R195C_MONO/README.md")"

# C-004: the backfill builds a row by the main loop's rules (one function,
# skill_row): a SKILL.md with no frontmatter gets 1.0.0 and an empty
# description, with a warning, as a full sync writes it. An unreadable one
# stops the run before anything is written.
printf '# beta\n\nNo frontmatter.\n' > "$R195C_MONO/beta/SKILL.md"
# delta lives only in the monorepo, with no frontmatter, so a full sync builds
# its row in the main loop and a --skills run in the backfill.
mkdir -p "$R195C_MONO/delta"
printf '# delta\n\nNo frontmatter either.\n' > "$R195C_MONO/delta/SKILL.md"
R195_RC=0
run_sync "$R195C_HOME" "$R195C_MONO" "$SCRATCH_DIR/r195c-2.stdout" "$SCRATCH_DIR/r195c-2.stderr" --skills alpha || R195_RC=$?
assert_eq "--skills when another skill's SKILL.md has no frontmatter exits 0, as a full sync does (#195 C-004)" "0" "$R195_RC"
assert_contains "…with a warning naming the file" "WARNING: $R195C_MONO/beta/SKILL.md has no description" \
    "$(cat "$SCRATCH_DIR/r195c-2.stderr")"
assert_line_present "…and the main loop's row: 1.0.0, no description, the kept link" \
    "| [beta](./beta/) | 1.0.0 |  | [repo](https://github.com/harness-fixture-user/beta) |" "$(cat "$R195C_MONO/README.md")"
R195C_DELTA_SUBSET="$(grep -F '| [delta](./delta/) |' "$R195C_MONO/README.md" || true)"
R195_RC=0
run_sync "$R195C_HOME" "$R195C_MONO" "$SCRATCH_DIR/r195c-2f.stdout" "$SCRATCH_DIR/r195c-2f.stderr" || R195_RC=$?
assert_eq "control: a full sync with the same monorepo-only skill exits 0" "0" "$R195_RC"
assert_eq "…and writes the same row for it as the --skills run did" \
    "$R195C_DELTA_SUBSET" "$(grep -F '| [delta](./delta/) |' "$R195C_MONO/README.md" || true)"
assert_line_present "…which is 1.0.0 with no description" "| [delta](./delta/) | 1.0.0 |  | — |" "$(cat "$R195C_MONO/README.md")"
rm -r "$R195C_MONO/delta"
cp "$R195C_HOME/beta/SKILL.md" "$R195C_MONO/beta/SKILL.md"
R195C_DIGEST="$(tree_digest "$R195C_MONO")"
chmod 000 "$R195C_MONO/beta/SKILL.md"
R195_RC=0
run_sync "$R195C_HOME" "$R195C_MONO" "$SCRATCH_DIR/r195c-3.stdout" "$SCRATCH_DIR/r195c-3.stderr" --skills alpha || R195_RC=$?
chmod 644 "$R195C_MONO/beta/SKILL.md"
R195C_DIGEST2="$(tree_digest "$R195C_MONO")"
assert_eq "--skills when another skill's SKILL.md cannot be read exits 1 (#93 review)" "1" "$R195_RC"
assert_contains "…and names the file" "Error: cannot read $R195C_MONO/beta/SKILL.md for its catalogue row" \
    "$(cat "$SCRATCH_DIR/r195c-3.stderr")"
assert_eq "…and nothing was written" "$R195C_DIGEST" "$R195C_DIGEST2"

# T7: the minimal README (no template beside the script) counts the whole
# catalogue too under --skills.
R195N_SKILL="$SCRATCH_DIR/publish-no-template"
cp -R "$(dirname "$(dirname "$SYNC_SCRIPT")")" "$R195N_SKILL"
rm -f "$R195N_SKILL/references/monorepo-readme-template.md"
R195N_MONO="$SCRATCH_DIR/monorepo-r195-notemplate"
mkdir -p "$R195N_MONO"
R195_RC=0
( SYNC_SCRIPT="$R195N_SKILL/scripts/sync-monorepo.sh"
  run_sync "$R195C_HOME" "$R195N_MONO" "$SCRATCH_DIR/r195n-1.stdout" "$SCRATCH_DIR/r195n-1.stderr" --add alpha,beta,gamma &&
  run_sync "$R195C_HOME" "$R195N_MONO" "$SCRATCH_DIR/r195n-2.stdout" "$SCRATCH_DIR/r195n-2.stderr" --skills alpha ) || R195_RC=$?
assert_eq "control: syncs with no README template exit 0 (#93 review)" "0" "$R195_RC"
assert_contains "control: …and use the minimal README" "generating minimal README" "$(cat "$SCRATCH_DIR/r195n-2.stdout")"
assert_contains "…whose count under --skills is the whole catalogue" "A curated collection of 3 reusable Agent Skills." \
    "$(cat "$R195N_MONO/README.md" 2>/dev/null || true)"

# --- #106 review: placeholder and fence edge cases, through prepare-plugin.sh.
r195_prep_fixture() { # <name> <body-file>
    mkdir -p "$PREPARE_FIXTURE_DIR/$1-plugin"
    printf -- '---\nname: %s\ndescription: Fixture skill for a placeholder edge case. Use when: testing issue 106.\nmetadata:\n  version: 1.0.0\n---\n\n# %s\n\n' "$1" "$1" \
        > "$PREPARE_FIXTURE_DIR/$1-plugin/SKILL.md"
    cat "$2" >> "$PREPARE_FIXTURE_DIR/$1-plugin/SKILL.md"
    printf '{"name": "%s-plugin", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "%s", "source": "."}], "commands": []}\n' "$1" "$1" \
        > "$PREPARE_FIXTURE_DIR/$1-plugin/plugin-manifest.json"
}

# K9: upper-case and spaced placeholders, and a stray backtick, are caught.
cat > "$SCRATCH_DIR/r195-k9.body" <<'EOF'
## Quick Check

The ` character is a backtick. Visit https://github.com/<github-user>/x first.

## Prerequisites

Clone <your repo> first.

## See Also

- https://github.com/<GITHUB_USER>/x
EOF
r195_prep_fixture r195k9 "$SCRATCH_DIR/r195-k9.body"
R195_RC=0
run_prepare r195k9-plugin "$SCRATCH_DIR/r195k9.stdout" "$SCRATCH_DIR/r195k9.stderr" || R195_RC=$?
R195_ERR="$(cat "$SCRATCH_DIR/r195k9.stderr")"
assert_eq "prepare-plugin.sh builds the K9 fixture (#106 review)" "0" "$R195_RC"
assert_line_present "a lone backtick does not hide a placeholder" \
    'dropped section "Quick Check": placeholder <github-user> in prose' "$R195_ERR"
assert_line_present "a placeholder with a space is caught" \
    'dropped section "Prerequisites": placeholder <your repo> in prose' "$R195_ERR"
assert_line_present "an upper-case placeholder is caught" \
    'dropped section "See Also": placeholder <GITHUB_USER> in prose' "$R195_ERR"
cat > "$SCRATCH_DIR/r195-k9ok.body" <<'EOF'
## See Also

- Press <KBD>Enter</KBD>, then run `List<string>` and `tool <x>`. R195-K9-OK-MARKER.
EOF
r195_prep_fixture r195k9ok "$SCRATCH_DIR/r195-k9ok.body"
R195_RC=0
run_prepare r195k9ok-plugin "$SCRATCH_DIR/r195k9ok.stdout" "$SCRATCH_DIR/r195k9ok.stderr" || R195_RC=$?
assert_eq "positive control: upper-case HTML and code spans build (#106 review)" "0" "$R195_RC"
assert_contains "…and the section stays" "R195-K9-OK-MARKER" "$(cat "$PREPARE_OUT_DIR/r195k9ok-plugin/README.md" 2>/dev/null || true)"

# T5: a placeholder in a Quick Reference section (the Usage fallback) is caught.
cat > "$SCRATCH_DIR/r195-qref.body" <<'EOF'
## Quick Reference

Visit https://github.com/<github-user>/qref.
EOF
r195_prep_fixture r195qref "$SCRATCH_DIR/r195-qref.body"
R195_RC=0
run_prepare r195qref-plugin "$SCRATCH_DIR/r195qref.stdout" "$SCRATCH_DIR/r195qref.stderr" || R195_RC=$?
assert_line_present "a Quick Reference section with a placeholder is dropped (#106 review)" \
    'dropped section "Quick Reference": placeholder <github-user> in prose' "$(cat "$SCRATCH_DIR/r195qref.stderr")"
assert_not_contains "…and not published" "<github-user>" "$(cat "$PREPARE_OUT_DIR/r195qref-plugin/README.md" 2>/dev/null || true)"

# K2: a fence closed by a CRLF line still closes, so the prose after it is checked.
printf '## Quick Check\n\n```bash\r\nrun it\r\n```\r\n\nVisit https://github.com/<github-user>/crlf\n\n## See Also\n\n- R195-CRLF-OTHER\n' \
    > "$SCRATCH_DIR/r195-crlf.body"
r195_prep_fixture r195crlf "$SCRATCH_DIR/r195-crlf.body"
R195_RC=0
run_prepare r195crlf-plugin "$SCRATCH_DIR/r195crlf.stdout" "$SCRATCH_DIR/r195crlf.stderr" || R195_RC=$?
assert_eq "prepare-plugin.sh builds a SKILL.md with a CRLF fence line (#106 review)" "0" "$R195_RC"
assert_line_present "…and checks the prose after the fence" \
    'dropped section "Quick Check": placeholder <github-user> in prose' "$(cat "$SCRATCH_DIR/r195crlf.stderr")"
assert_not_contains "…so it is not published" "<github-user>" "$(cat "$PREPARE_OUT_DIR/r195crlf-plugin/README.md" 2>/dev/null || true)"
assert_contains "…and the next section is still found" "R195-CRLF-OTHER" "$(cat "$PREPARE_OUT_DIR/r195crlf-plugin/README.md" 2>/dev/null || true)"

# K2: a fence that is never closed stops the build.
printf '## Quick Check\n\n```bash\nrun it\n\n## See Also\n\n- https://github.com/<github-user>/x\n' > "$SCRATCH_DIR/r195-open.body"
r195_prep_fixture r195open "$SCRATCH_DIR/r195-open.body"
R195_RC=0
run_prepare r195open-plugin "$SCRATCH_DIR/r195open.stdout" "$SCRATCH_DIR/r195open.stderr" || R195_RC=$?
assert_eq "a section whose code fence is never closed stops prepare-plugin.sh with exit 1 (#106 review)" "1" "$R195_RC"
assert_contains "…and says why" 'Error: section "Quick Check" of' "$(cat "$SCRATCH_DIR/r195open.stderr")"
assert_contains "…naming the fence" "has a code fence that is never closed" "$(cat "$SCRATCH_DIR/r195open.stderr")"

# K5: a failure while extracting a section stops the build instead of reading
# as an empty section. The fake perl fails only for extract_section's trim.
R195_FAKEPERL="$SCRATCH_DIR/fake-perl-trim"
mkdir -p "$R195_FAKEPERL"
cat > "$R195_FAKEPERL/perl" <<EOF
#!/usr/bin/env bash
for _a in "\$@"; do case "\$_a" in *'s/\\A\\s*\\n//'*) exit 2 ;; esac; done
exec "$(command -v perl)" "\$@"
EOF
chmod +x "$R195_FAKEPERL/perl"
R195_RC=0
( PATH="$R195_FAKEPERL:$PATH"; run_prepare r195k9ok-plugin "$SCRATCH_DIR/r195trim.stdout" "$SCRATCH_DIR/r195trim.stderr" \
    "$PREPARE_TMPDIR" "$PREPARE_OUT_DIR/r195trim-plugin" ) || R195_RC=$?
assert_eq "a section that cannot be extracted stops prepare-plugin.sh with exit 1 (#106 review)" "1" "$R195_RC"
assert_contains "…and says which" 'Error: could not read section "' "$(cat "$SCRATCH_DIR/r195trim.stderr")"

# T6: skill-kit publish's own SKILL.md, the live file with the same fenced
# "## See Also" shape.
mkdir -p "$PREPARE_FIXTURE_DIR/r195pub-plugin"
cp "$REPO_ROOT/plugins/skill-kit/skills/publish/SKILL.md" "$PREPARE_FIXTURE_DIR/r195pub-plugin/SKILL.md"
printf '{"name": "r195pub-plugin", "version": "1.0.0", "description": "Fixture plugin built from skill-kit publish SKILL.md.", "skills": [{"name": "publish", "source": "."}], "commands": []}\n' \
    > "$PREPARE_FIXTURE_DIR/r195pub-plugin/plugin-manifest.json"
assert_eq "precondition: skill-kit publish's SKILL.md has two \"## See Also\" lines" "2" \
    "$(grep -c '^## See Also$' "$PREPARE_FIXTURE_DIR/r195pub-plugin/SKILL.md" || true)"
R195_RC=0
run_prepare r195pub-plugin "$SCRATCH_DIR/r195pub.stdout" "$SCRATCH_DIR/r195pub.stderr" || R195_RC=$?
R195_README="$(cat "$PREPARE_OUT_DIR/r195pub-plugin/README.md" 2>/dev/null || true)"
assert_eq "prepare-plugin.sh builds skill-kit publish's SKILL.md (#106)" "0" "$R195_RC"
assert_not_contains "…with no <github-user> in the README" "<github-user>" "$R195_README"
assert_contains "…and its real See Also section" \
    "$(printf '## See Also\n\n- `skill-kit:author` — how to structure and write skills (the content)')" "$R195_README"

# ============================================================
# PR #195 cross-model review — X-001 to X-003, C-001 to C-005
# ============================================================

# X-001: a --skills run still builds and resyncs every plugin, so the
# reversion guard must see every plugin source, not only the skills it syncs.
# Two shapes: the skill named like its directory (foo), and a renamed one
# (install-statusline from my-statusline). Each publishes, then the monorepo
# gets a newer top-level copy of the source directory and the local source a
# stale edit, then `--skills alpha` runs.
for _x in same:foo:foo renamed:my-statusline:install-statusline; do
    _xv=${_x%%:*}; _xr=${_x#*:}; _xd=${_xr%%:*}; _xs=${_xr#*:}
    _xh="$SCRATCH_DIR/skills-home-x001-$_xv"; _xm="$SCRATCH_DIR/monorepo-x001-$_xv"
    mkdir -p "$_xh/alpha" "$_xh/$_xd" "$_xm"
    seed_top_level_skill "$_xm"
    printf -- '---\nname: alpha\ndescription: Alpha. Use when: testing X-001.\nmetadata:\n  version: 1.0.0\n---\n\n# alpha\n' > "$_xh/alpha/SKILL.md"
    printf -- '---\nname: %s\ndescription: Fixture. Use when: testing X-001.\nmetadata:\n  version: 1.0.0\n---\n\n# %s\n\nFirst body.\n' "$_xs" "$_xs" > "$_xh/$_xd/SKILL.md"
    printf '{"name": "%s", "version": "1.0.0", "description": "Fixture plugin.", "skills": [{"name": "%s", "source": "."}], "commands": []}\n' \
        "$_xd" "$_xs" > "$_xh/$_xd/plugin-manifest.json"
    R195_RC=0
    run_sync "$_xh" "$_xm" "$SCRATCH_DIR/x001-$_xv-1.stdout" "$SCRATCH_DIR/x001-$_xv-1.stderr" || R195_RC=$?
    assert_eq "control: the X-001 plugin publishes ($_xv)" "0" "$R195_RC"
    mkdir -p "$_xm/$_xd"
    printf -- '---\nname: %s\ndescription: In-repo copy, far newer. Use when: testing X-001.\nmetadata:\n  version: 9.9.9\n---\n\n# %s\n' "$_xd" "$_xd" > "$_xm/$_xd/SKILL.md"
    printf '\nX001-STALE-MARKER, a longer body.\n' >> "$_xh/$_xd/SKILL.md"
    R195_RC=0
    run_sync "$_xh" "$_xm" "$SCRATCH_DIR/x001-$_xv-2.stdout" "$SCRATCH_DIR/x001-$_xv-2.stderr" --skills alpha || R195_RC=$?
    assert_eq "--skills alpha refuses a plugin built from a stale source and exits 3 ($_xv, X-001)" "3" "$R195_RC"
    assert_contains "…saying which source ($_xv)" "REFUSED (plugin source)  $_xh/$_xd (v1.0.0) is older than $_xm/$_xd (v9.9.9)" \
        "$(cat "$SCRATCH_DIR/x001-$_xv-2.stdout")"
    assert_not_contains "…and does not publish the stale edit ($_xv)" "X001-STALE-MARKER" \
        "$(cat "$_xm/plugins/$_xd/skills/$_xs/SKILL.md" 2>/dev/null || true)"
    R195_RC=0
    run_sync "$_xh" "$_xm" "$SCRATCH_DIR/x001-$_xv-3.stdout" "$SCRATCH_DIR/x001-$_xv-3.stderr" --skills alpha --force-local || R195_RC=$?
    assert_eq "control: with --force-local the same run exits 0 ($_xv)" "0" "$R195_RC"
    assert_contains "…says it builds anyway ($_xv)" "--force-local given, building it anyway" "$(cat "$SCRATCH_DIR/x001-$_xv-3.stdout")"
    assert_contains "…and publishes the local copy ($_xv)" "X001-STALE-MARKER" \
        "$(cat "$_xm/plugins/$_xd/skills/$_xs/SKILL.md" 2>/dev/null || true)"
done

# C-001: a skills[] entry that is a number, a boolean or an array stops the run
# before anything is written, for a plugin that is not published yet too.
for _c in 'number:7' 'boolean:true' 'array:["x"]'; do
    _cn=${_c%%:*}; _cv=${_c#*:}
    _ch="$SCRATCH_DIR/skills-home-c001-$_cn"; _cm="$SCRATCH_DIR/monorepo-c001-$_cn"
    cp -R "$R195K_HOME" "$_ch"
    mkdir -p "$_cm"; seed_top_level_skill "$_cm"
    mkdir -p "$_ch/seed-skill"
    sed 's/^# seed-skill$/# seed-skill, edited locally/' "$_cm/seed-skill/SKILL.md" > "$_ch/seed-skill/SKILL.md"
    printf '{"name": "k1src", "version": "1.0.0", "description": "Fixture plugin.", "skills": [%s], "commands": []}\n' "$_cv" \
        > "$_ch/k1src/plugin-manifest.json"
    _cd="$(tree_digest "$_cm")"
    R195_RC=0
    run_sync "$_ch" "$_cm" "$SCRATCH_DIR/c001-$_cn.stdout" "$SCRATCH_DIR/c001-$_cn.stderr" || R195_RC=$?
    assert_eq "a skills[] entry that is a $_cn exits 1 (C-001)" "1" "$R195_RC"
    assert_contains "…naming the manifest and the problem ($_cn)" \
        "Error: $_ch/k1src/plugin-manifest.json: a skills[] entry is $_cn, not a name or an object" "$(cat "$SCRATCH_DIR/c001-$_cn.stderr")"
    assert_eq "…before anything is written ($_cn)" "$_cd" "$(tree_digest "$_cm")"
done

# X-002, X-003, C-002: CommonMark fences and code spans, and the wider
# placeholder pattern. Each case runs through both readers: extract_headings
# (awk) decides the Key Features, and the placeholder check (perl) decides
# whether a section is dropped.
cat > "$SCRATCH_DIR/r195-cm1.body" <<'EOF'
## Quick Check

```tool <repo>``` is an inline span, not a fence. Run ``tool <repo> uses a literal ` here`` too. R195-CM-KEPT-MARKER.

## Next Heading After Span

Text.
EOF
r195_prep_fixture r195cm1 "$SCRATCH_DIR/r195-cm1.body"
R195_RC=0
run_prepare r195cm1-plugin "$SCRATCH_DIR/r195cm1.stdout" "$SCRATCH_DIR/r195cm1.stderr" || R195_RC=$?
R195_README="$(cat "$PREPARE_OUT_DIR/r195cm1-plugin/README.md" 2>/dev/null || true)"
assert_eq "an inline \`\`\`span\`\`\` is not an unclosed fence (X-002)" "0" "$R195_RC"
assert_contains "…so the heading after it is still a Key Feature (awk)" "**Next Heading After Span**" "$R195_README"
assert_contains "…and a code span holding a literal backtick keeps its section (perl, X-003)" "R195-CM-KEPT-MARKER" "$R195_README"
assert_eq "…with nothing dropped" "0" "$(grep -c '^dropped section' "$SCRATCH_DIR/r195cm1.stderr" || true)"

printf '## Quick Check\n\n    ```\nVisit https://github.com/<github-user>/indented for setup.\n    ```\n\n## Prerequisites\n\n```js`x <github-user>\n\n## See Also\n\n- Clone <owner/repo>.\n\n## Indented Fence Heading\n\nText.\n\n    ```\n## Heading Between Indented Lines\n    ```\n' \
    > "$SCRATCH_DIR/r195-cm2.body"
r195_prep_fixture r195cm2 "$SCRATCH_DIR/r195-cm2.body"
R195_RC=0
run_prepare r195cm2-plugin "$SCRATCH_DIR/r195cm2.stdout" "$SCRATCH_DIR/r195cm2.stderr" || R195_RC=$?
R195_ERR="$(cat "$SCRATCH_DIR/r195cm2.stderr")"
assert_eq "4-space-indented and backtick-info \`\`\` lines are not fences (X-002)" "0" "$R195_RC"
assert_line_present "…so prose between indented \`\`\` lines is checked (perl)" \
    'dropped section "Quick Check": placeholder <github-user> in prose' "$R195_ERR"
assert_line_present "…and a backtick in the info string means no fence (perl)" \
    'dropped section "Prerequisites": placeholder <github-user> in prose' "$R195_ERR"
assert_line_present "…and <owner/repo> is a placeholder (C-002)" \
    'dropped section "See Also": placeholder <owner/repo> in prose' "$R195_ERR"
assert_contains "…and the heading after the indented lines is a Key Feature (awk)" "**Indented Fence Heading**" \
    "$(cat "$PREPARE_OUT_DIR/r195cm2-plugin/README.md" 2>/dev/null || true)"
assert_contains "…and so is a heading between two 4-space-indented \`\`\` lines (awk)" "**Heading Between Indented Lines**" \
    "$(cat "$PREPARE_OUT_DIR/r195cm2-plugin/README.md" 2>/dev/null || true)"

printf '## Prerequisites\n\nCheck < github-user> first.\n\n## See Also\n\n<details open><summary>More</summary>R195-DETAILS-MARKER</details>\n' \
    > "$SCRATCH_DIR/r195-cm3.body"
r195_prep_fixture r195cm3 "$SCRATCH_DIR/r195-cm3.body"
R195_RC=0
run_prepare r195cm3-plugin "$SCRATCH_DIR/r195cm3.stdout" "$SCRATCH_DIR/r195cm3.stderr" || R195_RC=$?
assert_line_present "a placeholder with a space after < is caught (C-002)" \
    'dropped section "Prerequisites": placeholder <github-user> in prose' "$(cat "$SCRATCH_DIR/r195cm3.stderr")"
assert_contains "…and <details open> is HTML, so its section stays (C-002)" "R195-DETAILS-MARKER" \
    "$(cat "$PREPARE_OUT_DIR/r195cm3-plugin/README.md" 2>/dev/null || true)"

# ============================================================
# PR #195 cross-model recheck — X-004 and X-005
# ============================================================

# X-004: the HTML allow-list takes the whole tag name, so a placeholder that
# starts with an HTML tag name is still a placeholder.
for _t in 'code-dir:drop' 'table-name:drop' 'code:keep' 'br/:keep' 'details open:keep'; do
    _tn=${_t%%:*}; _tw=${_t##*:}
    _tf="r195x4$(printf '%s' "$_tn" | tr -cd 'a-z')"
    printf '## See Also\n\n- Use <%s> here. R195-X004-MARKER.\n' "$_tn" > "$SCRATCH_DIR/$_tf.body"
    r195_prep_fixture "$_tf" "$SCRATCH_DIR/$_tf.body"
    R195_RC=0
    run_prepare "$_tf-plugin" "$SCRATCH_DIR/$_tf.stdout" "$SCRATCH_DIR/$_tf.stderr" || R195_RC=$?
    assert_eq "prepare-plugin.sh builds the <$_tn> fixture (X-004)" "0" "$R195_RC"
    if [[ "$_tw" == drop ]]; then
        assert_line_present "<$_tn> is a placeholder, not the HTML tag it starts with (X-004)" \
            "dropped section \"See Also\": placeholder <$_tn> in prose" "$(cat "$SCRATCH_DIR/$_tf.stderr")"
    else
        assert_contains "<$_tn> is HTML, so its section stays (X-004)" "R195-X004-MARKER" \
            "$(cat "$PREPARE_OUT_DIR/$_tf-plugin/README.md" 2>/dev/null || true)"
    fi
done

# X-005: a fence indented under a list item is a fence (CommonMark), for both
# readers. The perl check keeps the section whose only placeholder is inside
# it; the awk reader sees the heading after it. The inner 3-space ``` line is
# fence content: read on its own it would open a fence that never closes,
# which used to stop the build (perl) and hide the next heading (awk).
cat > "$SCRATCH_DIR/r195-x5.body" <<'EOF'
## Quick Check

- Example:

    ````bash
    run-it <monorepo-dir>
   ```
    ````

R195-X005-KEPT-MARKER.

## After List Fence

Text.
EOF
r195_prep_fixture r195x5 "$SCRATCH_DIR/r195-x5.body"
R195_RC=0
run_prepare r195x5-plugin "$SCRATCH_DIR/r195x5.stdout" "$SCRATCH_DIR/r195x5.stderr" || R195_RC=$?
R195_README="$(cat "$PREPARE_OUT_DIR/r195x5-plugin/README.md" 2>/dev/null || true)"
assert_eq "a fence indented under a list item builds (X-005)" "0" "$R195_RC"
assert_contains "…and its section is kept: the placeholder is code (perl)" "R195-X005-KEPT-MARKER" "$R195_README"
assert_contains "…and the heading after it is a Key Feature (awk)" "**After List Fence**" "$R195_README"
# Control: the same indent with no list item before it is still prose.
printf '## Quick Check\n\nText.\n\n    ```bash\nVisit <github-user> now.\n    ```\n' > "$SCRATCH_DIR/r195-x5b.body"
r195_prep_fixture r195x5b "$SCRATCH_DIR/r195-x5b.body"
R195_RC=0
run_prepare r195x5b-plugin "$SCRATCH_DIR/r195x5b.stdout" "$SCRATCH_DIR/r195x5b.stderr" || R195_RC=$?
assert_line_present "control: a 4-space \`\`\` with no list item before it is still prose (X-005)" \
    'dropped section "Quick Check": placeholder <github-user> in prose' "$(cat "$SCRATCH_DIR/r195x5b.stderr")"
# A list item's fence ends with the item: a line indented less than the item's
# content is outside it, so a placeholder there is prose.
printf '## Quick Check\n\n- Example:\n\n    ```bash\n    run-it\nVisit <github-user> after the item.\n\n## After Unclosed Item Fence\n\nText.\n' > "$SCRATCH_DIR/r195-x5c.body"
r195_prep_fixture r195x5c "$SCRATCH_DIR/r195-x5c.body"
R195_RC=0
run_prepare r195x5c-plugin "$SCRATCH_DIR/r195x5c.stdout" "$SCRATCH_DIR/r195x5c.stderr" || R195_RC=$?
assert_eq "a list item's fence ends with the item, not an unclosed fence (X-005)" "0" "$R195_RC"
assert_line_present "…so text after the item is checked as prose" \
    'dropped section "Quick Check": placeholder <github-user> in prose' "$(cat "$SCRATCH_DIR/r195x5c.stderr")"
assert_contains "…and the heading after the item is a Key Feature (awk)" "**After Unclosed Item Fence**" \
    "$(cat "$PREPARE_OUT_DIR/r195x5c-plugin/README.md" 2>/dev/null || true)"

# X-006: a fence after a list, indented less than the item's content column, is
# top-level: the list context ends at that line, so the fence's own closing
# line closes it and a "## " line inside it is code (both readers).
# The two readers are called directly, from the _lib.sh beside SYNC_SCRIPT.
r195_lib() { ( source "$(dirname "$SYNC_SCRIPT")/_lib.sh" && "$@" ); }
cat > "$SCRATCH_DIR/r195-x6.body" <<'EOF'
## Usage Notes

- Example:

```bash
tool <repo>
## Not a heading
```

R195-X006-REAL-TEXT.

## Next After X6

x
EOF
r195_prep_fixture r195x6 "$SCRATCH_DIR/r195-x6.body"
R195_RC=0
run_prepare r195x6-plugin "$SCRATCH_DIR/r195x6.stdout" "$SCRATCH_DIR/r195x6.stderr" || R195_RC=$?
R195_X6_MD="$PREPARE_FIXTURE_DIR/r195x6-plugin/SKILL.md"
assert_eq "a top-level fence after a list builds (X-006)" "0" "$R195_RC"
assert_eq "…and the check sees a closed fence and no placeholder in prose (perl)" "1" \
    "$(r195_lib section_has_prose_placeholder "$(r195_lib extract_section "$R195_X6_MD" "Usage Notes")" >/dev/null; echo $?)"
assert_contains "…and extract_section keeps the fence and the text after it (awk)" \
    "$(printf '```bash\ntool <repo>\n## Not a heading\n```\n\nR195-X006-REAL-TEXT.')" "$(r195_lib extract_section "$R195_X6_MD" "Usage Notes")"
assert_line_absent "…and extract_headings does not list the fenced line (awk)" "Not a heading" "$(r195_lib extract_headings "$R195_X6_MD" 20)"
assert_line_present "…but does list the next real heading" "Next After X6" "$(r195_lib extract_headings "$R195_X6_MD" 20)"
# 1 to 3 spaces of indent, below the content column of a "1.  " item (4), is
# still top-level.
for _i in 1 2 3; do
    _sp=$(printf '%*s' "$_i" '')
    printf -- '---\nname: x6\n---\n\n## Usage Notes\n\n1.  Step:\n\n%s```bash\n%stool <repo>\n## Not a heading %s\n%s```\n\nR195-X006-REAL-%s.\n\n## Next After X6\n' \
        "$_sp" "$_sp" "$_i" "$_sp" "$_i" > "$SCRATCH_DIR/r195-x6-$_i.md"
    assert_line_absent "a fence indented $_i after a list, below its content column, is top-level (awk)" \
        "Not a heading $_i" "$(r195_lib extract_headings "$SCRATCH_DIR/r195-x6-$_i.md" 20)"
    assert_eq "…and closed, with no placeholder in prose (perl, indent $_i)" "1" \
        "$(r195_lib section_has_prose_placeholder "$(r195_lib extract_section "$SCRATCH_DIR/r195-x6-$_i.md" "Usage Notes")" >/dev/null; echo $?)"
done

# Issue #94 — names used as paths must be one path component

i94_stdout="$SCRATCH_DIR/i94.stdout"
i94_stderr="$SCRATCH_DIR/i94.stderr"

i94_snapshot() (
    cd "$1"
    local prune="${2:-}"
    find . -path "$prune" -prune -o -print | LC_ALL=C sort
    find . -path "$prune" -prune -o -type f -exec cksum {} + | LC_ALL=C sort
)

# The harness also runs against historical scripts. Require the expected
# preflight refusal in preview before exercising the same inputs with writes
# enabled. Keep logs outside every snapshot.
i94_refusal() {
    local label="$1" diagnostic="$2" context="$3" mode rc err
    shift 3
    for mode in preview write; do
        rc=0
        if [[ "$mode" == preview ]]; then "$@" --dry-run || rc=$?
        else "$@" || rc=$?
        fi
        err=$(cat "$i94_stderr")
        assert_eq "$label ($mode) exits 1" 1 "$rc"
        assert_contains "$label ($mode) identifies the invalid name" "$diagnostic" "$err"
        assert_contains "$label ($mode) identifies the context" "$context" "$err"
        if [[ "$rc" != 1 || "$err" != *"$diagnostic"* || "$err" != *"$context"* ]]; then break; fi
    done
}

i94_manifest() {
    jq -n --arg name "$1" '{name: $name, version: "1.0.0", description: "Name validation fixture.",
        skills: [{name: "s", source: "."}], commands: []}'
}

i94_k=0
for i94_name in '../../victim94' 'a/b' '..' '.' $'a\nb' $'tail\n' '' object; do
    i94_k=$((i94_k + 1))
    i94_tree="$SCRATCH_DIR/i94-$i94_k"
    i94_mono="$i94_tree/root/mono"
    i94_manifest_path="$i94_mono/evil/plugin-manifest.json"
    mkdir -p "$i94_mono/evil" "$i94_tree/home" "$i94_tree/root/victim94" "$i94_tree/tmp/a/b"
    seed_top_level_skill "$i94_mono"
    printf 'keep\n' > "$i94_tree/root/victim94/precious.txt"
    if [[ "$i94_name" == object ]]; then
        i94_label="T2 object"
        i94_manifest s | jq '.name = {x: "../../victim94"}' > "$i94_manifest_path"
        i94_reason="name: is a object, not a string"
    else
        i94_label="T1 $(printf %q "$i94_name")"
        i94_manifest "$i94_name" > "$i94_manifest_path"
        i94_reason="name: $(printf %q "$i94_name") is not a single path component"
    fi
    i94_before=$(i94_snapshot "$i94_tree" ./root/mono)
    i94_mono_before=$(i94_snapshot "$i94_mono")
    TMPDIR="$i94_tree/tmp/a/b" i94_refusal "#94 $i94_label" "$i94_manifest_path: $i94_reason" \
        "Nothing was changed" run_sync "$i94_tree/home" "$i94_mono" "$i94_stdout" "$i94_stderr"
    assert_eq "#94 $i94_label preserves siblings and stage" "$i94_before" "$(i94_snapshot "$i94_tree" ./root/mono)"
    assert_eq "#94 $i94_label preserves monorepo" "$i94_mono_before" "$(i94_snapshot "$i94_mono")"
done

for i94_name in '../x' 'a/b' '..' '.' $'a\nb' '' $'\n'; do
    i94_k=$((i94_k + 1))
    i94_fixture="i94-prep-$i94_k"
    i94_manifest_path="$PREPARE_FIXTURE_DIR/$i94_fixture/plugin-manifest.json"
    i94_out="$PREPARE_OUT_DIR/$i94_fixture"
    mkdir -p "$PREPARE_FIXTURE_DIR/$i94_fixture"
    i94_manifest "$i94_name" > "$i94_manifest_path"
    i94_label="#94 T3 $(printf %q "$i94_name")"
    i94_refusal "$i94_label" "name: $(printf %q "$i94_name") is not a single path component" \
        "in $i94_manifest_path" run_prepare "$i94_fixture" "$i94_stdout" "$i94_stderr" "$PREPARE_TMPDIR" "$i94_out"
    assert_eq "$i94_label creates no output directory" absent "$(if [[ -e "$i94_out" ]]; then echo present; else echo absent; fi)"
done

i94_tree="$SCRATCH_DIR/i94-build"
i94_cwd="$i94_tree/cwd/a/b"
i94_manifest_path="$i94_tree/plugin-manifest.json"
mkdir -p "$i94_cwd/build" "$i94_tree/cwd/decoy94" "$i94_tree/tmp"
printf 'keep\n' > "$i94_tree/cwd/decoy94/precious.txt"
i94_manifest '../../../decoy94' > "$i94_manifest_path"
i94_default_prepare() (
    cd "$i94_cwd"
    TMPDIR="$i94_tree/tmp" "$PREPARE_SCRIPT" --github-user harness-fixture-user "$@" "$i94_manifest_path" \
        >"$i94_stdout" 2>"$i94_stderr"
)
i94_before=$(i94_snapshot "$i94_tree")
i94_refusal "#94 T3b default output" "name: ../../../decoy94 is not a single path component" \
    "in $i94_manifest_path" i94_default_prepare
assert_eq "#94 T3b preserves build parent and decoy" "$i94_before" "$(i94_snapshot "$i94_tree")"

for i94_field in skills commands agents; do
    case "$i94_field" in
        skills) i94_name='../../../pp_victim94/landed'; i94_source='.' ;;
        commands) i94_name='../c94'; i94_source='entry.md' ;;
        agents) i94_name='../a94'; i94_source='entry.md' ;;
    esac
    i94_fixture="i94-$i94_field"
    i94_dir="$PREPARE_FIXTURE_DIR/$i94_fixture"
    i94_tree="$SCRATCH_DIR/i94-output-$i94_field"
    mkdir -p "$i94_dir" "$i94_tree/build"
    cp "$PREPARE_FIXTURE_DIR/legacy-plugin/SKILL.md" "$i94_dir/SKILL.md"
    printf 'Fixture source.\n' > "$i94_dir/entry.md"
    i94_manifest ok94-plugin | jq --arg key "$i94_field" --arg n "$i94_name" --arg s "$i94_source" \
        '.[$key] = [{name: $n, source: $s}]' > "$i94_dir/plugin-manifest.json"
    i94_before=$(i94_snapshot "$i94_tree")
    i94_refusal "#94 T4 $i94_field" "${i94_field}[0].name: $i94_name is not a single path component" \
        "in $i94_dir/plugin-manifest.json" run_prepare "$i94_fixture" "$i94_stdout" "$i94_stderr" \
        "$PREPARE_TMPDIR" "$i94_tree/build/plugin"
    assert_eq "#94 T4 $i94_field preserves output tree" "$i94_before" "$(i94_snapshot "$i94_tree")"
done

i94_tree="$SCRATCH_DIR/i94-argv"
i94_mono="$i94_tree/mono/m"
i94_home="$i94_tree/home/skills"
seed_top_level_skill "$i94_mono"
mkdir -p "$i94_home" "$i94_tree/home/evil94/scripts" "$i94_tree/mono/evil94/scripts"
cp "$i94_mono/seed-skill/SKILL.md" "$i94_tree/home/evil94/SKILL.md"
printf 'keep\n' > "$i94_tree/mono/evil94/scripts/precious.txt"
i94_before=$(i94_snapshot "$i94_tree")
for i94_flag in --skills --add; do
    i94_refusal "#94 T5 $i94_flag" "../evil94 is not a single path component" "$i94_flag" \
        run_sync "$i94_home" "$i94_mono" "$i94_stdout" "$i94_stderr" "$i94_flag" ../evil94
    i94_refusal "#94 T5 $i94_flag init" "$(printf %q $'tail\n') is not a single path component" "$i94_flag" \
        run_sync "$i94_home" "$i94_tree/new" "$i94_stdout" "$i94_stderr" --init --public "$i94_flag" $'seed-skill,,tail\n,'
    assert_eq "#94 T5 $i94_flag preserves source, destination and init parent" "$i94_before" "$(i94_snapshot "$i94_tree")"
done

# Explicitly selected hidden sources are outside the ordinary manifest glob.
i94_dir="$i94_home/.selected"
mkdir -p "$i94_dir"
cp "$i94_mono/seed-skill/SKILL.md" "$i94_dir/SKILL.md"
i94_manifest ok94-plugin | jq '.agents = [{name: "a/b", source: "SKILL.md"}]' > "$i94_dir/plugin-manifest.json"
i94_before=$(i94_snapshot "$i94_tree")
i94_refusal "#94 selected dot-directory" "$i94_dir/plugin-manifest.json: agents[0].name: a/b is not a single path component" \
    "Nothing was changed" run_sync "$i94_home" "$i94_mono" "$i94_stdout" "$i94_stderr" --skills .selected
assert_eq "#94 selected dot-directory preserves monorepo" "$i94_before" "$(i94_snapshot "$i94_tree")"

# The same refusal through --add.
i94_refusal "#94 selected dot-directory via --add" "$i94_dir/plugin-manifest.json: agents[0].name: a/b is not a single path component" \
    "Nothing was changed" run_sync "$i94_home" "$i94_mono" "$i94_stdout" "$i94_stderr" --add .selected
assert_eq "#94 selected dot-directory via --add preserves monorepo" "$i94_before" "$(i94_snapshot "$i94_tree")"
rm -rf "$i94_dir"

# Positive control: a valid manifest in a selected dot-directory syncs.
i94_dir="$i94_home/.selected2"
mkdir -p "$i94_dir"
cp "$i94_mono/seed-skill/SKILL.md" "$i94_dir/SKILL.md"
printf 'Agent body.\n' > "$i94_dir/agent-src.md"
i94_manifest ok94-plugin | jq '.agents = [{name: "ok-agent", source: "agent-src.md"}]' > "$i94_dir/plugin-manifest.json"
i94_rc=0
run_sync "$i94_home" "$i94_mono" "$i94_stdout" "$i94_stderr" --skills .selected2 || i94_rc=$?
assert_eq "#94 selected dot-directory with a valid manifest exits 0" 0 "$i94_rc"
assert_file_exists "#94 selected dot-directory publishes the agent" "$i94_mono/.selected2/agents/ok-agent.md"

i94_tree="$SCRATCH_DIR/i94-positive"
mkdir -p "$i94_tree/home"
seed_top_level_skill "$i94_tree/mono"
i94_manifest_path="$i94_tree/mono/seed-skill/plugin-manifest.json"
i94_manifest ok94-plugin | jq '.skills[0].name = "seed-skill"' > "$i94_manifest_path"
i94_rc=0
run_sync "$i94_tree/home" "$i94_tree/mono" "$i94_stdout" "$i94_stderr" || i94_rc=$?
assert_eq "#94 T6(a) builds a valid top-level manifest" 0 "$i94_rc"
assert_file_exists "#94 T6(a) publishes plugin.json" "$i94_tree/mono/plugins/ok94-plugin/.claude-plugin/plugin.json"

for i94_name in 'ok94-plugin' '-n' 'my skill' 'UPPER' '' '.' '..' 'a/b' $'a\nb' $'a\rb' $'a\tb' $'tail\n' $'x\177'; do
    case "$i94_name" in ok94-plugin|-n|'my skill'|UPPER) i94_want=0 ;; *) i94_want=1 ;; esac
    i94_rc=0
    r195_lib is_path_component "$i94_name" || i94_rc=$?
    assert_eq "#94 T6(b) is_path_component $(printf %q "$i94_name")" "$i94_want" "$i94_rc"
done

# Check all diagnostics in one call, including indexes after skipped entries
# and fallback names from the filesystem. Non-arrays have no indexed names.
i94_manifest_path="$SCRATCH_DIR/i94-fields.json"
printf '%s\n' '{"name":null,"skills":[false,"a\n",{"name":7}],"commands":["skip",{}],"agents":{}}' > "$i94_manifest_path"
i94_rc=0
i94_errors=$(r195_lib manifest_name_errors "$i94_manifest_path" $'dir\n') || i94_rc=$?
assert_eq "#94 multiple invalid names exit 1" 1 "$i94_rc"
assert_eq "#94 every field keeps its index, type and complete value" \
    "$(printf 'name: %q is not a single path component\nskills[1].name: %q is not a single path component\nskills[2].name: is a number, not a string\ncommands[1].name: is a null, not a string' $'dir\n' $'a\n')" "$i94_errors"
printf '%s\n' '{"skills":{},"commands":false,"agents":"unused"}' > "$i94_manifest_path"
i94_rc=0
i94_errors=$(r195_lib manifest_name_errors "$i94_manifest_path" 'my skill') || i94_rc=$?
assert_eq "#94 a safe fallback with non-array collections exits 0" 0 "$i94_rc"
assert_eq "#94 safe names have no diagnostics" "" "$i94_errors"
i94_rc=0
i94_errors=$(r195_lib manifest_name_errors "$i94_manifest_path") || i94_rc=$?
assert_eq "#94 a missing name without fallback exits 1" 1 "$i94_rc"
assert_eq "#94 a missing name without fallback is identified" "name: missing" "$i94_errors"

# A real tab in a name is a control character.
printf '%s\n' '{"name":"a\tb"}' > "$i94_manifest_path"
i94_rc=0
i94_errors=$(r195_lib manifest_name_errors "$i94_manifest_path") || i94_rc=$?
assert_eq "#94 a name holding a tab exits 1" 1 "$i94_rc"
assert_eq "#94 a name holding a tab is identified" \
    "$(printf 'name: %q is not a single path component' $'a\tb')" "$i94_errors"

# NUL: bash drops the NUL byte on decode, so it is detected while the value is
# still JSON and refused with its own diagnostic.
printf '%s\n' '{"name":"a\u0000b"}' > "$i94_manifest_path"
i94_rc=0
i94_errors=$(r195_lib manifest_name_errors "$i94_manifest_path" 2>/dev/null) || i94_rc=$?
assert_eq "#94 an embedded NUL in a\\u0000b exits 1" 1 "$i94_rc"
assert_eq "#94 an embedded NUL is identified" "name: contains a NUL byte, not a single path component" "$i94_errors"
printf '%s\n' '{"name":"..\u0000"}' > "$i94_manifest_path"
i94_rc=0
i94_errors=$(r195_lib manifest_name_errors "$i94_manifest_path" 2>/dev/null) || i94_rc=$?
assert_eq "#94 a name that is .. once the NUL is dropped exits 1" 1 "$i94_rc"
# A trailing NUL on an otherwise valid name: only the NUL check can refuse it,
# so a check that skipped the last character would turn this red.
printf '%s\n' '{"name":"ab\u0000"}' > "$i94_manifest_path"
i94_rc=0
i94_errors=$(r195_lib manifest_name_errors "$i94_manifest_path" 2>/dev/null) || i94_rc=$?
assert_eq "#94 a trailing NUL in ab\\u0000 exits 1" 1 "$i94_rc"
assert_eq "#94 a trailing NUL is identified" "name: contains a NUL byte, not a single path component" "$i94_errors"

# Fail closed: when the record read yields nothing, the loop processes no
# record. A shadowed jq that prints nothing and exits 0 drives that path.
i94_shadow_jq_errors() { jq() { return 0; }; manifest_name_errors "$@"; }
printf '%s\n' '{"name":"ok94-plugin"}' > "$i94_manifest_path"
i94_rc=0
i94_errors=$(r195_lib i94_shadow_jq_errors "$i94_manifest_path") || i94_rc=$?
assert_eq "#94 an unreadable record set exits 1" 1 "$i94_rc"
assert_eq "#94 an unreadable record set is identified" "could not read manifest names" "$i94_errors"

# Backstop in the auto-build loop: the early pass reads names with `jq -rs`;
# the loop re-reads with its own expression. A PATH shim that returns a
# traversing name only for that exact expression makes the two reads differ.
i94_tree="$SCRATCH_DIR/i94-backstop"
i94_shim="$i94_tree/shim"
i94_real_jq="$(command -v jq)"
mkdir -p "$i94_shim" "$i94_tree/home" "$i94_tree/mono"
seed_top_level_skill "$i94_tree/mono"
mkdir -p "$i94_tree/home/bs94"
cp "$i94_tree/mono/seed-skill/SKILL.md" "$i94_tree/home/bs94/SKILL.md"
i94_manifest ok94-plugin > "$i94_tree/home/bs94/plugin-manifest.json"
cat > "$i94_shim/jq" <<SHIM
#!/bin/bash
if [[ "\$1" == -jr && "\$2" == 'if .name == null then empty else .name, "." end' ]]; then
  printf '../escape94.'
  exit 0
fi
exec "$i94_real_jq" "\$@"
SHIM
chmod +x "$i94_shim/jq"
i94_rc=0
PATH="$i94_shim:$PATH" run_sync "$i94_tree/home" "$i94_tree/mono" "$i94_stdout" "$i94_stderr" || i94_rc=$?
assert_eq "#94 backstop in the auto-build loop exits 1" 1 "$i94_rc"
assert_contains "#94 backstop in the auto-build loop names the plugin name" \
    "plugin name <../escape94> is not a single path component" "$(cat "$i94_stderr")"

# Same backstop with a trailing newline before the sentinel dot. A trim that
# goes through command substitution would strip the newline and accept "bad94".
cat > "$i94_shim/jq" <<SHIM
#!/bin/bash
if [[ "\$1" == -jr && "\$2" == 'if .name == null then empty else .name, "." end' ]]; then
  printf 'bad94\n.'
  exit 0
fi
exec "$i94_real_jq" "\$@"
SHIM
chmod +x "$i94_shim/jq"
i94_rc=0
PATH="$i94_shim:$PATH" run_sync "$i94_tree/home" "$i94_tree/mono" "$i94_stdout" "$i94_stderr" || i94_rc=$?
assert_eq "#94 backstop keeps a trailing newline in the plugin name and exits 1" 1 "$i94_rc"
assert_contains "#94 backstop with a trailing newline names the plugin name" \
    "plugin name <$(printf %q $'bad94\n')> is not a single path component" "$(cat "$i94_stderr")"

# ---------------------------------------------------------------------------
# Review fixes for #396 (#370, #379).
# ---------------------------------------------------------------------------
rf396="$SCRATCH_DIR/rf396"
rf396_lib="$(dirname "$SYNC_SCRIPT")/_lib.sh"

# #401: a published copy that holds a secret-like file (.env*, *.pem, *.key, any
# letter case, any file type) refuses the whole sync with exit 1, names every
# file and writes nothing. Nothing is removed in place.
r401="$SCRATCH_DIR/r401"
mkdir -p "$r401/skills" "$r401/repo"
seed_top_level_skill "$r401/skills"
seed_top_level_skill "$r401/repo"
r401_skill="$r401/skills/seed-skill"
r401_plugin="$r401/repo/plugins/pack"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$r401_skill/plugin-manifest.json"
mkdir -p "$r401_skill/scripts" "$r401_skill/references"
printf 'one\n' > "$r401_skill/scripts/keep"
printf 'one\n' > "$r401_skill/references/keep"
rc401=0
run_sync "$r401/skills" "$r401/repo" "$SCRATCH_DIR/r401.out" "$SCRATCH_DIR/r401.err" || rc401=$?
assert_eq "#401 first sync builds the plugin" 0 "$rc401"
printf '\nHand-written README line.\n' >> "$r401_plugin/README.md"
mkdir -p "$r401_plugin/hooks"
printf 'hook\n' > "$r401_plugin/hooks/keep"
# Positive control: the fixture with no planted file syncs cleanly, twice.
rc401=0
run_sync "$r401/skills" "$r401/repo" "$SCRATCH_DIR/r401.out" "$SCRATCH_DIR/r401.err" || rc401=$?
assert_eq "#401 control: an unchanged sync with no secret-like file exits 0" 0 "$rc401"
assert_not_contains "#401 control: the clean sync names no secret-like file" "secret-like" "$(cat "$SCRATCH_DIR/r401.err")"

# check_refused401 <label> <expected-name>... : sync (real and --dry-run) must
# exit 1, name each file and leave the whole fixture byte-identical.
check_refused401() {
    local label="$1" before rc name
    shift
    before="$(tree_digest "$r401")"
    for mode in real dry; do
        rc=0
        if [[ "$mode" == dry ]]; then
            run_sync "$r401/skills" "$r401/repo" "$SCRATCH_DIR/r401.out" "$SCRATCH_DIR/r401.err" --dry-run || rc=$?
        else
            run_sync "$r401/skills" "$r401/repo" "$SCRATCH_DIR/r401.out" "$SCRATCH_DIR/r401.err" || rc=$?
        fi
        assert_eq "#401 $label: $mode run exits 1" 1 "$rc"
        for name in "$@"; do
            assert_line_present "#401 $label: $mode run names $name" \
                "Error: $name is a secret-like file in a published copy" "$(cat "$SCRATCH_DIR/r401.err")"
        done
        assert_eq "#401 $label: $mode run writes nothing" "$before" "$(tree_digest "$r401")"
    done
}
# Each case is planted, refused, then removed by hand, as a person would.
touch "$r401_plugin/.env.stale"
check_refused401 "a plugin root .env file" plugins/pack/.env.stale
rm -f "$r401_plugin/.env.stale"
touch "$r401_plugin/hooks/old.KEY"
check_refused401 "an upper-case key under hooks/ in an unchanged plugin" plugins/pack/hooks/old.KEY
rm -f "$r401_plugin/hooks/old.KEY"
touch "$r401_plugin/skills/seed-skill/X.PEM"
check_refused401 "an upper-case pem at a skill root" plugins/pack/skills/seed-skill/X.PEM
rm -f "$r401_plugin/skills/seed-skill/X.PEM"
touch "$r401_plugin/skills/seed-skill/scripts/.ENV"
mkdir -p "$r401/repo/seed-skill/references"
touch "$r401/repo/seed-skill/references/old.pem"
check_refused401 "two files: a plugin copy and a top-level skill copy" \
    plugins/pack/skills/seed-skill/scripts/.ENV seed-skill/references/old.pem
rm -f "$r401_plugin/skills/seed-skill/scripts/.ENV" "$r401/repo/seed-skill/references/old.pem"
mkdir -p "$r401_plugin/hooks/vendor.pem"
check_refused401 "a directory with a secret-like name" plugins/pack/hooks/vendor.pem
rmdir "$r401_plugin/hooks/vendor.pem"
mkdir -p "$r401_plugin/.claude"
touch "$r401_plugin/.claude/x.key"
check_refused401 "a key under the plugin's .claude folder" plugins/pack/.claude/x.key
rm -rf "$r401_plugin/.claude"
# A hidden top-level skill copy is checked too.
mkdir -p "$r401/skills/.hid" "$r401/repo/.hid"
cp "$r401/skills/seed-skill/SKILL.md" "$r401/skills/.hid/SKILL.md"
cp "$r401/skills/seed-skill/SKILL.md" "$r401/repo/.hid/SKILL.md"
touch "$r401/repo/.hid/old.key"
check_refused401 "a hidden top-level skill copy" .hid/old.key
rm -rf "$r401/skills/.hid" "$r401/repo/.hid"
# X-014: glob settings the caller passes in (an exported SHELLOPTS=noglob, or
# BASHOPTS=failglob / dotglob) must not skip the top-level scan. A wrapper
# exports them, so the sync script's own bash starts with them on.
x14_sync_real="$SYNC_SCRIPT"
mkdir -p "$r401/repo/seed-skill/references"
touch "$r401/repo/seed-skill/references/x14.pem"
for x14_opts in "SHELLOPTS=braceexpand:hashall:interactive-comments:noglob" "BASHOPTS=failglob" "BASHOPTS=dotglob"; do
    x14_wrap="$SCRATCH_DIR/x14-sync-${x14_opts%%=*}-${x14_opts##*[=:]}.sh"
    printf '#!/bin/sh\nexec env %s bash "%s" "$@"\n' "$x14_opts" "$x14_sync_real" > "$x14_wrap"
    chmod +x "$x14_wrap"
    SYNC_SCRIPT="$x14_wrap"
    check_refused401 "a top-level copy under an inherited $x14_opts" seed-skill/references/x14.pem
    SYNC_SCRIPT="$x14_sync_real"
done
rm -f "$r401/repo/seed-skill/references/x14.pem"
# A top-level folder whose name starts with two dots is enumerated too: the
# glob needs its own pattern for it.
mkdir -p "$r401/skills/..x" "$r401/repo/..x"
cp "$r401/skills/seed-skill/SKILL.md" "$r401/skills/..x/SKILL.md"
cp "$r401/skills/seed-skill/SKILL.md" "$r401/repo/..x/SKILL.md"
touch "$r401/repo/..x/old.key"
check_refused401 "a top-level skill copy whose name starts with two dots" ..x/old.key
rm -rf "$r401/skills/..x" "$r401/repo/..x"
# X-001: a top-level copy whose SKILL.md is missing is still a copy (the source
# has one, so the sync would write into it).
rm -f "$r401/repo/seed-skill/SKILL.md"
mkdir -p "$r401/repo/seed-skill/scripts"
touch "$r401/repo/seed-skill/scripts/old.key"
check_refused401 "a top-level copy with no SKILL.md" seed-skill/scripts/old.key
rm -f "$r401/repo/seed-skill/scripts/old.key"
cp "$r401/skills/seed-skill/SKILL.md" "$r401/repo/seed-skill/SKILL.md"
# Only .git is pruned.
mkdir -p "$r401_plugin/.git"
touch "$r401_plugin/.git/x.key"
rc401=0
run_sync "$r401/skills" "$r401/repo" "$SCRATCH_DIR/r401.out" "$SCRATCH_DIR/r401.err" || rc401=$?
assert_eq "#401 a key inside a .git folder is not a published file" 0 "$rc401"
rm -rf "$r401_plugin/.git"
# A scan that cannot read a folder refuses (not under plugins/, where the
# symlink check would fail first).
mkdir -p "$r401/repo/seed-skill/references/locked"
chmod 000 "$r401/repo/seed-skill/references/locked"
if [[ -r "$r401/repo/seed-skill/references/locked" ]]; then
    echo "SKIP: #401 unreadable-folder case (running as root)"
else
    rc401=0
    run_sync "$r401/skills" "$r401/repo" "$SCRATCH_DIR/r401.out" "$SCRATCH_DIR/r401.err" || rc401=$?
    assert_eq "#401 an unreadable folder in a published copy refuses the sync" 1 "$rc401"
    assert_contains "#401 the unreadable folder is reported as a failed scan" \
        "could not check the published copies for secret-like files" "$(cat "$SCRATCH_DIR/r401.err")"
fi
chmod 755 "$r401/repo/seed-skill/references/locked"
rmdir "$r401/repo/seed-skill/references/locked"

# A monorepo path that holds a newline: the glob yields each folder whole,
# so the copy is still scanned (X-008).
nl401="$SCRATCH_DIR/nl"$'\n'"repo"
mkdir -p "$SCRATCH_DIR/nl401-skills" "$nl401/seed-skill/scripts"
seed_top_level_skill "$SCRATCH_DIR/nl401-skills"
seed_top_level_skill "$nl401"
mkdir -p "$SCRATCH_DIR/nl401-skills/seed-skill/scripts"
printf 'one\n' > "$SCRATCH_DIR/nl401-skills/seed-skill/scripts/keep"
touch "$nl401/seed-skill/scripts/old.key"
rc401=0
run_sync "$SCRATCH_DIR/nl401-skills" "$nl401" "$SCRATCH_DIR/nl401.out" "$SCRATCH_DIR/nl401.err" || rc401=$?
assert_eq "#401 a monorepo path with a newline: a secret-like file in a top-level copy refuses" 1 "$rc401"
assert_contains "#401 a monorepo path with a newline: the refusal names the file" \
    "seed-skill/scripts/old.key" "$(cat "$SCRATCH_DIR/nl401.err")"

# A monorepo root that cannot be listed cannot be checked, so the run stops (X-002).
un401="$SCRATCH_DIR/un401"
mkdir -p "$SCRATCH_DIR/un401-skills" "$un401"
seed_top_level_skill "$SCRATCH_DIR/un401-skills"
seed_top_level_skill "$un401"
chmod 311 "$un401"
if [[ -r "$un401" ]]; then
    echo "SKIP: #401 unreadable-root case (running as root)"
else
    rc401=0
    run_sync "$SCRATCH_DIR/un401-skills" "$un401" "$SCRATCH_DIR/un401.out" "$SCRATCH_DIR/un401.err" || rc401=$?
    assert_eq "#401 an unreadable monorepo root exits 1" 1 "$rc401"
    assert_contains "#401 an unreadable monorepo root says nothing was changed" \
        "cannot be read, so its layout and published copies cannot be checked. Nothing was changed." "$(cat "$SCRATCH_DIR/un401.err")"
fi
chmod 755 "$un401"
# An in-repo skill (its own source) is a source, not a copy: not checked.
mkdir -p "$r401/repo/in-repo"
cat > "$r401/repo/in-repo/SKILL.md" <<'INREPO'
---
name: in-repo
description: In-repo fixture skill with no local copy. Use when: testing.
metadata:
  version: 1.0.0
---

# in-repo
INREPO
touch "$r401/repo/in-repo/.env"
rc401=0
run_sync "$r401/skills" "$r401/repo" "$SCRATCH_DIR/r401.out" "$SCRATCH_DIR/r401.err" || rc401=$?
assert_eq "#401 an in-repo skill source with a .env is not refused" 0 "$rc401"
assert_file_exists "#401 the in-repo source's .env is left alone" "$r401/repo/in-repo/.env"
rm -rf "$r401/repo/in-repo"
assert_contains "#401 the hand-written plugin README survives every case" "Hand-written README line." "$(cat "$r401_plugin/README.md")"

# X-018: upper-case secret names (no lower-case twin) at a source skill root are
# left out of a full skill copy, in the build and in the synced plugin. A
# lower-case-only exclude pattern fails here.
x18="$SCRATCH_DIR/x18"
mkdir -p "$x18/skills" "$x18/repo"
seed_top_level_skill "$x18/skills"
seed_top_level_skill "$x18/repo"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$x18/skills/seed-skill/plugin-manifest.json"
touch "$x18/skills/seed-skill/.ENV" "$x18/skills/seed-skill/X.PEM" "$x18/skills/seed-skill/A.KEY"
rc401=0
"$PREPARE_SCRIPT" --github-user fixture --output-dir "$x18/build" "$x18/skills/seed-skill/plugin-manifest.json" \
    >"$SCRATCH_DIR/x18.out" 2>"$SCRATCH_DIR/x18.err" || rc401=$?
assert_eq "X-018 a build of a skill with upper-case secret names succeeds" 0 "$rc401"
assert_eq "X-018 the build leaves out upper-case secret names" "" \
    "$(find "$x18/build" \( -iname '.env*' -o -iname '*.pem' -o -iname '*.key' \) -print)"
rc401=0
run_sync "$x18/skills" "$x18/repo" "$SCRATCH_DIR/x18.out" "$SCRATCH_DIR/x18.err" || rc401=$?
assert_eq "X-018 a sync of that skill succeeds" 0 "$rc401"
assert_file_exists "X-018 the plugin is built" "$x18/repo/plugins/pack/skills/seed-skill/SKILL.md"
assert_eq "X-018 the synced plugin leaves out upper-case secret names" "" \
    "$(find "$x18/repo" \( -iname '.env*' -o -iname '*.pem' -o -iname '*.key' \) -print)"

# X-016 and X-017: the rebuild removes stale cache files that only it reaches
# (plugins/<p>/hooks/), and a folder copied with a read-only mode (0555) does
# not stop it: it finishes, and the hand-written README is kept.
x16="$SCRATCH_DIR/x16"
mkdir -p "$x16/skills" "$x16/repo"
seed_top_level_skill "$x16/skills"
seed_top_level_skill "$x16/repo"
x16_skill="$x16/skills/seed-skill"
x16_plugin="$x16/repo/plugins/pack"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$x16_skill/plugin-manifest.json"
mkdir -p "$x16_skill/assets"
printf 'asset\n' > "$x16_skill/assets/keep"
chmod 555 "$x16_skill/assets"
rc401=0
run_sync "$x16/skills" "$x16/repo" "$SCRATCH_DIR/x16.out" "$SCRATCH_DIR/x16.err" || rc401=$?
assert_eq "X-016 first sync of a skill with a read-only folder succeeds" 0 "$rc401"
assert_eq "X-016 the read-only mode is copied to the plugin" 555 \
    "$(stat -c '%a' "$x16_plugin/skills/seed-skill/assets" 2>/dev/null || stat -f '%Lp' "$x16_plugin/skills/seed-skill/assets")"
printf '\nHand-written README line.\n' >> "$x16_plugin/README.md"
chmod u+w "$x16_plugin/skills/seed-skill/assets"
mkdir -p "$x16_plugin/skills/seed-skill/assets/__pycache__" "$x16_plugin/hooks/__pycache__"
touch "$x16_plugin/skills/seed-skill/assets/__pycache__/m.pyc" "$x16_plugin/hooks/__pycache__/h.pyc" "$x16_plugin/hooks/stale.pyc"
chmod 555 "$x16_plugin/skills/seed-skill/assets"
# Protected names in the destination must survive the rebuild.
mkdir -p "$x16_plugin/.git" "$x16_plugin/.claude"
printf 'ref\n' > "$x16_plugin/.git/HEAD"
touch "$x16_plugin/.claude/x" "$x16_plugin/.DS_Store"
printf '\nAn added line.\n' >> "$x16_skill/SKILL.md"
rc401=0
run_sync "$x16/skills" "$x16/repo" "$SCRATCH_DIR/x16.out" "$SCRATCH_DIR/x16.err" || rc401=$?
assert_contains "X-016 the SKILL.md change triggers a rebuild" "Auto-build plugin: pack" "$(cat "$SCRATCH_DIR/x16.out")"
assert_eq "X-016 a rebuild over a read-only folder with a stale cache finishes" 0 "$rc401"
assert_contains "X-016 the rebuild keeps the hand-written README" "Hand-written README line." "$(cat "$x16_plugin/README.md")"
assert_contains "X-016 the rebuild copies the SKILL.md change" "An added line." "$(cat "$x16_plugin/skills/seed-skill/SKILL.md")"
assert_eq "X-016 the stale cache in the read-only folder is removed" absent \
    "$([[ -e "$x16_plugin/skills/seed-skill/assets/__pycache__" ]] && echo present || echo absent)"
assert_eq "X-017 the rebuild removes stale cache files under hooks/" "" \
    "$(find "$x16_plugin/hooks" \( -name __pycache__ -o -name '*.pyc' \) -print 2>/dev/null)"
assert_file_exists "protect: a rebuild keeps the destination .git/HEAD" "$x16_plugin/.git/HEAD"
assert_file_exists "protect: a rebuild keeps the destination .claude file" "$x16_plugin/.claude/x"
assert_file_exists "protect: a rebuild keeps the destination .DS_Store" "$x16_plugin/.DS_Store"
chmod -R u+w "$x16" 2>/dev/null || true

# X-016 through copy_dir: a resync of a read-only scripts/ folder (mode 0555)
# with a stale cache in the copy finishes and removes the cache, in the
# top-level skill copy and in the plugin copy.
x16b="$SCRATCH_DIR/x16b"
mkdir -p "$x16b/skills" "$x16b/repo"
seed_top_level_skill "$x16b/skills"
seed_top_level_skill "$x16b/repo"
x16b_skill="$x16b/skills/seed-skill"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$x16b_skill/plugin-manifest.json"
mkdir -p "$x16b_skill/scripts"
printf 'one\n' > "$x16b_skill/scripts/keep"
chmod 555 "$x16b_skill/scripts"
rc401=0
run_sync "$x16b/skills" "$x16b/repo" "$SCRATCH_DIR/x16b.out" "$SCRATCH_DIR/x16b.err" || rc401=$?
assert_eq "X-016 copy_dir: first sync of a read-only scripts/ folder succeeds" 0 "$rc401"
for x16b_dst in "$x16b/repo/seed-skill/scripts" "$x16b/repo/plugins/pack/skills/seed-skill/scripts"; do
    chmod u+w "$x16b_dst"
    mkdir -p "$x16b_dst/__pycache__"
    touch "$x16b_dst/__pycache__/m.pyc"
    chmod 555 "$x16b_dst"
done
chmod u+w "$x16b_skill/scripts"
printf 'two\n' >> "$x16b_skill/scripts/keep"
chmod 555 "$x16b_skill/scripts"
rc401=0
run_sync "$x16b/skills" "$x16b/repo" "$SCRATCH_DIR/x16b.out" "$SCRATCH_DIR/x16b.err" || rc401=$?
assert_eq "X-016 copy_dir: a resync over read-only copies with a stale cache finishes" 0 "$rc401"
for x16b_dst in "$x16b/repo/seed-skill/scripts" "$x16b/repo/plugins/pack/skills/seed-skill/scripts"; do
    assert_eq "X-016 copy_dir: the stale cache is removed from ${x16b_dst#"$x16b"/}" absent \
        "$([[ -e "$x16b_dst/__pycache__" ]] && echo present || echo absent)"
    assert_contains "X-016 copy_dir: the change reaches ${x16b_dst#"$x16b"/}" two "$(cat "$x16b_dst/keep")"
done
chmod -R u+w "$x16b" 2>/dev/null || true

# X-017 through --add-plugin (copy_build_into): a stale cache under the
# destination's hooks/ is removed, and the README there is kept.
x17="$SCRATCH_DIR/x17"
mkdir -p "$x17/repo" "$RUN_CWD/build/x17-pack/.claude-plugin" "$RUN_CWD/build/x17-pack/skills/x17-skill"
seed_top_level_skill "$x17/repo"
echo '{"name": "x17-pack", "version": "0.1.0", "description": "x17 fixture"}' > "$RUN_CWD/build/x17-pack/.claude-plugin/plugin.json"
printf -- '---\nname: x17-skill\ndescription: Fixture skill. Use when: testing.\nmetadata:\n  version: 0.1.0\n---\n\n# x17-skill\n' \
    > "$RUN_CWD/build/x17-pack/skills/x17-skill/SKILL.md"
printf '# x17-pack\n\nGenerated README.\n' > "$RUN_CWD/build/x17-pack/README.md"
mkdir -p "$x17/repo/plugins/x17-pack/hooks/__pycache__"
touch "$x17/repo/plugins/x17-pack/hooks/__pycache__/h.pyc"
printf '# x17-pack\n\nHand-written README line. `x17-skill`\n' > "$x17/repo/plugins/x17-pack/README.md"
mkdir -p "$x17/repo/plugins/x17-pack/.git" "$x17/repo/plugins/x17-pack/.claude"
printf 'ref\n' > "$x17/repo/plugins/x17-pack/.git/HEAD"
touch "$x17/repo/plugins/x17-pack/.claude/x" "$x17/repo/plugins/x17-pack/.DS_Store"
rc401=0
run_sync "$SKILLS_HOME_FIXTURE" "$x17/repo" "$SCRATCH_DIR/x17.out" "$SCRATCH_DIR/x17.err" --add-plugin x17-pack || rc401=$?
assert_eq "X-017 --add-plugin over a stale cache succeeds" 0 "$rc401"
assert_file_exists "X-017 --add-plugin copies the plugin" "$x17/repo/plugins/x17-pack/skills/x17-skill/SKILL.md"
assert_eq "X-017 --add-plugin removes the stale cache under hooks/" absent \
    "$([[ -e "$x17/repo/plugins/x17-pack/hooks/__pycache__" ]] && echo present || echo absent)"
assert_contains "X-017 --add-plugin keeps the hand-written README" "Hand-written README line." "$(cat "$x17/repo/plugins/x17-pack/README.md")"
assert_file_exists "protect: --add-plugin keeps the destination .git/HEAD" "$x17/repo/plugins/x17-pack/.git/HEAD"
assert_file_exists "protect: --add-plugin keeps the destination .claude file" "$x17/repo/plugins/x17-pack/.claude/x"
assert_file_exists "protect: --add-plugin keeps the destination .DS_Store" "$x17/repo/plugins/x17-pack/.DS_Store"

# C-006: when rsync fails on the plugin destination, the hand-written README is
# put back, in --add-plugin (copy_build_into) and in the auto-build rebuild.
# The shim fails only for a destination that is <monorepo>/plugins/<name>/ (not
# the staging copy --add-plugin checks first) and scribbles over its README first; every other rsync call runs the real one.
c006_real_rsync="$(command -v rsync)"
c006_shim="$SCRATCH_DIR/c006-shim"
C006_LOG="$SCRATCH_DIR/c006-shim.log"
: > "$C006_LOG"
mkdir -p "$c006_shim"
cat > "$c006_shim/rsync" <<SHIM
#!/bin/bash
last="\${!#}"
if [[ "\$last" == "\$C006_ROOT"/plugins/*/ ]]; then
    printf '%s\n' "\$last" >> "\$C006_LOG"
    printf 'JUNK from the failed rsync\n' > "\${last}README.md"
    exit 23
fi
exec "$c006_real_rsync" "\$@"
SHIM
chmod +x "$c006_shim/rsync"
# run_sync_c006 <skills-home> <monorepo> <out> <err> [args...]: run_sync with the shim first on PATH.
run_sync_c006() {
    local rc=0
    ( export PATH="$c006_shim:$PATH" C006_ROOT="$2" C006_LOG; run_sync "$@" ) || rc=$?
    return "$rc"
}
# --add-plugin
printf '# x17-pack\n\nKept README text. `x17-skill`\n' > "$x17/repo/plugins/x17-pack/README.md"
printf 'changed\n' >> "$RUN_CWD/build/x17-pack/skills/x17-skill/SKILL.md"
cp "$x17/repo/plugins/x17-pack/README.md" "$SCRATCH_DIR/c006a.readme.orig"
rc401=0
run_sync_c006 "$SKILLS_HOME_FIXTURE" "$x17/repo" "$SCRATCH_DIR/c006a.out" "$SCRATCH_DIR/c006a.err" --add-plugin x17-pack || rc401=$?
assert_eq "C-006 --add-plugin: a failed rsync exits 1" 1 "$rc401"
assert_contains "C-006 --add-plugin: the shim ran and named the destination" "$x17/repo/plugins/x17-pack/" "$(cat "$C006_LOG")"
cmp -s "$SCRATCH_DIR/c006a.readme.orig" "$x17/repo/plugins/x17-pack/README.md" && cmp_rc=0 || cmp_rc=1
assert_eq "C-006 --add-plugin: the README is put back byte for byte" 0 "$cmp_rc"
assert_not_contains "C-006 --add-plugin: the junk the rsync left is gone" "JUNK" "$(cat "$x17/repo/plugins/x17-pack/README.md")"
rm -rf "$RUN_CWD/build/x17-pack"
# auto-build rebuild
c006="$SCRATCH_DIR/c006"
mkdir -p "$c006/skills" "$c006/repo"
seed_top_level_skill "$c006/skills"
seed_top_level_skill "$c006/repo"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$c006/skills/seed-skill/plugin-manifest.json"
rc401=0
run_sync "$c006/skills" "$c006/repo" "$SCRATCH_DIR/c006.out" "$SCRATCH_DIR/c006.err" || rc401=$?
assert_eq "C-006 rebuild: the first sync builds the plugin" 0 "$rc401"
printf '\nKept README text.\n' >> "$c006/repo/plugins/pack/README.md"
printf '\nAn added line.\n' >> "$c006/skills/seed-skill/SKILL.md"
cp "$c006/repo/plugins/pack/README.md" "$SCRATCH_DIR/c006.readme.orig"
: > "$C006_LOG"
rc401=0
run_sync_c006 "$c006/skills" "$c006/repo" "$SCRATCH_DIR/c006.out" "$SCRATCH_DIR/c006.err" || rc401=$?
assert_eq "C-006 rebuild: a failed rsync exits 1" 1 "$rc401"
assert_contains "C-006 rebuild: the shim ran and named the destination" "$c006/repo/plugins/pack/" "$(cat "$C006_LOG")"
cmp -s "$SCRATCH_DIR/c006.readme.orig" "$c006/repo/plugins/pack/README.md" && cmp_rc=0 || cmp_rc=1
assert_eq "C-006 rebuild: the README is put back byte for byte" 0 "$cmp_rc"
assert_not_contains "C-006 rebuild: the junk the rsync left is gone" "JUNK" "$(cat "$c006/repo/plugins/pack/README.md")"
assert_contains "C-006 rebuild: the error says the README was kept" "its README was kept" "$(cat "$SCRATCH_DIR/c006.err")"

# Plugin-only monorepo: plugins/ is the source, so only the --add-plugin
# destination is a published copy to check.
po401="$(po_fixture r401)"
mkdir -p "$RUN_CWD/build/po401/.claude-plugin" "$RUN_CWD/build/po401/skills/po401-skill"
echo '{"name": "po401", "version": "0.1.0", "description": "po401 fixture"}' > "$RUN_CWD/build/po401/.claude-plugin/plugin.json"
printf -- '---\nname: po401-skill\ndescription: Fixture skill. Use when: testing.\nmetadata:\n  version: 0.1.0\n---\n\n# po401-skill\n' \
    > "$RUN_CWD/build/po401/skills/po401-skill/SKILL.md"
printf '# po401\n\n`po401-skill`\n' > "$RUN_CWD/build/po401/README.md"
touch "$po401/plugins/pg/.env.example"
po_sync "$po401" r401-other --add-plugin po401
assert_eq "#401 plugin-only: a .env in another plugin's source does not block --add-plugin" 0 "$PO_RC"
po401b="$(po_fixture r401b)"
mkdir -p "$po401b/plugins/po401"
touch "$po401b/plugins/po401/OLD.PEM"
po401b_before="$(tree_digest "$po401b")"
po_sync "$po401b" r401-dest --add-plugin po401
assert_eq "#401 plugin-only: a secret-like file in the --add-plugin destination refuses" 1 "$PO_RC"
assert_line_present "#401 plugin-only: the refusal names the file" \
    "Error: plugins/po401/OLD.PEM is a secret-like file in a published copy" "$PO_ERR"
assert_eq "#401 plugin-only: the refusal writes nothing" "$po401b_before" "$(tree_digest "$po401b")"
po_sync "$po401b" r401-dest-dry --dry-run --add-plugin po401
assert_eq "#401 plugin-only: --dry-run with a secret-like file in the destination refuses" 1 "$PO_RC"
assert_line_present "#401 plugin-only: the --dry-run refusal names the file" \
    "Error: plugins/po401/OLD.PEM is a secret-like file in a published copy" "$PO_ERR"
assert_eq "#401 plugin-only: the --dry-run refusal writes nothing" "$po401b_before" "$(tree_digest "$po401b")"
rm -rf "$RUN_CWD/build/po401"

# copy_dir keeps .git, .claude and .DS_Store in a destination, and removes only
# the cache names: a secret-like name is left for the refusal to report.
protect401="$SCRATCH_DIR/protect401"
mkdir -p "$protect401/src" "$protect401/dst/.git" "$protect401/dst/.claude" "$protect401/dst/__pycache__"
printf 'new\n' > "$protect401/src/keep"
printf 'ref\n' > "$protect401/dst/.git/HEAD"
touch "$protect401/dst/.claude/x" "$protect401/dst/.DS_Store" "$protect401/dst/__pycache__/f" "$protect401/dst/stale.pyc"
( source "$rf396_lib"; DRY_RUN=false; copy_dir "$protect401/src" "$protect401/dst" fixture/ ) >/dev/null
assert_file_exists "protect: copy_dir keeps a destination .git/HEAD" "$protect401/dst/.git/HEAD"
assert_file_exists "protect: copy_dir keeps a destination .claude file" "$protect401/dst/.claude/x"
assert_file_exists "protect: copy_dir keeps a destination .DS_Store" "$protect401/dst/.DS_Store"
assert_eq "protect: copy_dir purges cache files" "" \
    "$(find "$protect401/dst" \( -name '__pycache__' -o -name '*.pyc' \) -print)"
assert_eq "protect: copy_dir copies the source file" "new" "$(cat "$protect401/dst/keep")"

# X-007: adding or removing the references directory resyncs the plugin.
mkdir -p "$rf396/x7/skills" "$rf396/x7/repo"
seed_top_level_skill "$rf396/x7/skills"
seed_top_level_skill "$rf396/x7/repo"
x7_skill="$rf396/x7/skills/seed-skill"
x7_plugin="$rf396/x7/repo/plugins/pack/skills/seed-skill"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$x7_skill/plugin-manifest.json"
mkdir -p "$x7_skill/scripts"
printf 'one\n' > "$x7_skill/scripts/keep"
rc396=0
run_sync "$rf396/x7/skills" "$rf396/x7/repo" "$SCRATCH_DIR/rf.out" "$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "X-007 first sync of a skill without references succeeds" 0 "$rc396"
assert_eq "X-007 the plugin starts without references" absent "$([[ -e "$x7_plugin/references" ]] && echo present || echo absent)"
mkdir -p "$x7_skill/references"
printf 'first reference\n' > "$x7_skill/references/new.md"
rc396=0
run_sync "$rf396/x7/skills" "$rf396/x7/repo" "$SCRATCH_DIR/rf.out" "$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "X-007 a sync after adding references succeeds" 0 "$rc396"
assert_eq "X-007 the first references file reaches the plugin" "first reference" "$(cat "$x7_plugin/references/new.md" 2>/dev/null)"
rm -rf "$x7_skill/references"
rc396=0
run_sync "$rf396/x7/skills" "$rf396/x7/repo" "$SCRATCH_DIR/rf.out" "$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "X-007 a sync after removing references succeeds" 0 "$rc396"
assert_eq "X-007 removing the source references removes them from the plugin" absent \
    "$([[ -e "$x7_plugin/references" ]] && echo present || echo absent)"
assert_file_exists "X-007 the plugin keeps its other files" "$x7_plugin/scripts/keep"

# X-006: links inside excluded directories are not copied, so they do not block.
# A link in copied content is still refused.
mkdir -p "$rf396/x6/skills" "$rf396/x6/repo"
seed_top_level_skill "$rf396/x6/skills"
seed_top_level_skill "$rf396/x6/repo"
x6_skill="$rf396/x6/skills/seed-skill"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$x6_skill/plugin-manifest.json"
mkdir -p "$x6_skill/scripts/node_modules/.bin" "$x6_skill/scripts/__pycache__"
printf 'one\n' > "$x6_skill/scripts/keep"
ln -s ../keep "$x6_skill/scripts/node_modules/.bin/tool"
ln -s ../keep "$x6_skill/scripts/__pycache__/link"
mkdir -p "$x6_skill/scripts/.env.local" "$x6_skill/scripts/vendor.pem"
ln -s ../keep "$x6_skill/scripts/.env.local/link"
ln -s ../keep "$x6_skill/scripts/vendor.pem/link"
rc396=0
run_sync "$rf396/x6/skills" "$rf396/x6/repo" "$SCRATCH_DIR/rf.out" "$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "X-006 sync accepts links inside excluded directories" 0 "$rc396"
assert_file_exists "X-006 the regular file is published" "$rf396/x6/repo/plugins/pack/skills/seed-skill/scripts/keep"
assert_eq "X-006 the excluded links are not published" "" \
    "$(find "$rf396/x6/repo" -type l -print)"
rc396=0
"$PREPARE_SCRIPT" --github-user fixture --output-dir "$rf396/x6/build" "$x6_skill/plugin-manifest.json" \
    >"$SCRATCH_DIR/rf.out" 2>"$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "X-006 prepare accepts links inside excluded directories" 0 "$rc396"
ln -s keep "$x6_skill/scripts/linked"
rc396=0
run_sync "$rf396/x6/skills" "$rf396/x6/repo" "$SCRATCH_DIR/rf.out" "$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "X-006 a link in copied content is still refused" 1 "$rc396"
assert_contains "X-006 the refusal names the symlink" "refusing to copy a symlink" "$(cat "$SCRATCH_DIR/rf.err")"
rm "$x6_skill/scripts/linked"

# X-002: explicit command and agent sources with secret-like names are refused
# before any write, through both entry points. Regular names still work (the
# allowed-roots fixture above publishes commands/local.md and agents/local.md).
check_refused_source secret-env commands "a secret-like filename" "refusing a secret-like filename"
check_refused_source secret-pem commands "a secret-like filename" "refusing a secret-like filename"
check_refused_source secret-key agents "a secret-like filename" "refusing a secret-like filename"
check_refused_source secret-env-agent agents "a secret-like filename" "refusing a secret-like filename"
check_refused_source secret-env-upper commands "an upper-case secret-like filename" "refusing a secret-like filename"
check_refused_source secret-pem-upper agents "an upper-case secret-like filename" "refusing a secret-like filename"

# C-006: the .Git alias case reports a skip when the volume is case-sensitive.
mkdir -p "$rf396/case"
touch "$rf396/case/probe"
if [[ -e "$rf396/case/PROBE" ]]; then
    assert_eq "C-006 a case-insensitive volume exercises the .Git alias" yes \
        "$(grep -q 'SKIP: git-alias' "$SCRATCH_DIR/git-alias.skip" 2>/dev/null && echo no || echo yes)"
else
    assert_eq "C-006 a case-sensitive volume reports the .Git alias skip" yes \
        "$(grep -q 'SKIP: git-alias' "$SCRATCH_DIR/git-alias.skip" 2>/dev/null && echo yes || echo no)"
fi

# C-007: filename patterns match scripts/pre-commit.sh, and findings carry the
# right path for unusual names and the other content alternatives.
hook_env=$(grep '^STAGED_ENV=' "$REPO_ROOT/scripts/pre-commit.sh" | sed -E "s/.*grep -E '([^']*)'.*/\1/")
hook_key=$(grep '^SECRET_FILES=' "$REPO_ROOT/scripts/pre-commit.sh" | sed -E "s/.*grep -E '([^']*)'.*/\1/")
lib_env=$(sed -n "s/^[[:space:]]*local path env_pattern='\(.*\)'\$/\1/p" "$rf396_lib")
lib_key=$(sed -n "s/^[[:space:]]*local key_pattern='\(.*\)'\$/\1/p" "$rf396_lib")
assert_eq "C-007 the hook's .env pattern is not empty" yes "$([[ -n "$hook_env" ]] && echo yes || echo no)"
assert_eq "C-007 the init scan uses the pre-commit .env filename pattern" "$hook_env" "$lib_env"
assert_eq "C-007 the hook's key pattern is not empty" yes "$([[ -n "$hook_key" ]] && echo yes || echo no)"
assert_eq "C-007 the init scan uses the pre-commit key filename pattern" "$hook_key" "$lib_key"
rf_scan="$rf396/scan"
git init -q "$rf_scan"
gh_token="gh""p_$(printf 'a%.0s' $(seq 1 36))"
sk_token="s""k-$(printf 'b%.0s' $(seq 1 24))"
pw_line='pass''word = "abcdefgh1"'
printf '%s\n' "$pw_line" > "$rf_scan/we ird\"é.md"
printf '%s\n' "$pw_line" > "$rf_scan/line
break.md"
printf '%s\n' "$gh_token" > "$rf_scan/gh.txt"
printf '%s\n' "$sk_token" > "$rf_scan/sk.txt"
printf '%s\n' 'harmless text' > "$rf_scan/clean.txt"
git -C "$rf_scan" add -A
rf_hits=$(cd "$rf_scan" && source "$rf396_lib" && staged_secret_hits) || rf_hits="scan failed"
assert_line_present "C-007 a content hit in a path with a space, quote and accent names the full path" \
    '"we ird\"\303\251.md" (secret content)' "$rf_hits"
assert_contains "C-007 the quoted path is reported with its finding" "(secret content)" "$(grep 'we ird' <<< "$rf_hits")"
# X-019: the path format does not follow a user's core.quotePath=false.
printf '[core]\n\tquotePath = false\n' > "$rf396/quotepath-false.gitconfig"
rf_hits_qp=$(cd "$rf_scan" && export GIT_CONFIG_GLOBAL="$rf396/quotepath-false.gitconfig" && source "$rf396_lib" && staged_secret_hits) || rf_hits_qp="scan failed"
assert_line_present "X-019 the accented path is octal-quoted under a global core.quotePath=false" \
    '"we ird\"\303\251.md" (secret content)' "$rf_hits_qp"
assert_contains "C-007 a content hit in a path with a newline is found" 'line\nbreak.md" (secret content)' "$rf_hits"
assert_contains "C-007 a GitHub token is found" "gh.txt (secret content)" "$rf_hits"
assert_contains "C-007 an sk- key is found" "sk.txt (secret content)" "$rf_hits"
assert_not_contains "C-007 a clean file is not reported" "clean.txt" "$rf_hits"
assert_eq "C-007 findings never print the matched content" absent \
    "$(grep -qF -e "$gh_token" -e "$sk_token" -e 'abcdefgh1' <<< "$rf_hits" && echo present || echo absent)"

# C-008: the dry-run preview counts only the files the copy would write.
cnt396="$rf396/count"
mkdir -p "$cnt396/src/sub" "$cnt396/src/node_modules" "$cnt396/src/__pycache__" "$cnt396/src/.git" "$cnt396/src/.claude"
touch "$cnt396/src/a.sh" "$cnt396/src/sub/b.sh" "$cnt396/src/c.md"
touch "$cnt396/src/.env" "$cnt396/src/.env.local" "$cnt396/src/x.pem" "$cnt396/src/x.key" "$cnt396/src/x.pyc" "$cnt396/src/.DS_Store"
touch "$cnt396/src/node_modules/f" "$cnt396/src/__pycache__/f" "$cnt396/src/.git/f" "$cnt396/src/.claude/f"
dry396=$( source "$rf396_lib"; DRY_RUN=true; copy_dir "$cnt396/src" "$cnt396/dst" "fixture/" )
assert_contains "C-008 the preview counts only the three published files" "WOULD COPY    fixture/ (3 files)" "$dry396"
assert_eq "C-008 the preview writes nothing" absent "$([[ -e "$cnt396/dst" ]] && echo present || echo absent)"
rc396=0
"$PREPARE_SCRIPT" --dry-run --github-user fixture --output-dir "$cnt396/out" "$x6_skill/plugin-manifest.json" \
    >"$SCRATCH_DIR/rf.out" 2>"$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "C-008 a prepare preview succeeds" 0 "$rc396"
assert_contains "C-008 the prepare preview counts the skill's two published files" \
    "WOULD COPY  skills/seed-skill/ (2 files)" "$(cat "$SCRATCH_DIR/rf.out")"

# Extra: a failing jq is reported as jq failing, not as invalid JSON.
jqf="$rf396/jqfail"
mkdir -p "$jqf/skills/pack" "$jqf/repo" "$jqf/bin"
seed_top_level_skill "$jqf/skills"
printf '%s\n' '{"name":"pack","version":"1.0.0","description":"Fixture plugin.","skills":["seed-skill"]}' > "$jqf/skills/pack/plugin-manifest.json"
real_jq=$(command -v jq)
cat > "$jqf/bin/jq" <<SHIM
#!/bin/sh
if [ "\$1" = empty ]; then echo "jq: fixture failure" >&2; exit 3; fi
exec "$real_jq" "\$@"
SHIM
chmod +x "$jqf/bin/jq"
rc396=0
PATH="$jqf/bin:$PATH" run_sync "$jqf/skills" "$jqf/repo" "$SCRATCH_DIR/rf.out" "$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "a failing jq refuses the sync" 1 "$rc396"
assert_contains "a failing jq is named as a jq failure" "jq failed" "$(cat "$SCRATCH_DIR/rf.err")"
assert_not_contains "a failing jq is not called invalid JSON" "is not valid JSON" "$(cat "$SCRATCH_DIR/rf.err")"
printf '{ broken\n' > "$jqf/skills/pack/plugin-manifest.json"
rc396=0
run_sync "$jqf/skills" "$jqf/repo" "$SCRATCH_DIR/rf.out" "$SCRATCH_DIR/rf.err" || rc396=$?
assert_eq "invalid JSON still refuses the sync" 1 "$rc396"
assert_contains "invalid JSON is still reported as invalid JSON" "is not valid JSON" "$(cat "$SCRATCH_DIR/rf.err")"

echo ""
if [[ "$FAIL_COUNT" -eq 0 ]]; then
    echo "All assertions passed."
    exit 0
else
    echo "$FAIL_COUNT assertion(s) failed."
    exit 1
fi
