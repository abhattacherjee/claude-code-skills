# Tiered lane — the `--lane tiered` steps

`review:deep --lane tiered` runs the steps below in place of Phase 1 and Phase 2's R1 to R3. The
Phase 2 table in SKILL.md lists a separate reference for each step. The steps below say where this
lane differs. Scripts are written `<SCRIPTS_DIR>`, as in the other reference files.

Use the Step 2.6 values by name: `FIX_K`, `FIX_SHA`, `REVIEWED_SHA`, `BASE_REF`, `RECHECK_ROUND` and
`ID_START`. This file does not redefine them. **Read `./references/step-2-0-pick-adversary.md` now**
and run Step 2.0 first (`ADVERSARY`, `ADVERSARY_FLAG`),
because T0 needs to know whether a cross-model reviewer exists.

## Contents

- T0 Size gate
- T1 Round 1
- T2 Judge
- T3 Tiebreak
- T4 Fix
- T5 Re-check and sign-off
- T6 Fallbacks

### T0 Size gate

Write every changed file path to `<RUN_DIR>/files.txt`, one per line. Take the list from
`git diff --name-only --no-renames` on the whole change, before Phase 0 leaves out lockfiles and
generated files. A lockfile hidden from this list would turn a mixed diff into a `light` one, and
without `--no-renames` a code file renamed into `docs/` shows only its new path. Then run:

```bash
python3 "<SCRIPTS_DIR>/lane_scope.py" --files "<RUN_DIR>/files.txt"
```

It prints `light` or `full`. Only the exact word `light` takes the light path. Exit 2, any other
output, or an empty file list means `full`. If `ADVERSARY` is `claude-only` there is no cross-model
reviewer, so the answer is `full` whatever the script says.

- `full`: go to T1.
- `light` (only lockfiles or docs changed; manifests such as `package.json` can carry scripts, so <!-- gate: run-code -->
  they are `full`): first wait for CI. With a PR,
  poll `gh pr checks <PR>` until nothing is pending. Any failing check: stop and tell the user. With
  no PR, and only with `RUN_CODE=yes` (SKILL.md Phase 0a), run `./scripts/commit-preflight.sh` (or
  the repo's equivalent) and stop if it fails; with `RUN_CODE=no`, skip it and say so in the report.
  Then **read `./references/step-2-1-r1-discovery.md` now** and **`./references/step-2-4-converge.md`**.
  Step 2.1 gives the exit 3 and exit 4 rules for the find command. Step 2.4 gives the synthesis
  command for T2. Run only the adversary find command from T1, with no Claude reviewers. Give it the
  whole diff, lockfiles included; Phase 0 would leave them out, and the diff would be empty. There are no
  Claude findings, so write `{"findings":[]}` to `<RUN_DIR>/r1-claude.json` and `{"verdicts":[]}` to
  `<RUN_DIR>/r2-<ADVERSARY>-verdicts.json` before T2: `synthesize.py` stops on a missing file. The
  adversary's findings go through T2 to T4 as usual, and T5 signs off.
  With `--scope-brief`, also write the light-path `not-run` file, as `./references/scope-brief.md` says.

### T1 Round 1

**Read `./references/step-2-1-r1-discovery.md` now.**

In one message, launch the reviewers below. Each reviews the diff independently:

- `review:bug-hunter`, dispatched with `model: "sonnet"`.
- `review:convention-reviewer`, dispatched with `model: "sonnet"`.
- A test-quality pass, when the change adds or edits a test, or adds a check, guard or
  validation: a second `review:bug-hunter`, dispatched with `model: "sonnet"`, given the test
  brief below in place of its usual focus.
- The adversary finder. With Codex, run:

```bash
"<SCRIPTS_DIR>/codex-review.sh" --mode find --diff "<DIFF>" --timeout 540 --out "<RUN_DIR>/r1-<ADVERSARY>.json"
```

With Gemini, run:

```bash
REVIEW_RUN_ID="<USAGE_RUN_ID>" REVIEW_GEMINI_MAX_CALLS="<REVIEW_GEMINI_MAX_CALLS>" \
  "<SCRIPTS_DIR>/gemini-review.sh" --mode find --diff "<DIFF>" --timeout 540 --out "<RUN_DIR>/r1-<ADVERSARY>.json"
```

For Gemini in either the light or full path, apply the [budget-denial rule](gemini-call-budget.md)
before Step 2.1's generic exit 3 handling, in forced and auto mode. Handle other exit 3 results
and exit 4 as Step 2.1 says, including the forced-adversary stop.
If Codex was picked automatically and is unavailable, T6 applies.

Every Claude dispatch uses the delivery contract in `./references/dispatch-contract.md`, with its
tool-call budget (results files `<RUN_DIR>/r1-bug-hunter.json`, `<RUN_DIR>/r1-convention.json`
and, when it runs, `<RUN_DIR>/r1-tests.json`). Give them the byte-identical diff and the
untrusted-input text from Step 2.1. When Phase 0a made them, also pass the
`<RUN_DIR>/base-instructions` path and the `CHANGED_INSTRUCTION=` list. Merge the Claude files into `<RUN_DIR>/r1-claude.json`
(`C-001..`) and record the round, as Step 2.1 says.
With `--scope-brief` and a `SCOPE_BRIEF_ID` from Phase 0, add the four `SCOPE_*` lines from
`./references/scope-brief.md` to the `review:convention-reviewer` dispatch, and to no other dispatch.

**The test brief.** The general bug-hunter misses tests that cannot fail: on one replay it found
none of six vacuous-test defects. Give the test-quality pass this brief, and tell it to report
only test and guard defects:

> For each test the change adds or edits, and each check, guard or validation it adds:
> 1. Name the code change that should turn the test red. Read the assertion and decide whether a
>    broken version of the code would still pass it (a prefix or substring check that a wrong
>    value also satisfies, an assertion on a string that is always present).
> 2. For a test that walks files or scans for matches: is there a positive control that the walk
>    found at least one file and the scan at least one match? Without one, an empty walk passes.
> 3. For a regex or pattern guard: list the forms it must catch, including every syntax variant
>    the tool accepts (shorthands, quoting, whitespace), and check each against the pattern.
> 4. Exported or public values the change edits: is each one asserted somewhere?
> 5. Claims in docs or comments about behavior the change adds: is each one true, and tested?
>
> See `./references/vacuous-tests.md` for the patterns. Give each defect `file:line` and the
> concrete test that would catch the regression.

### T2 Judge

**Read `./references/step-2-2-r2-cross-examination.md` and `./references/step-2-4-converge.md` now.**

First label the findings both sides raised. This run takes no verdict files:

```bash
"<SCRIPTS_DIR>/synthesize.py" --match \
  --adversary "<ADVERSARY>" \
  --claude-findings "<RUN_DIR>/r1-claude.json" \
  --adversary-findings "<RUN_DIR>/r1-<ADVERSARY>.json" \
  --json "<RUN_DIR>/match.json"
```

A matched pair gets `raised_by_both` and `matched_with` in `match.json`. A match is only a label:
it never makes a survivor and never skips a judge, because two different defects on nearby lines
can match. Every finding is judged. The label is only a hint in the report: fix and check each
confirmed finding on its own, even when one change looks like it fixes both.

- The adversary judges every Claude finding with Step 2.2's `--mode judge` call. Apply the Gemini
  [budget-denial rule](gemini-call-budget.md) before Step 2.2's generic exit 3 or missing-verdict
  handling.
- `review:cross-examiner`, dispatched with `model: "sonnet"`, judges every adversary finding.
  Opus runs only in T3, to break a tie. Its prompt holds only those
  findings, each with its cited line range, and nothing else from the run. Its tools are Read, Grep,
  Glob, and Write for its results file: no shell and no web access. It still reads the current
  source. Dispatch it as Step 2.2 says (results file
  `<RUN_DIR>/r2-claude-verdicts.json`, with the exact verdict shape given there).

When both judges are done, run Step 2.4's `synthesize.py` command with `--match` and
`--guard-tiebreak` added, then go to T3. If a direction's confirm-rate guard fired this pass or
on an earlier pass in `guard-log.jsonl`, queue every finding that is not minor the judge refuted
in that direction. On the light path there are no Claude findings, so only the cross-examiner runs.

### T3 Tiebreak

**Read `./references/step-2-3-r3-counter.md` now.**

Give refuted findings outside the guard queue Step 2.3's concede or defend turn. Collect every
defended finding and every id in `report.json`'s `summary.guard_tiebreak.queued` that Opus has
yet to decide. A Step 2.3 concession does not settle a queued finding.

Make **one** `review:cross-examiner` dispatch with `model: "opus"` for all of them.
It decides each from the finding, the defence and the cited lines. For a queued finding with
no defence, it uses the judge's refutation (`kill_reason`) in place of the defence.
This is the only Opus call in the lane, at most once per T2 pass, and Opus is never asked
to judge an Opus finding: no Claude reviewer runs on Opus in this lane. Record the round as
Step 2.3 says.

Write the cross-examiner's decisions to `<RUN_DIR>/r3-tiebreak.json`. Keep concessions and
outcomes for defended findings in `<RUN_DIR>/r3-decisions.json`. Both files use a `decisions`
list with an `id`, a `status` (`survivor` or `rejected`) and a `reason` for each entry.
Only the tiebreak file can settle a queued id. The script warns and ignores any entry for that
id in `r3-decisions.json`. A queued id stays `unconfirmed` with outcome
`pending` until that file has its decision. Re-run the T2 `synthesize.py` command with
`--decisions "<RUN_DIR>/r3-decisions.json"` and `--tiebreak "<RUN_DIR>/r3-tiebreak.json"`, so `report.json`
and `report.md` carry the outcome before T4 picks the survivors. Never edit `report.json` by
hand: Step 2.5, the re-check and any replay scoring read it.

### T4 Fix

Only with `RUN_CODE=yes` (SKILL.md Phase 0a). In report-only mode, skip T4 and T5: no implementer <!-- gate: run-code -->
is dispatched. Write the report with the survivors unfixed; its first line is
`Not signed off: report only (<PR_AUTHOR>'s change, no code run)`.

**Read `./references/step-2-5-fix-and-finalize.md` and `./references/step-2-6-recheck.md` now.**

One fix wave for all survivors (`RUN_CODE=yes` only), as Step 2.5 says: check cites first, then one <!-- gate: run-code -->
implementer sub-agent on `model: "sonnet"`. Never give the fixes to the adversary's model (Codex, or Gemini on the
fallback path), even through a code-change tool such as `cx`: its re-check in T5 is the sign-off,
and it must not sign off its own fixes. With Codex as the adversary, the dispatch carries the
`cx-declined: codex-adversary:` line from `./references/dispatch-contract.md`. This lane never puts the
implementer on Opus unless the user asks for it; Step 2.5's security-gate exception does not apply here, because the adversary
re-checks every fix in T5. Verify the fixes in your own context, as Step 2.5 says, and record
`phase2-fix`. Right after that record, set `FIX_K` and `FIX_SHA` as Step 2.6 says.

### T5 Re-check and sign-off

**Read `./references/step-2-6-recheck.md` again if it is no longer in your context.**

The adversary re-checks the fix range `REVIEWED_SHA..FIX_SHA` with `--prior`, until
the `next` call prints `stop cap` (cap `RECHECK_CAP`: `--recheck-cap N`, 1 to 6, default 3; SKILL.md checks it
before Phase 0). Step 2.6's `next` call to recheck_cap.py is the only cap check, with Codex and with
Gemini. Use `FIX_K` and `FIX_SHA` from T4, work out `ID_START` again before each call,
and add 1 to `RECHECK_ROUND` on each pass. With Codex, run Step 2.6 as written, including its
exit-code rules. With Gemini, T6 gives the command. Apply the
[budget-denial rule](gemini-call-budget.md) before any re-check failure or loop decision.
The re-check is the sign-off:

- When `summary.guard_tiebreak.pending` is non-empty, the first line is
  `Not signed off: guard tiebreak not run (<ids>)`. The "Reached T3 through the confirm-rate guard"
  section of `report.md` names every queued id and its outcome.
- With no guard tiebreak pending, clean means signed off: every finding the adversary can check
  is `resolved`, `unchecked=0`, and there are no new survivors. A `resolved` re-check with no reason is not evidence: `recheck` counts
  it as unchecked and lists it in `pr-audit: no_reason=` (#388). Re-check those once more; if the
  adversary again gives no reason, the first line is `Not signed off: re-check gave no reasons`. The final report names the sign-off model (Codex or Gemini) and the
  `FIX_SHA` it checked.
- A fired confirm-rate guard goes on the report's first line. Step 2.4's `synthesize.py` appends a
  line to `<RUN_DIR>/guard-log.jsonl` each time a guard fires, and never clears it, so a later T2
  pass over a few new findings cannot hide an earlier one. When that file has a line, put
  `(confirm-rate guard fired in T2: <direction> <confirm_rate> over <judged>)` next to the sign-off
  on the first line, once per direction (#388).
- New findings go back through T2 to T4, for those findings only. Then re-check the new fix range.
- At the cap (`stop cap`), the open items go to the user. The run is not signed off: the report's
  first line says `Not signed off: re-check cap reached (<RECHECK_CAP> rounds)`.
- Two re-check rounds in a row that each find a defect caused by the previous fix, in the same
  rule or subsystem: stop patching that rule and propose a redesign, as
  `./references/redesign-stop.md` says, at any cap (`stop redesign`). The report's first line says
  `Not signed off: redesign needed (<rule>)`.
- A run that is not signed off prints an `Unsigned reason:` line under the first line (SKILL.md,
  Final report).

The Claude reviewers do not run again in rounds 2+. There is one exception: a re-check finding that
changes the design, or touches the guard behind a Critical. For that, run T1's two reviewers once
more on the fix range.

### T6 Fallbacks

Each fallback names a step whose reference you should read again if it is no longer in your context.

- **Gemini is the selected adversary.** With `ADVERSARY=gemini`, either forced or selected
  automatically when Codex is unavailable at the start, Gemini does every adversary job in T1 to
  T5. For T5, run Step 2.6's `scope-prior` and diff commands first. Then run:

```bash
REVIEW_RUN_ID="<USAGE_RUN_ID>" REVIEW_GEMINI_MAX_CALLS="<REVIEW_GEMINI_MAX_CALLS>" \
  "<SCRIPTS_DIR>/gemini-review.sh" --mode find --prior "<RUN_DIR>/prior-<FIX_K>.json" --id-start "<ID_START>" --diff "<RUN_DIR>/fix-range-<FIX_K>.diff" --timeout 540 --out "<RUN_DIR>/recheck-<K>.json"
```

  Apply the [budget-denial rule](gemini-call-budget.md) first and leave the remaining threads open
  on that terminal branch. Exit 4 (`SECRET_SUSPECTED`) follows Step 2.1. On any other exit 3 or on
  exit 1, stop, leave the threads open and name the failure. The report's first line says
  `Not signed off: re-check stopped (Gemini exit <n>)`. On exit 0, build and post the record with
  `python3 "<SCRIPTS_DIR>/pr-audit.py" recheck --adversary gemini --prior "<RUN_DIR>/round-<FIX_K>.json" --run-dir "<RUN_DIR>" --rechecks "<RUN_DIR>/recheck-<K>.json" --round "<K>" --head-sha "<FIX_SHA>" --out "<RUN_DIR>/round-<K>.json"`.
  Gemini closes resolved threads for findings with `origin` `gemini` or `claude`, the way a Codex
  re-check closes Codex's and Claude's. It never closes a Codex finding: those threads stay open for
  a person to resolve; list them in the final report. A clean Gemini re-check (no new survivors,
  `unchecked=0`, every in-scope finding resolved with a reason) is a sign-off, and the report names Gemini.
- **Codex becomes unavailable during the re-check.** Stop the re-check loop at once, as Step 2.6
  says for any other exit 3, and leave the remaining threads open. Do not retry, and do not switch
  to Gemini mid-loop; the one exception is Step 2.6's own `ADVERSARY_REFUSED:` sweep. If that sweep
  hits the Gemini [budget-denial rule](gemini-call-budget.md), it takes precedence over the Codex
  refusal outcome. For Codex unavailability, post the round summary and tell the user. The run is
  not signed off: the report's first line says `Not signed
  off: Codex unavailable during the re-check (<reason>)`.
- **No cross-model reviewer.** Follow Step 2.0's Claude-only path (the user is asked first). Run T1
  without the finder; `review:cross-examiner` judges the Claude findings; fix as T4 says; there is
  no re-check. The report's first line says `Not signed off: no cross-model pass (<reason>)`, with
  the reason (quota, login or timeout). Never call this run signed off.
