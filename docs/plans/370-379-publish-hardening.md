# Plan: publish hardening (#370) and small hardening items (#379)

One branch, one PR. #370 tasks come first (Tasks 1-4), then #379 (Tasks 5-8). If the
authored diff passes ~1,500 lines, split at the Task 4 | Task 5 boundary.

Ruling (user, 2026-11-28): a manifest source may live under these **allowed roots**, compared
as physical paths (`pwd -P`): the manifest's own directory, `$SKILLS_HOME` (default
`~/.claude/skills`), `$MONOREPO_DIR` when set, `~/.claude/commands` and `~/.claude/agents`.
A root that does not exist is skipped. This keeps #92 sibling sources (`../one-dir`) and
the documented `~/.claude/commands/<cmd>.md` form working.

Write every test first and watch it fail. Keep exploit recipes out of commit messages, test
labels and CHANGELOGs: say what is refused, not how to abuse it.

## Amendments after review of this plan (they override the tasks below)

- **One exclude list.** `_lib.sh` holds one list (`.git`, `.claude`, `.DS_Store`, `.env*`,
  `*.pem`, `*.key`, `__pycache__`, `*.pyc`, `node_modules`) used by every rsync writer:
  `prepare-plugin.sh`'s skill rsync, `copy_dir`, and the resync stage's `scripts/` and
  `references/` rsyncs in `sync-monorepo.sh` (~:1980-2000), plus that stage's `diff -rq`
  filter. Test through `sync-monorepo.sh`: an excluded file is absent after a full sync, and a
  second sync reports no update.
- **Pre-pass before the first write.** `sync-monorepo.sh` scans every selected skill dir
  (bare skills and `--dry-run` included) for symlinks before it writes anything. The
  `copy_file` / `copy_dir` refusals stay as backstops.
- **The source dir itself.** Use `find "$src/" -mindepth 1 -type l`, so a source dir that is a
  link inside the roots (the #92 K3 control) still works.
- **No `.git` component.** A source whose physical path has a `.git` component is refused,
  even under an allowed root.
- **`is_safe_name`** refuses a leading `-` and runs under `LC_ALL=C`.
- **Every fixture suite.** Tasks 1-4 run `scripts/test-sync-hygiene.sh`,
  `scripts/test-catalogue.sh` and `plugins/skill-kit/tests/run-tests.sh` before each commit.
- **`--init` scan order.** Scan before `git init` (or undo the init this run made), so a
  blocked run leaves no `.git` and the next `--init` scans again. Test: hit, fix, re-run, and
  the scan runs again. Build the fake secret at runtime in the test, so this repo's own
  `pre-commit.sh` does not block the commit. Set a git identity and a scratch `HOME`; the
  `gh` shim answers `gh api user`. Update existing `--init` tests to pass `--public`;
  `--dry-run --init` does not need it. No override flag for a false positive: the user fixes
  or removes the file (documented).
- **Auto-build of unnamed manifests.** Check the auto-build loop (~:1572). If it builds
  manifests for skills the user did not name, list it in the report as carried, unless the
  fix is small.
- **Task 6:** check that `record/SKILL.md` gives the verifier a run dir; shim `npm` in the
  scaffold test; run Task 6 last of the #379 tasks.
- **Task 7:** write the receipt after the `rsync --delete`. Skills installed before receipts
  existed are now skipped without `--force`; say so in the report (Task 9 puts it in the
  CHANGELOG).

## Task 1: confine manifest sources (#370, criterion 1)

Delegate: codex — self-contained in 4 files, with one check command.

Files: `plugins/skill-kit/skills/publish/scripts/_lib.sh`, `prepare-plugin.sh`,
`sync-monorepo.sh` (same dir), `scripts/test-sync-hygiene.sh`.

- `_lib.sh`: add `physical_path <path>` (prints the `pwd -P` form of an existing dir, or of a
  file's parent dir plus its basename; returns 1 if it does not exist) and
  `source_root_ok <physical> <manifest_dir>` (returns 0 when the path equals an allowed root
  or sits under one, `"$p" == "$root"/*`).
- Add `manifest_source_errors <manifest> <manifest_dir>`: for every `skills[].source`,
  `commands[].source`, `agents[].source` and a non-empty `hooks.source`, resolve with
  `resolve_source_path`, then print `<field>: source is outside the allowed roots` for one
  that is outside. A missing source is left to the existing "not found" errors. Return 1 on
  any error.
- `prepare-plugin.sh`: call it right after the `manifest_name_errors` check, before
  `rm -rf "$OUTPUT_DIR"`, on `--dry-run` too. On error print each line and exit 1.
- `sync-monorepo.sh`: call it for every manifest in `map_manifest_skill_sources` (the early
  pass, before any write), and once more as a backstop where the main loop copies
  `agents[]` (`AGENT_SRC_RESOLVED`, ~:1394). It must export `SKILLS_HOME` and
  `MONOREPO_DIR` to `prepare-plugin.sh`.
- Tests (`test-sync-hygiene.sh`): a skill, a command, an agent and a hooks source outside
  the roots each exit 1 with nothing written (decoy dir digest unchanged), on a real run and
  on `--dry-run`, through both `prepare-plugin.sh` and `sync-monorepo.sh`. `..` segments that
  climb out are refused. Controls: a `../sibling` source inside `$SKILLS_HOME` and an
  in-repo source still publish; the #92 K3 control (a symlinked source dir that resolves
  inside the roots) still passes.

Check: `bash scripts/test-sync-hygiene.sh`

## Task 2: refuse symlinks in what publish copies; add excludes (#370, criteria 2 and 6b)

Delegate: codex — same 4 files as Task 1, one check command; runs after Task 1.

- `_lib.sh` `copy_file`: a source that is a symlink prints
  `Error: <label>: refusing to copy a symlink` and exits 1. `copy_dir`: refuses when
  `find "$src" -type l` finds any link (excluding `.git`), before anything is written.
- `prepare-plugin.sh`: in the Task 1 pre-pass, refuse a command or agent source file that is
  a symlink, and any symlink inside a skill source dir or the hooks dir (not counting the
  source dir path itself, which Task 1 resolves). The skill rsync also excludes `.env*`,
  `*.pem`, `*.key`, `__pycache__`, `*.pyc` and `node_modules`.
- `sync-monorepo.sh`: the resync stage (`cp "$_SRC/SKILL.md"`, the `scripts/` and
  `references/` rsyncs, ~:1974-2000) refuses symlinks the same way.
- Tests: a symlinked SKILL.md, LICENSE, agent file, command file, and a link inside a skill
  `scripts/` dir and a hooks dir are each refused with exit 1 and nothing written. An
  `.env` and a `node_modules/` inside a skill source are not in the build.

Check: `bash scripts/test-sync-hygiene.sh`

## Task 3: symlinks on write paths under plugins/; typed names (#370 criteria 3-4, #379 bullet 4)

Delegate: codex — 5 files, one check command.

Files: `_lib.sh`, `sync-monorepo.sh`, `sync-individual-repos.sh`, `prepare-skill-repo.sh`,
`scripts/test-sync-hygiene.sh` (or `plugins/skill-kit/tests/run-tests.sh` for the last two
scripts).

- Reproduce first: a test where `plugins/<name>/skills` (one level below the entries
  `refuse_plugin_symlinks` checks today) is a symlink to a decoy dir, then a sync. Record
  whether the decoy changes. Then make `refuse_plugin_symlinks` refuse a symlink at any
  depth under `plugins/` (`find "$d" -type l`), and the test must pass with the decoy
  unchanged.
- Add `is_safe_name` to `_lib.sh`: `is_path_component` and only `[A-Za-z0-9._-]`.
- `sync-individual-repos.sh`: each typed skill name must pass `is_safe_name`; else exit 1
  before any write. `prepare-skill-repo.sh`: the frontmatter `name` and `GITHUB_USER` must
  pass it before the `sed` at ~:270; same for the `sed` in `sync-individual-repos.sh`
  ~:283. That keeps names out of sed program text.
- Tests: `../x`, `a/b`, `a|b` and `a&b` names exit 1 with nothing written; a normal name
  still works.

Check: `bash scripts/test-sync-hygiene.sh && bash plugins/skill-kit/tests/run-tests.sh`

## Task 4: `--init` needs `--public` and a clean secret scan (#370, criteria 5 and 6a)

Delegate: codex — 3 files, one check command.

Files: `sync-monorepo.sh`, `_lib.sh`, `scripts/test-sync-hygiene.sh`.

- New `--public` flag. `--init` without it exits 1 before any write, with a message naming
  the flag. `gh repo create` keeps `--public` only when it was given.
- `_lib.sh` `staged_secret_hits`: the content pattern and filename patterns copied from
  `scripts/pre-commit.sh` (`SECRET_PATTERN`, the `.env` and key-file lists), run over
  `git diff --cached` added lines and names. Print file names and the pattern class, never
  the matched text.
- In the init block: after `git add -A` and before `git commit`, run it. On a hit:
  `git reset -q`, print the files, exit 1. No commit, no `gh repo create`.
- Tests (offline, with a `gh` shim on `PATH` that records its argv and a scratch `HOME`):
  no `--public` exits 1 and creates nothing; a fake key in a skill blocks the commit and the
  shim is never called; a clean tree commits and the shim sees `--public`. An identity test
  checks the copied pattern equals the `SECRET_PATTERN` line in `scripts/pre-commit.sh`.

Check: `bash scripts/test-sync-hygiene.sh`

## Task 5: dev-flow worktree installs only on request (#379 bullet 1)

Delegate: codex — 2-3 files, one check command.

Files: `plugins/dev-flow/skills/worktree/scripts/setup-worktree.sh`, its `SKILL.md`,
`plugins/dev-flow/tests/run-tests.sh`.

- `create` runs `install_deps` only with `--install`. `--no-install` is still accepted (a
  no-op). After create without `--install`, print the `install <branch>` command to run.
  The explicit `install <branch>` subcommand is unchanged. Update `--help` and SKILL.md.
- Tests: with an `npm` shim on `PATH` that records calls, `create` without `--install`
  never calls npm; `create --install` does.

Check: `bash plugins/dev-flow/tests/run-tests.sh`

## Task 6: demo-video frames, scaffold .gitignore, capture notice (#379 bullet 2)

Delegate: codex — 4 files, one check command.

Files: `plugins/demo-video/agents/zoom-qa-verifier.md`,
`plugins/demo-video/skills/produce/scripts/scaffold-project.sh`,
`plugins/demo-video/skills/record/scripts/record.sh`,
`plugins/demo-video/skills/record/SKILL.md`, `plugins/demo-video/tests/run-tests.sh`.

Coordination: the #366/#371 session owns `install_deps()`, flag parsing and pins in
`scaffold-project.sh` and the install-deps lines in record/SKILL.md. Touch only the lines
below.

- zoom-qa-verifier: write frames under the analysis run dir it is given (for example
  `<analysis-dir>/verify-frames/`), never the cwd.
- scaffold-project.sh: write a `.gitignore` (`node_modules/`, `out/`, `public/screenshots/`,
  `public/audio/`, `.env*`) after the `mkdir -p src/scenes ...` line.
- record.sh: print a notice before capture starts: the whole screen is recorded, and frames
  are later read by an AI model.
- record/SKILL.md: one sentence telling the agent to tell the user this before Step 1.
- Tests: the scaffold writes `.gitignore` with those lines; record.sh's notice text appears
  before the ffmpeg call (static check).

Check: `bash plugins/demo-video/tests/run-tests.sh`

## Task 7: install-plugin.sh install receipt (#379 bullet 3)

Delegate: codex — 3 files, one check command.

Files: `scripts/install-plugin.sh`, `plugins/skill-kit/skills/publish/scripts/install-plugin.sh`
(byte-identical copy), `plugins/skill-kit/tests/run-tests.sh`.

- Install writes `skills/<name>/.installed-by` holding the plugin name. An existing
  `skills/<name>` without a receipt for this plugin is skipped with
  `SKIP skills/<name>/ (not installed by <plugin>; use --force to replace)`. `--force`
  replaces it. Uninstall removes only a dir whose receipt names this plugin; else SKIP with a
  message.
- Tests: a same-named user skill survives install and uninstall; `--force` replaces it;
  a normal install then uninstall works; the two copies are byte-identical (`cmp`).

Check: `bash plugins/skill-kit/tests/run-tests.sh`

## Task 8: release-monorepo pushes only main and the new tag (#379 bullet 5)

Delegate: codex — 2 files, one check command.

Files: `plugins/skill-kit/skills/publish/scripts/release-monorepo.sh`,
`plugins/skill-kit/tests/run-tests.sh`.

- Replace `git push origin main --tags` with `git push origin main "refs/tags/$TAG_NAME"`.
- Test: a static check that the script has no `--tags` push and pushes `refs/tags/$TAG_NAME`;
  if a fixture run is cheap (local bare remote, `gh` shim), a stray local tag is not pushed.

Check: `bash plugins/skill-kit/tests/run-tests.sh`

## Task 9: versions, CHANGELOGs, docs

Delegate: claude — version numbers and counts across several plugins and the root files.

- skill-kit 1.3.2 → 1.4.0 (publish skill minor bump), dev-flow and demo-video minor bumps
  (demo-video takes the next free number after the #371 PR, whichever lands second).
- Plugin and skill CHANGELOGs, root CHANGELOG, marketplace.json, README version cells.
- publish SKILL.md: the allowed roots, symlink refusal, `--public`, the secret scan, and the
  new exit paths.

Check: `./scripts/commit-preflight.sh`

## Failure modes

- **Fail-open paths:** a source that does not exist must not skip the confinement check and
  then get copied later (Task 1 leaves "not found" to the existing errors, which exit 1;
  test both). `physical_path` failing must count as outside, not inside. A scan that cannot
  run (`git diff` error) must block the commit, not pass it.
- **Exit codes:** every refusal exits 1 before the first write; tests assert the code and
  a decoy digest, not only stderr.
- **Date boundaries:** none; no dates are computed.
- **Doc counts:** CHANGELOG and PR body counts come from the diff.
- **Broken Markdown:** CHANGELOG entries go inside their version blocks; the root README
  table rows stay whole.
- **Unrelated changes:** check `git diff --stat` and `--diff-filter=D` against
  `origin/develop`; nothing outside the files above.
- **Inputs:** the manifest (the user's copy; jq reads it each time; Task 1 checks the same
  file the copy reads), `$SKILLS_HOME` and `$MONOREPO_DIR` (env, defaulted), the secret
  pattern (source of truth `scripts/pre-commit.sh`; identity test catches a stale copy),
  install receipts (a missing receipt means "not ours").
- **Bypass routes:**
  - Confinement: `..` segments (beaten by `pwd -P`), a symlinked parent dir (`pwd -P`), a root
    prefix match like `/home/u/.claude/skills-evil` (test it: `"$root"/*` not `"$root"*`),
    a source that is a symlink to outside (Task 2 refuses links; Task 1 resolves dirs).
  - Symlinks: a link deeper in a tree (find, not one level), a link created after the
    check (time-of-check: out of scope, noted).
  - `--init`: running without `--init` then pushing by hand is the user's own act;
    the scan covers only the first commit, which is the issue's scope.
  - Receipt: a user skill could carry a copied receipt; that means the user installed it
    from this plugin, so replacing it is correct.
