# Re-check cap and the unsigned reason

Read this for `--recheck-cap N`, for the Step 2.6 and T5 loop decision, and when the final report
is not signed off. The script is `<SCRIPTS_DIR>/recheck_cap.py` (#440).

## The flag

- `--recheck-cap N` caps the adversary re-check rounds in Step 2.6 and T5. `N` is a whole number
  from 1 to 6, written as one digit: `05`, ` 5`, `+5` and `5.0` are usage errors.
- Without the flag the cap is 3, as before, so a caller that does not pass it sees no change.
  `--recheck-cap` with no value after it is a usage error, not the default: do not run `parse`
  for it; stop as for exit 2 below.
- Check it before Phase 0, with the `--lane` check:
  `python3 "<SCRIPTS_DIR>/recheck_cap.py" parse <N>`, with no `<N>` only when the flag is absent.
  Exit 0 prints `RECHECK_CAP=<N>`: note it once, like `RUN_ID`, and write it as a literal into
  every `next` call. Exit 2 is a usage error: stop, print the Arguments block, and run nothing.
- It sets only the re-check cap. Phase 1's `--max-rounds` is separate. With `--phase1-only`, or
  with no adversary re-check (Gemini or Claude-only in the legacy lane), it has no effect.

## The loop decision

`RECHECK_ROUND` starts at 0. After a non-clean round, add 1 before running the cap check, so the
first `next` call passes 1. Run
`python3 "<SCRIPTS_DIR>/recheck_cap.py" next --round <RECHECK_ROUND> --cap <RECHECK_CAP>`. Add
`--redesign-tripped` when `./redesign-stop.md` tripped this round. It prints one word pair:

| Output | Meaning |
|--------|---------|
| `continue` | Loop back to step 1 |
| `stop redesign` | The redesign stop ends the loop, at any cap; it wins over the cap |
| `stop cap` | `RECHECK_ROUND` reached `RECHECK_CAP` |

This is the only cap check. Never compare the numbers by hand. Exit 2 means a bad `--round` or
`--cap`: stop and report it.

## First lines when Step 2.6 or T5 ends without a sign-off

Apply the Gemini [budget-denial rule](gemini-call-budget.md) before selecting any other outcome,
including when Gemini was called because Codex refused.

| How it ended | First line |
|--------------|------------|
| `stop cap` | `Not signed off: re-check cap reached (<RECHECK_CAP> rounds)` |
| `stop redesign` | `Not signed off: redesign needed (<rule>)` |
| `codex-review.sh` exit 3, `ADVERSARY_UNAVAILABLE:` | `Not signed off: Codex unavailable during the re-check (<reason>)` |
| Gemini [budget-denial rule](gemini-call-budget.md), including during a sweep | `Not signed off: call budget` |
| `codex-review.sh` exit 3, `ADVERSARY_REFUSED:` (with or without a Gemini sweep outside the budget-denial rule) | `Not signed off: Codex refused the re-check` |
| `codex-review.sh` exit 1, `pr-audit.py` exit 2, or a Gemini re-check exit 1 or exit 3 outside the budget-denial rule | `Not signed off: re-check stopped (<what stopped it>)` |

## The unsigned reason

When the report's first line starts with `Not signed off:`, write that line with the Write tool
to `<RUN_DIR>/first-line.txt` (never `echo` it: it can hold reviewer text) and run
`python3 "<SCRIPTS_DIR>/recheck_cap.py" reason < "<RUN_DIR>/first-line.txt"`. Print its output as the second line,
unchanged. Callers such as `/ship-issue` read it. It prints `Unsigned reason: <token>`:

| Token | First line starts with |
|-------|------------------------|
| `cap` | `Not signed off: re-check cap reached` |
| `claude-only` | `Not signed off: no cross-model pass` |
| `stopped` | `Not signed off: redesign needed`, `Codex unavailable during the re-check`, `Codex refused the re-check` or `re-check stopped` |
| `other` | any other `Not signed off:` line, including `call budget`, `report only` and `re-check gave no reasons` |

A signed-off first line gets no reason line: `reason` prints nothing and exits 3.
