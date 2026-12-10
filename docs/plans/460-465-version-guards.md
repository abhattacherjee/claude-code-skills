# Plan: plugin version guards (#460, #465)

One branch, one PR. Both issues are about a plugin version bump that misses a file.

- #460: the docs-drift guard fails when a plugin's `plugin.json` version has no `## [<version>]` section in `plugins/<p>/CHANGELOG.md`.
- #465: `plugins/statusline/tests/test_structure.py` stops pinning literal versions and checks the version invariant instead.

## Design rulings

- **#460 checks every plugin, every run**, not only plugins whose version differs from `origin/develop`. The CI checkout is shallow, so `origin/develop` is not there, and all 9 plugins pass the stricter check today. The issue's optional skill-version check is left out.
- **#465 has no bump script to run.** `scripts/bump-version.sh` bumps the repo's git tag, and `release-monorepo.sh` bumps the monorepo. A plugin bump is done by hand (#444's file set). AC2's evidence is a hand patch bump in a temp copy of the plugin: `plugin.json`, a new top CHANGELOG section, one skill's `metadata.version`.

## Task 1: `scripts/check-plugin-changelogs.py` and its wiring (#460)

Delegate: codex — self-contained, 3 files, runnable check.

Files:
- Create `scripts/check-plugin-changelogs.py` (Python 3.9, standard library only). Usage: `check-plugin-changelogs.py <repo root>`. For each `plugins/*/.claude-plugin/plugin.json`, read `version`. Read `plugins/<p>/CHANGELOG.md`. Collect version headings: lines matching `^## \[(\d+\.\d+\.\d+[^\]]*)\]`, skipping lines inside ``` fences. Pass when the plugin.json version is among them.
  - Drift (exit 1, messages on **stdout**): `plugins/<p>/CHANGELOG.md: no "## [<v>]" section for plugin.json version <v>`; `plugins/<p>/CHANGELOG.md: missing (plugin.json version <v>)`.
  - Could not run (exit 2, message on stderr): no `plugins/` dir, a plugin.json that is not JSON or has no string `version`.
  - Clean: exit 0, no output.
  - `-h`/`--help` prints the header docstring.
- Edit `scripts/check-docs.sh`: run it as a fourth `run_check`; update the header comment (four checks) and the clean line (`catalogue, doc references, skill structure and plugin changelogs are clean`). Add it to the missing-file loop.
- Edit `scripts/test-check-docs.sh`: the fixture copies the new checker and writes `plugins/skill-kit/CHANGELOG.md` with `## [1.0.0] - 2026-01-01`. Update the clean-message expectation. New cases:
  - version bumped in plugin.json with no CHANGELOG section → exit 1, message names `## [1.0.1]` (run catalogue.py after the bump so only this check fails);
  - the section only inside a ``` fence → exit 1;
  - a `### [1.0.1]` heading → exit 1;
  - `## [Unreleased]` only → exit 1;
  - `## [1.0.10]` when the version is `1.0.1` → exit 1;
  - CHANGELOG.md removed → exit 1, message says missing;
  - section added → exit 0;
  - plugin.json not JSON → exit 2;
  - checker removed → exit 2.

Check: `bash scripts/test-check-docs.sh && ./scripts/check-docs.sh`

## Task 2: statusline version invariant (#465)

Delegate: codex — one test file, runnable check.

File: `plugins/statusline/tests/test_structure.py`.
- Remove the literal `"1.0.3"` pin and `SKILL_VERSIONS`.
- Add `SEMVER = re.compile(r"^\d+\.\d+\.\d+$")` and a helper `_top_changelog_version(text)` returning the first `## [x.y.z]` heading's version, skipping `[Unreleased]`, or `None`.
- `test_plugin_manifest`: name is `statusline`, version matches `SEMVER`, and equals `_top_changelog_version` of `plugins/statusline/CHANGELOG.md`.
- `test_skill_name_matches_directory_and_version`: name matches the directory, `metadata.version` exists and matches `SEMVER`.
- New `test_top_changelog_version` unit cases: Unreleased skipped; a mismatch (`1.0.4` vs top `1.0.3`) is detected; no version heading → `None`.
- Python 3.9: no `X | None`.

Check: `python3 -m pytest -q plugins/statusline/tests/test_structure.py`

## Task 3: docs and release notes

Delegate: claude — touches `.github/workflows/validate-skill.yml` (guarded path) and docs.

- `CONTRIBUTING.md` line 55: name the plugin-changelog check.
- `.github/workflows/validate-skill.yml` docs-drift comment: name the new check.
- Root `CHANGELOG.md` `[Unreleased]`: one entry for both issues. No plugin version bump: `scripts/` is repo tooling and the statusline change is test-only.

## Failure modes

- **Fail-open paths:** a crash in the checker must be exit 2, not 0; `run_check` already maps exit 1 + stderr to 2. Test: invalid plugin.json → 2; checker missing → 2.
- **Exit codes:** 0/1/2 as above; drift on stdout only. Tests assert each code.
- **Date boundaries:** none; headings may carry any date or none.
- **Doc counts:** check-docs.sh header says "three checks" → "four". CONTRIBUTING wording checked by grep.
- **Broken Markdown:** CONTRIBUTING and CHANGELOG edits go through check-docs.sh and the preflight markdown lint.
- **Unrelated changes:** diff limited to the files named here.
- **Inputs:** `plugins/*/.claude-plugin/plugin.json` (source of truth for the version) and `plugins/*/CHANGELOG.md`. Stale or missing copy: missing CHANGELOG → exit 1 test; plugin.json unreadable → exit 2 test.
- **Bypass routes:** cheapest passing input is a filler heading. Covered: heading inside a code fence (fails), `###` level (fails), `[Unreleased]` (fails), prefix match `1.0.10` for `1.0.1` (fails). A real `## [<v>]` with no body still passes: accepted, the guard is about the missing section, not its content. For #465, a CHANGELOG with no version heading makes the top version `None`, which fails the equality test.

Principles: test-behavior-not-implementation — #465 tests the invariant, not literal values.
