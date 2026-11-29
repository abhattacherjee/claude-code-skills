# Plan: #401 publish refuses a published copy that holds a secret-like file

Issue: https://github.com/abhattacherjee/claude-code-skills/issues/401
Decision (user, 2026-11-29, on #401): refuse and name the file; drop the in-place clean-up.
Item 5 (`--skills` scope, symlink time-of-check) is carried to #409.

## Task 1: Refusal scan, cache-only purge, README kept on a failed rebuild

Delegate: claude — security gate; the refusal contract, its scan expression and its call sites need one author.

Files: `plugins/skill-kit/skills/publish/scripts/_lib.sh`, `plugins/skill-kit/skills/publish/scripts/sync-monorepo.sh`, `plugins/skill-kit/skills/publish/references/safety-checks.md`.

1. `_lib.sh`: add `published_secret_hits <root> <dir>...`. It runs one `find` per dir, prunes only `.git`, and matches `-iname '.env*' -o -iname '*.pem' -o -iname '*.key'` for any file type. It prints each hit relative to `<root>`, one per line, and returns 1 if `find` fails (fail closed).
2. `_lib.sh`: `purge_excluded` removes only cache names (`__pycache__`, `*.pyc`, `node_modules`). Update its comment and the `PUBLISH_EXCLUDES` comment.
3. `_lib.sh`: `staged_secret_hits` runs its patch `git diff` with `-c core.quotePath=true` (X-019).
4. `sync-monorepo.sh`: add `refuse_published_secrets`. It covers `plugins/` and each top-level directory with a `SKILL.md`. On a hit it prints `Error: <path> is a secret-like file in a published copy`, one line per hit, then `Remove it and re-run. Nothing was changed.`, and exits 1. It runs:
   - in the classic layout, next to the `refuse_plugin_symlinks` guard (before any write, on `--dry-run` too);
   - in the plugin-only layout with `--add-plugin`, on `plugins/<name>/` only, before the staging copy;
   - once more after the last write in the classic layout (after the catalogue step), with `Do not commit this sync.` in place of `Nothing was changed.`
5. `sync-monorepo.sh`: remove the root-level secret removal loop in the resync stage, and the secret clause in `publish_section_differs`.
6. `sync-monorepo.sh` (X-016): in `copy_build_into` and in the auto-build rebuild, a failed `rsync` or `purge_excluded` restores the preserved README before it returns 1 or exits 1.
7. `safety-checks.md`: replace the clean-up text with the refusal and its scope (plugin-only: `--add-plugin` copy only).

Check: `./scripts/test-sync-hygiene.sh`

## Task 2: Tests

Delegate: claude — the fixtures pin the refusal contract from Task 1, so they share its author.

File: `scripts/test-sync-hygiene.sh` (replace the X-001 block and the `copy_dir still purges secret-like` assertion).

- Refusal, one case each, exit 1, file named, a tree listing (`find | sort` plus `cksum`) unchanged before and after: a plugin root `.env.stale`; `hooks/old.KEY` in an unchanged plugin; a skill root `X.PEM` in an unchanged plugin; `scripts/.ENV` in a plugin copy; a top-level skill copy `references/old.pem`; a directory named `vendor.pem`; `--dry-run`. Every hit in a fixture with two files is listed.
- A positive control: the same fixture with no planted file exits 0.
- Post-write scan: no source can write a secret-like name (`PUBLISH_EXCLUDES` drops it), so the test plants one with a PATH shim on `rsync` that copies a `.env` in, and expects exit 1 with `Do not commit this sync.`
- Plugin-only `--add-plugin`: a secret in `plugins/<name>/` refuses; one in another plugin does not.
- X-016: a rebuild over a stale `__pycache__` in a folder copied with mode `0555`: either it exits 0, or the README is unchanged. Restore modes after.
- X-017: a stale `__pycache__` under `plugins/pack/hooks/`, reached only by the rebuild, is gone after a rebuild.
- X-018: a source skill root with `.ENV`, `X.PEM` and `A.KEY` (no lowercase twin) is not in the built or synced plugin.
- X-019: the C-007 assertion also runs with a temporary `GIT_CONFIG_GLOBAL` that sets `core.quotePath=false`.

Check: `./scripts/test-sync-hygiene.sh`

## Task 3: Versions and changelogs

Delegate: claude — four short doc edits, faster inline than a brief.

publish `SKILL.md` `metadata.version` and skill-kit `plugin.json` to 1.4.1 (or the next free version if another v4.6 PR lands first). Entries in `plugins/skill-kit/skills/publish/CHANGELOG.md`, `plugins/skill-kit/CHANGELOG.md` and the root `CHANGELOG.md` under `[Unreleased]`, on top. Then `python3 plugins/skill-kit/skills/publish/scripts/catalogue.py --check .`.

Check: `python3 plugins/skill-kit/skills/publish/scripts/catalogue.py --check .`

## Failure modes

- **Fail-open paths:** `find` errors (unreadable dir) must refuse, not pass. Test: a scan dir with mode 000 makes `published_secret_hits` return 1 and the sync exit 1.
- **Exit codes:** refusal is exit 1 in both the pre-write and post-write case; positive control exit 0. Tested above.
- **Date boundaries:** not applicable (no dates read).
- **Doc counts:** `safety-checks.md` and the CHANGELOG list names and patterns, not counts. Check the listed patterns against `PUBLISH_EXCLUDES` by eye.
- **Broken Markdown:** CHANGELOG entries go inside the existing `[Unreleased]` block; re-read the five lines around each.
- **Unrelated changes:** only the three scripts, the reference, the test file, the plan and the version/changelog files.
- **Inputs:** reads the monorepo work tree (`plugins/`, top-level skill dirs). The work tree is the source of truth for what a commit would publish. A stale or missing `plugins/` is a no-op (tested by the first sync of a fresh fixture).
- **Bypass routes:** (a) a name in a case the pattern misses: `-iname` and an uppercase-only fixture; (b) a secret-like directory, not file: `vendor.pem/` fixture; (c) a hit under `.claude/`: not pruned, fixture `plugins/pack/.claude/x.key` refuses; (d) a hit that only appears after a write: the post-write scan; (e) a scan that errors and prints nothing: fail closed, tested; (f) a symlink named `.env` or `x.pem`: `-iname` matches any file type, and `refuse_plugin_symlinks` refuses it first; either message counts.
- **Mutations to run (AC 4):** delete the rebuild's `purge_excluded` call; make `PUBLISH_EXCLUDES`, `secret_like_name` and the new scan lowercase-only, one at a time. Each must turn a test red.
