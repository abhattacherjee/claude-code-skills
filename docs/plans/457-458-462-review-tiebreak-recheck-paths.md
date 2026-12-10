# Plan: review guard tiebreak (#457), scoped re-check prior (#458), skill-dir reference paths (#462)

One branch, one PR: `feature/457-458-462-review-tiebreak-recheck-paths`. All three touch the
`review` plugin, milestone v4.7. Estimated authored diff ~600 lines, 7 tasks: under the caps.

Review plugin version: 1.13.0 -> 1.14.0; `deep` 1.11.0 -> 1.12.0; `adversarial` 1.11.0 -> 1.12.0.
Scripts must run on Python 3.9 (no `X | None`, no `match`).

## Design

**#457.** `synthesize.py` builds a guard tiebreak queue. A direction is *fired* when this pass's
`low_signal` is true, or when the `--guard-log` file (read before this pass appends) already has a
line whose `direction` equals that direction string exactly. A missing log is empty; a malformed
line is skipped with a warning. For each fired direction, every finding of that direction's author
side whose R2 verdict is `refute` and whose severity is not `minor` (case-folded, stripped; any
other spelling, empty or missing counts as important, fail closed) is queued. The queue comes from
the R2 verdict, not the status after `--decisions`, so a re-run with decisions keeps it.

- Each queued finding gets `"guard_tiebreak": true`.
- With no `--decisions` entry for a queued finding, its status becomes `unconfirmed` (not
  `rejected`), so the run can't ship it as rejected. A decision sets survivor or rejected as today.
- `report.json` `summary.guard_tiebreak`: `{"queued": [ids], "pending": [ids with no decision]}`.
- stdout line `guard_tiebreak: queued=<n> pending=<n> (<ids>)`; stderr warning when pending > 0.
- `report.md`: a "Reached T3 through the confirm-rate guard" section listing each queued finding and
  its outcome (survivor, rejected, or pending).
- Minor refuted findings are unchanged: rejected unless a manual defence is decided in T3.
- **Opt-in (advisor, Phase 4):** all of the above runs only with `--guard-tiebreak`. The tiered
  lane passes it; `review:adversarial` Step 4 and the legacy lane do not, so their output is unchanged.
- **Only the tiebreak clears a queued id:** `--tiebreak <RUN_DIR>/r3-tiebreak.json` (the Opus
  cross-examiner's `{"decisions":[{"id","status","reason"}]}`). A queued id takes its status from
  that file. A `--decisions` entry for a queued id the tiebreak file does not name is ignored with
  a warning, and the finding stays `pending`, so a concession in Step 2.3 cannot clear it.

Docs: `tiered-lane.md` T3 sends every queued id (from `report.json` `summary.guard_tiebreak.queued`)
to the one Opus dispatch with the refutation as the counter-text, even with no defence; a
concession does not apply to a queued finding. T5: `pending` non-empty -> first line
`Not signed off: guard tiebreak not run (<ids>)`. The final report names the queued ids.
`step-2-3-r3-counter.md` and `step-2-4-converge.md` get the matching lines.

**#458.** `pr-audit.py scope-prior --record round-<FIX_K>.json [--run-dir <RUN_DIR>] --out prior-<FIX_K>.json`.
The record must be phase `phase2-fix` (else exit 2). Scope = findings with a `resolution` event
`fixed` in that record, plus, with `--run-dir`, every finding not *verified* in history that is a
survivor or was ever fixed. History: files named exactly `round-<digits>.json` in `--run-dir` with
`round` < the fix record's round, in `round` order (not file-name order); a duplicate `round`, a
name/`round` mismatch or an invalid record exits 2. Walking history in order, a finding becomes
verified on a `recheck` `resolved` event that `ar.should_resolve` accepts, and stops being verified
on a later `fixed` resolution or a non-`resolved` recheck. (Not `findings_still_open`: it treats a
`fixed` event as closed, so a fix never re-checked would drop out.) Without `--run-dir`, every
survivor stays in scope (fail closed). Rejected findings never fixed are always out.
Stderr: `pr-audit: scope=<n> (<ids>) out=<n>`.

`recheck` with a `phase2-fix` prior and the same optional `--run-dir` applies the same scope:
an out-of-scope finding is carried over unchanged with no events, any re-check event for it is
dropped with a warning, and it is not counted in `unchecked=`. A prior of any other phase keeps
today's behaviour. Shared helper: `recheck_scope(rec, run_dir)`.

Docs: Step 2.6 and `tiered-lane.md` T5/T6 run `scope-prior` after the fix record and pass
`prior-<FIX_K>.json` to `codex-review.sh --prior` / `gemini-review.sh --prior`; `recheck` keeps
`--prior round-<FIX_K>.json` and adds `--run-dir "<RUN_DIR>"`. `audit-trail.md` and
`deep_shell_commands.txt` match.

**#462.** Respell every `references/<file>` read site in `deep/SKILL.md` (28) and
`adversarial/SKILL.md` (1) as `${CLAUDE_SKILL_DIR}/references/<file>`; site list from
`check-skill-commands.py --only references plugins/review`. Reference files keep `./references/`
(no substitution there). Update the `Path convention` note and every `test_skill_docs.py` pin that
reads SKILL.md text; pins on reference-file text stay. Keep both `--scope-brief` lines. CI: drop the
review exclusion in the references step and update both comments.

## Failure modes

- **Fail-open paths:** #457 queued finding left `rejected` when T3 is skipped -> test: no decisions,
  queued finding is `unconfirmed` and listed `pending`. #458 unfixed survivor dropped from scope ->
  test: fix record with a never-fixed survivor, no `--run-dir`, stays in scope and gets `unchecked`.
- **Exit codes:** `scope-prior` on a non-`phase2-fix` record exits 2; unreadable `--run-dir` exits 2;
  synthesize keeps exit 0 with a malformed guard log (warning) -> tests for each.
- **Date boundaries:** none; no dates read.
- **Doc counts:** SKILL.md char count measured after edits (test pins < 20,000); "28 sites" taken
  from the checker, not by hand.
- **Broken Markdown:** new report.md section and doc edits checked by `test_skill_docs.py` and a
  read of the rendered section in a fixture run.
- **Unrelated changes:** each cx diff read in full; `git log --name-status` after each apply.
- **Inputs:** synthesize reads `--guard-log` (source of truth for earlier passes; missing -> empty,
  malformed line -> skipped, test for both) and the verdict files. `scope-prior`/`recheck` read the
  fix record and `round-*.json` in `--run-dir` (round order from the `round` field; test with
  `round-10.json` vs `round-2.json`).
- **Bypass routes (guard):** cheapest passes: (1) a severity spelled `Important ` or `high` -> must
  queue (test); (2) a guard fired in an earlier pass but not this one -> must queue from the log
  (test); (3) a decisions file that concedes a queued finding -> it is decided `rejected` only by an
  explicit decision; the doc says concessions don't apply; (4) guard not fired -> finding stays
  `rejected` (negative-arm test). For #458: a finding fixed in an earlier wave and listed again with
  no event -> out of scope only when history shows it closed (test with the #455 round-4/round-6
  shape); a `fixed` event in a non-`phase2-fix` record -> no scoping (test).

**Principles:** foundational-thinking: an undecided queued finding reuses the `unconfirmed` status
plus a `guard_tiebreak` field; no new status value in `report.json` or audit records.

## Tasks

## Task 1: synthesize.py guard tiebreak queue (#457)
Delegate: codex — self-contained script + its tests, `Check:` runs the synthesize test files.
Files: `plugins/review/skills/adversarial/scripts/synthesize.py`, `test_synthesize_decisions.py` (or a new `test_synthesize_guard_tiebreak.py`).

## Task 2: #457 docs and doc tests
Delegate: codex — four reference/skill text files and `test_skill_docs.py`, checked by that test file.
Files: `deep/references/tiered-lane.md`, `deep/references/step-2-3-r3-counter.md`, `deep/references/step-2-4-converge.md`, `test_skill_docs.py`.

## Task 3: pr-audit.py scope-prior and scoped recheck (#458)
Delegate: codex — one script + its tests, `Check:` runs the pr-audit test files.
Files: `pr-audit.py`, `test_pr_audit_recheck.py`.

## Task 4: #458 docs
Delegate: codex — reference text and the shell-command allowlist, checked by `test_skill_docs.py` and `test_skill_paths.py`.
Files: `deep/references/step-2-6-recheck.md`, `deep/references/tiered-lane.md`, `deep/references/audit-trail.md`, `adversarial/scripts/deep_shell_commands.txt`, `test_skill_docs.py`.

## Task 5: #462 SKILL.md reference paths
Delegate: codex — two SKILL.md files and their doc-test pins; `Check:` is the references checker plus the doc tests.
Files: `deep/SKILL.md`, `adversarial/SKILL.md`, `test_skill_docs.py`, `test_skill_paths.py`.
A trial respell showed `test_skill_paths.py::DocCoverage::test_a_command_started_by_an_env_path_is_executable`
reads a backticked `${CLAUDE_SKILL_DIR}/references/x.md` as a command and fails ("not executable"):
exempt a `references/*.md` read there, and plant a bogus name to prove the references scan still bites.

## Task 6: #462 CI step
Delegate: claude — `.github/` is a guarded path `cx apply` refuses.
Files: `.github/workflows/validate-skill.yml`.

## Task 7: versions and changelogs
Delegate: claude — five version strings in sync across manifests and changelogs; the sync check is repo-wide.
Files: `.claude-plugin/marketplace.json`, `plugins/review/.claude-plugin/plugin.json`, `CHANGELOG.md`, `README.md`, `plugins/review/CHANGELOG.md`, `plugins/review/README.md`, `deep/CHANGELOG.md`, `adversarial/CHANGELOG.md`.

Tasks 2, 4 and 5 all edit `test_skill_docs.py`; tasks 2 and 4 both edit `tiered-lane.md`: run them one after another.
