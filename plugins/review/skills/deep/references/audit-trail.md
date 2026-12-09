# Audit trail — one record per round

Every round of Phase 1 and Phase 2 is saved on the PR (or, with no PR, in the local report file) by
the `adversarial` skill's `scripts/pr-audit.py`. You write one JSON record per round; the
script posts it. Never post comments by hand.

## Contents

- Setup (Phase 0)
- After each round
- What goes in each record

## Setup (Phase 0)

The Bash tool keeps no shell variables between calls, so nothing below is a shell variable. Each
command shows a value as `<NAME>`; replace it with the real value before you run the command.
`<SCRIPTS_DIR>` is the scripts directory that `SKILL.md` names (`skills/adversarial/scripts` in
this plugin). This file is read as plain text, so `SKILL.md` gives you its full path.

Run this once. It prints the run id, then the run directory:

```bash
echo "dr-$(date +%Y%m%d-%H%M%S)-$$"
mktemp -d
```

Keep these values in your notes for the whole run:

- `RUN_ID`: the first printed line.
- `RUN_DIR`: the second printed line.
- `K`: the round counter, shared by both phases. It starts at 0.
- `PREV_HEAD`: the previous round's head SHA as JSON. It starts as `null`.
- `PR`: the PR number in PR mode; none in local mode.
- `NO_POST`: true when the user asked not to post to the PR.

## After each round

1. Add 1 to `K`. Head SHA: `gh pr view "<PR>" --json headRefOid -q .headRefOid` in PR mode,
   `git rev-parse HEAD` otherwise.
2. Write `<RUN_DIR>/round-<K>.json`:

```json
{
  "schema": "audit-round/v1", "run_id": "<RUN_ID>", "skill": "deep",
  "phase": "phase1 | phase2-r1 | phase2-r2 | phase2-r3 | phase2-fix | phase2-recheck",
  "round": <K>, "adversary": "gemini | codex | claude-only",
  "head_sha": "<40 hex>", "prev_head_sha": <PREV_HEAD>,
  "findings": [{
    "id": "R-001", "origin": "claude | gemini | codex",
    "path": "src/a.py or null", "line": 41,
    "severity": "critical | important | minor", "category": "bug",
    "title": "...", "rationale": "...",
    "status": "survivor | rejected | unconfirmed",
    "claude_confirmed": true | false,
    "events": [ only THIS round's events, in order ]
  }]
}
```

   Events: `{"by": "claude|gemini|codex", "kind": "verdict", "verdict": "confirm|refute", "text": "..."}`,
   `{"by": ..., "kind": "counter", "text": "..."}`,
   `{"by": ..., "kind": "resolution", "resolution": "fixed|pushback|deferred", "sha": "<40 hex, only once committed>", "text": "..."}`,
   `{"by": ..., "kind": "recheck", "result": "resolved|partly|missed", "text": "..."}`.

   `claude_confirmed`: for a finding raised by an adversary (`origin` is `codex` or `gemini`) that
   Claude confirmed, set `"claude_confirmed": true` in that round's record and in every later
   record you write by hand for that finding (`phase2-r3`, `phase2-fix`). Claude confirmed it when
   its R2 verdict was `confirm`, or when it became a survivor in R3 because Claude backed down. On a
   PR you did not write, a record without the flag withholds the adversary's text, because a
   `phase2-fix` record holds only resolution events. Everywhere else leave the key out or set it to
   `false`. Never set it on a finding Claude did not confirm. The `recheck` mode of `pr-audit.py`
   carries it forward, so do not add it to a re-check record by hand.

3. Post it. In PR mode, unless `NO_POST` is true:

```bash
python3 "<SCRIPTS_DIR>/pr-audit.py" post --pr "<PR>" --record "<RUN_DIR>/round-<K>.json"
```

   In local mode, or when `NO_POST` is true, write it to the local file instead:

```bash
b=$(git branch --show-current | tr / -); [ -n "$b" ] || { echo "detached HEAD: pass --out with a file name you choose" >&2; false; } && python3 "<SCRIPTS_DIR>/pr-audit.py" local --record "<RUN_DIR>/round-<K>.json" --out "./$b.adversarial-review.md"
```

   Run it as one command: the shell works out the branch name, so you never type it. A branch
   name is untrusted text (git allows backticks and `;` in it). The `./` keeps a name that starts
   with `-` from being read as an option.

   pr-audit.py only trusts markers in comments written by the logged-in `gh` user, so post with
   the same account every round.

   `post` waits at least 1 s between writes, and the gap holds across every `pr-audit.py` on the
   machine, so parallel review runs on one account do not burst. By default, a run retries once
   after GitHub's requested wait or a 300 s back-off, and stops writing if it hits another rate
   limit or the wait would exceed its 360 s budget. A round takes about one second per comment, so run
   `post` in the foreground with the Bash tool's `timeout` set to 600000 ms. The default 120 s
   can kill it during a back-off. `post` also stops writing 540 s after it starts, so it reports
   before the Bash tool's 600 s cap; a rerun later posts only what is missing. The 1 s gap spaces
   `pr-audit.py`'s own writes. GitHub counts all of the account's activity, and some endpoints
   have lower limits, so the limit can still be hit (and the hourly one, about 500 content
   writes an hour, is not covered at all). Then `post` waits or stops. The settings are in the
   table below.

4. Set `PREV_HEAD` to this round's head SHA, as a JSON string (for example `"abc123..."`).

Exit codes:

- 0: everything was posted.
- 1: the trail is incomplete. Some posts failed (listed on stderr), or `gh` is unusable or the PR
  cannot be read. `post` writes a local file only when `--fallback-out` is given — without it the
  failure is only reported (pass `--fallback-out` to keep a copy), and the `local` subcommand is
  the documented way to write the trail by hand. Note it for the final report and carry on.
  Rerunning the same command later posts only what is missing and updates the summary. When
  stderr says `hit GitHub's rate limit`, rerun it after the review ends, not at once. When it says
  `reached PR_AUDIT_RUN_LIMIT`, the run only ran out of time: rerun it now.
- 2: the record is invalid, or a `PR_AUDIT_*` setting is invalid: a number below 0 or not a
  number, a `PR_AUDIT_RETRIES` that is not a whole number, or an empty `PR_AUDIT_STATE_DIR`. Fix
  it and rerun.
- 3: pr-audit.py crashed. Some posts may already be on the PR, so the trail may be partial.
  Note its one-line error for the final report and carry on.

A posting failure never stops the review.

Write pacing settings (environment variables, read by `post`):

| Variable | Default | Meaning |
|---|---|---|
| `PR_AUDIT_WRITE_GAP` | `1.0` | Minimum seconds between writes; `0` turns the gap off |
| `PR_AUDIT_RETRIES` | `1` | Rate-limit retries per run (0 or 1) |
| `PR_AUDIT_BACKOFF_BASE` | `300` | First back-off in seconds when GitHub gives no wait time |
| `PR_AUDIT_BACKOFF_CAP` | `600` | Longest computed back-off; a wait GitHub names (`Retry-After`) is used in full |
| `PR_AUDIT_RETRY_BUDGET` | `360` | Total seconds one run may wait on rate limits; waiting on another run's shared cooldown counts too |
| `PR_AUDIT_RUN_LIMIT` | `540` | Seconds after which one run starts no more writes and does not wait for one; `0` turns the limit off |
| `PR_AUDIT_STATE_DIR` | `~/.cache/pr-audit` | Shared pacing state; a different dir opts out of sharing |

The gap is shared per machine. Sessions on two machines posting as one account are not paced
against each other.

## What goes in each record

| Round | Findings to include | Events |
|---|---|---|
| Phase 1, each round | every actionable finding raised this round, ids `R-001…` continuing across rounds; plus earlier findings being re-checked; `adversary: claude-only` | `resolution` for each fix or pushback (`fixed` has no `sha` until the Phase 1 commit); `recheck` by the re-reviewer for findings fixed last round |
| Phase 2 R1 | all Claude (`C-`) and adversary (`G-`/`X-`) findings, `status: unconfirmed` | none |
| Phase 2 R2 | every judged finding; confirmed findings get `status: survivor`, refuted ones keep `status: unconfirmed` — a refute's final status is decided in R3, not here | `verdict` by the judging model |
| Phase 2 R3 | every R2-refuted finding | For contested findings, record `counter` then `verdict`: `survivor` if the refuter backed down, `rejected` if the origin gave up. Every other R2-refuted finding gets `rejected`. |
| Phase 2 fix | survivors | `resolution` with the Phase 2 commit `sha` |
| Phase 2 re-check (Codex; Gemini in the tiered lane) | every finding from the last `phase2-fix` record, plus the re-checking model's new findings | Built by the `recheck` mode of `pr-audit.py`, never by hand: one `recheck` event by the re-checking model (`codex`, or `gemini` with `--adversary gemini`) on each re-checked finding; a finding the re-checking model did not re-check is carried over unchanged with no events (its thread stays open); new findings get `status: unconfirmed` and no events |

A `rejected` finding's thread is resolved at once. So a finding refuted in R2 keeps
`status: unconfirmed` in the phase2-r2 record, even though its refute `verdict` is recorded there.
Writing `rejected` in R2 would close the thread before the R3 counter round runs. A contested
refutation could then flip the finding back to `survivor` after its thread was closed.

A fixed finding's thread stays open until the latest `recheck` event on it in the record says
`resolved` and was made by the record's `adversary` (with `claude-only`, any model's re-check
counts). Phase 1 records use `"adversary": "claude-only"`, so the Claude re-reviewer's re-check can
resolve a Phase 1 thread. Phase 2 records use the Phase 2 adversary: `codex`, `gemini`, or
`claude-only` when Step 2.0 degrades. With `gemini` or `codex`, only that model's re-check resolves
a Phase 2 thread.

With Codex, Step 2.6 re-checks every fix. Build that record with the `recheck` mode of `pr-audit.py`:

```bash
python3 "<SCRIPTS_DIR>/pr-audit.py" recheck --prior "<RUN_DIR>/round-<FIX_K>.json" --rechecks "<RUN_DIR>/recheck-<K>.json" \
  --round "<K>" --head-sha "<FIX_SHA>" --out "<RUN_DIR>/round-<K>.json"
```

`--prior` is the last `phase2-fix` record. `--rechecks` is the output of a `codex-review.sh` run
with `--mode find --prior`. The record takes `run_id`, `skill` and `adversary` from the prior record, and its
`prev_head_sha` is the prior head. An earlier finding Codex did not re-check is carried over
unchanged with no events, and stderr reports `unchecked=<N> (<ids>)`. The exit is still 0, so read
that line: Step 2.6 counts those findings as not resolved. Exit 2 means the inputs do not make a valid record, or
`--out` could not be written; a new finding that reuses an earlier id is one cause (rerun
`codex-review.sh` with a higher `--id-start`). Once `recheck` writes `<RUN_DIR>/round-<K>.json` (exit 0), you post it exactly as in
"After each round" step 3 above, so a posting failure there (or a `pr-audit.py` crash) follows the
generic Exit codes section above (0/1/3) — `recheck`'s own exit 2 covers only the record-building
step itself. When Codex refused the re-check (`ADVERSARY_REFUSED:`) and Gemini swept the fix range
(Step 2.6), pass `--gemini-sweep` and the Gemini output as `--rechecks`: every earlier finding
(Codex's and Claude's) is carried over unchanged with no events, so no thread closes, and Gemini's
findings are added with `origin` `gemini` and `status` `unconfirmed` (a severity outside
critical/important/minor is mapped as in `record`). In the legacy lane, with Gemini or Claude-only there is no re-check round, so fixed Phase 2 threads stay
open. The tiered lane adds a Gemini re-check (the `recheck` mode of `pr-audit.py` with `--adversary gemini`): it closes
resolved Gemini and Claude findings, never Codex's, so a Codex thread stays open. On repos that require conversation resolution before merge, resolve those threads by hand
after checking the fix.
