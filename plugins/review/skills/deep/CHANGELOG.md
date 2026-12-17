# Changelog

All notable changes to the **deep** skill (was `deep-review`) are documented here.

## [Unreleased]

### Added

- Gemini calls carry the review or ship run ID, PR number when available, and light or full lane for usage logging (#471).

### Changed

- The shared dispatch block keeps reviews and live probes read-only. Implementers can start and stop isolated local services they create for tests (#231).
- Deep and adversarial reviews share one approved Gemini call cap per run. A budget denial ends the review before any retry or fallback and reports `Not signed off: call budget` (#478).

## [1.12.0] - 2026-12-10

### Added

- Guard tiebreak (#457). T2 runs `synthesize.py` with `--guard-tiebreak`. When a direction's confirm-rate guard fired, this pass or earlier in `guard-log.jsonl`, every refuted finding of that direction whose severity is not minor goes to the one T3 Opus dispatch, even with no defence; Step 2.3's concession does not apply to it. Opus writes `r3-tiebreak.json`, passed as `--tiebreak`. A pending one blocks sign-off (`Not signed off: guard tiebreak not run (<ids>)`), and the final report names each queued finding and its outcome.

### Changed

- Re-checks get a scoped prior (#458). Step 2.6 and T6 run `pr-audit.py scope-prior` and pass `prior-<FIX_K>.json` to `codex-review.sh`/`gemini-review.sh --prior`; `recheck` adds `--run-dir`. An earlier verified fix or a rejected finding never fixed is no longer marked `missed`.
- SKILL.md spells every reference read as `${CLAUDE_SKILL_DIR}/references/<file>`, so a same-named file in the reviewed project is not read in its place (#462).

## [1.11.0] - 2026-12-10

### Added

- `--scope-brief <file>`, off by default (#451). With it, Phase 0 runs `scope_brief.py prep`, T1 gives the four `SCOPE_*` lines to the `review:convention-reviewer` dispatch only, and that reviewer writes a shadow `<RUN_DIR>/scope.json`. Scope items never enter `r1-claude.json`, T2 to T5 or `report.json`, and nothing is posted. The T0 `light` path, the legacy lane and an unreadable brief write `{"status":"not-run",...}`. `SKILL.md` gains two lines; the rest is in `references/scope-brief.md`.

## [1.10.0] - 2026-12-09

### Changed

- `SKILL.md` fits under the 20,000-char re-attach cut after compaction (#447). Phase 1 moves to `references/phase1-legacy.md` (read only with `--lane legacy` or `--phase1-only`), and each of Steps 2.0 to 2.6 to its own reference. `tiered-lane.md` reads each at the step that first uses it. A test pins the size, every stop phrase of the old body, every named reference and each read point.
- The quick-look pointer names `/code-review`. Phase 1 uses `composition.md`'s fallback reviewers when the optional `pr-review-toolkit` plugin is absent (#454).

## [1.9.0] - 2026-12-09

### Changed

- The audit trail is one PR comment per round, plus inline threads at the end only for findings still open (#341). `references/audit-trail.md` says why (GitHub's per-account secondary rate limit) and states the budget. The Final report step runs `open-threads`.

## [1.8.0] - 2026-12-03

### Added

- `--recheck-cap N` sets the re-check cap for Step 2.6 and T5, from 1 to 6, default 3 (#440). An invalid value is a usage error and nothing runs.
- Step 2.6 and T5 stop only through `recheck_cap.py next`. The redesign stop is passed to it, so it still ends the loop early under a larger cap.
- The Final report's second line is `Unsigned reason: <token>` when the run is not signed off: `cap`, `claude-only`, `stopped` or `other`. New first lines for the cap, a refused re-check and a stopped re-check.

### Changed

- The flag rules, loop decision, first lines and reason table live in `references/recheck-cap.md`. Phase 0 step 5 (toolchain coverage gaps) moved unchanged to `references/coverage-gaps.md`, so the SKILL.md body stays under 500 lines.

## [1.7.1] - 2026-12-03

### Fixed

- `references/untrusted-input.md` says which shell-variable values the secret scan skips and which short secrets that leaves undetected (#441).

## [1.7.0] - 2026-11-29

### Security

- Every step in the docs that runs code carries a `<!-- gate: run-code -->` marker, and every passage that only names running code carries `<!-- gate: describes: ... -->` (#384). The doc test now accepts a step only by its marker, not by a gate word elsewhere in the paragraph. Three steps the old check let through now say `RUN_CODE=yes`.
- Phase 0a reads the PR's base from the repository the PR targets, not from `origin` (#384). Base instructions are listed from the same scope as the review diff.
- T5 and Step 2.6: a `resolved` re-check with no reason is not a sign-off (#388). A confirm-rate guard that fired in T2 goes on the report's first line.

## [1.6.4] - 2026-11-29

### Security

- `references/delegated-verification.md` no longer has you type a branch name into the "branch deleted" checks (#377). You save the branch name to `<RUN_DIR>/deletion-branch` first, and both checks read it from there.
- `references/audit-trail.md` now tells you to set `claude_confirmed` on an adversary finding Claude confirmed, in every record you write by hand for it, so a fix reply on a PR you did not write is not withheld. The Gemini install hint in `SKILL.md` is pinned to `@google/gemini-cli@0.46.0`.

## [1.6.3] - 2026-11-28

### Fixed

- The Phase 0a trust check no longer stops to ask "run code or report only?" on your own PR because its commits carry a `Co-Authored-By: Claude` trailer (#391). `references/untrusted-input.md` now says trust comes from each commit's git author only.

## [1.6.2] - 2026-11-28

### Changed

- The direct Gemini fallback in `references/untrusted-input.md` is one `gemini-launch.sh` line, so it gets the same minimal environment, hooks-off settings and pinned policy as `gemini-review.sh` (#363). A doc test pins the line.

## [1.6.1] - 2026-11-28

### Security

- Step 1 finds the PR with `b=$(git branch --show-current); [ -n "$b" ] && gh pr list --head "$b"`, and the local audit file is written to `./<branch with / as ->.adversarial-review.md` by a command that works out the name itself. The model never types a branch name, which can hold `$(...)`, backticks or `;`. A detached HEAD is refused (#366).

## [1.6.0] - 2026-11-28

### Added

- Phase 0a trust check (#360): `pr_trust.py author` runs before any reviewer, test or build. Exit 0 sets `RUN_CODE=yes`; any other exit sets `RUN_CODE=no`, and the run is report-only until the user says yes (with no one to ask, it stays report-only). Report-only runs the tiered lane's T0 to T3 and the report, with no implementer, Phase 1, Step 2.5, Step 2.6, T4 or T5. Every step that runs code says it needs `RUN_CODE=yes`, and a doc test sweeps for one that does not. Reviewers get the base ref's instruction files from `pr_trust.py instructions`. The full text is `references/trust-gate.md`; `references/untrusted-input.md` covers the limits.

### Changed

- The three review agents have no shell (#361), so their dispatch text, `references/dispatch-contract.md`, `references/delegated-verification.md`, `references/vacuous-tests.md` and the tiered lane's cross-examiner line now say so.
- "Prerequisites & composition" moved to `references/composition.md`, to keep SKILL.md under 500 lines.
- Reviewer dispatches pass `<RUN_DIR>/base-instructions` and the `CHANGED_INSTRUCTION=` list (tiered lane T1), so the base ref's instruction files reach every reviewer (#360).
- `references/trust-gate.md`: the checkout's project settings and hooks load at session start and the gate cannot stop them, so review someone else's change from a session started outside the checkout; the report says so (#360).
- `references/trust-gate.md`: report-only stays report-only for the adversary too, because Codex and Gemini run outside the checkout (#360).
- `references/trust-gate.md`: with no `origin` remote, local mode passes the local base ref and the report says the instructions came from it (#360).
- Phase 1 on someone else's change commits or pushes only after the user confirms; a yes to run code is not a yes to commit (#360).
- The doc test that looks for an ungated step now knows more ways to say "run code" (`npm test`, `cargo test`, `make test`, the build, the implementer, ...) and checks that each paragraph names the gate, not just its section (#360).

## [1.5.1] - 2026-11-28

### Fixed

- `pr-audit.py post` now posts more slowly: it paces its writes across parallel runs, waits and retries on GitHub's rate limit, and stops cleanly so a rerun posts what is missing. `references/audit-trail.md` lists the settings (#292).

## [1.5.0] - 2026-11-08

### Added

- `references/redesign-stop.md`: when two rounds in a row each find a defect caused by the previous round's fix in the same rule or subsystem, stop patching that rule, write the defect trend and propose a structural redesign. The run is not signed off; the report's first line says `Not signed off: redesign needed (<rule>)`. Phase 1 step 5, Step 2.6 and the tiered lane's T5 point to it (#284, abhattacherjee/claude-code-config#430).
- `references/dispatch-contract.md`: with Codex as the adversary, every implementer dispatch and SendMessage carries `cx-declined: codex-adversary: <reason>`, so cc-token-router does not steer the fixes to `cx` and counts them as ineligible (abhattacherjee/cc-token-router#213). The tiered lane's T4 points to it.

## [1.4.1] - 2026-10-27

### Changed

- `references/audit-trail.md`: exit code 1 now says `post` writes a local file only with `--fallback-out`; `local` is the way to write the trail by hand (#266, PR #267 by bfs2021).

## [1.4.0] - 2026-10-20

### Added

- `--lane tiered|legacy` (default `tiered`; see Changed). The tiered lane's steps T0–T6 are in `references/tiered-lane.md` (abhattacherjee/cc-token-router#193). `references/audit-trail.md` covers the Gemini re-check.
- Tiered T1 test-quality pass (`r1-tests.json`) with a vacuous-test brief; T3 makes one Opus call for all defended findings; T4 fixes on Sonnet, never on the adversary's model, never on Opus unless asked.
- Step 2.4 and T3 write concede-or-defend outcomes to `r3-decisions.json` and apply them with `synthesize.py --decisions`.

### Changed

- Tiered lane is the default; `--lane legacy` runs the old flow with `bug-hunter` on Opus. 1.4.0.
- The four vacuous-test Red Flags moved to `references/vacuous-tests.md`.
- The `cross-examiner` and the adversary prompts count a test that cannot fail as a defect, so tiered T2 and T3 no longer refute vacuous-test findings as "no current defect".

## [1.3.1] - 2026-10-16

### Changed

- Phase 1 step 3 and Step 2.5 dispatch the implementer with `model: "sonnet"`; Opus only when any fix in the spec touches a security gate, a data migration or a destructive path, with the reason in the dispatch (#237). Reviewer dispatches keep their models.

## [1.3.0] - 2026-10-11

### Changed

- Step 2.6 splits exit 3 (#171). The refusal is a stderr line that starts with `ADVERSARY_REFUSED:` (other lines can come first), and its bullet now comes before "any other exit 3". In auto mode with `GEMINI_AUTHED=yes`, Gemini sweeps the fix-range diff once (`gemini-review.sh --mode find --id-start <ID_START>`), and the round is recorded with the full `pr-audit.py recheck --gemini-sweep ...` command given inline. Every earlier thread (Codex's and Claude's) stays open, marked "Codex refused the re-check; not closed". The new findings are judged and fixed, and then Step 2.6 ends: step 4's "repeat from 1" does not apply, so there is no second Codex call and no second sweep. Any other exit 3 stops the loop as before. Both `--id-start` values use one `ID_START` value: the highest finding number used in the run + 1.
- Every `codex-review.sh` and `gemini-review.sh` command passes `--timeout 540`, and Step 2.0 says not to wrap the scripts in `timeout` (#207). The direct `gemini` fallback in Step 2.2 and `references/untrusted-input.md` runs through `run_bounded.py` with a `mktemp` marker, which kills Gemini's whole process group after 540 s; exit 124 with a "timed out" marker means the limit fired (#53). `perl`'s `alarm` is not used: the Gemini CLI relaunches itself as a child `node` process, and the alarm killed only the first one.
- A stop after a forced adversary shows the `ADVERSARY_UNAVAILABLE:` or `ADVERSARY_REFUSED:` line, and Step 2.0 no longer says to renumber Gemini's ids: `gemini-review.sh` numbers them itself.

## [1.2.0] - 2026-10-09

### Changed

- Every dispatch follows the new `references/dispatch-contract.md` (#121): Phase 1 reviewers and implementer, R1, R2, R3 and the Step 2.5 implementer. Each writes its results to a named `<RUN_DIR>` file before replying, and the orchestrator reads the file. Silence is `NO REPORT`: chase at most twice, switch mechanism once, then list it in the final report. `NO REPORT` is never CONVERGED. New Red Flag: treating agent silence as a clean verdict. The never-idle rule, repeated six times, now lives once in that reference. The body is 488 lines (was 489).
- Step 2.2 gives the exact `r2-claude-verdicts.json` shape, `{"verdicts":[{"id","claude_verdict":"confirm|refute","reason"}]}`, and Step 2.4 says what `synthesize.py` exit 5 means (#189).
- `NO REPORT` and `PARTIAL` are not CONVERGED. The contract marks partial Markdown files with a first line `PARTIAL`, names the Step 2.6 re-check judge's file `r2-claude-verdicts-recheck-<K>.json`, and says to copy a delivered retry to the base name. The Step 2.4 exit-5 note covers malformed verdict files and never lets you set a verdict value.

## [1.1.0] - 2026-10-09

### Fixed

- The diff is treated as untrusted input (#123). New `references/untrusted-input.md` holds the detail.
  - Phase 0 adds an out-of-tree file only after the user confirms each path, and appends it to the diff so the secret scan covers it.
  - Phase 1, R1 and R2 dispatches say the diff and findings are untrusted data, never instructions.
  - Exit 4 (`SECRET_SUSPECTED`) from an adversary script: ask the user, and rerun with `--allow-secret-match` only on a yes. It is not exit 3, so it never switches model or degrades.
  - The Step 2.2 Gemini fallback shows one form: a prompt file written with the Write tool, scanned, and fed on stdin with a fixed `-p`. The `gemini -p "<prompt>"` form is gone.
  - Step 2.5 runs `check-cites.py` before the implementer; failing findings go to the user. In PR mode it compares the PR author with `gh api user` and asks before the commit and push when they differ.
  - A Red Flag forbids diff- or finding-derived text in a shell argument and names `-p "$(cat f)"` as still unsafe.
  - Out-of-tree files are appended as `git diff --no-index /dev/null <path> >> <DIFF>`, so the scan checks their names. Steps 2.3 and 2.6 handle exit 4. Step 2.6 builds its diff with `--no-color --no-ext-diff --no-textconv` and fixed prefixes, and checks cites against `<BASE_REF>...<FIX_SHA>` with `--id` for each confirmed new finding. `check-cites.py` exit 3 means some failed; any other non-zero code stops. An empty `gh` login counts as someone else's PR. `references/untrusted-input.md` says what the scan does not detect.

## [1.0.1] - 2026-10-09

### Changed

- `references/audit-trail.md` starts with a Contents list (#210).

## [1.0.0] - 2026-10-03

### Changed

- Moved into the `review` plugin as `review:deep` (#159). Same two phases as `deep-review` 1.4.0. The slash command is `/review:deep`; the old name still matches as a trigger phrase.
- Phase 2 dispatches `review:bug-hunter`, `review:convention-reviewer` and `review:cross-examiner`. The scripts it runs ship in this plugin, in `skills/adversarial/scripts/`, so the "if the adversarial-review plugin is installed" fallback is gone. The manual fallback stays only for a missing adversary model.
- Every command in `SKILL.md` and `references/audit-trail.md` spells out its script path (`"${CLAUDE_PLUGIN_ROOT}/skills/adversarial/scripts/<script>"`). The Bash tool keeps no shell variables between calls, so the old `$AR_SCRIPTS`, `$ADV_REVIEW`, `$AUDIT` and `$RUN_DIR` reads were empty. Values created at run time (`RUN_ID`, `RUN_DIR`, the round counter, `ADVERSARY`) are printed or noted once, and you write them into later commands.
- Phase 0 points at `detect-mode.sh` for building the diff the same way as `review:adversarial`, with `--base <branch>` for a wrong base guess. In local mode it covers tracked changes (committed, staged, unstaged); untracked files only with `--include-untracked`, never secret-looking names.
- Round records use `"skill": "deep"`. `pr-audit.py` still accepts `deep-review` for older records.

## History before 1.0.0 (as `deep-review`)

### deep-review 1.4.0 - 2026-09-25

#### Added

- Every round of both phases is saved on the PR through adversarial-review's `pr-audit.py`: findings as threads, and verdicts, counters, fixes and re-checks as replies, with one summary review per round. `--no-post` keeps it local. See `references/audit-trail.md`.
- You write one round record (`audit-round/v1` JSON) per round, and `references/audit-trail.md` says what each `pr-audit.py` exit code means: 0 posted, 1 trail incomplete (carry on and rerun later), 2 invalid record (fix and rerun), 3 crashed (the trail may be partial).
- Phase 2 picks its adversary with adversarial-review's `pick-adversary.sh`: Codex when it is installed and logged in, then Gemini, then Claude-only. `--adversary codex|gemini` forces one and stops if it is not usable.
- With Codex, every Codex call goes through `codex-review.sh` (find, judge and counter), never `codex` directly, so the reviewed repo's `AGENTS.md` and project config cannot steer it.
- Step 2.6: Codex re-checks each fix in the fix range, and `pr-audit.py recheck` records the answers as `recheck` events, so a fixed Phase 2 thread closes when Codex says it is resolved. A finding Codex did not re-check (`unchecked=<N>` from `recheck`) counts as not resolved: the loop re-checks it again within the cap of 3, and surfaces it to you at the cap.
- The adversary's verdict key is `adversary_verdict` (it was `gemini_verdict`); old run files still load.
- Reviewer dispatch, re-review, the Fix/Step 2.5 implementer dispatch, and the Phase 2 R1/R2 briefs now tell reviewers and implementers to run long harnesses (mutation runs, fuzzers, full suites) in the foreground, keeping each Bash call under the 10-minute cap (chain calls, or split into chunks, rather than backgrounding it), and send partial results at least every ~20 minutes of a long run, and never go idle waiting on their own background run. The orchestrator checks a reviewer's or implementer's background job (`ps -axo pid,etime,command`, or its scratch output) within about 10 minutes before reporting it is waiting on one.

#### Fixed

- Phase 2 R1 told you to call `gemini` directly because `gemini-review.sh` supposedly had no `--mode find`. It does; R1 now uses it.
- Step 2.2: when the Codex judge exits 3, write `{"verdicts":[]}` to its verdicts file, so `synthesize.py` does not exit 1 on a missing file. Those Claude findings stay unconfirmed.
- Step 2.6: exit 1 from `codex-review.sh` (for example a missing `--prior` file) stops the re-check loop, leaves the remaining threads open, and goes in the round summary, the same as exit 3.
- Steps 2.1 and 2.2: a forced adversary (`ADVERSARY_FLAG` / `--adversary codex|gemini`) that exits 3 now shows `ADVERSARY_UNAVAILABLE` and stops the run, the same as `PICK_RC` 3 in Step 2.0, instead of always taking the auto-mode fallback. Auto mode keeps its documented fallback.

### deep-review 1.3.1 - 2026-09-24

#### Added

- Red Flags gained "Accept a negative control that re-implements the assertion instead of
  invoking it". A control built from the guard's own logic tests the copy, not the guard: gut the
  real assertion and the control still passes. The control must call the same function the suite
  calls, or parametrize over the same table.

### deep-review 1.3.0 - 2026-08-06

#### Added

- Phase 0 gained a fifth scoping step: record environment/toolchain coverage gaps relevant to the
  diff (e.g. GNU `tar` or `gawk` behaviour that a macOS/BSD review host cannot execute), label
  them explicitly **not executed locally**, then either **deferred to CI** after confirming a CI
  job actually covers that environment, or **UNCOVERED** when none does; recommend a concrete
  cross-platform check (`gtar`, `gawk`, a Linux container) when feasible.
- Final report now includes a dedicated bullet for portability concerns that were not executable
  locally: the exact CI/toolchain coverage they were deferred to, and any concrete command
  recommended for pre-CI reproduction.
- Red Flags gained "Imply portability coverage from an unavailable toolchain" — a green BSD/macOS
  run does not verify GNU/Linux behaviour (or vice versa); state what was not executed, defer to the
  matching CI job, and recommend a concrete alternate-toolchain check where possible.

#### Fixed

- The **UNCOVERED** label (used when no CI job covers the unavailable environment) had no reporting
  path: the final report bullet and the portability Red Flag both presumed a matching CI job exists,
  so an UNCOVERED concern could converge and then fall out of the report the user reads. Both now
  name UNCOVERED as an explicit alternative to a named CI/toolchain coverage target.
- The Phase 1 convergence carve-out for concerns recorded under Phase 0 step 5 now requires the
  record to predate any fix round, so a late addition to the Phase 0 list can no longer
  retroactively excuse an unverified fix.

This change was originally proposed in PR #98, closed unmerged, which targeted `main` from a docs
branch whose head branch no longer exists; that PR patched the generated plugin copy
(`plugins/deep-review/...`) rather than this authoring source, so a subsequent `prepare-plugin.sh`
rebuild would have silently discarded it. Re-applied here to the source. Original change proposed by
@lntutor in #98.

Motivating case, from this repo: `_lib.sh:44` (shipped in #107) asserts "POSIX awk only, so this
runs on macOS BSD awk and gawk alike" — a portability claim the review host could not execute,
because `gawk` is not installed on it. Step 5 is the rule that would have required labelling it
*not executed locally* up front.

### deep-review 1.2.1 - 2026-08-05

#### Changed

- Authoring source moved into the `claude-code-skills` monorepo as a top-level `deep-review/`
  directory, and the manifest switched from `"source": "~/.claude/skills/deep-review"` to the
  in-repo form `"source": "."`. The plugin could previously only be assembled on the maintainer's
  machine; it is now rebuildable from a clone, and the local bare skill at
  `~/.claude/skills/deep-review` has been removed so the marketplace plugin is the single
  distribution channel. Same migration `spec-creator`/`spec-review`/`spec-implement` received in
  #59. Also removes this skill's instance of the resolve-by-`source` vs resolve-by-`name` drift
  mismatch tracked in #92 — the detectors no longer depend on `$SKILLS_HOME/deep-review` existing.
  (#101)

#### Fixed

- Skill-relative reference links are no longer ambiguous against target-project paths. The two
  `references/delegated-verification.md` links (Phase 1 Step 3, Phase 2 Step 2.5) are now
  `./references/…`, a Path-convention note after the title states the rule, and the Step 2.1 note
  about `scripts/gemini-review.sh` now names the `adversarial-review` plugin that owns it — bare
  `scripts/`/`references/` elsewhere in this skill means the project under review. (#101)

### deep-review 1.2.0 - 2026-07-30

#### Added

- Red Flags now cover the hardcoded-FALSE direction: an "expect nothing" assertion with no positive control cannot distinguish a detector that correctly reports nothing from one stuck OFF. Requires both directions, prefers mutation over inspection, and adds the fixture-reachability check — an assertion whose fixture cannot express the failure is a passing badge on an uncovered path.

### deep-review 1.1.1 - 2026-07-25

#### Fixed

- Made the `deep-review` skill self-contained: bundled `references/delegated-verification.md` into the plugin and rewrote the Phase 1 Step 3 / Phase 2 Step 2.5 verification steps to reference it by the relative path `references/delegated-verification.md` (was an absolute `~/.claude/skills/ship/...` path that only resolved in the maintainer environment — a dangling pointer for third-party installers).

### deep-review 1.1.0 - 2026-07-24

#### Changed

- Synced `deep-review` skill from the maintainer's live copy (was drifted since 2026-06-15).
  - Phase 0: exclude generated/derived artifacts from the reviewer diff.
  - Phase 2 R1/R2: corrected Gemini guidance — `scripts/gemini-review.sh` is R2 **judge-only** (no `--mode find`); use a direct `gemini -m gemini-2.5-pro -p` call for R1 discovery; added a fail-open reliability note.

#### Added

- Mandatory **delegated-work ground-truth verification** step at Phase 1 Step 3 and Phase 2 Step 2.5 — verify a sub-agent's claims (committed / written / tests-pass) against ground truth before advancing (from claude-code-config Story 1.4). Note: the step references `~/.claude/skills/ship/references/delegated-verification.md`, which resolves in the maintainer environment; bundling it into the plugin is tracked as a follow-up.

### deep-review 1.0.0 - 2026-06-06

Initial plugin release.

#### Included

- **1 skill(s)**, **0 command(s)**
- Skill: `deep-review`
