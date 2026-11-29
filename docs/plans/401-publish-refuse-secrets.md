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
4. `sync-monorepo.sh`: add `refuse_published_secrets`. It covers `plugins/` and each top-level folder whose name resolves to a skill source, hidden ones included. As built after review: the folders come from a bash glob (`*`, `.[!.]*`, `..?*`) with the glob settings pinned, after a check that the root is readable and searchable. A top-level folder that is its own source (`skill_source_dir` resolves to it, the in-repo case) is a source, not a copy, and is skipped. On a hit it prints `Error: <path> is a secret-like file in a published copy`, one line per hit, then `Error: remove each file named above, then re-run.` and `Error: nothing was changed.`, and exits 1. A monorepo root that cannot be read stops the run earlier, before the layout check. It runs:
   - in the classic layout, next to the `refuse_plugin_symlinks` guard (before any write, on `--dry-run` too);
   - in the plugin-only layout with `--add-plugin`, on `plugins/<name>/` only, before the staging copy.
   There is no post-write scan: no writer can produce a secret-like name (`PUBLISH_EXCLUDES`), and X-018 tests that. A file that appears mid-run is the time-of-check class carried to #409.
5. `sync-monorepo.sh`: remove the root-level secret removal loop in the resync stage, and the secret clause in `publish_section_differs`.
6. `sync-monorepo.sh` and `_lib.sh` (X-016): in `copy_build_into`, the auto-build rebuild and `copy_dir`, make the destination writable (`chmod -R u+w`), purge caches, then `rsync`, so a folder copied with mode `0555` no longer stops the run. A failed step still restores the preserved README before it returns 1 or exits 1.
7. Docs: `safety-checks.md` (replace the clean-up text with the refusal and its scope), the exit-code text in the `sync-monorepo.sh` usage header, the publish `SKILL.md` safety line, and `plugin-only-monorepo.md` for the `--add-plugin` refusal.

Check: `./scripts/test-sync-hygiene.sh`

## Task 2: Tests

Delegate: claude — the fixtures pin the refusal contract from Task 1, so they share its author.

File: `scripts/test-sync-hygiene.sh` (replace the X-001 block and the `copy_dir still purges secret-like` assertion).

- Refusal, one case each, exit 1, file named, a tree listing (`find | sort` plus `cksum`) unchanged before and after: a plugin root `.env.stale`; `hooks/old.KEY` in an unchanged plugin; a skill root `X.PEM` in an unchanged plugin; `scripts/.ENV` in a plugin copy; a top-level skill copy `references/old.pem`; a directory named `vendor.pem`; `--dry-run`. Every hit in a fixture with two files is listed.
- A positive control: the same fixture with no planted file exits 0.
- An in-repo skill (its own source) with a `.env` in it syncs with exit 0. A hidden top-level skill copy `.hid/old.key` refuses.
- Plugin-only `--add-plugin`: a secret in `plugins/<name>/` refuses; one in another plugin does not.
- X-016: a rebuild over a stale `__pycache__` in a folder copied with mode `0555` exits 0, prints the `Auto-build plugin` line, keeps the hand-written README and removes the cache. Seen red on the unfixed code. Restore modes after.
- X-017: a stale `__pycache__` under `plugins/pack/hooks/`, reached only by the rebuild, is gone after a rebuild; the same through `--add-plugin` (`copy_build_into`). Mutate both purge sites.
- X-018: a source skill root with `.ENV`, `X.PEM` and `A.KEY` (no lowercase twin) is not in the built or synced plugin.
- X-019: the C-007 assertion also runs with a temporary `GIT_CONFIG_GLOBAL` that sets `core.quotePath=false`.

Check: `./scripts/test-sync-hygiene.sh`

## Task 3: Versions and changelogs

Delegate: claude — four short doc edits, faster inline than a brief.

publish `SKILL.md` `metadata.version` and skill-kit `plugin.json` to 1.4.1 (or the next free version if another v4.6 PR lands first). Entries in `plugins/skill-kit/skills/publish/CHANGELOG.md`, `plugins/skill-kit/CHANGELOG.md` and the root `CHANGELOG.md` under `[Unreleased]`, on top. Then `python3 plugins/skill-kit/skills/publish/scripts/catalogue.py --check .`.

Check: `python3 plugins/skill-kit/skills/publish/scripts/catalogue.py --check .`

## Failure modes

- **Fail-open paths:** `find` errors (unreadable dir) must refuse, not pass. Test: an unreadable folder inside a top-level skill copy (not under `plugins/`, where `refuse_plugin_symlinks` would fail first and shadow it) makes the sync exit 1 with the new scan's message.
- **Exit codes:** refusal is exit 1 on a real run and on `--dry-run`; positive control exit 0. Tested above.
- **Date boundaries:** not applicable (no dates read).
- **Doc counts:** `safety-checks.md` and the CHANGELOG list names and patterns, not counts. Check the listed patterns against `PUBLISH_EXCLUDES` by eye.
- **Broken Markdown:** CHANGELOG entries go inside the existing `[Unreleased]` block; re-read the five lines around each.
- **Unrelated changes:** only the three scripts, the reference, the test file, the plan and the version/changelog files.
- **Inputs:** reads the monorepo work tree (`plugins/`, top-level skill dirs). The work tree is the source of truth for what a commit would publish. A stale or missing `plugins/` is a no-op (tested by the first sync of a fresh fixture).
- **Bypass routes:** (a) a name in a case the pattern misses: `-iname` and an uppercase-only fixture; (b) a secret-like directory, not file: `vendor.pem/` fixture; (c) a hit under `.claude/`: not pruned, fixture `plugins/pack/.claude/x.key` refuses; (d) a hit that only appears mid-run: carried to #409; (e) a scan that errors and prints nothing: fail closed, tested; (f) a symlink named `.env` or `x.pem`: `-iname` matches any file type, and `refuse_plugin_symlinks` refuses it first; either message counts.
- **Mutations to run (AC 4):** delete the rebuild's `purge_excluded` call; make `PUBLISH_EXCLUDES`, `secret_like_name` and the new scan lowercase-only, one at a time. Each must turn a test red.
