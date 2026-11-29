#!/usr/bin/env bash
# sync-monorepo.sh — Sync skills and plugins from ~/.claude/skills/ into a monorepo directory
# Generates root README with catalog table, plugin section, and per-skill READMEs.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TEMPLATE_DIR="$(dirname "$SCRIPT_DIR")/references"
SKILLS_HOME="${SKILLS_HOME:-$HOME/.claude/skills}"
TODAY=$(date +%Y-%m-%d)
YEAR=$(date +%Y)

# Load shared library
source "$SCRIPT_DIR/_lib.sh"

# Defaults
DRY_RUN=false
INIT_MODE=false
PUBLIC_FLAG=""
FORCE_LOCAL=false
GITHUB_USER=""
SKILLS_LIST=""
ADD_SKILL=""
# Whether --add was PASSED, as distinct from what it was passed. `--add ""` is a
# non-empty intent with an empty value: the operator asked to add a skill and
# named none. Gating the branch on `-n "$ADD_SKILL"` skipped it wholesale, so
# the run was byte-identical to one with no --add at all — measured: rc=0,
# "Sync complete. 1 skills", same as a plain discovery sync. Same silent no-op
# the `--add ,` guard exists to refuse, reached by a shorter argument.
ADD_GIVEN=false
ADD_PLUGIN=""
JSON_MODE=false
MONOREPO_DIR=""
AUTHOR="Abhishek"

usage() {
  cat <<'EOF'
Usage: sync-monorepo.sh [options] <monorepo-dir>

Syncs skills and plugins from ~/.claude/skills/ into a monorepo directory with a
generated root README containing a catalog table and plugin section.

Options:
  --dry-run              Preview changes without writing
  --skills <list>        Comma-separated top-level skill names to re-sync
                         (default: all in monorepo). Plugins are still checked
                         and rebuilt; one built from a local source older than
                         the monorepo's copy is refused (exit 3), as in a full
                         sync. The README catalogue, count and install-all
                         lines still list every top-level skill. Mutually
                         exclusive with --add.
  --add <skill-name>     Add a new skill to the monorepo. Mutually exclusive
                         with --skills.
  --add-plugin <name>    Add a plugin from ./build/<name>/ to plugins/
  --github-user NAME     GitHub username (default: auto-detect via gh api)
  --author NAME          Name for LICENSE copyright (default: Abhishek)
  --init                 Scan and commit the staged files, then create the repo
  --public               Consent to creating a public GitHub repo with --init
  --force-local          Sync even when the local ~/.claude/skills copy is OLDER
                         than the copy already in the monorepo (by default such a
                         skill is refused and skipped, see "Reversion guard")
  --json                 Plugin-only monorepo only: print one JSON object on
                         stdout, {"layout","validated","catalogue"} (plus
                         "error" on failure); the log goes to stderr.
                         "catalogue" is "written", "clean", "drift", or
                         "not-run" when the run stopped before catalogue.py
  -h, --help             Show this help

Plugin-only monorepo (#190):
  A monorepo that has plugins/*/.claude-plugin/plugin.json and no top-level
  skill directory has its own mode. It writes only the catalogue, plus the
  copied plugin with --add-plugin:
    plain         validate-plugin.sh on every plugin (any failure: exit 1,
                  nothing written), then catalogue.py writes the README table,
                  marketplace.json and each plugin README's meta line
    --dry-run     the same validation, then catalogue.py --check; prints the
                  drift and writes nothing (exit 0 unless validation fails)
    --add-plugin  validates ./build/<name>/ and every plugin, and checks the
                  catalogue in a staging copy with the build in it; only then
                  copies the build to plugins/<name>/ and runs catalogue.py
    --skills, --add, --init   refused, exit 1, nothing written
  Exit 1 also when catalogue.py cannot run (for example, the README has no
  catalogue markers), or when it wrote the catalogue but found drift only a
  hand edit can fix (a plugin README that does not name a skill or agent).
  Standalone plugins (standalone-plugins.txt, next to this script) are skipped.
  Any other monorepo (a new or empty directory, or one with top-level skills)
  takes the flow below; there catalogue.py writes the README plugin table and
  marketplace.json too, so one tool writes them in every layout.

--init and a new directory:
  --init requires --public unless previewing with --dry-run. Before the first
  commit, staged content and filenames are checked for potential secrets.
  Fix or remove any flagged file and rerun --init. There is no override.
  --init, or a monorepo directory that does not exist yet, needs the skills
  named with --skills or --add. The old default set (conversation-search,
  skill-authoring, skill-publishing) named top-level skills that no longer
  exist, so there is no default; a run that names none exits 1.

Reversion guard:
  A skill's source is the local ~/.claude/skills copy when one exists, else the
  in-repo directory. If a stale local copy lingers after the skill has moved
  into the monorepo, syncing would silently overwrite newer in-repo content with
  older local content. Any skill whose in-repo SKILL.md version is strictly
  newer than the local one is therefore REFUSED and skipped; the rest of the
  sync still runs and the script exits 3. Use --force-local to override.

Exit status:
  0  success
  1  usage/setup error — bad/missing arguments, a --skills value that resolves
     to no valid skill, an --add value naming a skill with no SKILL.md, or a
     published copy (plugins/ or a top-level skill copy) that holds a
     secret-like file (.env*, *.pem, *.key; nothing is written, #401) —
     or a manifest could not be published: its plugin build failed, its
     skills[] could not be read, or it declares a bare-string agents[] entry
     (the catalogue is then deliberately left un-regenerated rather than
     describing an unbuilt plugin or an emptied one)
  3  completed, but skills were refused by the reversion guard

  All three manifest failures are collected across the run and reported in one
  summary that names each, under its own reason, so several broken manifests
  take one re-run rather than one each.

  A --skills or --add value that matches no real skill is a usage error, not a
  build failure, but it deliberately shares exit 1 with one rather than mint a
  third code: the unknown-option and missing-monorepo-directory errors above
  already use 1 for "usage/setup error", and --add's no-names-matched case has
  used 1 since PR #76. This keeps 1 to its existing two senses instead of
  letting a third meaning accrete onto it silently.

  --skills and --add differ in WHAT they refuse. --skills is refused only when
  *every* named skill fails to resolve (a partial resolution is a legitimate
  run); --add is refused when *any* name it contributes fails, because --add
  names are typed one at a time to introduce a skill, so an unresolvable one is
  a typo rather than a subset.

  1 wins over 3: a run that both refused a skill and failed a build stops at the
  build failure, so the end-of-run REFUSED summary never prints — the refusal is
  still reported, but only as an inline line earlier in the log.

  --dry-run cannot predict a 1 from a failed BUILD. Plugins are not assembled at
  all under --dry-run, so a manifest that is well-formed but names a missing
  source previews as a clean plan and only fails on the real run. It DOES
  correctly predict the rest: a 3 (the reversion guard runs unconditionally); a
  1 from --skills or --add resolving to no valid skill (those guards run before
  any --dry-run gate, so a bad value refuses the preview exactly as it would
  refuse the real run); a 1 from a manifest whose skills[] cannot be read at
  all, since that read happens regardless of whether a build follows it; and a 1
  from a bare-string agents[] entry, which the main sync loop rejects before the
  build stage is reached. A --dry-run that hits any of those says so explicitly
  rather than repeating the real run's "already written" wording.

Stdin:
  A loop that iterates a captured list IN THE CURRENT SHELL reads that list from
  fd 3 and runs its body with stdin on /dev/null. The /dev/null is what
  guarantees a child cannot consume the list: fd 3 is inherited across exec like
  any other descriptor, so it is a convention (nothing reads fd 3 unless written
  to) rather than a barrier, while the /dev/null makes stdin an immediate EOF for
  every child. Those loops therefore never read the caller's stdin.

  TWO loops deliberately do NOT follow that pattern, and must not be "fixed" to
  match it:
    - filter_skill_candidates() is a pipeline filter. It is invoked as
      `find … | filter_skill_candidates | sort`, so its input IS stdin by
      definition. Moving it to fd 3 makes it read nothing, discover_skills()
      returns an empty list, and the run reports "Skills to sync (0)" and
      "Sync complete. 0 skills synced" at exit 0 while rewriting the catalogue
      empty — verified by doing it.
    - the README placeholder loop pipes into a subshell whose stdout is
      redirected to a file, so it assigns nothing back and has no list to lose.

Examples:
  sync-monorepo.sh --init --public --add my-new-skill ~/dev/claude-code-skills
  sync-monorepo.sh ~/dev/claude-code-skills
  sync-monorepo.sh --add my-new-skill ~/dev/claude-code-skills
  sync-monorepo.sh --add-plugin <plugin-name> ~/dev/claude-code-skills
  sync-monorepo.sh --dry-run ~/dev/claude-code-skills
EOF
  exit 0
}

# --- Parse arguments ---
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)      DRY_RUN=true; shift ;;
    --init)         INIT_MODE=true; shift ;;
    --public)       PUBLIC_FLAG=--public; shift ;;
    --skills)       SKILLS_LIST="$2"; shift 2 ;;
    --add)          ADD_SKILL="$2"; ADD_GIVEN=true; shift 2 ;;
    --add-plugin)   ADD_PLUGIN="$2"; shift 2 ;;
    --github-user)  GITHUB_USER="$2"; shift 2 ;;
    --author)       AUTHOR="$2"; shift 2 ;;
    --force-local)  FORCE_LOCAL=true; shift ;;
    --json)         JSON_MODE=true; shift ;;
    -h|--help)      usage ;;
    -*)             echo "Error: Unknown option: $1" >&2; exit 1 ;;
    *)              MONOREPO_DIR="$1"; shift ;;
  esac
done

# Mutually exclusive: discover_skills() returns from the --add branch without
# ever reading SKILLS_LIST (#80's post-loop guard, further down, gates on
# SKILLS_LIST alone). Silently letting one win would mean --skills's value is
# accepted on the command line but never actually consulted — and worse, a
# --skills value that matched nothing would still surface as an error naming
# the *wrong* flag's value, since the guard has no way to know which flag
# actually produced the (empty) list it is refusing. Reject the combination
# outright rather than pick a silent winner.
# $ADD_GIVEN, not `-n "$ADD_SKILL"`: `--add "" --skills x` passes both flags, so
# the mutual-exclusion diagnosis is the accurate one to give.
if $ADD_GIVEN && [[ -n "$SKILLS_LIST" ]]; then
  echo "Error: --add and --skills are mutually exclusive; pass one or the other" >&2
  exit 1
fi

if [[ -z "$MONOREPO_DIR" ]]; then
  echo "Error: monorepo directory is required" >&2
  echo "Usage: sync-monorepo.sh [options] <monorepo-dir>" >&2
  exit 1
fi
export SKILLS_HOME MONOREPO_DIR

# Standalone plugins: distributed via their own marketplace, not this monorepo.
# THE one place to edit when migrating another plugin out is
# standalone-plugins.txt next to this script; catalogue.py reads the same file.
# The discovery skip (SKIP line), the --add-plugin refusal and the plugin-only
# validation all read STANDALONE_PLUGINS. A missing file stops the run (#190).
# Naming assumption: each plugin's repo is abhattacherjee/<name> and its
# marketplace is <name>-repo. The SKIP message and the generated README note
# both derive from that; a plugin that breaks it needs this code changed.
# early_fail <message>: an error before the plugin-only mode starts. With
# --json it also prints the JSON error object, so a caller that parses stdout
# never gets nothing (#190).
early_fail() {
  echo "Error: $1" >&2
  if $JSON_MODE; then
    local layout=other
    is_plugin_only_monorepo "$MONOREPO_DIR" && layout=plugin-only
    python3 -c 'import json, sys; print(json.dumps({"layout": sys.argv[1], "validated": 0, "catalogue": "not-run", "error": sys.argv[2]}))' \
      "$layout" "$1"
  fi
  exit 1
}

if $INIT_MODE && ! $DRY_RUN && [[ -z "$PUBLIC_FLAG" ]]; then
  early_fail "--init requires --public to create a public GitHub repository"
fi

STANDALONE_PLUGINS=""
load_standalone_plugins "$SCRIPT_DIR" || early_fail "standalone-plugins.txt could not be loaded (see above). Nothing was changed."
if [[ -d "$MONOREPO_DIR" && ! -r "$MONOREPO_DIR" ]]; then
  early_fail "$MONOREPO_DIR cannot be read, so its layout and published copies cannot be checked. Nothing was changed."
fi

is_standalone_plugin() {
  local _p
  for _p in $STANDALONE_PLUGINS; do
    [[ "$_p" == "$1" ]] && return 0
  done
  return 1
}

# --add-plugin must not put a standalone plugin back into the monorepo. Refused
# before any build or copy; the gate sits ahead of every write.
if [[ -n "$ADD_PLUGIN" ]] && ! [[ "$ADD_PLUGIN" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
  early_fail "--add-plugin takes a bare plugin name (lowercase letters, digits, hyphens), got: $ADD_PLUGIN"
fi
if [[ -n "$ADD_PLUGIN" ]] && is_standalone_plugin "$ADD_PLUGIN"; then
  early_fail "$ADD_PLUGIN ships from its own marketplace; not adding it to this monorepo"
fi

# Split only on commas. The line-based discovery lists are safe to build
# after this check, including when an argument contained a trailing newline.
HIDDEN_MANIFESTS=()
check_skill_arguments() {
  local flag="$1" rest="$2," name src
  while [[ -n "$rest" ]]; do
    name=${rest%%,*}
    rest=${rest#*,}
    [[ -n "$name" ]] || continue
    is_path_component "$name" || early_fail "$flag: $(printf %q "$name") is not a single path component"
    # An explicit dot-directory is a valid skill source. Its agents are
    # copied by the main sync loop, but */plugin-manifest.json won't see it.
    if [[ "$name" == .* ]]; then
      src=$(skill_source_dir "$name")
      [[ -z "$src" ]] || HIDDEN_MANIFESTS+=("$src/plugin-manifest.json")
    fi
  done
}
check_skill_arguments --skills "$SKILLS_LIST"
check_skill_arguments --add "$ADD_SKILL"

# Check the whole destination tree before any plugin files are written.
refuse_plugin_symlinks() {
  local d="$MONOREPO_DIR/plugins" link
  [[ -e "$d" || -L "$d" ]] || return 0
  if ! link=$(find "$d" -type l -print -quit); then
    echo "Error: could not check plugins for symlinks" >&2
    return 1
  fi
  if [[ -n "$link" ]]; then
    printf 'Error: %s is a symlink; refusing to write through it\n' "${link#"$MONOREPO_DIR"/}" >&2
    return 1
  fi
}

# refuse_published_secrets [dir...]: refuse the run when a published copy
# holds a secret-like file (#401). With no arguments it checks plugins/ and
# every top-level folder that is a skill copy: one whose name resolves to a
# skill source, with or without its own SKILL.md (the sync writes into a copy
# whose SKILL.md is missing). Hidden folders are checked; .git and plugins are
# not. A folder that is its own source (an in-repo skill) is a source, not a
# copy, and is skipped. Every hit is named. A scan that fails refuses too, and
# so does a monorepo root that is not readable and searchable. The top-level
# folders come from a bash glob, not from find output: a glob yields each path
# whole, so a name with a newline or odd bytes is not split, and there is no
# temp file or read loop that can fail quietly. The glob has three patterns
# (plain, .x, ..x) because a glob skips dot names unless asked; symlinked
# folders are skipped, as find -type d skipped them. The glob settings a caller
# can pass in (SHELLOPTS=noglob, BASHOPTS=failglob or dotglob, GLOBIGNORE) are
# pinned for the loop and put back after it: with noglob the patterns stay
# literal, and failglob aborts the loop, so either would skip the top-level
# scan (X-014). Nothing is removed: the person removes the file and re-runs.
refuse_published_secrets() {
  local dirs=("$@") d name src="" hits glob_restore gi_set=0 gi_val=""
  if [[ ${#dirs[@]} -eq 0 ]]; then
    dirs=("$MONOREPO_DIR/plugins")
    if ! [[ -r "$MONOREPO_DIR" && -x "$MONOREPO_DIR" ]]; then
      echo "Error: could not check the published copies for secret-like files" >&2
      return 1
    fi
    # shopt -p prints the commands that restore each setting as it is now.
    glob_restore=$(shopt -p nullglob failglob dotglob)
    if [[ $- == *f* ]]; then glob_restore+=$'\nset -f'; fi
    if [[ -n "${GLOBIGNORE+x}" ]]; then gi_set=1; gi_val=$GLOBIGNORE; fi
    unset GLOBIGNORE
    set +f
    shopt -s nullglob
    shopt -u failglob dotglob
    for d in "$MONOREPO_DIR"/* "$MONOREPO_DIR"/.[!.]* "$MONOREPO_DIR"/..?*; do
      [[ -d "$d" && ! -L "$d" ]] || continue
      name=${d##*/}
      [[ "$name" != .git && "$name" != plugins ]] || continue
      src=$(skill_source_dir "$name") || src=$'\n'
      [[ "$src" != $'\n' ]] || break
      [[ -n "$src" ]] || continue
      [[ "$src" -ef "$d" ]] && continue
      dirs+=("$d")
    done
    # GLOBIGNORE first: setting it turns dotglob on, and the shopt line after
    # puts dotglob back as it was.
    if [[ $gi_set -eq 1 ]]; then GLOBIGNORE=$gi_val; fi
    eval "$glob_restore"
    if [[ "$src" == $'\n' ]]; then
      return 1
    fi
  fi
  if ! hits=$(published_secret_hits "$MONOREPO_DIR" "${dirs[@]}"); then
    echo "Error: could not check the published copies for secret-like files" >&2
    return 1
  fi
  [[ -n "$hits" ]] || return 0
  while IFS= read -r d; do
    printf 'Error: %s is a secret-like file in a published copy\n' "$d" >&2
  done <<< "$hits"
  echo "Error: remove each file named above, then re-run." >&2
  return 1
}

# Check the --add-plugin build before anything is copied.
check_plugin_build() {
  PLUGIN_BUILD="./build/$ADD_PLUGIN"
  # Neither ./build, the build directory nor anything in it may be a symlink:
  # the build is copied with rsync -a, which would copy a link that points
  # outside the repo into plugins/ (#190 X-001).
  if [[ -L ./build ]]; then
    echo "Error: ./build is a symlink; refusing to copy through it" >&2
    return 1
  fi
  if [[ -L "$PLUGIN_BUILD" ]]; then
    echo "Error: $PLUGIN_BUILD is a symlink; refusing to copy through it" >&2
    return 1
  fi
  refuse_plugin_symlinks || return 1
  if [[ ! -d "$PLUGIN_BUILD" ]]; then
    echo "Error: plugin build directory not found: $PLUGIN_BUILD" >&2
    echo "Run: prepare-plugin.sh <manifest-file> first" >&2
    return 1
  fi
  if [[ ! -f "$PLUGIN_BUILD/.claude-plugin/plugin.json" ]]; then
    echo "Error: $PLUGIN_BUILD is not a valid plugin (missing .claude-plugin/plugin.json)" >&2
    return 1
  fi
  local link
  link="$(find "$PLUGIN_BUILD" -type l -print 2>/dev/null | head -1)"
  if [[ -n "$link" ]]; then
    echo "Error: $PLUGIN_BUILD holds a symlink ($link); refusing to copy it" >&2
    return 1
  fi

  # The build dir name is not the plugin's identity: plugin.json is. Refuse a
  # standalone plugin built under any other directory name. Fails closed: an
  # unreadable or empty name is refused too.
  local build_name
  build_name=$(jq -r '.name // empty' "$PLUGIN_BUILD/.claude-plugin/plugin.json" 2>/dev/null | tr '[:upper:]' '[:lower:]')
  if [[ -z "$build_name" ]]; then
    echo "Error: $PLUGIN_BUILD/.claude-plugin/plugin.json has no readable name" >&2
    return 1
  fi
  if is_standalone_plugin "$build_name"; then
    echo "Error: $PLUGIN_BUILD is the $build_name plugin, which ships from its own marketplace; not adding it to this monorepo" >&2
    return 1
  fi
  # It is copied to plugins/$ADD_PLUGIN/, and catalogue.py requires a plugin's
  # name to match its directory, so a different name is refused here (#190).
  local raw_name
  raw_name=$(jq -r '.name // empty' "$PLUGIN_BUILD/.claude-plugin/plugin.json" 2>/dev/null)
  if [[ "$raw_name" != "$ADD_PLUGIN" ]]; then
    echo "Error: $PLUGIN_BUILD is the $raw_name plugin, not $ADD_PLUGIN; its plugin.json name must match the --add-plugin name" >&2
    return 1
  fi
}

# copy_build_into <plugins-dir>: copy ./build/$ADD_PLUGIN/ to
# <plugins-dir>/$ADD_PLUGIN/, keeping a README.md already there. Used for the
# real copy and for the staging view below.
copy_build_into() {
  local dst="$1/$ADD_PLUGIN" preserved=""
  # Preserve hand-written README if it exists in the destination.
  if [[ -f "$dst/README.md" ]]; then
    preserved=$(mktemp)
    cp "$dst/README.md" "$preserved"
  fi
  mkdir -p "$dst"
  # Writable first, then the cache purge, then the copy, so a folder copied
  # with a read-only mode (0555) does not stop it (X-016). On a failure the
  # README is put back before returning.
  if ! { chmod -R u+w "$dst" && purge_excluded "$dst" && rsync -a --delete "${PUBLISH_EXCLUDES[@]}" "$PLUGIN_BUILD/" "$dst/"; }; then
    [[ -n "$preserved" ]] && cp "$preserved" "$dst/README.md"
    rm -f "$preserved"
    return 1
  fi
  # Restore preserved README (overwrite auto-generated template)
  if [[ -n "$preserved" ]]; then
    cp "$preserved" "$dst/README.md"
    rm -f "$preserved"
    COPY_PRESERVED="README"
  else
    COPY_PRESERVED=""
  fi
  # Preserve execute permissions on scripts
  find "$dst" -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true
}

# add_plugin_from_build: --add-plugin's copy of ./build/$ADD_PLUGIN/ into
# plugins/$ADD_PLUGIN/ (WOULD COPY under --dry-run). Both layouts call it.
add_plugin_from_build() {
  check_plugin_build || return 1
  echo "--- Plugin: $ADD_PLUGIN ---"
  if $DRY_RUN; then
    echo "  WOULD COPY  plugins/$ADD_PLUGIN/"
    return 0
  fi
  copy_build_into "$MONOREPO_DIR/plugins" || return 1
  if [[ -n "$COPY_PRESERVED" ]]; then
    echo "  SYNCED  plugins/$ADD_PLUGIN/ ($COPY_PRESERVED preserved)"
  else
    echo "  SYNCED  plugins/$ADD_PLUGIN/"
  fi
}

# make_staging_view: a temp copy of what catalogue.py reads (plugins/, README.md,
# .claude-plugin/ and scripts/install-plugin.sh), with ./build/$ADD_PLUGIN/
# copied in. --add-plugin validates and checks this view before it copies
# anything, so a build catalogue.py would refuse never lands in plugins/.
# Sets STAGE_DIR. Remove it with drop_staging_view.
make_staging_view() {
  # The copy below must never follow or keep a symlink, so any symlink in what
  # it copies is refused first (#190 X-001).
  local link f
  refuse_plugin_symlinks || return 1
  for f in .claude-plugin README.md; do
    if [[ -L "$MONOREPO_DIR/$f" ]]; then
      echo "Error: $f is a symlink; the staging copy refuses symlinks" >&2
      return 1
    fi
  done
  if [[ -d "$MONOREPO_DIR/.claude-plugin" ]]; then
    link=$(find "$MONOREPO_DIR/.claude-plugin" -type l -print -quit) || return 1
    if [[ -n "$link" ]]; then
      echo "Error: ${link#"$MONOREPO_DIR"/} is a symlink; the staging copy refuses symlinks" >&2
      return 1
    fi
  fi
  STAGE_DIR="$(cd "$(mktemp -d)" && pwd -P)"
  mkdir -p "$STAGE_DIR/plugins"
  if [[ -d "$MONOREPO_DIR/plugins" ]]; then
    cp -R "$MONOREPO_DIR/plugins/." "$STAGE_DIR/plugins/" || return 1
  fi
  local f
  for f in README.md .claude-plugin; do
    if [[ -e "$MONOREPO_DIR/$f" || -L "$MONOREPO_DIR/$f" ]]; then
      cp -R "$MONOREPO_DIR/$f" "$STAGE_DIR/$f" || return 1
    fi
  done
  if [[ -e "$MONOREPO_DIR/scripts/install-plugin.sh" ]]; then
    mkdir -p "$STAGE_DIR/scripts"
    : > "$STAGE_DIR/scripts/install-plugin.sh"
  fi
  copy_build_into "$STAGE_DIR/plugins"
}

drop_staging_view() {
  if [[ -n "${STAGE_DIR:-}" && -d "$STAGE_DIR" ]]; then
    rm -rf "$STAGE_DIR"
  fi
  STAGE_DIR=""
}

# --- Plugin-only monorepo (#190) ---------------------------------------------
# A monorepo with plugins/*/.claude-plugin/plugin.json and no top-level skill
# directory (is_plugin_only_monorepo in _lib.sh). sync_plugin_only validates,
# then lets catalogue.py write the catalogue, and always exits: nothing below
# its call runs for this layout. Every refusal, validation and catalogue check
# runs before the first write (with an --add-plugin build, on a staging copy),
# so exit 1 from those means nothing changed. Only a failure while writing
# itself can leave a partial result, and then catalogue.py names what it
# already replaced.

# po_json <catalogue-state> [error]: the --json object, on the saved stdout (fd 3).
po_json() {
  $JSON_MODE || return 0
  python3 - "$1" "${PLUGINS_VALIDATED:-0}" "${2:-}" >&3 <<'PY'
import json, sys
d = {"layout": "plugin-only", "validated": int(sys.argv[2]), "catalogue": sys.argv[1]}
if sys.argv[3]:
    d["error"] = sys.argv[3]
print(json.dumps(d))
PY
}

# po_fail <message> [catalogue-state]: say why on stderr, print the --json error, exit 1.
po_fail() {
  drop_staging_view
  echo "Error: sync-monorepo.sh: $1" >&2
  po_json "${2:-not-run}" "$1"
  exit 1
}

# report_hand_edits <catalogue output>: on stderr, the drift catalogue.py could
# not fix, headed by whether it wrote anything first (#190 F14).
report_hand_edits() {
  {
    if printf '%s\n' "$1" | grep -q '^WROTE '; then
      echo "catalogue written; these need a hand edit:"
    else
      echo "the catalogue is up to date; these need a hand edit:"
    fi
    printf '%s\n' "$1" | grep -v '^WROTE ' | sed 's/^/  /'
  } >&2
}

sync_plugin_only() {
  local cat="$SCRIPT_DIR/catalogue.py" out rc names="" n
  # Under --json, stdout carries only the JSON object; the log goes to stderr.
  if $JSON_MODE; then exec 3>&1 1>&2; fi
  PLUGINS_VALIDATED=0
  echo "Plugin-only monorepo: $MONOREPO_DIR (#190)"

  if [[ -n "$SKILLS_LIST" ]]; then
    po_fail "--skills: plugin-only monorepo has no top-level skills; edit plugins/<group>/skills/<name>/ and run sync. Nothing was changed."
  fi
  if $ADD_GIVEN; then
    po_fail "--add: plugin-only monorepo has no top-level skills; edit plugins/<group>/skills/<name>/ and run sync. Nothing was changed."
  fi
  if $INIT_MODE; then
    po_fail "--init: the monorepo is already initialised (it has plugins/). Nothing was changed."
  fi
  refuse_plugin_symlinks || po_fail "a symlink under plugins/ (see above). Nothing was changed."
  [[ -f "$cat" ]] || po_fail "$cat is missing. Nothing was changed."

  local view="$MONOREPO_DIR"
  if [[ -n "$ADD_PLUGIN" ]]; then
    check_plugin_build || po_fail "--add-plugin: ./build/$ADD_PLUGIN cannot be added (see above). Nothing was changed."
    # plugins/ is the source in this layout, so only the copy's destination is
    # a published copy to check (#401).
    refuse_published_secrets "$MONOREPO_DIR/plugins/$ADD_PLUGIN" \
      || po_fail "--add-plugin: plugins/$ADD_PLUGIN holds a secret-like file (see above). Nothing was changed."
    echo "--- Validating ./build/$ADD_PLUGIN ---"
    if ! out="$("$SCRIPT_DIR/validate-plugin.sh" "./build/$ADD_PLUGIN" 2>&1 </dev/null)"; then
      printf '%s\n' "$out" | grep -E '^ *FAIL|^Error' >&2 || true
      po_fail "--add-plugin: build/$ADD_PLUGIN fails validate-plugin.sh. Nothing was changed."
    fi
    # Everything below is checked on a staging copy with the build in it.
    make_staging_view || po_fail "--add-plugin: could not make a staging copy to check the build. Nothing was changed."
    view="$STAGE_DIR"
  fi

  echo "--- Validating plugins ---"
  if ! validate_all_plugins "$view" "$SCRIPT_DIR/validate-plugin.sh"; then
    for n in $PLUGINS_FAILED; do names="${names:+$names, }plugins/$n"; done
    po_fail "these plugins fail validate-plugin.sh: $names. Nothing was changed."
  fi

  # catalogue.py --check before any write, so a catalogue that cannot be
  # written (exit 2: no markers, a bad plugin.json, a symlink) stops the run
  # with nothing changed, --add-plugin's copy included.
  echo "--- Catalogue ---"
  run_catalogue "$cat" --check "$view"
  out="$CAT_OUT"
  rc=$CAT_RC
  if [[ -n "${STAGE_DIR:-}" ]]; then
    out="${out//$STAGE_DIR/$MONOREPO_DIR}"
  fi
  drop_staging_view
  if [[ $rc -ge 2 ]]; then
    printf '%s\n' "$out" >&2
    po_fail "catalogue.py cannot run (see above). Nothing was changed."
  fi

  if $DRY_RUN; then
    [[ -n "$ADD_PLUGIN" ]] && add_plugin_from_build
    if [[ $rc -eq 0 ]]; then
      echo "  catalogue.py --check: clean"
    else
      echo "  catalogue.py --check found drift (a sync writes what it can):"
      printf '%s\n' "$out"
    fi
    echo ""
    echo "Dry run complete. No files were written."
    po_json "$([[ $rc -eq 0 ]] && echo clean || echo drift)"
    exit 0
  fi

  if [[ -n "$ADD_PLUGIN" ]]; then
    add_plugin_from_build || po_fail "--add-plugin: copying ./build/$ADD_PLUGIN failed."
  fi
  run_catalogue "$cat" "$MONOREPO_DIR"
  out="$CAT_OUT"
  rc=$CAT_RC
  case $rc in
    0)
      if [[ -n "$out" ]]; then
        printf '%s\n' "$out" | sed 's/^WROTE /  SYNCED  /'
        echo ""
        echo "Sync complete: catalogue written for $PLUGINS_VALIDATED plugin(s) in $MONOREPO_DIR"
        po_json written
      else
        echo "  catalogue is clean; nothing to write"
        echo ""
        echo "Sync complete: $PLUGINS_VALIDATED plugin(s) validated, catalogue already clean"
        po_json clean
      fi
      exit 0
      ;;
    1)
      printf '%s\n' "$out" | grep '^WROTE ' | sed 's/^WROTE /  SYNCED  /' || true
      report_hand_edits "$out"
      po_fail "the catalogue has drift only a hand edit can fix (listed above)." drift
      ;;
    *)
      printf '%s\n' "$out" >&2
      po_fail "catalogue.py cannot run (see above). It names any file it already replaced; nothing else was written."
      ;;
  esac
}

if is_plugin_only_monorepo "$MONOREPO_DIR"; then
  sync_plugin_only
fi
if $JSON_MODE; then
  echo "Error: --json is only supported for a plugin-only monorepo" >&2
  exit 1
fi

# validate_catalogue_inputs <message> [no-build]: catalogue.py --validate-plugins on the
# monorepo (with an --add-plugin build, on a staging copy). It loads and checks
# every plugin and write target without needing README markers, so a plugin
# catalogue.py would refuse stops the sync before a write, not after the README,
# CHANGELOG and workflow were rewritten (#190 F3). Exit 2 stops the run.
validate_catalogue_inputs() {
  local view="$MONOREPO_DIR" any=false f
  for f in "$MONOREPO_DIR"/plugins/*/.claude-plugin/plugin.json; do
    [[ -f "$f" ]] && any=true
  done
  if [[ "${2:-}" != no-build && -n "$ADD_PLUGIN" ]]; then
    check_plugin_build || { echo "Error: --add-plugin: ./build/$ADD_PLUGIN cannot be added (see above). $1" >&2; exit 1; }
    make_staging_view || { drop_staging_view; echo "Error: could not make a staging copy to check ./build/$ADD_PLUGIN. $1" >&2; exit 1; }
    view="$STAGE_DIR"
    any=true
  fi
  $any || return 0
  run_catalogue "$SCRIPT_DIR/catalogue.py" --validate-plugins "$view"
  local out="$CAT_OUT"
  [[ -n "${STAGE_DIR:-}" ]] && out="${out//$STAGE_DIR/$MONOREPO_DIR}"
  drop_staging_view
  if [[ $CAT_RC -ne 0 ]]; then
    printf '%s\n' "$out" >&2
    echo "Error: catalogue.py cannot use these plugins (see above). $1" >&2
    exit 1
  fi
}
if [[ -d "$MONOREPO_DIR" ]]; then
  refuse_plugin_symlinks || { echo "Error: nothing was changed." >&2; exit 1; }
  refuse_published_secrets || { echo "Error: nothing was changed." >&2; exit 1; }
fi

# --- Where each manifest's skills come from (#92) ---
# prepare-plugin.sh finds a plugin's skills through each skills[] entry's
# "source". The auto-build drift check and the plugin resync below must look in
# the same place. They used to look the skill NAME up as a directory
# (skill_source_dir), so a manifest whose skill name differs from its source
# directory (custom-statusline: skill install-statusline, source
# custom-statusline/) was never rebuilt or resynced, with no output at all.
#
# MANIFEST_SKILL_SOURCES holds one "<plugin> US <skill> US <source-dir>" line
# per resolvable skill, US being the 0x1f unit separator, which no name or path
# here holds (a tab-separated `read` would merge an empty field into the next).
# MANIFEST_PLUGINS lists every plugin that has a manifest, one per line. Both
# read the same manifests as the auto-build stage, in the same order, with the
# same shadowing and standalone skips. The source directory is the physical
# path (`pwd -P`), so the reversion guard can compare it with -ef.
#
# Errors here stop the run with exit 1 before anything is written:
#   - a manifest that is not a valid JSON object. The auto-build stage would
#     otherwise abort on it later with no message, after skills are written;
#   - a skills value that is not an array, or a skills[] entry that is not a
#     name (a string) or an object with a non-empty string name and source:
#     null, a number, a boolean, an array, or an object without them. The
#     drift checks would skip it, and the build would fail only after the
#     skills were written;
#   - for a plugin that is already published, a source that does not resolve
#     to a directory with a SKILL.md. The drift checks are the only readers of
#     a published plugin's source and would otherwise skip it. For an
#     unpublished plugin the build reports it, with prepare-plugin.sh's own
#     message and exit 1.
MANIFEST_SKILL_SOURCES=""
MANIFEST_PLUGINS=""

# Resync also reads home-directory agents with the published filenames.
check_resync_agent() {
  check_publish_source "Error: agents/$1" "$HOME/.claude/agents/$1" "" file >&2
}

map_manifest_skill_sources() {
  local m pname seen="" pairs sname ssrc sok dir bad="" jqerr jqrc published parent fallback errors line
  local agents agent
  local us=$'\037'
  for m in "$SKILLS_HOME"/*/plugin-manifest.json "$MONOREPO_DIR"/*/plugin-manifest.json \
           ${HIDDEN_MANIFESTS[@]+"${HIDDEN_MANIFESTS[@]}"}; do
    [[ -f "$m" ]] || continue
    jqrc=0
    jqerr=$(jq empty "$m" 2>&1) || jqrc=$?
    if [[ "$jqrc" -ne 0 ]]; then
      # Bad input gives a "parse error" message. Any other failure (jq missing,
      # unreadable file, crash) is jq itself, and the exit code differs by version.
      if [[ "$jqerr" == *"parse error"* ]]; then
        echo "Error: $m is not valid JSON:" >&2
      else
        echo "Error: jq failed (exit $jqrc) while reading $m:" >&2
      fi
      printf '%s\n' "$jqerr" | sed 's/^/    | /' >&2
      bad=1
      continue
    fi
    if [[ "$(jq -r 'type' "$m")" != object ]]; then
      echo "Error: $m is not a JSON object" >&2
      bad=1
      continue
    fi
    parent=${m%/*}
    fallback=${parent##*/}
    if ! errors=$(manifest_name_errors "$m" "$fallback") || ! errors=$(manifest_source_errors "$m" "$parent"); then
      while IFS= read -r line; do printf 'Error: %s: %s\n' "$m" "$line" >&2; done <<< "$errors"
      bad=1
      continue
    fi
    # Explicitly selected hidden skills do not participate in plugin discovery.
    [[ "$fallback" == .* ]] && continue
    pname=$(jq -r '.name // ""' "$m")
    [[ -n "$pname" ]] || pname="$fallback"
    if printf '%s' "$seen" | grep -qxF -- "$pname"; then continue; fi
    seen="${seen}${pname}"$'\n'
    is_standalone_plugin "$pname" && continue
    MANIFEST_PLUGINS="${MANIFEST_PLUGINS}${pname}"$'\n'
    # A build can introduce these agents before the resync stage runs.
    agents=$(jq -r '.agents | arrays | .[] | objects | .name | strings' "$m") || return 1
    while IFS= read -r agent; do
      [[ -n "$agent" ]] || continue
      check_resync_agent "$agent.md" || bad=1
    done <<< "$agents"
    published=false
    [[ -d "$MONOREPO_DIR/plugins/$pname/.claude-plugin" ]] && published=true
    # One line per entry: name, source and "ok" or the problem, joined by US. A
    # bare string means source "." (see manifest_skill_names in _lib.sh).
    pairs=$(jq -r '(.skills // []) | if type == "array" then .[] else {notarray: true} end
      | if type == "string" then [., ".", "ok"]
        elif type == "object" and .notarray then ["", "", "skills is not an array"]
        elif type != "object" then ["", "", "a skills[] entry is \(type), not a name or an object"]
        elif (.source | type) == "string" and (.source | explode | any(. == 10 or . == 31))
          then ["", "", "skill source contains a line break or field separator"]
        else
          [ (.name | if type == "string" then . else "" end),
            (.source | if type == "string" then . else "" end),
            (if (.name | type) == "string" and .name != "" and (.source | type) == "string" and .source != ""
             then "ok" else "a skills[] entry has no string name and source" end) ]
        end
      | join("\u001f")' "$m")
    while IFS="$us" read -r sname ssrc sok <&3; do
      [[ -z "$sname$ssrc$sok" ]] && continue
      if [[ "$sok" != ok ]]; then
        echo "Error: $m: $sok${sname:+ (name: $sname)}" >&2
        bad=1
        continue
      fi
      dir=$(resolve_source_path "$ssrc" "$parent")
      if [[ -n "$dir" && -f "$dir/SKILL.md" ]]; then
        if ! dir=$(physical_path "$dir" && printf .); then
          echo "Error: $m: cannot resolve skill source" >&2
          bad=1
          continue
        fi
        dir=${dir%$'\n.'}
        if [[ "$dir" == *$'\n'* || "$dir" == *"$us"* ]]; then
          echo "Error: $m: skill source contains a line break or field separator" >&2
          bad=1
          continue
        fi
        MANIFEST_SKILL_SOURCES="${MANIFEST_SKILL_SOURCES}${pname}${us}${sname}${us}${dir}"$'\n'
      elif $published; then
        echo "Error: $m: skill source $ssrc does not resolve (no SKILL.md at $dir)" >&2
        bad=1
      fi
    done 3<<< "$pairs" </dev/null
  done
  [[ -z "$bad" ]]
}
if ! map_manifest_skill_sources; then
  echo "       Fix the manifest and re-run. Nothing was changed." >&2
  exit 1
fi

# plugin_has_manifest <plugin>: true when a manifest declares this plugin.
plugin_has_manifest() {
  printf '%s' "$MANIFEST_PLUGINS" | grep -qxF -- "$1"
}

# plugin_skill_source <plugin> <skill>: the directory a published plugin skill
# is built from. For a plugin with a manifest, only the manifest's source counts:
# a skill the manifest does not list prints nothing, and is never looked up by
# name, which could find an unrelated $SKILLS_HOME/<name> (#92 review). The name
# lookup is kept for a plugin with no manifest at all (one added with
# --add-plugin).
plugin_skill_source() {
  if plugin_has_manifest "$1"; then
    printf '%s' "$MANIFEST_SKILL_SOURCES" \
      | awk -F$'\037' -v p="$1" -v s="$2" '$1==p && $2==s && !f {print $3; f=1}'
  else
    skill_source_dir "$2"
  fi
}

# skill_source_dir() now lives in _lib.sh (issue #78) — it is called from
# validate-pre-sync.sh too, and having two definitions is exactly the
# extract_field()-style duplication a fix once needed two rounds to fully close
# (#35, then #37). _lib.sh is sourced above, before this script sets
# MONOREPO_DIR, but the hoisted definition tolerates that (${MONOREPO_DIR:-});
# by the time anything here calls it, MONOREPO_DIR is set.

# Canonicalise a directory path for identity comparison. Non-existent paths are
# returned unchanged (nothing can be identical to them that matters here).
canonical_dir() {
  if [[ -d "$1" ]]; then (cd "$1" && pwd -P); else echo "$1"; fi
}

# True when version $1 is strictly newer than version $2. Semver-aware via
# `sort -V`, so 2.4.10 correctly beats 2.4.9 (a string compare would not).
# Either side empty/unparseable => false, so an unknown version never triggers
# a refusal.
version_gt() {
  local a="$1" b="$2"
  [[ -z "$a" || -z "$b" ]] && return 1
  [[ "$a" =~ ^[0-9]+(\.[0-9]+)*([.-][0-9A-Za-z.-]+)?$ ]] || return 1
  [[ "$b" =~ ^[0-9]+(\.[0-9]+)*([.-][0-9A-Za-z.-]+)?$ ]] || return 1
  [[ "$a" == "$b" ]] && return 1
  [[ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -1)" == "$a" ]]
}

# Skills refused by the reversion guard (newline-separated) and their count.
REFUSED_SKILLS=""
REFUSED_COUNT=0

# True when the reversion guard refused this skill, i.e. its local source is
# stale. EVERY writer that copies from skill_source_dir() must consult this
# before writing — the plugin build and plugin resync stages read the same
# local-first source, so an unguarded writer reverts exactly the content the
# guard just protected. Consulted only after the main sync loop has run.
skill_refused() {
  [[ -n "$REFUSED_SKILLS" ]] || return 1
  printf '%s' "$REFUSED_SKILLS" | grep -qxF "$1"
}

# plugin_skill_refused <plugin> <skill>: skill_refused for a plugin skill. The
# refusal is recorded against the top-level directory name, and a plugin skill
# can be built from a directory with another name (#92: skill
# install-statusline, source custom-statusline/), or through a symlink. So the
# skill is refused when its own name is, or when its source is the same
# directory (-ef) as $SKILLS_HOME/<name> for a refused <name>. Prints <name> in
# that second case when it differs from the skill name, for the SKIP line.
plugin_skill_refused() {
  skill_refused "$2" && return 0
  local src r
  src=$(plugin_skill_source "$1" "$2")
  [[ -n "$src" && -n "$REFUSED_SKILLS$PLUGIN_SOURCE_REFUSED" ]] || return 1
  while IFS= read -r r; do
    [[ -z "$r" ]] && continue
    if [[ -d "$SKILLS_HOME/$r" && "$src" -ef "$SKILLS_HOME/$r" ]]; then
      [[ "$r" != "$2" ]] && printf '%s\n' "$r"
      return 0
    fi
  done <<< "$REFUSED_SKILLS$PLUGIN_SOURCE_REFUSED"
  return 1
}

# --- Reversion guard for plugin sources (X-001) ---
# The main loop refuses a top-level skill whose local copy is older than the
# monorepo's, but only for the skills it syncs. A --skills run syncs a subset
# and still auto-builds and resyncs every plugin, so a plugin built from a
# refused-in-a-full-run source was rebuilt from it at exit 0. This check runs on
# every run, before anything is written, for every source a manifest declares
# (MANIFEST_SKILL_SOURCES): a source that is $SKILLS_HOME/<name> (by -ef) while
# the monorepo's <name>/SKILL.md has a strictly newer version is refused. The
# plugin is then skipped by plugin_skill_refused, and the run exits 3, as a full
# sync does. --force-local lets the local copy win, as in the main loop.
PLUGIN_SOURCE_REFUSED=""
check_plugin_source_versions() {
  local plug sk src cand cname srcv dstv
  while IFS=$'\037' read -r plug sk src; do
    [[ -n "$src" && -f "$src/SKILL.md" ]] || continue
    for cand in "$SKILLS_HOME"/*/; do
      cand="${cand%/}"
      [[ -d "$cand" && "$src" -ef "$cand" ]] || continue
      cname=$(basename "$cand")
      [[ -f "$MONOREPO_DIR/$cname/SKILL.md" ]] || continue
      srcv=$(extract_version "$src/SKILL.md")
      dstv=$(extract_version "$MONOREPO_DIR/$cname/SKILL.md")
      version_gt "$dstv" "$srcv" || continue
      if $FORCE_LOCAL; then
        echo "  WARNING: plugin $plug is built from $cand (v$srcv), older than $MONOREPO_DIR/$cname (v$dstv); --force-local given, building it anyway."
        continue
      fi
      if ! printf '%s' "$PLUGIN_SOURCE_REFUSED" | grep -qxF -- "$cname"; then
        PLUGIN_SOURCE_REFUSED="${PLUGIN_SOURCE_REFUSED}${cname}"$'\n'
        echo "  REFUSED (plugin source)  $cand (v$srcv) is older than $MONOREPO_DIR/$cname (v$dstv); plugin $plug is not rebuilt from it"
      fi
    done
  done <<< "$MANIFEST_SKILL_SOURCES"
}

# --- Resolve GitHub user (via shared _lib.sh) ---
resolve_github_user

echo "GitHub user: $GITHUB_USER"
echo "Monorepo:    $MONOREPO_DIR"
echo "Source:      $SKILLS_HOME"
echo ""

# extract_field, extract_version, short_desc from _lib.sh

# --- Check init arguments before discovery ---
if $INIT_MODE; then
  if [[ -d "$MONOREPO_DIR/.git" || -f "$MONOREPO_DIR/.git" ]]; then
    echo "Warning: $MONOREPO_DIR already has Git metadata. Skipping init."
    INIT_MODE=false
  else
    # No default skill set any more (see the end of discover_skills): stop
    # before mkdir.
    if ! $ADD_GIVEN && [[ -z "$SKILLS_LIST" ]]; then
      echo "Error: --init needs the skills to publish, named with --skills or --add" >&2
      exit 1
    fi
  fi
fi

# Filters a newline-separated list of top-level monorepo directory names down to
# those that are actually skills — same condition skill_source_dir() applies (a
# SKILL.md under either $SKILLS_HOME/<name> or $MONOREPO_DIR/<name>), so discovery
# can never disagree with sourcing. A directory the monorepo has for other reasons
# (docs, build) fails this test and is announced (not silently dropped) at
# non-error severity on stderr, so it never enters the sync loop and never
# produces the loop's "no SKILL.md" ERROR. Written to stderr, not stdout, because
# stdout here is captured by discover_skills()'s callers as the skill list itself.
filter_skill_candidates() {
  local name
  # STDIN, deliberately — do NOT convert this to `<&3` for consistency with the
  # list-driven loops elsewhere in this file. This is a pipeline FILTER, invoked
  # as `find … | filter_skill_candidates | sort`, so stdin is its input by
  # definition. On fd 3 it reads nothing, discover_skills() returns an empty
  # list, and the run prints "Skills to sync (0)" / "Sync complete. 0 skills
  # synced" at exit 0 while rewriting the catalogue empty — measured, not
  # theorised. The fd-3 rule applies to loops iterating a captured list in the
  # current shell; this is not one.
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    # printf, not echo: bash's echo eats a leading -n/-e/-E, so a directory so
    # named would vanish from the list with no SKIP line either. Absurd in
    # practice, but not dropping things silently is this function's whole job.
    if [[ -n "$(skill_source_dir "$name")" ]]; then
      printf '%s\n' "$name"
    else
      printf '%s\n' "  SKIP (not a skill: no SKILL.md)  $name" >&2
    fi
  done
}

# --- Determine which skills to sync ---
discover_skills() {
  # If --add specified, add it to existing skills
  if $ADD_GIVEN; then
    # Get existing skill dirs in monorepo (exclude plugins/, scripts/, .git, .github,
    # and any top-level directory that isn't a skill, e.g. docs/, build/)
    local existing=""
    if [[ -d "$MONOREPO_DIR" ]]; then
      existing=$(list_top_level_candidates "$MONOREPO_DIR" | filter_skill_candidates | sort)
    fi
    # ADD_SKILL itself is a user-typed name, like --skills below — kept unfiltered
    # so a genuine typo still surfaces the loop's existing ERROR, not a silent SKIP.
    #
    # printf, not echo, in both branches: bash's echo consumes a leading -n/-e/-E
    # as its own option. Here that bites only when $existing is empty (an --add
    # into a monorepo with no skills yet), where the argument is the bare name and
    # `--add -n` produced no output at all.
    #
    # The trailing `grep -v '^$'` drops blank lines, which is also what's left
    # when ADD_SKILL is itself nothing but separators (e.g. `--add ,`): grep has
    # nothing to match, exits 1, and under `set -e` that killed the run with
    # rc=1 and empty stderr — no explanation. So the result is captured first
    # and checked before use.
    #
    # The check is on the ADD-CONTRIBUTED names, not on the union. That
    # distinction is the whole guard: an earlier version tested the union, which
    # is only empty when the monorepo is ALSO empty. Against a POPULATED
    # monorepo `--add ,` therefore contributed nothing, left the union non-empty
    # via $existing, and the run completed at rc=0 with the next-steps banner —
    # the operator asked to add a skill, none was added, and the run reported
    # success. Measured: rc=0 on a populated monorepo, rc=1 on an empty one, so
    # the guard fired only in the case where nothing was at stake.
    #
    # The machine-discovered list stays NEWLINE-separated end to end; only the
    # user-typed $ADD_SKILL is comma-split. It used to be joined with
    # `tr '\n' ','` and split back apart here, which is lossy for a directory
    # name containing a comma — legal on both platforms, and exactly the
    # "names are unconstrained free text" premise issue #81 rests on. Measured
    # on a monorepo holding `alpha,beta/`: the name split into `alpha` and
    # `beta`, neither resolved, and the skill was deleted from the published
    # catalogue while staying on disk, at rc=0, with every downstream figure
    # agreeing with the loss. The per-name --add guard below cannot catch it —
    # it checks only $ADD_SKILL-contributed names and trusts $existing by
    # construction, which is correct, because $existing came through
    # filter_skill_candidates() and was intact until this join mangled it.
    local add_split
    add_split=$(printf '%s\n' "$ADD_SKILL" | tr ',' '\n' | grep -v '^$' || true)
    if [[ -z "$add_split" ]]; then
      echo "Error: --add produced no skill names from: '$ADD_SKILL'" >&2
      exit 1
    fi
    local combined
    combined=$(printf '%s\n%s\n' "$existing" "$add_split" | sort -u | grep -v '^$' || true)

    # Every name --add contributes must resolve to a real SKILL.md before the
    # run is allowed to regenerate anything (closes #85; same shape as #80).
    #
    # Without this, `--add nosuchskill` against a POPULATED monorepo printed one
    # inline "ERROR: no SKILL.md …" from the sync loop, `continue`d, and went on
    # to rewrite the README, CHANGELOG and marketplace at exit 0 — the same
    # "reports success while not doing its job" shape #80 closed for --skills.
    # #80's post-loop guard cannot catch it: it fires only when *zero* names
    # resolved, and any monorepo holding at least one real skill contributes
    # resolvable names through $existing — filter_skill_candidates() only emits
    # names that already have a SKILL.md — so SKILLS_RESOLVED_COUNT is non-zero
    # there. (It IS zero for a monorepo holding no skills at all, which is the
    # narrower case #85 covered and this check also now catches.) #85 tracked the
    # narrower empty-monorepo case, where the count IS 0 but the guard is gated
    # on $SKILLS_LIST rather than $ADD_SKILL; a per-name check here subsumes it,
    # and fires earlier — before the sync loop writes anything at all.
    #
    # Only the --add-contributed names are checked, not $combined: $existing
    # came through filter_skill_candidates(), so those already resolve by
    # construction, and re-testing them would turn a monorepo carrying one
    # unrelated broken directory into a permanent --add outage.
    #
    # Split on commas rather than testing "$ADD_SKILL" whole: --add takes the
    # same comma-separated form as --skills (it is comma-split into $combined
    # two lines up), so a single skill_source_dir "$ADD_SKILL" test would look
    # for a skill literally named "a,b" and refuse a legitimate `--add a,b`.
    local _add_unresolved="" _add_name
    while IFS= read -r _add_name <&3; do
      [[ -z "$_add_name" ]] && continue
      if [[ -z "$(skill_source_dir "$_add_name")" ]]; then
        _add_unresolved="${_add_unresolved:+$_add_unresolved, }$_add_name"
      fi
    done 3<<< "$(printf '%s\n' "$ADD_SKILL" | tr ',' '\n')" </dev/null
    if [[ -n "$_add_unresolved" ]]; then
      echo "Error: --add named skills with no SKILL.md: $_add_unresolved" >&2
      echo "       Looked under $SKILLS_HOME/<name>/ and $MONOREPO_DIR/<name>/." >&2
      echo "       Nothing was synced; the monorepo README, CHANGELOG and" >&2
      echo "       marketplace catalogue are left untouched." >&2
      exit 1
    fi

    printf '%s\n' "$combined"
    return
  fi

  # If --skills specified, use that list
  if [[ -n "$SKILLS_LIST" ]]; then
    # Mirrors the --add branch above: a value that is nothing but separators
    # (e.g. `--skills ,`) reduces to blank lines after comma-splitting, and a
    # bare `grep -v '^$'` on an all-blank input exits 1 and would abort the
    # whole run under `set -e` with empty stderr — no explanation. Capture the
    # filtered result first and, if nothing survives, fail loudly and say why.
    #
    # `sort -u`, matching the --add branch's (#80, where this branch's own
    # `sort` was introduced): with a plain
    # `sort`, `--skills alpha,alpha` synced the same skill twice — two
    # "--- alpha ---" stanzas, two identical catalogue rows, two identical
    # `cp -r` install lines published as instructions, and a doubled count in
    # the summary, the README and the CHANGELOG. Everything agreed with
    # everything else, so nothing flagged it. Naming a skill twice in one
    # --skills value is a typo with exactly one sensible reading.
    local skills_filtered
    skills_filtered=$(printf '%s\n' "$SKILLS_LIST" | tr ',' '\n' | sort -u | grep -v '^$' || true)
    if [[ -z "$skills_filtered" ]]; then
      echo "Error: --skills produced no skill names from: '$SKILLS_LIST'" >&2
      exit 1
    fi
    printf '%s\n' "$skills_filtered"
    return
  fi

  # If monorepo exists, sync skills already in it (exclude plugins/, scripts/, .git,
  # .github, and any top-level directory that isn't a skill, e.g. docs/, build/)
  if [[ -d "$MONOREPO_DIR" ]]; then
    list_top_level_candidates "$MONOREPO_DIR" | filter_skill_candidates | sort
    return
  fi

  # The monorepo directory does not exist and no skill was named. There is no
  # default set any more: the old one (conversation-search, skill-authoring,
  # skill-publishing) named top-level skills that #167 deleted. A fresh --init
  # with no names is stopped earlier, before it creates the directory.
  echo "Error: $MONOREPO_DIR does not exist; name the skills to publish with --skills or --add" >&2
  exit 1
}

SKILLS_TO_SYNC=$(discover_skills)

# Bare skills and plugins without manifests use the local-first source lookup.
check_named_skill_source() {
  local src
  src=$(skill_source_dir "$1") || return 1
  [[ -n "$src" ]] || return 0
  check_publish_source "Error: $1" "$src" "" directory >&2
}

check_resync_sources() {
  local plugin_dir="$1" entry
  if ! plugin_has_manifest "${plugin_dir##*/}"; then
    for entry in "$plugin_dir"/skills/*; do
      [[ -d "$entry" ]] || continue
      check_named_skill_source "${entry##*/}" || return 1
    done
  fi
  for entry in "$plugin_dir"/agents/*.md; do
    [[ -f "$entry" ]] || continue
    check_resync_agent "${entry##*/}" || return 1
  done
}

while IFS= read -r name <&3; do
  [[ -n "$name" ]] || continue
  check_named_skill_source "$name" || exit 1
done 3<<< "$SKILLS_TO_SYNC" </dev/null
for plugin_dir in "$MONOREPO_DIR"/plugins/*; do
  [[ -d "$plugin_dir" ]] || continue
  check_resync_sources "$plugin_dir" || exit 1
done
if [[ -n "$ADD_PLUGIN" ]]; then
  check_resync_sources "./build/$ADD_PLUGIN" || exit 1
fi
if [[ -d "$MONOREPO_DIR" ]]; then
  validate_catalogue_inputs "Nothing was changed."
fi
check_plugin_source_versions

if $INIT_MODE; then
  echo "Initializing monorepo at $MONOREPO_DIR..."
  if ! $DRY_RUN; then mkdir -p "$MONOREPO_DIR"; fi
fi

# An empty list needs its own branch both times: `echo ""` emits a newline, so
# `wc -l` reports 1 skill that does not exist, and the `sed` below renders it as
# a bare "  - " bullet. Newly reachable — before discovery filtered non-skill
# directories, docs/ and build/ kept the list non-empty; a monorepo containing
# only those now yields nothing.
if [[ -z "$SKILLS_TO_SYNC" ]]; then
  SKILL_COUNT=0
else
  SKILL_COUNT=$(printf '%s\n' "$SKILLS_TO_SYNC" | wc -l | tr -d ' ')
fi

echo "Skills to sync ($SKILL_COUNT):"
if [[ -n "$SKILLS_TO_SYNC" ]]; then
  printf '%s\n' "$SKILLS_TO_SYNC" | sed 's/^/  - /'
fi
echo ""

# write_file, copy_file, copy_dir from _lib.sh

# --- Sync each skill ---
# The skill catalogue: one name and one README table row per skill, in two
# parallel arrays (bash 3.2 has no associative arrays). The main loop adds the
# skills it syncs; skills already in the monorepo that this run did not sync
# are added after it (#93), and the rows are then sorted by name.
CAT_NAMES=()
CAT_ROWS=()
catalog_add() {
  CAT_NAMES+=("$1")
  CAT_ROWS+=("$2")
}
catalog_has() {
  local i
  for ((i = 0; i < ${#CAT_NAMES[@]}; i++)); do
    [[ "${CAT_NAMES[$i]}" == "$1" ]] && return 0
  done
  return 1
}

# skill_row <name> <SKILL.md>: the catalogue row for one top-level skill, used
# by the main loop and the backfill below, so the two cannot build rows by
# different rules (#195 review C-004). Sets ROW (the table row) and ROW_VERSION,
# ROW_SHORT and ROW_URL (the repo URL, or empty), which the main loop also uses
# for the skill's own README. Runs in the current shell: one gh call per skill.
# Rules:
#   - an unreadable SKILL.md is an error (return 1, message on stderr);
#   - extract_field's exit 3 (a description it cannot parse) is returned as is;
#   - no version: 1.0.0, as the main loop always wrote;
#   - no description: the row has an empty description and a WARNING says so;
#   - the repo link comes from `gh repo view`. When that fails, the link in the
#     existing README row is kept, because gh cannot tell "no such repo" from
#     "gh is not working". A repo deleted since the last sync therefore keeps
#     its link until gh works again.
skill_row() {
  local name="$1" md="$2" desc old
  if [[ ! -f "$md" || ! -r "$md" ]]; then
    echo "Error: cannot read $md for its catalogue row" >&2
    return 1
  fi
  desc=$(extract_field "$md" "description") || return $?
  ROW_SHORT=$(short_desc "$desc")
  ROW_VERSION=$(extract_version "$md")
  [[ -z "$ROW_VERSION" ]] && ROW_VERSION="1.0.0"
  if [[ -z "$desc" ]]; then
    echo "  WARNING: $md has no description; its catalogue row has none" >&2
  fi
  ROW_URL=""
  if gh repo view "$GITHUB_USER/$name" --json url --jq '.url' >/dev/null 2>&1; then
    ROW_URL="https://github.com/$GITHUB_USER/$name"
  elif [[ -f "$MONOREPO_DIR/README.md" ]]; then
    old=$(grep -F -- "| [$name](./$name/) |" "$MONOREPO_DIR/README.md" | head -1 || true)
    old="${old% |}"
    old="${old##* | }"
    if [[ "$old" == "[repo](https://github.com/"*")" ]]; then
      old="${old#\[repo\](}"
      ROW_URL="${old%)}"
    fi
  fi
  local link="—"
  [[ -n "$ROW_URL" ]] && link="[repo]($ROW_URL)"
  ROW="| [$name](./$name/) | $ROW_VERSION | $ROW_SHORT | $link |"
}

# --- Backfill: skills this run does not sync keep their catalogue rows (#93) ---
# `--skills alpha` re-syncs alpha; it does not mean "the catalogue is now just
# alpha". Every top-level skill already in the monorepo that this run does not
# sync gets its row from its SKILL.md as it was last published, built as the
# main loop builds one, so the table, the count and the install-all lines match
# what a full sync would write. A full sync or --add syncs every such skill, so
# this finds none there. A --skills name with no SKILL.md has no directory here
# and gets no row.
#
# The row comes from skill_row, as in the main loop. Done before the main
# loop, so a SKILL.md that cannot give a row (unreadable, or a description
# extract_field cannot parse) stops the run before anything is written.
BF_NAMES=()
BF_ROWS=()
if [[ -d "$MONOREPO_DIR" ]]; then
  _BF_BAD=""
  while IFS= read -r _BF_NAME <&3; do
    [[ -z "$_BF_NAME" ]] && continue
    _BF_MD="$MONOREPO_DIR/$_BF_NAME/SKILL.md"
    [[ -e "$_BF_MD" ]] || continue
    printf '%s\n' "$SKILLS_TO_SYNC" | grep -qxF -- "$_BF_NAME" && continue
    if ! skill_row "$_BF_NAME" "$_BF_MD"; then
      _BF_BAD=1
      continue
    fi
    BF_NAMES+=("$_BF_NAME")
    BF_ROWS+=("$ROW")
  done 3<<< "$(list_top_level_candidates "$MONOREPO_DIR")" </dev/null
  if [[ -n "$_BF_BAD" ]]; then
    echo "       Fix the SKILL.md above, or sync that skill too. Nothing was changed." >&2
    exit 1
  fi
fi

# Counts every SKILLS_TO_SYNC entry that resolved to a real skill (found a
# SKILL.md), whether it was ultimately copied or refused by the reversion
# guard further down — a refusal is a legitimate outcome (exit 3), not the
# "no such skill" case this counter exists to catch.
#
# Two readers: the explicit --skills guard after the loop (#80) and
# SKILLS_SYNCED_COUNT (this minus REFUSED_COUNT). The README's skill count used
# to read it too; since #93 that is CATALOG_COUNT, the catalogue's own row
# count, because with --skills this counts only the named skills. The
# reasoning lives at the {{SKILL_COUNT}} substitution site.
SKILLS_RESOLVED_COUNT=0

# Manifests the main sync loop refused for a bare-string agents[] entry.
# Declared HERE, before the loop, rather than alongside _FAILED_BUILDS in the
# auto-build stage below: this loop runs first, and a variable declared after it
# cannot collect from it. Folded into the same collected-failure exit as the
# auto-build stage's own lists, so all three report through one summary.
_BARE_ENTRY_MANIFESTS=""

# Line-wise, not `for SKILL_NAME in $SKILLS_TO_SYNC` (issue #81): unquoted word
# splitting breaks a skill directory whose name contains a space into separate
# tokens, each of which fails to resolve — two loud "no SKILL.md" ERRORs where
# there should have been one successful sync. A here-string, not a pipe: this
# loop assigns CAT_NAMES/CAT_ROWS, REFUSED_SKILLS, REFUSED_COUNT and
# SKILLS_RESOLVED_COUNT, all read after the loop, and a pipe would run the body
# in a subshell and silently discard every one of them. A here-string on an
# empty $SKILLS_TO_SYNC still feeds one blank line, hence the guard below.
#
# `<&3` / `3<<<`, not plain stdin: `done <<< "$LIST"` makes the list the loop
# BODY's stdin, and this body shells out to gh, rsync, cp, diff, find and jq.
# Any child that reads stdin — because it is a filter by nature, or because a
# future version grows a prompt — consumes the rest of the skill list, and the
# loop then exits early having synced only the skills read so far. It exits 0
# while doing it, and the CHANGELOG's "Synced N skills" and its inventory agree
# with the truncation, so nothing flags it. (Since #93 the README catalogue
# also lists skills already in the monorepo, so it would keep their rows.) The
# old `for SKILL_NAME in $SKILLS_TO_SYNC` had no such exposure; converting to
# `while read` created it.
#
# TWO mechanisms, and they are not equally strong — an earlier version of this
# comment claimed fd 3 alone meant "no child can reach the list at all", which
# is FALSE and was measured to be false:
#
#   1. `3<<<` moves the list off stdin. This is a CONVENTION, not a barrier.
#      fd 3 is inherited across exec like any other descriptor, so a child that
#      deliberately reads `<&3` consumes the list exactly as a stdin-reading
#      child did. Measured on a 4-line list: a body running `head -1 <&3` cut
#      the loop to 2 iterations. What fd 3 actually buys is that stdin is read
#      by filters *by nature* — cat, sed, grep, a future `gh` subcommand that
#      grows a prompt — whereas nothing reads fd 3 unless it was written to.
#      That is a real and sufficient reduction in exposure; it is not immunity.
#
#   2. `</dev/null` on the loop makes the stdin half UNCONDITIONAL. The body's
#      stdin is /dev/null rather than whatever the caller had, so every child
#      spawned here — gh, rsync, cp, diff, find, jq — gets immediate EOF and
#      cannot consume anything, deliberately or otherwise. It also removes the
#      one downside of moving the list off stdin: with the list on fd 3 the
#      body would otherwise inherit the caller's stdin, so a stdin-reading
#      child would HANG on an interactive terminal instead of truncating. A
#      hang is the better failure, but /dev/null avoids both.
#
# Together: (2) closes the reachable case; (1) means a child would have to name
# fd 3 explicitly to break it, which nothing does by accident. The same
# treatment is applied to every converted loop in this file and in
# validate-pre-sync.sh.
while IFS= read -r SKILL_NAME <&3; do
  [[ -z "$SKILL_NAME" ]] && continue
  SKILL_SRC=$(skill_source_dir "$SKILL_NAME")
  SKILL_DST="$MONOREPO_DIR/$SKILL_NAME"

  echo "--- $SKILL_NAME ---"

  if [[ -z "$SKILL_SRC" ]]; then
    echo "  ERROR: no SKILL.md in $SKILLS_HOME/$SKILL_NAME or $SKILL_DST, skipping"
    echo ""
    continue
  fi
  SKILL_MD="$SKILL_SRC/SKILL.md"
  SKILLS_RESOLVED_COUNT=$((SKILLS_RESOLVED_COUNT + 1))

  # When the source IS the destination (in-repo source directory), every copy
  # below would be a directory-onto-itself operation: `cp a a` fails and
  # `rsync -a --delete src/ src/` risks destroying the tree. Nothing needs
  # copying — the content is already where the monorepo wants it.
  SKILL_IN_PLACE=false
  if [[ "$(canonical_dir "$SKILL_SRC")" == "$(canonical_dir "$SKILL_DST")" ]]; then
    SKILL_IN_PLACE=true
    echo "  in-repo source — already in place, nothing to copy"
  fi

  # --- Reversion guard ---
  # skill_source_dir() is local-first, so a stale local copy left behind after a
  # skill moved into the monorepo still wins and this loop would copy it
  # backwards over newer in-repo content. Distinguish the two directions by
  # version: for a normal skill the in-repo copy is just the previous sync's
  # output, so it is older or equal — that is a legitimate forward sync.
  # Only a strictly newer in-repo version means the local copy is behind.
  SKILL_REVERTED=false
  if ! $SKILL_IN_PLACE && [[ -f "$SKILL_DST/SKILL.md" ]]; then
    SRC_VER=$(extract_version "$SKILL_MD")
    DST_VER=$(extract_version "$SKILL_DST/SKILL.md")
    if version_gt "$DST_VER" "$SRC_VER"; then
      if $FORCE_LOCAL; then
        echo "  WARNING: in-repo copy is NEWER (v$DST_VER) than the local source (v$SRC_VER)"
        echo "           --force-local given — overwriting it with the local copy."
      else
        echo "  REFUSED: syncing would revert newer in-repo content"
        echo "    local source: $SKILL_SRC (v$SRC_VER)"
        echo "    in-repo dest: $SKILL_DST (v$DST_VER)"
        echo "    The local copy is stale; copying it would downgrade the monorepo."
        echo "    To proceed deliberately, either:"
        echo "      - remove the stale local copy so the in-repo copy becomes the source:"
        echo "          rm -rf $SKILL_SRC"
        echo "      - or re-run with --force-local to let the local copy win."
        SKILL_REVERTED=true
        REFUSED_SKILLS="${REFUSED_SKILLS}${SKILL_NAME}"$'\n'
        REFUSED_COUNT=$((REFUSED_COUNT + 1))
        # Describe the skill by what the repo actually holds, so the catalog row
        # built below (and the root README generated from it) is not rewritten
        # with the stale local metadata of a skill we are declining to sync.
        SKILL_MD="$SKILL_DST/SKILL.md"
      fi
    elif [[ -n "$SRC_VER" && "$SRC_VER" == "$DST_VER" ]] \
         && ! diff -q "$SKILL_MD" "$SKILL_DST/SKILL.md" >/dev/null 2>&1; then
      echo "  NOTE: same version (v$SRC_VER) but content differs — treating as an"
      echo "        un-bumped local edit and syncing forward."
    fi
  fi

  # Extract metadata. The row, version, short description and repo URL come
  # from skill_row, the same function the backfill uses.
  NAME=$(extract_field "$SKILL_MD" "name")
  skill_row "$SKILL_NAME" "$SKILL_MD" || exit $?
  VERSION="$ROW_VERSION"
  SHORT="$ROW_SHORT"
  INDIVIDUAL_REPO_URL="$ROW_URL"
  catalog_add "$SKILL_NAME" "$ROW"

  # Refused above: the catalog row is kept (from the in-repo metadata), so
  # this skill's row is unchanged, but nothing is copied for this skill. The
  # README's overall "N reusable Agent Skills" figure (built further down)
  # is CATALOG_COUNT, the number of rows, so it counts this one too.
  # SKILLS_SYNCED_COUNT (resolved minus refused) undercounts the catalogue by
  # REFUSED_COUNT whenever anything here is refused, and shipped as exactly
  # that regression once already (issue #81, third pass) — do not repeat it.
  if $SKILL_REVERTED; then
    echo ""
    continue
  fi

  if ! $SKILL_IN_PLACE; then
    # Copy SKILL.md
    copy_file "$SKILL_MD" "$SKILL_DST/SKILL.md" "$SKILL_NAME/SKILL.md"

    # Copy scripts/
    if [[ -d "$SKILL_SRC/scripts" ]]; then
      copy_dir "$SKILL_SRC/scripts" "$SKILL_DST/scripts" "$SKILL_NAME/scripts/"
      # Preserve execute permissions
      if ! $DRY_RUN; then
        find "$SKILL_DST/scripts" -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true
      fi
    fi

    # Copy references/
    if [[ -d "$SKILL_SRC/references" ]]; then
      copy_dir "$SKILL_SRC/references" "$SKILL_DST/references" "$SKILL_NAME/references/"
    fi
  fi

  # Copy agents declared in plugin-manifest.json (if any)
  MANIFEST="$SKILL_SRC/plugin-manifest.json"
  if [[ -f "$MANIFEST" ]]; then
    AGENT_COUNT=$(jq -r '.agents // [] | length' "$MANIFEST" 2>/dev/null)
    # Bare-string agents[] entries are refused, same as prepare-plugin.sh (#73).
    # That guard lived only there, and this loop runs FIRST — so on a manifest
    # carrying `"agents": ["x"]` the run died right below at
    # `jq -r ".agents[0].name"` with a raw `jq: error … Cannot index string
    # with "name"` and rc=5, and prepare-plugin.sh's friendly explanation never
    # printed because the sync never reached the auto-build stage. Checked here
    # too, with the same message text, so whichever script meets the manifest
    # first says the same actionable thing.
    #
    # Scoped to agents[] alone, unlike prepare-plugin.sh's commands+agents
    # sweep: agents[] is the only array this loop indexes, so it is the only one
    # whose shape can break it. A bare commands[] entry is still refused by
    # prepare-plugin.sh at the auto-build stage below, which is the script that
    # actually reads it.
    #
    # Recorded into _BARE_ENTRY_MANIFESTS and exited on after the auto-build
    # stage, NOT left to that stage to catch. An earlier version of this guard
    # claimed "the very next stage runs prepare-plugin.sh against this same
    # manifest, which exits 1 on it", and that is false whenever the build does
    # not run: prepare-plugin.sh is invoked only when _NEEDS_BUILD is true, so
    # adding `"agents": ["x"]` to an ALREADY-PUBLISHED plugin's manifest without
    # touching its SKILL.md — the natural way to add an agent, in exactly the
    # legacy bare-string form this batch exists to tolerate — left the drift
    # check finding nothing, the build never running, the declared agents
    # silently not copied, and README/CHANGELOG/marketplace all regenerated at
    # exit 0. Measured pre/post on one fixture: rc 5 (fatal, nothing written)
    # before the guard existed, rc 0 with the catalogue regenerated after it.
    #
    # SIX conditions leave prepare-plugin.sh un-run and would have bypassed the
    # claimed net identically, not the three an earlier draft of this comment
    # listed: --dry-run; a shadowed manifest; the standalone-marketplace skip
    # (STANDALONE_PLUGINS); --add-plugin targeting this same plugin; the skill having been
    # refused by the reversion guard; and PREPARE_SCRIPT not being executable,
    # which skips the entire stage. The seventh is the one above — no drift, so
    # _NEEDS_BUILD is simply false.
    #
    # That made this guard a LOUDNESS REGRESSION: before it, such a manifest
    # died at `jq -r ".agents[$ai].name"` with rc=5 — ugly, but fatal, and
    # nothing downstream was written. Trading a loud abort for a quiet ERROR
    # line above a successful-looking run is the exact defect shape this whole
    # batch exists to remove.
    #
    # Collected rather than `exit 1` here so a run with several broken manifests
    # still names all of them in one pass, matching the auto-build stage.
    _BARE_AGENTS=$(manifest_bare_entries "$MANIFEST" agents 2>/dev/null || true)
    if [[ -n "$_BARE_AGENTS" ]]; then
      echo "  ERROR: agent entry must be an object with 'name' and 'source', not a bare string: $_BARE_AGENTS" >&2
      echo "         in $MANIFEST" >&2
      _BARE_ENTRY_MANIFESTS="${_BARE_ENTRY_MANIFESTS:+$_BARE_ENTRY_MANIFESTS }$MANIFEST"
      AGENT_COUNT=0
    fi
    if [[ "$AGENT_COUNT" -gt 0 ]]; then
      if ! $DRY_RUN; then
        mkdir -p "$SKILL_DST/agents"
      fi
      for (( ai=0; ai<AGENT_COUNT; ai++ )); do
        AGENT_NAME=$(jq -r ".agents[$ai].name" "$MANIFEST")
        AGENT_SRC=$(jq -r ".agents[$ai].source" "$MANIFEST")
        # Resolve ~ and relative paths against the manifest's own directory
        # (SKILL_SRC, since MANIFEST is "$SKILL_SRC/plugin-manifest.json") —
        # matches prepare-plugin.sh's resolve_source_path for agents[].source.
        AGENT_SRC_RESOLVED=$(resolve_source_path "$AGENT_SRC" "$SKILL_SRC")
        if [[ -f "$AGENT_SRC_RESOLVED" ]]; then
          if ! error=$(check_publish_source "agents[$ai].source" "$AGENT_SRC_RESOLVED" "$SKILL_SRC" file); then
            printf 'Error: %s: %s\n' "$MANIFEST" "$error" >&2
            exit 1
          fi
          copy_file "$AGENT_SRC_RESOLVED" "$SKILL_DST/agents/$AGENT_NAME.md" "$SKILL_NAME/agents/$AGENT_NAME.md"
        else
          echo "  Warning: agent source not found: $AGENT_SRC_RESOLVED"
        fi
      done
    fi
  fi

  if ! $SKILL_IN_PLACE; then
    # Copy CHANGELOG.md if it exists
    copy_file "$SKILL_SRC/CHANGELOG.md" "$SKILL_DST/CHANGELOG.md" "$SKILL_NAME/CHANGELOG.md"

    # Copy LICENSE if it exists
    copy_file "$SKILL_SRC/LICENSE" "$SKILL_DST/LICENSE" "$SKILL_NAME/LICENSE"
  fi

  # Per-skill README.md: copy local if it exists, otherwise generate.
  # An in-place source needs no copy — its own README is already the destination.
  if [[ -f "$SKILL_SRC/README.md" ]]; then
    if ! $SKILL_IN_PLACE; then
      # Use the skill's own README (preserves fork context, custom sections, etc.)
      copy_file "$SKILL_SRC/README.md" "$SKILL_DST/README.md" "$SKILL_NAME/README.md"
    fi
  else
    # Generate a default README with monorepo install instructions
    SKILL_README="# $NAME

$SHORT

## Installation

### From this monorepo

\`\`\`bash
CCS=\"\$(mktemp -d)\"
git clone https://github.com/$GITHUB_USER/claude-code-skills.git \"\$CCS\"
cp -r \"\$CCS\"/$SKILL_NAME ~/.claude/skills/$SKILL_NAME
rm -rf \"\$CCS\"
\`\`\`

### Sparse checkout (minimal download)

\`\`\`bash
CCS=\"\$(mktemp -d)\"
git clone --filter=blob:none --sparse https://github.com/$GITHUB_USER/claude-code-skills.git \"\$CCS\"
git -C \"\$CCS\" sparse-checkout set $SKILL_NAME
cp -r \"\$CCS\"/$SKILL_NAME ~/.claude/skills/$SKILL_NAME
rm -rf \"\$CCS\"
\`\`\`"

    # Add individual repo install if it exists
    if [[ -n "$INDIVIDUAL_REPO_URL" ]]; then
      SKILL_README="$SKILL_README

### From individual repo

\`\`\`bash
git clone $INDIVIDUAL_REPO_URL.git ~/.claude/skills/$SKILL_NAME
\`\`\`"
    fi

    SKILL_README="$SKILL_README

## Updating

\`\`\`bash
# If installed from monorepo, re-copy after pulling
cd /path/to/claude-code-skills && git pull
cp -r $SKILL_NAME ~/.claude/skills/$SKILL_NAME

# If installed from individual repo
git -C ~/.claude/skills/$SKILL_NAME pull
\`\`\`

## What It Does

$SHORT

## Compatibility

This skill follows the **Agent Skills** standard — a \`SKILL.md\` file with YAML frontmatter. Recognized by:

- [Claude Code](https://docs.anthropic.com/en/docs/agents-and-tools/claude-code/overview) (Anthropic)
- [Cursor](https://www.cursor.com/)
- [Codex CLI](https://github.com/openai/codex) (OpenAI)
- [Gemini CLI](https://github.com/google-gemini/gemini-cli) (Google)

## License

[MIT](LICENSE)"

    write_file "$SKILL_DST/README.md" "$SKILL_README" "$SKILL_NAME/README.md" "true"
  fi

  echo ""
done 3<<< "$SKILLS_TO_SYNC" </dev/null

# --- Guard: an explicit --skills value that matched no real skill must not
# proceed to rebuild the catalogue (#80, second half). The discover_skills()
# branch above already refuses a --skills value that produces no names at all
# (e.g. `--skills ,`) before this loop ever runs; this catches the quieter
# case where every named skill fails to resolve a SKILL.md (e.g. `--skills
# nosuchskill`) — the loop only prints an inline "ERROR: no SKILL.md ..." per
# name and `continue`s, so without this the run would still reach exit 0
# having synced nothing and then regenerate the README/CHANGELOG/marketplace
# from whatever was already on disk. Sited here — after the main sync loop,
# before the plugin auto-build stage and every stage that follows it — so
# nothing downstream runs on a wasted invocation.
#
# Discovery-driven runs (no --skills given) are deliberately exempt: a
# monorepo that genuinely has no skills yet is a legitimate zero, not a usage
# error, and must keep exiting 0 (see the "empty monorepo" fixture).
if [[ -n "$SKILLS_LIST" && "$SKILLS_RESOLVED_COUNT" -eq 0 ]]; then
  echo "" >&2
  echo "Error: --skills matched no valid skills (no SKILL.md found) from: '$SKILLS_LIST'" >&2
  echo "       Nothing was synced; the monorepo README, CHANGELOG and" >&2
  echo "       marketplace catalogue are left untouched." >&2
  exit 1
fi

# Skills actually synced: resolved minus refused (issue #81, second pass).
# SKILL_COUNT is the discovered/requested count, printed above the loop as the
# *plan* before anything has been attempted — legitimately SKILL_COUNT, left
# alone. Every stage below that describes "how many skills" in the past
# tense — the CHANGELOG's "Synced N skills" entry, the --init git commit
# message, and the closing "Sync complete." line — is a claim about what
# actually happened, and must use this figure instead. The README's count
# describes the catalogue, not this run, and is CATALOG_COUNT.
SKILLS_SYNCED_COUNT=$((SKILLS_RESOLVED_COUNT - REFUSED_COUNT))

# --- Discover and sync plugins ---
discover_plugins() {
  # Scan $MONOREPO_DIR/plugins/ for directories with .claude-plugin/plugin.json
  if [[ -d "$MONOREPO_DIR/plugins" ]]; then
    find "$MONOREPO_DIR/plugins" -maxdepth 1 -mindepth 1 -type d \
      -exec basename {} \; 2>/dev/null | sort
  fi
}

# --- Auto-discover and build plugins from plugin-manifest.json files ---
# Plugin-first: any skill with a plugin-manifest.json is automatically assembled
# and synced as a plugin. No --add-plugin needed for known plugins.
PREPARE_SCRIPT="$SCRIPT_DIR/prepare-plugin.sh"
AUTO_BUILT_PLUGINS=""
# Two lists, not one, because the two failures are not the same event and the
# summary must not claim more than happened: _FAILED_BUILDS is a build that was
# ATTEMPTED and failed; _UNREADABLE_MANIFESTS is a manifest whose skills[] could
# not be read, where no build was attempted at all. Reporting the second as
# "plugin build failed" was itself a message claiming more than occurred, in a
# change set whose whole theme is that messages must not do that.
#
# Space-separated, matching AUTO_BUILT_PLUGINS' idiom. Collected across the
# stage and acted on once, together with _BARE_ENTRY_MANIFESTS from the main
# sync loop, in the combined check after this block.
#
# Which of the three a --dry-run can produce: _UNREADABLE_MANIFESTS from this
# stage (the build does not run under --dry-run, but the manifest is read
# regardless), and _BARE_ENTRY_MANIFESTS from the main sync loop, whose guard is
# not gated on DRY_RUN either — verified: a --dry-run over an already-published
# plugin with `"agents": ["x"]` exits 1. Only _FAILED_BUILDS is unreachable under
# --dry-run, because only it needs a build to have been attempted. That is
# deliberate: both of the others are defects a dry run can genuinely see, so it
# should say so rather than predict a clean run that will not happen.
_FAILED_BUILDS=""
_UNREADABLE_MANIFESTS=""

if [[ -x "$PREPARE_SCRIPT" ]]; then
  # Auto-built plugins are assembled into a throwaway temp directory, never the
  # caller's cwd — otherwise a sync run from the monorepo root leaves an
  # untracked ./build/ tree that a routine `git add -A` would commit. One temp
  # dir covers the whole auto-build stage; each plugin gets its own subdir.
  _AUTO_BUILD_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sync-autobuild.XXXXXX")"
  # The build keeps a read-only source mode (0555), so make it writable before
  # removing it, or the removal fails and the run exits 1 (X-016).
  trap 'chmod -R u+w "$_AUTO_BUILD_TMP" 2>/dev/null; rm -rf "$_AUTO_BUILD_TMP"' EXIT

  # Manifests live either in the local skills home or in an in-repo top-level
  # skill directory. Local ones are scanned first so they take precedence.
  # Records "<plugin-name><TAB><manifest-path>" for each name already claimed.
  _SEEN_MANIFESTS=""

  for _MANIFEST in "$SKILLS_HOME"/*/plugin-manifest.json "$MONOREPO_DIR"/*/plugin-manifest.json; do
    [[ ! -f "$_MANIFEST" ]] && continue
    _MANIFEST_PARENT=${_MANIFEST%/*}
    _MANIFEST_SKILL=${_MANIFEST_PARENT##*/}
    _MANIFEST_NAME=$(jq -jr 'if .name == null then empty else .name, "." end' "$_MANIFEST")
    if [[ -z "$_MANIFEST_NAME" ]]; then
      _MANIFEST_NAME="$_MANIFEST_SKILL"
    else
      _MANIFEST_NAME=${_MANIFEST_NAME%.}
    fi
    # Backstop: the early pass checks the same manifests; this re-check guards
    # the path built below in case this read differs.
    if ! is_path_component "$_MANIFEST_NAME"; then
      printf '  ERROR: %s: plugin name <%q> is not a single path component\n' "$_MANIFEST" "$_MANIFEST_NAME" >&2
      exit 1
    fi

    # Local-first precedence. Announce every shadowed manifest by name — a
    # silent skip here is exactly what makes a stale source invisible.
    # No `exit` in the awk body: an early-exiting reader is the same shape as the
    # `echo … | head -1` removed from the CHANGELOG stage below, and it is
    # likewise evaluated with the EXIT trap already registered — the condition
    # that turns a silent SIGPIPE into a visible "write error: Broken pipe".
    # $_SEEN_MANIFESTS is a few KiB at this repo's scale, far under the 64 KiB
    # pipe buffer, so it cannot fire today; keeping the reader draining its input
    # means it cannot start to. `!f` keeps first-match-wins semantics.
    _SHADOWED_BY=$(printf '%s' "$_SEEN_MANIFESTS" | awk -F'\t' -v n="$_MANIFEST_NAME" '$1==n && !f {print $2; f=1}')
    if [[ -n "$_SHADOWED_BY" ]]; then
      echo "  SKIP (shadowed)  $_MANIFEST  —  already claimed by $_SHADOWED_BY"
      continue
    fi
    _SEEN_MANIFESTS="${_SEEN_MANIFESTS}${_MANIFEST_NAME}"$'\t'"${_MANIFEST}"$'\n'

    # Standalone plugins — distributed via their own marketplace, not this
    # monorepo. The list is STANDALONE_PLUGINS, defined near the top.
    if is_standalone_plugin "$_MANIFEST_NAME"; then
      echo "  SKIP (standalone marketplace: abhattacherjee/$_MANIFEST_NAME)  $_MANIFEST_NAME"
      continue
    fi

    # Skip if --add-plugin targets this same plugin (handled below)
    [[ "$ADD_PLUGIN" == "$_MANIFEST_NAME" ]] && continue

    # One read of this manifest's skill names, shared by the reversion-guard
    # check immediately below and the drift check after it. manifest_skill_names()
    # tolerates the legacy bare-string `"skills": ["name"]` form (#73): before it,
    # both sites' `jq -r '.skills[…].name'` errored into `2>/dev/null` on such a
    # manifest, so the reversion guard saw no skills to check and the drift check
    # saw no first skill and never rebuilt the plugin at all.
    #
    # A failed read is recorded as a build failure, NOT swallowed. The earlier
    # `2>/dev/null || true` here claimed to keep "the pre-existing tolerance of
    # an unreadable manifest", and that was only half true. At the base commit
    # there were two reads: the reversion guard's `for _PLUGIN_SKILL in $(jq …)`
    # — a command substitution in a `for` word-list, which does not trip
    # `set -e`, so genuinely tolerant — and the drift check's
    # `_FIRST_SKILL=$(jq …)`, an ASSIGNMENT, which under `set -e` did abort the
    # run. Consolidating both onto one tolerant read silently downgraded the
    # second from fatal to skipped, on the destructive path: with
    # $_MANIFEST_SKILL_NAMES empty, $_REFUSED_IN_PLUGIN stays empty, so the
    # reversion guard does not fire and the plugin is rebuilt from the stale
    # local source the main loop just refused, then `rsync -a --delete`'d over
    # the published copy under a reassuring "AUTO-SYNCED" line.
    #
    # This is reachable: `"skills": [123]` makes manifest_skill_names exit 5
    # (`Cannot index number with string "name"`), and the `.name` read further
    # up succeeds on the same file, so nothing earlier catches it.
    #
    # stderr is captured SEPARATELY, on the failure path only — never merged
    # into $_MANIFEST_SKILL_NAMES. On the success path that variable *is* the
    # skill-name list: it feeds the reversion guard and _FIRST_SKILL. A `2>&1`
    # here would let any jq diagnostic that accompanies a zero exit become a
    # phantom skill name, and a phantom _FIRST_SKILL resolves nowhere, so the
    # drift check falls through, _NEEDS_BUILD stays false, and the plugin is
    # silently never rebuilt — #73 re-entering through its own fix. No such
    # warning is reachable for this filter today; merging a diagnostic stream
    # into data that is then read as data is unsafe by construction regardless.
    # The second invocation runs only when the first failed, so the success
    # path still costs one jq.
    if ! _MANIFEST_SKILL_NAMES=$(manifest_skill_names "$_MANIFEST" 2>/dev/null); then
      _MANIFEST_READ_ERR=$(manifest_skill_names "$_MANIFEST" 2>&1 >/dev/null || true)
      echo "  ERROR: cannot read skills[] from $_MANIFEST" >&2
      sed 's/^/    | /' <<< "$_MANIFEST_READ_ERR" >&2 || true
      _UNREADABLE_MANIFESTS="${_UNREADABLE_MANIFESTS:+$_UNREADABLE_MANIFESTS }$_MANIFEST"
      continue
    fi

    # A skill refused by the reversion guard must not be rebuilt into a plugin
    # either: prepare-plugin.sh reads the same stale local source, so the rsync
    # below would revert plugins/<name>/ exactly as the main loop would have.
    # PLUGIN_SOURCE_REFUSED too: a --skills run refuses plugin sources the main
    # loop never saw (X-001).
    if [[ -n "$REFUSED_SKILLS$PLUGIN_SOURCE_REFUSED" ]]; then
      _REFUSED_IN_PLUGIN=""
      # Line-wise (issue #81): a manifest skill name containing a space would
      # otherwise be split into fragments, neither of which matches the
      # refused name skill_refused() actually recorded — the reversion guard
      # would then silently miss its own refusal and let the plugin rebuild
      # over the stale local source it exists to protect against. Here-string,
      # not a pipe: _REFUSED_IN_PLUGIN is read immediately after this loop, in
      # the current shell. On fd 3, not stdin: see the main sync loop's comment —
      # the body is pure bash today, but a stdin-consuming child added later
      # would silently truncate the list of skills this guard checks, which is
      # the one list whose truncation lets the guard miss its own refusal.
      while IFS= read -r _PLUGIN_SKILL <&3; do
        [[ -z "$_PLUGIN_SKILL" ]] && continue
        # Through the manifest's source, not just the name (#92): a skill built
        # from a refused directory of another name is just as stale.
        if _REFUSED_VIA=$(plugin_skill_refused "$_MANIFEST_NAME" "$_PLUGIN_SKILL"); then
          _REFUSED_IN_PLUGIN="${_REFUSED_IN_PLUGIN:+$_REFUSED_IN_PLUGIN }$_PLUGIN_SKILL${_REFUSED_VIA:+ (source $_REFUSED_VIA)}"
        fi
      done 3<<< "$_MANIFEST_SKILL_NAMES" </dev/null
      if [[ -n "$_REFUSED_IN_PLUGIN" ]]; then
        echo "  SKIP (reversion guard)  plugins/$_MANIFEST_NAME  —  stale local source for: $_REFUSED_IN_PLUGIN"
        continue
      fi
    fi

    # Check if source skill content has changed vs the monorepo plugin copy.
    # Build if: (a) plugin doesn't exist in monorepo yet, or (b) source has drifted.
    _NEEDS_BUILD=false
    _PLUGIN_DST="$MONOREPO_DIR/plugins/$_MANIFEST_NAME"

    if [[ ! -d "$_PLUGIN_DST/.claude-plugin" ]]; then
      _NEEDS_BUILD=true
    else
      # Quick drift check: compare SKILL.md versions. First line of the shared
      # name list above; parameter expansion rather than `| head -1`, which
      # would put a first-line reader on the far end of a pipe (the EPIPE shape
      # removed from the CHANGELOG stage below).
      _FIRST_SKILL="${_MANIFEST_SKILL_NAMES%%$'\n'*}"
      if [[ -n "$_FIRST_SKILL" ]]; then
        # The manifest's own source for this skill (#92), as prepare-plugin.sh
        # reads it. A published plugin whose source does not resolve already
        # stopped the run before the first write (map_manifest_skill_sources).
        _FIRST_SRC_DIR=$(plugin_skill_source "$_MANIFEST_NAME" "$_FIRST_SKILL")
        _SRC_MD="${_FIRST_SRC_DIR:+$_FIRST_SRC_DIR/SKILL.md}"
        _DST_MD="$_PLUGIN_DST/skills/$_FIRST_SKILL/SKILL.md"
        if [[ -f "$_SRC_MD" && -f "$_DST_MD" ]]; then
          if ! diff -q "$_SRC_MD" "$_DST_MD" >/dev/null 2>&1; then
            _NEEDS_BUILD=true
          fi
        elif [[ -f "$_SRC_MD" ]]; then
          _NEEDS_BUILD=true
        fi
      fi
    fi

    if $_NEEDS_BUILD; then
      echo "--- Auto-build plugin: $_MANIFEST_NAME ---"
      if $DRY_RUN; then
        echo "  WOULD BUILD + SYNC  plugins/$_MANIFEST_NAME/"
      else
        # Build the plugin via prepare-plugin.sh, into the temp stage dir.
        # The child's output is captured rather than discarded: on the failure
        # path below it holds the only actionable line (e.g.
        # "ERROR: skill source not found: <path>"), and since the stage is a
        # mktemp -d removed by the EXIT trap, there is no longer a partial
        # ./build/<name>/ tree left in the caller's cwd to post-mortem instead.
        # The log lives in the stage root, NOT in $_BUILD_DIR: prepare-plugin.sh
        # starts with `rm -rf "$OUTPUT_DIR"`, which would unlink the log out from
        # under the open descriptor and leave it reading empty.
        _BUILD_DIR="$_AUTO_BUILD_TMP/$_MANIFEST_NAME"
        _BUILD_LOG="$_AUTO_BUILD_TMP/$_MANIFEST_NAME.log"
        # --author forwarded alongside --github-user (#79, second half). #79
        # fixed the identity the child re-derives from `gh api user`; --author
        # is the identity it falls back to a hardcoded default for, on the SAME
        # command line. Unforwarded, `--author "Jane Doe"` produced
        # `Copyright (c) 2026 Jane Doe` in the monorepo LICENSE and in
        # marketplace.json's owner.name, and `Copyright (c) 2026 Abhishek` in
        # every auto-built plugin's own LICENSE — one run advertising two
        # identities, which is #79's defect verbatim, in a distributed MIT
        # licence sitting next to a marketplace entry that contradicts it.
        # A manifest-level `.author` still wins inside the child, so per-plugin
        # overrides are unaffected.
        #
        # Audited the whole invocation rather than assuming these two are all:
        # prepare-plugin.sh accepts exactly four flags — --output-dir,
        # --github-user, --author, --dry-run. The first three are now forwarded.
        # --dry-run deliberately is not: under --dry-run this stage prints
        # "WOULD BUILD + SYNC" and never invokes the child at all, so there is
        # nothing to forward it to.
        if "$PREPARE_SCRIPT" --output-dir "$_BUILD_DIR" --github-user "$GITHUB_USER" --author "$AUTHOR" "$_MANIFEST" >"$_BUILD_LOG" 2>&1; then
          if [[ -d "$_BUILD_DIR/.claude-plugin" ]]; then
            # Preserve hand-written README if it exists in destination
            _PRESERVED_README=""
            if [[ -f "$_PLUGIN_DST/README.md" ]]; then
              _PRESERVED_README=$(mktemp)
              cp "$_PLUGIN_DST/README.md" "$_PRESERVED_README"
            fi

            mkdir -p "$_PLUGIN_DST"
            # Writable first, then the cache purge, then the copy, so a folder
            # copied with a read-only mode (0555) does not stop the rebuild
            # (X-016). On a failure the README is put back before the exit.
            if ! { chmod -R u+w "$_PLUGIN_DST" && purge_excluded "$_PLUGIN_DST" \
                && rsync -a --delete "${PUBLISH_EXCLUDES[@]}" "$_BUILD_DIR/" "$_PLUGIN_DST/"; }; then
              [[ -n "$_PRESERVED_README" ]] && cp "$_PRESERVED_README" "$_PLUGIN_DST/README.md"
              rm -f "$_PRESERVED_README"
              echo "Error: could not copy the $_MANIFEST_NAME build into plugins/$_MANIFEST_NAME/ (see above); its README was kept." >&2
              exit 1
            fi

            # Restore preserved README
            _PRESERVED_MSG=""
            if [[ -n "$_PRESERVED_README" ]]; then
              cp "$_PRESERVED_README" "$_PLUGIN_DST/README.md"
              rm -f "$_PRESERVED_README"
              _PRESERVED_MSG=" (README preserved)"
            fi

            find "$_PLUGIN_DST" -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true
            echo "  AUTO-SYNCED  plugins/$_MANIFEST_NAME/$_PRESERVED_MSG"
            # prepare-plugin.sh notes each SKILL.md section it left out of the
            # README for holding a placeholder (#106). The build log is shown
            # only on failure, so pass the notes on when the generated README
            # is the one published.
            if [[ -z "$_PRESERVED_MSG" ]]; then
              grep '^dropped section ' "$_BUILD_LOG" | sed 's/^/    NOTE: /' || true
            fi
            AUTO_BUILT_PLUGINS="${AUTO_BUILT_PLUGINS:+$AUTO_BUILT_PLUGINS }$_MANIFEST_NAME"
          else
            echo "  Warning: build produced no plugin at $_BUILD_DIR"
          fi
        else
          # A failed build is fatal (#73). Surface the child's own diagnosis
          # first: with the build stage a mktemp -d that the EXIT trap removes,
          # it is the only artifact the failure ever produces, and a bare
          # "failed" line leaves it undiagnosable.
          #
          # Recorded rather than exited on right here so a run with several
          # broken manifests names all of them in one pass instead of one per
          # re-run. The exit happens at the end of this loop — still ahead of
          # every stage that regenerates the catalogue.
          #
          # Record the failure even when its log could not be written.
          echo "  ERROR: prepare-plugin.sh failed for $_MANIFEST" >&2
          _FAILED_BUILDS="${_FAILED_BUILDS:+$_FAILED_BUILDS }$_MANIFEST"
          sed 's/^/    | /' "$_BUILD_LOG" >&2 || true
        fi
      fi
      echo ""
    fi
  done

fi

# --- Collected-failure gate (#73) ---
# A manifest that could not be published must stop the run. Everything after
# this point regenerates the monorepo's catalogue — the root README's plugin
# table, the CHANGELOG entry and .claude-plugin/marketplace.json — from the
# published plugins/ tree. Continuing would publish a catalogue describing a
# plugin this run failed to build, at whatever version was already on disk, and
# report exit 0 while doing it. That is the "reports success while not doing its
# job" shape, and before this it was exactly what happened.
#
# OUTSIDE the `[[ -x "$PREPARE_SCRIPT" ]]` block, deliberately. Two of the three
# lists are filled inside it, but _BARE_ENTRY_MANIFESTS is filled by the main
# sync loop, which runs whether or not prepare-plugin.sh is even present. Nested
# inside, a missing or non-executable prepare-plugin.sh would silently disarm
# the bare-entry refusal along with the build ones.
#
# The trade-off is deliberate. Stopping here leaves skills synced but the
# README/CHANGELOG/marketplace not regenerated — inconsistent, but loud, fully
# git-recoverable, and fixed by re-running after the manifest is corrected.
if [[ -n "$_FAILED_BUILDS$_UNREADABLE_MANIFESTS$_BARE_ENTRY_MANIFESTS" ]]; then
  echo "" >&2
  echo "Error: refusing to continue — one or more manifests could not be published." >&2
  # Named separately rather than lumped under one "build failed" line: only the
  # first is a build that ran and failed. Calling a read error or a rejected
  # entry a "build failure" is a message claiming more than happened, which is
  # the defect class this whole batch exists to remove.
  if [[ -n "$_FAILED_BUILDS" ]]; then
    echo "       plugin build failed:        $_FAILED_BUILDS" >&2
  fi
  if [[ -n "$_UNREADABLE_MANIFESTS" ]]; then
    echo "       skills[] could not be read: $_UNREADABLE_MANIFESTS" >&2
  fi
  if [[ -n "$_BARE_ENTRY_MANIFESTS" ]]; then
    echo "       bare-string agents[] entry: $_BARE_ENTRY_MANIFESTS" >&2
  fi
  echo "       The diagnosis for each is above." >&2
  # Under --dry-run nothing was written at all, so the "already written"
  # sentence would be false. Verified: a --dry-run over a manifest with
  # "skills": [123] reached this gate and printed it.
  if $DRY_RUN; then
    echo "       Nothing was written — this was a --dry-run." >&2
  else
    echo "       Skills synced before this point are already written; the" >&2
    echo "       monorepo README, CHANGELOG and marketplace catalogue are" >&2
    echo "       deliberately NOT regenerated, so they cannot come to describe" >&2
    echo "       a manifest this run could not publish." >&2
  fi
  echo "       Fix the manifest and re-run." >&2
  exit 1
fi

# Add new plugin from build directory if --add-plugin specified (manual override)
if [[ -n "$ADD_PLUGIN" ]]; then
  add_plugin_from_build || exit 1
  echo ""
fi

# --- Auto-resync plugins when bare skill content changes ---
# After syncing bare skills, check if any plugin copies have drifted.
# Patches skill content directly (SKILL.md, scripts/, references/, agents/)
# without touching plugin README/plugin.json (those are managed separately).
# CHANGELOG.md IS synced from source to keep version history in sync.
publish_dirs_differ() {
  local rc=0
  diff -rq "${PUBLISH_EXCLUDES[@]}" "$1" "$2" >/dev/null || rc=$?
  case "$rc" in
    0) return 1 ;;
    1) return 0 ;;
    *) exit 1 ;; # diff could not read the directories.
  esac
}

# publish_section_differs <plugin-dir> <source-dir>: true when the plugin copy
# of a section needs a resync. A section that exists on one side only counts
# (the first reference was added, or the last one was removed). A secret-like
# file in the plugin copy already stopped the run (refuse_published_secrets).
publish_section_differs() {
  local plugin_dir="$1" source_dir="$2"
  if [[ -d "$plugin_dir" && -d "$source_dir" ]]; then
    publish_dirs_differ "$plugin_dir" "$source_dir"
    return
  fi
  [[ -d "$plugin_dir" || -d "$source_dir" ]]
}

if [[ -d "$MONOREPO_DIR/plugins" ]]; then
  PLUGINS_RESYNCED=0
  for _PLUGIN_DIR in "$MONOREPO_DIR/plugins"/*/; do
    [[ ! -d "$_PLUGIN_DIR" ]] && continue
    _PLUGIN_NAME=$(basename "$_PLUGIN_DIR")
    _PLUGIN_DRIFTED=false

    # Every copy below resolves its source through the same local-first
    # skill_source_dir() the main loop refused, so without this the resync
    # reverts plugins/<name>/ — the copy installers actually receive — right
    # after the sync announced it had refused to. Announce the skipped skills
    # once per plugin, then skip them individually in each stage: a plugin
    # whose OTHER skills legitimately drifted must still resync those.
    _PLUGIN_REFUSED=""
    for _PREF_DIR in "$_PLUGIN_DIR"skills/*/; do
      [[ ! -d "$_PREF_DIR" ]] && continue
      _PREF_NAME=$(basename "$_PREF_DIR")
      # A skill directory the plugin's manifest no longer lists has no source,
      # so nothing below touches it. Say so rather than skip it silently.
      if plugin_has_manifest "$_PLUGIN_NAME" && [[ -z "$(plugin_skill_source "$_PLUGIN_NAME" "$_PREF_NAME")" ]]; then
        echo "  WARNING: plugins/$_PLUGIN_NAME/skills/$_PREF_NAME/ is not in the plugin's manifest; not resynced"
      fi
      if _REFUSED_VIA=$(plugin_skill_refused "$_PLUGIN_NAME" "$_PREF_NAME"); then
        _PLUGIN_REFUSED="${_PLUGIN_REFUSED:+$_PLUGIN_REFUSED }$_PREF_NAME${_REFUSED_VIA:+ (source $_REFUSED_VIA)}"
      fi
    done
    if [[ -n "$_PLUGIN_REFUSED" ]]; then
      echo "  SKIP (reversion guard)  plugins/$_PLUGIN_NAME resync  —  stale local source for: $_PLUGIN_REFUSED"
    fi

    # Check each skill in the plugin against its source
    for _PSKILL_MD in "$_PLUGIN_DIR"skills/*/SKILL.md; do
      [[ ! -f "$_PSKILL_MD" ]] && continue
      _SNAME=$(basename "$(dirname "$_PSKILL_MD")")
      if plugin_skill_refused "$_PLUGIN_NAME" "$_SNAME" >/dev/null; then continue; fi
      _SNAME_SRC=$(plugin_skill_source "$_PLUGIN_NAME" "$_SNAME")
      _SRC_MD="${_SNAME_SRC:+$_SNAME_SRC/SKILL.md}"
      if [[ -f "$_SRC_MD" ]] && ! diff -q "$_PSKILL_MD" "$_SRC_MD" >/dev/null 2>&1; then
        _PLUGIN_DRIFTED=true; break
      fi
    done

    # Check the same directories and patterns that the resync copies.
    if ! $_PLUGIN_DRIFTED; then
      for _PSKILL_DIR in "$_PLUGIN_DIR"skills/*; do
        [[ -d "$_PSKILL_DIR" ]] || continue
        _SNAME=${_PSKILL_DIR##*/}
        if plugin_skill_refused "$_PLUGIN_NAME" "$_SNAME" >/dev/null; then continue; fi
        _SNAME_SRC=$(plugin_skill_source "$_PLUGIN_NAME" "$_SNAME")
        [[ -n "$_SNAME_SRC" ]] || continue
        for _section in scripts references; do
          if publish_section_differs "$_PSKILL_DIR/$_section" "$_SNAME_SRC/$_section"; then
            _PLUGIN_DRIFTED=true
            break 2
          fi
        done
      done
    fi

    # Check agents
    if ! $_PLUGIN_DRIFTED; then
      for _PAGENT in "$_PLUGIN_DIR"agents/*.md; do
        [[ ! -f "$_PAGENT" ]] && continue
        _AFILE=$(basename "$_PAGENT")
        _SRC_AGENT="$HOME/.claude/agents/$_AFILE"
        if [[ -f "$_SRC_AGENT" ]] && ! diff -q "$_PAGENT" "$_SRC_AGENT" >/dev/null 2>&1; then
          _PLUGIN_DRIFTED=true; break
        fi
      done
    fi

    # Check CHANGELOGs (skill-level and plugin-root)
    if ! $_PLUGIN_DRIFTED; then
      for _PCL in "$_PLUGIN_DIR"skills/*/CHANGELOG.md; do
        [[ ! -f "$_PCL" ]] && continue
        _SNAME=$(basename "$(dirname "$_PCL")")
        if plugin_skill_refused "$_PLUGIN_NAME" "$_SNAME" >/dev/null; then continue; fi
        _SNAME_SRC=$(plugin_skill_source "$_PLUGIN_NAME" "$_SNAME")
        _SRC_CL="${_SNAME_SRC:+$_SNAME_SRC/CHANGELOG.md}"
        if [[ -f "$_SRC_CL" ]] && ! diff -q "$_PCL" "$_SRC_CL" >/dev/null 2>&1; then
          _PLUGIN_DRIFTED=true; break
        fi
      done
    fi

    if $_PLUGIN_DRIFTED; then
      echo "--- Plugin resync: $_PLUGIN_NAME ---"
      _PATCHED=""

      # Patch skill files
      for _PSKILL_DIR in "$_PLUGIN_DIR"skills/*/; do
        [[ ! -d "$_PSKILL_DIR" ]] && continue
        _SNAME=$(basename "$_PSKILL_DIR")
        # Guards SKILL.md, scripts/, references/ and CHANGELOG.md below in one
        # place — all four copy from the same refused local source.
        if plugin_skill_refused "$_PLUGIN_NAME" "$_SNAME" >/dev/null; then continue; fi
        _SRC=$(plugin_skill_source "$_PLUGIN_NAME" "$_SNAME")
        [[ -z "$_SRC" ]] && continue

        # SKILL.md
        if [[ -f "$_SRC/SKILL.md" ]] && ! diff -q "$_PSKILL_DIR/SKILL.md" "$_SRC/SKILL.md" >/dev/null 2>&1; then
          if $DRY_RUN; then
            echo "  WOULD UPDATE  plugins/$_PLUGIN_NAME/skills/$_SNAME/SKILL.md"
          else
            copy_file "$_SRC/SKILL.md" "$_PSKILL_DIR/SKILL.md" "$_SNAME/SKILL.md" >/dev/null
            _PATCHED="${_PATCHED:+$_PATCHED, }SKILL.md"
          fi
        fi

        for _section in scripts references; do
          publish_section_differs "$_PSKILL_DIR/$_section" "$_SRC/$_section" || continue
          if $DRY_RUN; then
            echo "  WOULD UPDATE  plugins/$_PLUGIN_NAME/skills/$_SNAME/$_section/"
          else
            if [[ -d "$_SRC/$_section" ]]; then
              copy_dir "$_SRC/$_section" "$_PSKILL_DIR/$_section" "$_SNAME/$_section/" >/dev/null
            else
              # The source no longer has this section: remove the stale copy.
              rm -rf -- "$_PSKILL_DIR/${_section:?}"
            fi
            if [[ "$_section" == scripts && -d "$_PSKILL_DIR/scripts" ]]; then
              find "$_PSKILL_DIR/scripts" -name '*.sh' -exec chmod +x {} \; 2>/dev/null || true
            fi
            _PATCHED="${_PATCHED:+$_PATCHED, }$_section"
          fi
        done

        # CHANGELOG.md — sync from source skill to plugin skill directory
        if [[ -f "$_SRC/CHANGELOG.md" && -f "$_PSKILL_DIR/CHANGELOG.md" ]]; then
          if ! diff -q "$_PSKILL_DIR/CHANGELOG.md" "$_SRC/CHANGELOG.md" >/dev/null 2>&1; then
            if $DRY_RUN; then
              echo "  WOULD UPDATE  plugins/$_PLUGIN_NAME/skills/$_SNAME/CHANGELOG.md"
            else
              copy_file "$_SRC/CHANGELOG.md" "$_PSKILL_DIR/CHANGELOG.md" "$_SNAME/CHANGELOG.md" >/dev/null
              _PATCHED="${_PATCHED:+$_PATCHED, }CHANGELOG.md"
            fi
          fi
        fi
      done

      # CHANGELOG.md — also sync to plugin root (top-level CHANGELOG)
      # Use the first skill's CHANGELOG as the plugin-level CHANGELOG. "First"
      # is the manifest's skills[0], as prepare-plugin.sh reads it (#92); the
      # first directory by name only for a plugin no manifest declares. By
      # name alone, a manifest listing zeta before alpha got alpha's CHANGELOG
      # copied over the root one on every resync.
      _FIRST_SNAME=$(printf '%s' "$MANIFEST_SKILL_SOURCES" | awk -F$'\037' -v p="$_PLUGIN_NAME" '$1==p && !f {print $2; f=1}')
      if [[ -z "$_FIRST_SNAME" ]]; then
        _FIRST_SKILL_DIR=$(ls -d "$_PLUGIN_DIR"skills/*/ 2>/dev/null | head -1)
        [[ -n "$_FIRST_SKILL_DIR" ]] && _FIRST_SNAME=$(basename "$_FIRST_SKILL_DIR")
      fi
      # A refused first skill would drag the plugin-root CHANGELOG backwards too,
      # leaving the plugin advertising a version its files no longer are.
      if [[ -n "$_FIRST_SNAME" ]] && ! plugin_skill_refused "$_PLUGIN_NAME" "$_FIRST_SNAME" >/dev/null; then
        _FIRST_SNAME_SRC=$(plugin_skill_source "$_PLUGIN_NAME" "$_FIRST_SNAME")
        _FIRST_SRC_CL="${_FIRST_SNAME_SRC:+$_FIRST_SNAME_SRC/CHANGELOG.md}"
        if [[ -f "$_FIRST_SRC_CL" && -f "$_PLUGIN_DIR/CHANGELOG.md" ]]; then
          if ! diff -q "$_PLUGIN_DIR/CHANGELOG.md" "$_FIRST_SRC_CL" >/dev/null 2>&1; then
            if $DRY_RUN; then
              echo "  WOULD UPDATE  plugins/$_PLUGIN_NAME/CHANGELOG.md"
            else
              copy_file "$_FIRST_SRC_CL" "$_PLUGIN_DIR/CHANGELOG.md" "$_PLUGIN_NAME/CHANGELOG.md" >/dev/null
              _PATCHED="${_PATCHED:+$_PATCHED, }root CHANGELOG.md"
            fi
          fi
        fi
      fi

      # Patch agent files
      if [[ -d "$_PLUGIN_DIR/agents" ]]; then
        for _PAGENT in "$_PLUGIN_DIR"agents/*.md; do
          [[ ! -f "$_PAGENT" ]] && continue
          _AFILE=$(basename "$_PAGENT")
          _SRC_AGENT="$HOME/.claude/agents/$_AFILE"
          if [[ -f "$_SRC_AGENT" ]] && ! diff -q "$_PAGENT" "$_SRC_AGENT" >/dev/null 2>&1; then
            if $DRY_RUN; then
              echo "  WOULD UPDATE  plugins/$_PLUGIN_NAME/agents/$_AFILE"
            else
              copy_file "$_SRC_AGENT" "$_PAGENT" "agents/$_AFILE" >/dev/null
              _PATCHED="${_PATCHED:+$_PATCHED, }agents/$_AFILE"
            fi
          fi
        done
      fi

      if ! $DRY_RUN && [[ -n "$_PATCHED" ]]; then
        echo "  RESYNCED  plugins/$_PLUGIN_NAME/ ($_PATCHED)"
      fi
      PLUGINS_RESYNCED=$((PLUGINS_RESYNCED + 1))
    fi
  done

  if [[ $PLUGINS_RESYNCED -gt 0 ]]; then
    echo ""
  fi
fi

# Count the published plugins. The README plugin table and marketplace.json
# are written by catalogue.py further down (#190), not built here, so a
# description holding a quote or a backslash can no longer break the JSON.
PLUGINS_TO_LIST=$(discover_plugins)
PLUGIN_COUNT=0

if [[ -n "$PLUGINS_TO_LIST" ]]; then
  # Line-wise (issue #81): a plugin directory name can contain a space, and
  # word-splitting it would silently drop the plugin from PLUGIN_COUNT.
  # Here-string, not a pipe: PLUGIN_COUNT is read after the loop. On fd 3, not
  # stdin: see the main sync loop's comment.
  while IFS= read -r PLUGIN_NAME <&3; do
    [[ -z "$PLUGIN_NAME" ]] && continue
    if [[ -f "$MONOREPO_DIR/plugins/$PLUGIN_NAME/.claude-plugin/plugin.json" ]]; then
      PLUGIN_COUNT=$((PLUGIN_COUNT + 1))
    fi
  done 3<<< "$PLUGINS_TO_LIST" </dev/null
fi

# The plugins may have changed since the check at the start (auto-builds,
# --add-plugin, resyncs): check them again before the README, CHANGELOG and
# workflow are written (#190 F3).
if [[ $PLUGIN_COUNT -gt 0 ]]; then
  validate_catalogue_inputs "The skills and plugins synced above are already written; README.md, CHANGELOG.md and the other root files were not." no-build
fi

# Rows for skills this run did not sync (see "backfill" before the main loop).
for ((_bi = 0; _bi < ${#BF_NAMES[@]}; _bi++)); do
  catalog_has "${BF_NAMES[$_bi]}" || catalog_add "${BF_NAMES[$_bi]}" "${BF_ROWS[$_bi]}"
done

# Sorted by name with the same `sort` discovery uses, so a --skills run writes
# the rows in the order a full sync does. CATALOG_NAMES (one per line) drives
# the table, the install-all lines and CATALOG_COUNT.
CATALOG_NAMES=""
if [[ ${#CAT_NAMES[@]} -gt 0 ]]; then
  CATALOG_NAMES=$(printf '%s\n' "${CAT_NAMES[@]}" | sort)
fi
CATALOG_ROWS=""
CATALOG_COUNT=0
while IFS= read -r _CAT_NAME <&3; do
  [[ -z "$_CAT_NAME" ]] && continue
  for ((_ci = 0; _ci < ${#CAT_NAMES[@]}; _ci++)); do
    if [[ "${CAT_NAMES[$_ci]}" == "$_CAT_NAME" ]]; then
      CATALOG_ROWS="${CATALOG_ROWS}${CAT_ROWS[$_ci]}
"
      CATALOG_COUNT=$((CATALOG_COUNT + 1))
      break
    fi
  done
done 3<<< "$CATALOG_NAMES" </dev/null

# --- Generate root README ---
echo "--- Root files ---"

# Build catalog table
CATALOG_TABLE="| Skill | Version | Description | Individual Repo |
|-------|---------|-------------|-----------------|
$CATALOG_ROWS"

# Read template and replace placeholders
if [[ -f "$TEMPLATE_DIR/monorepo-readme-template.md" ]]; then
  # Extract everything after the --- separator (skip the template header)
  ROOT_README=$(sed '1,/^---$/d' "$TEMPLATE_DIR/monorepo-readme-template.md")
  ROOT_README=$(echo "$ROOT_README" | sed "s|{{GITHUB_USER}}|$GITHUB_USER|g")
  # CATALOG_COUNT: this placeholder describes the catalogue table right below
  # it, so it is that table's row count, and nothing else. Not
  # SKILLS_SYNCED_COUNT (issue #81, third pass): a refused skill keeps its row
  # (the main loop adds it before the reversion guard's `continue`), so that
  # figure undercounts the table whenever anything is refused. Not
  # SKILLS_RESOLVED_COUNT either (#93): with --skills it counts only the named
  # skills, while the table also lists every skill this run did not sync.
  ROOT_README=$(echo "$ROOT_README" | sed "s|{{SKILL_COUNT}}|$CATALOG_COUNT|g")
  ROOT_README=$(echo "$ROOT_README" | sed "s|{{LAST_UPDATED}}|$TODAY|g")
  # Build install-all commands (one cp -r per skill)
  INSTALL_ALL_CMDS=""
  # Line-wise (issue #81): word-splitting a space-named skill here would turn
  # one real skill into two bogus, non-functional `cp -r` lines instead of the
  # one correct command — wrong instructions published with a straight face,
  # not merely a miscount. Here-string, not a pipe: INSTALL_ALL_CMDS is read
  # immediately after this loop. On fd 3 plus `</dev/null`, not stdin: see the
  # main sync loop's comment — pure-bash body today, uniform treatment so a
  # later addition cannot reintroduce the STDIN truncation silently. It is not
  # proof against a child that names fd 3 outright; nothing here is.
  # CATALOG_NAMES, not SKILLS_TO_SYNC (#93): one line per catalogue row, so a
  # --skills run still lists every skill, and a --skills name with no
  # SKILL.md gets no install line.
  while IFS= read -r SKILL_NAME <&3; do
    [[ -z "$SKILL_NAME" ]] && continue
    INSTALL_ALL_CMDS="${INSTALL_ALL_CMDS}cp -r \"\$CCS\"/$SKILL_NAME ~/.claude/skills/$SKILL_NAME
"
  done 3<<< "$CATALOG_NAMES" </dev/null

  # Build plugin section (only if plugins exist)
  PLUGIN_SECTION=""
  if [[ $PLUGIN_COUNT -gt 0 ]]; then
    STANDALONE_NOTE=""
    for _sp in $STANDALONE_PLUGINS; do
      STANDALONE_NOTE="${STANDALONE_NOTE}${_sp} is not in this marketplace. It installs from its own: \`/plugin marketplace add abhattacherjee/${_sp}\`, then \`/plugin install ${_sp}@${_sp}-repo\`.

"
    done
    # The table itself is written between these markers by catalogue.py,
    # after README.md is written (#190).
    PLUGIN_TABLE="<!-- catalogue:start -->
<!-- catalogue:end -->"

    PLUGIN_SECTION="## Plugins

Plugins bundle skills, commands, agents, and hooks into a single installable package.

${STANDALONE_NOTE}$PLUGIN_TABLE

### Install via Claude Code (Recommended)

Add this repo as a plugin marketplace, then install individual plugins:

\`\`\`shell
# Add the marketplace (one-time setup)
/plugin marketplace add $GITHUB_USER/claude-code-skills

# Install a plugin
/plugin install PLUGIN_NAME@claude-code-skills
\`\`\`

To browse all available plugins interactively, run \`/plugin\` and go to the **Discover** tab.

### Install via Script

\`\`\`bash
CCS=\"\$(mktemp -d)\"
git clone https://github.com/$GITHUB_USER/claude-code-skills.git \"\$CCS\"
\"\$CCS/scripts/install-plugin.sh\" \"\$CCS/plugins/PLUGIN_NAME\"
rm -rf \"\$CCS\"
\`\`\`

### Uninstall a Plugin

\`\`\`bash
# Via Claude Code
/plugin uninstall PLUGIN_NAME@claude-code-skills

# Via script
CCS=\"\$(mktemp -d)\"
git clone https://github.com/$GITHUB_USER/claude-code-skills.git \"\$CCS\"
\"\$CCS/scripts/install-plugin.sh\" --uninstall \"\$CCS/plugins/PLUGIN_NAME\"
rm -rf \"\$CCS\"
\`\`\`"
  fi

  # Replace multi-line placeholders (catalog table, install-all commands, plugin section)
  TMPFILE=$(mktemp)
  echo "$ROOT_README" | while IFS= read -r line; do
    if [[ "$line" == *"{{SKILL_CATALOG_TABLE}}"* ]]; then
      echo "$CATALOG_TABLE"
    elif [[ "$line" == *"{{SKILL_INSTALL_ALL_COMMANDS}}"* ]]; then
      printf "%s" "$INSTALL_ALL_CMDS"
    elif [[ "$line" == *"{{PLUGIN_SECTION}}"* ]]; then
      if [[ -n "$PLUGIN_SECTION" ]]; then
        echo "$PLUGIN_SECTION"
      fi
    else
      echo "$line"
    fi
  done > "$TMPFILE"
  ROOT_README=$(cat "$TMPFILE")
  rm -f "$TMPFILE"
else
  echo "  Warning: monorepo-readme-template.md not found, generating minimal README"
  # CATALOG_COUNT: same reasoning as the template branch above. This describes
  # $CATALOG_TABLE's actual contents, immediately below it.
  ROOT_README="# Claude Code Skills

A curated collection of $CATALOG_COUNT reusable Agent Skills.

## Skills

$CATALOG_TABLE

## License

MIT

---
*Last synced: $TODAY*"
fi

write_file "$MONOREPO_DIR/README.md" "$ROOT_README" "README.md" "true"

# --- Update root CHANGELOG.md (audit log style) ---
# The root CHANGELOG tracks monorepo-level events only.
# Per-skill change details live in <skill>/CHANGELOG.md.
#
# Strategy: prepend a new sync entry to the existing file.
# If today already has a "Monorepo sync" entry, replace it (idempotent).

CHANGELOG_HEADER="# Changelog

All notable changes to the **claude-code-skills** monorepo are documented here.
Each skill also maintains its own \`CHANGELOG.md\` within its directory.

Format: Monorepo-level events only. For per-skill change details, see \`<skill>/CHANGELOG.md\`.
"

# Build a compact skill inventory: name + version
SKILL_INVENTORY=""
# Line-wise (issue #81): a space-named skill split into fragments here resolves
# neither via skill_source_dir(), so it silently vanishes from the CHANGELOG's
# inventory instead of getting its own "- `name` vX.Y.Z" line. Here-string, not
# a pipe: SKILL_INVENTORY is read immediately after this loop. On fd 3, not
# stdin: see the main sync loop's comment. This body shells out to sed and grep
# (via extract_version/extract_field), so it has the exposure directly.
while IFS= read -r SKILL_NAME <&3; do
  [[ -z "$SKILL_NAME" ]] && continue
  SKILL_SRC=$(skill_source_dir "$SKILL_NAME")
  SKILL_MD="${SKILL_SRC:+$SKILL_SRC/SKILL.md}"
  # Refused skills were not copied, so describe them by what the repo actually
  # holds — reading the stale local copy here would record a version the
  # monorepo never received. Mirrors the catalog-row handling in the main loop
  # (issue #81, third pass): the inventory, like the catalogue, still lists a
  # refused skill — it did not vanish from the monorepo, it just didn't get a
  # fresh copy this run — so its entry is annotated rather than omitted. Without
  # this, "Synced 0 skills" would sit directly above a non-empty bullet list
  # with no explanation of what that entry is doing there.
  INVENTORY_REFUSED_NOTE=""
  if skill_refused "$SKILL_NAME"; then
    INVENTORY_REFUSED_NOTE=" (REFUSED — stale local source, not synced this run)"
    if [[ -f "$MONOREPO_DIR/$SKILL_NAME/SKILL.md" ]]; then
      SKILL_MD="$MONOREPO_DIR/$SKILL_NAME/SKILL.md"
    fi
  fi
  if [[ -f "$SKILL_MD" ]]; then
    VERSION=$(extract_version "$SKILL_MD")
    # TWO statements, and a short_desc() call rather than a fourth inline copy of
    # its sed. Both halves are load-bearing:
    #
    #   - `X=$(extract_field … | sed …)` takes the PIPELINE's rc, which is
    #     sed's, and nothing in this directory sets `pipefail`. extract_field's
    #     `exit 3` on an unrecognized block-scalar header therefore arrived here
    #     as rc 0 with an empty $SHORT_DESC — a description-less inventory row
    #     written at exit 0, the exact fail-open shape the guard was added to
    #     remove. A bare assignment from a single command propagates rc, so
    #     `set -e` acts on it.
    #   - `X=$(short_desc "$(extract_field …)")` would NOT fix that: measured,
    #     the assignment takes the OUTER substitution's rc (short_desc's, i.e.
    #     sed's, i.e. 0) and discards the inner 3. Hence two statements.
    #
    # The inline sed was `s/\. Use when:.*//`, which DROPPED the sentence's
    # period; short_desc's is `s/\. Use when:.*/\./`, which keeps it. This row
    # therefore gains a trailing "." for any description carrying a "Use when:"
    # clause — a deliberate change, and now the same text as the catalogue row
    # built from short_desc at line 582 of this file.
    INVENTORY_DESC=$(extract_field "$SKILL_MD" "description")
    SHORT_DESC=$(short_desc "$INVENTORY_DESC")
    SKILL_INVENTORY="${SKILL_INVENTORY}
- \`$SKILL_NAME\` v${VERSION:-?.?.?}${INVENTORY_REFUSED_NOTE} — $SHORT_DESC"
  fi
done 3<<< "$SKILLS_TO_SYNC" </dev/null

# SKILLS_SYNCED_COUNT, not SKILL_COUNT (issue #81, second pass): "Synced" is
# past tense — a claim about what happened, persisted into the CHANGELOG —
# not the discovered/requested count.
SYNC_ENTRY="## [$TODAY] — Monorepo sync

Synced $SKILLS_SYNCED_COUNT skills from local source.
$SKILL_INVENTORY
"

# Preserve existing entries, replacing today's "Monorepo sync" if present.
# If the top entry is a versioned release (from release-monorepo.sh), keep it.
EXISTING_ENTRIES=""
SKIP_SYNC_ENTRY=false
if [[ -f "$MONOREPO_DIR/CHANGELOG.md" ]]; then
  # Extract all ## entries
  ALL_ENTRIES=$(awk '/^## \[/{found=1} found{print}' "$MONOREPO_DIR/CHANGELOG.md")
  # Parameter expansion, not `echo … | head -1`. `head` exits after the first
  # line, so `echo` races it and takes EPIPE once the entry text is well past
  # the 64 KiB pipe buffer. Normally the SIGPIPE kills echo silently; with an
  # EXIT trap registered, bash no longer leaves SIGPIPE at its default
  # disposition in the command-substitution subshell — the trap does not run
  # there, but echo's write() now returns EPIPE and gets reported:
  #   sync-monorepo.sh: line NNNN: echo: write error: Broken pipe
  # Stripping from the first newline is equivalent for every input, allocates
  # no subshell, and cannot race a reader.
  FIRST_ENTRY="${ALL_ENTRIES%%$'\n'*}"

  if echo "$FIRST_ENTRY" | grep -q "## \[$TODAY\] — Monorepo sync"; then
    # Today's sync entry exists — replace it with fresh one
    EXISTING_ENTRIES=$(echo "$ALL_ENTRIES" | awk '/^## \[/{count++} count>=2{print}')
  elif echo "$FIRST_ENTRY" | grep -qE "## \[[0-9]+\.[0-9]+\.[0-9]+\] - $TODAY"; then
    # Today's versioned release exists (from release-monorepo.sh) — don't clobber it
    EXISTING_ENTRIES="$ALL_ENTRIES"
    SKIP_SYNC_ENTRY=true
  else
    EXISTING_ENTRIES="$ALL_ENTRIES"
  fi
fi

if $SKIP_SYNC_ENTRY; then
  ROOT_CHANGELOG="${CHANGELOG_HEADER}
${EXISTING_ENTRIES}"
else
  ROOT_CHANGELOG="${CHANGELOG_HEADER}${SYNC_ENTRY}"
  if [[ -n "$EXISTING_ENTRIES" ]]; then
    ROOT_CHANGELOG="${ROOT_CHANGELOG}
${EXISTING_ENTRIES}"
  fi
fi

write_file "$MONOREPO_DIR/CHANGELOG.md" "$ROOT_CHANGELOG" "CHANGELOG.md" "true"

# --- .gitignore ---
# /build/ is here because prepare-plugin.sh's default --output-dir is
# ./build/<plugin-name>/: any plugin build run from the monorepo root drops a
# tree there, and it shows up in the `git status` of the "Next steps" banner
# this script prints. A monorepo generated without this line invites committing it.
# Root-anchored deliberately: an unanchored `build/` matches at every depth, so
# a plugin that legitimately ships plugins/<name>/build/ would be silently
# excluded from that same `git status`.
GITIGNORE=".DS_Store
*.swp
*~
.claude/
/build/"

write_file "$MONOREPO_DIR/.gitignore" "$GITIGNORE" ".gitignore"

# write_file does not overwrite, so the template above reaches any monorepo that
# has no .gitignore YET — a freshly --init-ed one, and equally a hand-made
# `mkdir` directory being synced for the first time. (An earlier version of this
# comment said "only ever reaches a freshly --init-ed monorepo", which is false;
# the error was pessimistic — it understated the fix's reach rather than
# overstating a guarantee — so unlike the other absolutes corrected on this
# branch it suppressed no audit, and the NOTE it justifies is unaffected.)
#
# A monorepo that already HAS a .gitignore keeps it and gets a bare
# "SKIP    .gitignore (already exists)" line, which reads exactly like "already
# correct" — so the fix above would reach nobody in that state, silently. Say so
# instead.
#
# Advisory, never fatal: the file belongs to the monorepo, not to this script,
# and refusing to sync over a hand-edited .gitignore would be a far worse
# failure than the untracked build/ tree this warns about. The test is for the
# literal root-anchored line, matching what the template writes; a monorepo
# ignoring build/ some other way gets a NOTE it can ignore.
if [[ -f "$MONOREPO_DIR/.gitignore" ]] && ! grep -qxF '/build/' "$MONOREPO_DIR/.gitignore"; then
  echo "  NOTE: .gitignore exists but has no '/build/' line — prepare-plugin.sh"
  echo "        writes ./build/<name>/ by default, and it shows up in the"
  echo "        'git status' of the Next steps below. Leave it out, and add: /build/"
fi

# --- LICENSE ---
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

write_file "$MONOREPO_DIR/LICENSE" "$LICENSE_CONTENT" "LICENSE"

# --- CONTRIBUTING.md (monorepo variant from template) ---
if [[ -f "$TEMPLATE_DIR/CONTRIBUTING-template.md" ]]; then
  # Write scope content to temp file for awk multiline replacement
  SCOPE_TMP=$(mktemp)
  cat > "$SCOPE_TMP" <<'SCOPE_EOF'
### Adding a new skill

1. Create a new directory at the repo root (e.g., `my-skill/`). A skill that ships inside a plugin goes at `plugins/<plugin>/skills/<name>/` instead
2. Add a `SKILL.md` with valid YAML frontmatter
3. Optionally add `scripts/` and `references/` directories

### Improving an existing skill

- Edit the skill's `SKILL.md` to improve instructions or metadata
- Add or improve scripts in the skill's `scripts/` directory
- Add or update reference material in the skill's `references/` directory
- Fix bugs or improve documentation
SCOPE_EOF

  # Single-line replacements with sed, multiline with awk
  CONTRIBUTING_TMP=$(mktemp)
  sed "s|{{REPO_NAME}}|claude-code-skills|g; s|{{GITHUB_USER}}|$GITHUB_USER|g; s|{{VALIDATE_COMMAND}}|scripts/validate-skill.sh <skill-directory>|g" \
    "$TEMPLATE_DIR/CONTRIBUTING-template.md" > "$CONTRIBUTING_TMP"
  # Replace {{CONTRIBUTING_SCOPE}} line with scope file contents
  awk -v scopefile="$SCOPE_TMP" '{
    if ($0 ~ /\{\{CONTRIBUTING_SCOPE\}\}/) {
      while ((getline line < scopefile) > 0) print line
      close(scopefile)
    } else print
  }' "$CONTRIBUTING_TMP" > "$CONTRIBUTING_TMP.out"
  mv "$CONTRIBUTING_TMP.out" "$CONTRIBUTING_TMP"

  CONTRIBUTING_CONTENT=$(cat "$CONTRIBUTING_TMP")
  rm -f "$SCOPE_TMP" "$CONTRIBUTING_TMP"
  write_file "$MONOREPO_DIR/CONTRIBUTING.md" "$CONTRIBUTING_CONTENT" "CONTRIBUTING.md" "true"
fi

# --- .github/PULL_REQUEST_TEMPLATE.md ---
if [[ -f "$TEMPLATE_DIR/PR_TEMPLATE-template.md" ]]; then
  PR_TEMPLATE_CONTENT=$(cat "$TEMPLATE_DIR/PR_TEMPLATE-template.md")
  if $DRY_RUN; then
    echo "  WOULD UPDATE  .github/PULL_REQUEST_TEMPLATE.md"
  else
    mkdir -p "$MONOREPO_DIR/.github"
    echo "$PR_TEMPLATE_CONTENT" > "$MONOREPO_DIR/.github/PULL_REQUEST_TEMPLATE.md"
    echo "  SYNCED  .github/PULL_REQUEST_TEMPLATE.md"
  fi
fi

# --- .github/workflows/validate-skill.yml (monorepo variant) ---
if [[ -f "$TEMPLATE_DIR/workflow-monorepo.yml" ]]; then
  if $DRY_RUN; then
    echo "  WOULD UPDATE  .github/workflows/validate-skill.yml"
  else
    mkdir -p "$MONOREPO_DIR/.github/workflows"
    cp "$TEMPLATE_DIR/workflow-monorepo.yml" "$MONOREPO_DIR/.github/workflows/validate-skill.yml"
    echo "  SYNCED  .github/workflows/validate-skill.yml"
  fi
fi

# --- scripts/validate-skill.sh (copy from skill-publishing) ---
VALIDATE_SRC="$SCRIPT_DIR/validate-skill.sh"
if [[ -f "$VALIDATE_SRC" ]]; then
  if $DRY_RUN; then
    echo "  WOULD UPDATE  scripts/validate-skill.sh"
  else
    mkdir -p "$MONOREPO_DIR/scripts"
    cp "$VALIDATE_SRC" "$MONOREPO_DIR/scripts/validate-skill.sh"
    chmod +x "$MONOREPO_DIR/scripts/validate-skill.sh"
    echo "  SYNCED  scripts/validate-skill.sh"
  fi
fi

# --- scripts/validate-plugin.sh (copy from skill-publishing) ---
VALIDATE_PLUGIN_SRC="$SCRIPT_DIR/validate-plugin.sh"
if [[ -f "$VALIDATE_PLUGIN_SRC" ]]; then
  if $DRY_RUN; then
    echo "  WOULD UPDATE  scripts/validate-plugin.sh"
  else
    mkdir -p "$MONOREPO_DIR/scripts"
    cp "$VALIDATE_PLUGIN_SRC" "$MONOREPO_DIR/scripts/validate-plugin.sh"
    chmod +x "$MONOREPO_DIR/scripts/validate-plugin.sh"
    echo "  SYNCED  scripts/validate-plugin.sh"
  fi
fi

# --- scripts/install-plugin.sh (copy from skill-publishing) ---
INSTALL_PLUGIN_SRC="$SCRIPT_DIR/install-plugin.sh"
if [[ -f "$INSTALL_PLUGIN_SRC" ]]; then
  if $DRY_RUN; then
    echo "  WOULD UPDATE  scripts/install-plugin.sh"
  else
    mkdir -p "$MONOREPO_DIR/scripts"
    cp "$INSTALL_PLUGIN_SRC" "$MONOREPO_DIR/scripts/install-plugin.sh"
    chmod +x "$MONOREPO_DIR/scripts/install-plugin.sh"
    echo "  SYNCED  scripts/install-plugin.sh"
  fi
fi

# --- scripts/catalogue.py and standalone-plugins.txt (copy from skill-kit publish) ---
# The monorepo's CI runs `python3 scripts/catalogue.py --check .` (#190).
for _cat_file in catalogue.py standalone-plugins.txt; do
  if [[ -f "$SCRIPT_DIR/$_cat_file" ]]; then
    if $DRY_RUN; then
      echo "  WOULD UPDATE  scripts/$_cat_file"
    else
      mkdir -p "$MONOREPO_DIR/scripts"
      cp "$SCRIPT_DIR/$_cat_file" "$MONOREPO_DIR/scripts/$_cat_file"
      [[ "$_cat_file" == *.py ]] && chmod +x "$MONOREPO_DIR/scripts/$_cat_file"
      echo "  SYNCED  scripts/$_cat_file"
    fi
  fi
done

# --- The catalogue: README plugin table, marketplace.json, plugin README meta lines ---
CAT_HAND_EDITS=""
# catalogue.py is the one writer of these in every layout (#190). It keeps
# marketplace.json's other keys (owner, metadata) as they are; --marketplace-name
# and --owner are used only when the file does not exist yet. Under --dry-run
# the README above was not written, so there is nothing to check it against:
# say what would be written instead.
if [[ $PLUGIN_COUNT -gt 0 ]]; then
  if $DRY_RUN; then
    echo "  WOULD UPDATE  README plugin table, .claude-plugin/marketplace.json and plugin README meta lines (catalogue.py)"
  else
    run_catalogue "$SCRIPT_DIR/catalogue.py" --marketplace-name claude-code-skills --owner "$AUTHOR" "$MONOREPO_DIR"
    printf '%s\n' "$CAT_OUT" | grep '^WROTE ' | sed 's/^WROTE /  SYNCED  /' || true
    if [[ $CAT_RC -eq 1 ]]; then
      # Reported at the end, so a REFUSED skill (exit 3) is not hidden by it.
      CAT_HAND_EDITS="$CAT_OUT"
    elif [[ $CAT_RC -ne 0 ]]; then
      printf '%s\n' "$CAT_OUT" >&2
      echo "Error: catalogue.py cannot run (see above). It names any catalogue file it already replaced; README.md, CHANGELOG.md and the other root files above were already written by this sync." >&2
      exit 1
    fi
  fi
fi

echo ""

# --- Init mode: git init + create repo ---
if $INIT_MODE && ! $DRY_RUN && [[ -n "$CAT_HAND_EDITS" ]]; then
  echo "Not initialising the git repository: the catalogue needs the hand edits listed below first. Fix them, then re-run with --init."
elif $INIT_MODE && ! $DRY_RUN; then
  echo "Initializing git repository..."
  cd "$MONOREPO_DIR"
  (
    # Reserve the directory first so cleanup removes only this run's Git metadata.
    mkdir .git
    trap 'rm -rf .git' EXIT
    git init
    git add -A
    if ! hits=$(staged_secret_hits); then
      echo "Error: could not scan the staged files. Initial commit refused." >&2
      exit 1
    fi
    if [[ -n "$hits" ]]; then
      printf 'Potential secrets in staged files:\n%s\n' "$hits" >&2
      echo "Initial commit refused. Fix or remove the flagged files and rerun --init. There is no override." >&2
      exit 1
    fi
    trap - EXIT
  )
  # SKILLS_SYNCED_COUNT, not SKILL_COUNT (issue #81, second pass): "synced" is
  # past tense, persisted into a commit message this time.
  git commit -m "Initial commit: $SKILLS_SYNCED_COUNT skills synced from local source"

  echo ""
  echo "Creating GitHub repository..."
  gh repo create claude-code-skills "$PUBLIC_FLAG" \
    --description "A curated collection of reusable Agent Skills for Claude Code, Cursor, Codex CLI, and Gemini CLI" \
    --source . --push

  echo ""
  echo "Monorepo initialized and pushed to GitHub."
  echo "URL: https://github.com/$GITHUB_USER/claude-code-skills"
elif $INIT_MODE && $DRY_RUN; then
  echo "WOULD: git init, commit, and create GitHub repo 'claude-code-skills'"
fi

# --- Summary ---
echo ""
if $DRY_RUN; then
  echo "Dry run complete. No files were written."
else
  # SKILLS_SYNCED_COUNT, not SKILL_COUNT (issue #81): SKILL_COUNT is how many
  # names discover_skills() produced, which under the unquoted-loop bug this
  # task fixes was not the same thing as how many the loop actually processed
  # — a name that IFS-split into unresolvable fragments was still counted here
  # even though nothing was copied for it. SKILLS_SYNCED_COUNT (computed once,
  # right after the main loop — see its definition above) is
  # SKILLS_RESOLVED_COUNT minus REFUSED_COUNT: every other stage that reports
  # this same figure in the past tense uses the identical variable, so there is
  # one honest number instead of several that could drift apart.
  echo "Sync complete. $SKILLS_SYNCED_COUNT skills synced to $MONOREPO_DIR"
  if [[ -n "$AUTO_BUILT_PLUGINS" ]]; then
    echo "Auto-built plugins: $AUTO_BUILT_PLUGINS"
  fi
  if ! $INIT_MODE; then
    echo ""
    echo "Next steps (skill-kit:publish SKILL.md, Step 5): on a feature branch, never main,"
    echo "  cd $MONOREPO_DIR"
    echo "  git status --short                  # the paths this sync wrote"
    echo "  git add -- <PATH>...                # each of them, by name"
    echo "  git commit -m \"Sync skills ($TODAY)\""
    echo "  git push -u origin HEAD"
    echo "  gh pr create --base <BASE_BRANCH> --fill"
  fi
fi

# A run that declined to sync part of its input has not succeeded, so exit
# non-zero (3, distinct from the exit-1 usage/setup errors) after doing all the
# work it safely could. Callers and CI then see the skip instead of a clean 0.
if [[ -n "$CAT_HAND_EDITS" ]]; then
  echo ""
  report_hand_edits "$CAT_HAND_EDITS"
fi
# Skills the main loop refused, plus plugin sources refused before it (X-001),
# each named once.
ALL_REFUSED=$(printf '%s%s' "$REFUSED_SKILLS" "$PLUGIN_SOURCE_REFUSED" | awk 'NF && !seen[$0]++')
if [[ -n "$ALL_REFUSED" ]]; then
  ALL_REFUSED_COUNT=$(printf '%s\n' "$ALL_REFUSED" | wc -l | tr -d ' ')
  echo ""
  echo "REFUSED $ALL_REFUSED_COUNT skill(s) — stale local source would have reverted newer in-repo content:"
  printf '%s\n' "$ALL_REFUSED" | sed 's/^/  - /'
  echo "Remove the stale local copies, or re-run with --force-local to override."
  exit 3
fi

# Catalogue drift only a hand edit can fix (listed above). Checked after the
# REFUSED exit, so exit 3 wins and both are reported (#190).
if [[ -n "$CAT_HAND_EDITS" ]]; then
  exit 1
fi
