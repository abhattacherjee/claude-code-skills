# Step 2.3 — R3: counter-round (the "let the primary counter" round)

This reference is read from review:deep's SKILL.md at T3 in the tiered lane and at R3 in the legacy lane.

### Step 2.3 — R3: counter-round (the "let the primary counter" round)

This is what makes it >=3 rounds and forces genuine convergence rather than a stalemate:
- For each finding the opponent **refuted**, send it back to the originator to **concede or
  defend**, grounded in source. Feed the refuter's reason and the relevant current file facts.
  - With Codex as the originator, use the script:
    `"<SCRIPTS_DIR>/codex-review.sh" --diff <DIFF> --mode counter --findings <refuted-X.json> --timeout 540 --out "<RUN_DIR>/r3-codex-counters.json"`.
    Each finding in `<refuted-X.json>` carries Claude's refutation in `kill_reason`. It returns
    `{"counters":[{"id","position":"concede|defend","reason"}]}`.
  - For Claude findings that Codex refuted, write Claude's defence into each finding's `rationale`
    and ask Codex again with `--mode judge`. A Claude agent dispatched to concede or defend
    follows the contract (`./references/dispatch-contract.md`; `<RUN_DIR>/r3-claude-counters.json`).
  - Exit 4 (`SECRET_SUSPECTED`) from either call: as in Step 2.1. Ask the user, rerun with
    `--allow-secret-match` only on a yes, and never switch adversary.
- **Settle factual disputes with direct evidence, not opinion.** If one model claims "X already
  exists / the catch is empty / the name has a space", run the actual `grep`/read and put the
  evidence in front of both. Evidence ends the dispute (in this skill's origin run, a `grep` of
  all check-name assignments settled a naming dispute and the primary conceded).
- A judgment-call disagreement (e.g. keep-vs-delete dead code) can be legitimately *defended* by
  either side on its real merits — if it stays split after evidence, escalate it to the user as an
  explicit decision rather than forcing a verdict.

Record the round (phase `phase2-r3`). For contested findings, record `counter` then `verdict`:
`survivor` if the refuter backed down, `rejected` if the origin gave up. Every other R2-refuted
finding gets `rejected`, with one exception. In the tiered lane with `--guard-tiebreak`, a finding
queued by the guard skips concede-or-defend and goes to the T3 tiebreak.

