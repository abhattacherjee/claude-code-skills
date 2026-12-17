# Step 2.6 — Adversary re-check rounds (Codex only)

This reference is read from review:deep's SKILL.md at T4 and T5 in the tiered lane and at the re-check step in the legacy lane.

### Step 2.6 — Adversary re-check rounds (Codex only)

With `ADVERSARY=codex`, Codex checks each fix itself, so fixed Phase 2 threads can close. Right
after writing the `phase2-fix` record, note these values and write them into the commands below:

- `FIX_K`: the `phase2-fix` record's own round number (`K` at that moment).
- `FIX_SHA`: that record's `head_sha`, the commit its resolution events point to.
- `REVIEWED_SHA`: the head the Phase 2 R1 diff was taken from.
- `BASE_REF`: in PR mode the `BASE_REF=` line from Phase 0a; in local mode the Phase 0 base (for example `origin/develop`).
- `RECHECK_ROUND`: re-check rounds run so far. It starts at 0 and is capped at `RECHECK_CAP` (`--recheck-cap`, default 3; step 4).
- `ID_START`: the highest finding number used anywhere in this run so far (Codex's, Claude's and
  Gemini's) + 1, worked out again before each `--id-start`, so a new id never reuses a dropped one.

1. Build the scoped prior:
   `python3 "<SCRIPTS_DIR>/pr-audit.py" scope-prior --record "<RUN_DIR>/round-<FIX_K>.json" --run-dir "<RUN_DIR>" --out "<RUN_DIR>/prior-<FIX_K>.json"`.
   It reads the `round-<digits>.json` history and prints `pr-audit: scope=<n> (<ids>) out=<m>`
   on stderr. A bad or duplicate history record gives exit 2.
   On exit 2, stop and report the exact stderr message as in step 3.
   Then run
   `git -c color.ui=never diff --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ <REVIEWED_SHA>..<FIX_SHA> > "<RUN_DIR>/fix-range-<FIX_K>.diff"`
   — only the changes made since the reviewed head. The flags keep the user's git config (color,
   prefixes, an external diff tool, a textconv filter) out of what is scanned and sent.
2. Add 1 to `K`, then
   `"<SCRIPTS_DIR>/codex-review.sh" --diff "<RUN_DIR>/fix-range-<FIX_K>.diff" --mode find --prior "<RUN_DIR>/prior-<FIX_K>.json" --id-start <ID_START> --timeout 540 --out "<RUN_DIR>/recheck-<K>.json"`.
   The scoped prior holds only this wave's fixes and any survivor or earlier fix still waiting
   for a verified re-check. Earlier fixes already verified as resolved and rejected findings
   that were never fixed stay out, so Codex cannot mark them `missed` (#458). Never reuse a
   `--round` value, here or anywhere else in the run; `K` only ever increases.
   - **Exit 4** (`SECRET_SUSPECTED`): as in Step 2.1. Ask the user; rerun with
     `--allow-secret-match` only on a yes. Never switch to Gemini or Claude-only.
   - **Exit 3 and a stderr line that starts with `ADVERSARY_REFUSED:`** (other lines can come
     first): Codex refused the content. A Gemini sweep never closes a Codex thread; it only looks
     for new defects. With `ADVERSARY_FLAG=codex` or `GEMINI_AUTHED` not `yes`, stop as for any
     other exit 3 (next bullet) and name the refusal in the round summary. In auto mode (no
     `ADVERSARY_FLAG`) with `GEMINI_AUTHED=yes`, sweep once:

     (a) Run:

     ```bash
     REVIEW_RUN_ID="<USAGE_RUN_ID>" REVIEW_GEMINI_MAX_CALLS="<REVIEW_GEMINI_MAX_CALLS>" \
       "<SCRIPTS_DIR>/gemini-review.sh" --diff "<RUN_DIR>/fix-range-<FIX_K>.diff" --mode find --id-start "<ID_START>" --timeout 540 --out "<RUN_DIR>/recheck-<K>-gemini.json"
     ```

     Apply the Gemini [budget-denial rule](gemini-call-budget.md) first, before generic stderr or
     exit 3 handling and before reporting the Codex refusal outcome. On that branch, leave the
     remaining threads open and end the review before (b).
     (exit 4: as in Step 2.1; any other exit 3 or exit 1: stop, threads open, name both failures).
     (b) In place of step 3's command, run and post (exit 2: as in step 3)
     `python3 "<SCRIPTS_DIR>/pr-audit.py" recheck --gemini-sweep --prior "<RUN_DIR>/round-<FIX_K>.json" --rechecks "<RUN_DIR>/recheck-<K>-gemini.json" --round "<K>" --head-sha "<FIX_SHA>" --out "<RUN_DIR>/round-<K>.json"`.
     Every earlier finding (Codex's and Claude's) stays open, and the `G-` findings are added
     `unconfirmed`. In the round summary mark each earlier finding "Codex refused the re-check; not
     closed". (c) Judge the `G-` findings, check cites and fix the survivors as step 4 says. (d) Then
     **end Step 2.6**: skip step 4's unchecked rule and every "repeat from 1". There is no second
     Codex call and no second sweep, and the next fix gets no Codex re-check.
   - **Any other exit 3** (`ADVERSARY_UNAVAILABLE:`): Codex became unavailable mid-loop (auth
     expiry, quota, a tripped isolation canary). Stop the re-check loop at once: do not retry, and
     do not fall back to Gemini or Claude-only, because only `codex`'s own re-check closes a Codex
     thread (./references/audit-trail.md). Leave the remaining threads open, post the round summary
     noting Codex became unavailable, and tell the user.
   - **Exit 1**: `codex-review.sh` could not use its inputs (a missing `--prior` or `--diff` file)
     or write `--out`. Stop the re-check loop as for exit 3, without guessed flags, and
     leave the remaining threads open; note the exact stderr message in the round summary and tell the user.
3. `python3 "<SCRIPTS_DIR>/pr-audit.py" recheck --prior "<RUN_DIR>/round-<FIX_K>.json" --run-dir "<RUN_DIR>" --rechecks "<RUN_DIR>/recheck-<K>.json" --round "<K>" --head-sha "<FIX_SHA>" --out "<RUN_DIR>/round-<K>.json"`,
   then post it as in ./references/audit-trail.md. A `resolved` re-check closes its thread.
   - **Exit 2** means the re-check inputs don't make a valid record (see
     ./references/audit-trail.md for the causes). Stop, report the exact stderr message to the
     user, and leave the remaining threads open — do not retry with guessed flags.
4. After a Gemini sweep (step 2), use only this step's judging and cites check, and never repeat from 1.
   Read the `pr-audit: unchecked=<N> (<ids>)` line that `recheck` prints on stderr. Each id in it
   is a finding Codex gave no re-check for, or marked `resolved` with no reason (also listed in `pr-audit: no_reason=`).
   `recheck` carries it into the record unchanged with no events, so its thread stays open. Count every unchecked finding as not resolved.
   Ids in `out_of_scope=` are outside this wave and count as neither unchecked nor resolved.
   `partly` or `missed`: set `REVIEWED_SHA` to the value of `FIX_SHA`, then fix again (Step 2.5) — this keeps the
   next fix range to only what changed since *this* re-check, not every earlier fix stacked
   together. Step 2.5 writes a new `phase2-fix` record; set `FIX_K` to its round and `FIX_SHA` to
   its `head_sha`, then repeat from 1. New findings in the re-check record: judge them with the
   cross-examiner (Step 2.2, results file `<RUN_DIR>/r2-claude-verdicts-recheck-<K>.json`), fix the survivors (Step 2.5) the same way, and repeat from 1.
   Before either fix, check cites against the whole change, so a `missed` finding in a file the
   last fix did not touch still passes:
   `git -c color.ui=never diff --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ <BASE_REF>...<FIX_SHA> > "<RUN_DIR>/cites-<K>.diff"`, then
   `python3 "<SCRIPTS_DIR>/check-cites.py" --diff "<RUN_DIR>/cites-<K>.diff" --findings "<RUN_DIR>/round-<K>.json" --status survivor`,
   plus `--id <ID>` for each new finding the cross-examiner confirmed (its record still says
   `unconfirmed`). Exit codes as in Step 2.5.
   Unchecked findings with nothing else to fix: do not fix again; repeat from 1 with the same
   `FIX_K`, `FIX_SHA` and `REVIEWED_SHA`, so Codex re-checks the same fix range.
   Stop when the re-check round is clean (every in-scope finding `resolved`, `unchecked=0` and no new
   survivors). Otherwise, first add 1 to `RECHECK_ROUND` so the first call passes round 1. Then
   apply `./references/redesign-stop.md`, then run the only cap check (never compare by hand) using
   `python3 "<SCRIPTS_DIR>/recheck_cap.py" next --round <RECHECK_ROUND> --cap <RECHECK_CAP>`,
   with `--redesign-tripped` when that rule tripped. `continue`: repeat from 1. `stop redesign` or
   `stop cap` (separate from Phase 1's `--max-rounds`): surface what is left to the user, naming each
   finding still unchecked as one Codex never re-checked. First lines: `./references/recheck-cap.md`.

With Gemini or Claude-only there is no re-check round (the tiered lane adds a Gemini one; see T5 and T6): check fixed Phase 2 findings yourself.
