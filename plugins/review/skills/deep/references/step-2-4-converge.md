# Step 2.4 — Converge (survivor rule)

This reference is read from review:deep's SKILL.md on the T0 light path and at T2 in the tiered lane and after R2 in the legacy lane.

### Step 2.4 — Converge (survivor rule)

| Finding origin | Survives when |
|---|---|
| Claude (C-NNN) | The adversary confirms (R2), or concedes its refutation (R3) |
| Adversary (X-NNN Codex, G-NNN Gemini) | Claude confirms (R2), or concedes its refutation (R3) |

- **Survivors** — both models agree -> fix them.
- **Unconfirmed** — opponent abstained -> report, fix at discretion.
- **Rejected** — opponent refuted and originator conceded -> record with reason; do not fix.

`synthesize.py` applies the R1 and R2 part of this rule. Run it once R2 is done:

```bash
"<SCRIPTS_DIR>/synthesize.py" \
  --adversary "<ADVERSARY>" \
  --claude-findings "<RUN_DIR>/r1-claude.json" \
  --adversary-findings "<RUN_DIR>/r1-<ADVERSARY>.json" \
  --adversary-verdicts "<RUN_DIR>/r2-<ADVERSARY>-verdicts.json" \
  --claude-verdicts "<RUN_DIR>/r2-claude-verdicts.json" \
  --md "<RUN_DIR>/report.md" \
  --json "<RUN_DIR>/report.json" --guard-log "<RUN_DIR>/guard-log.jsonl"
```

**Exit 5:** a verdicts file is malformed: no `verdicts` list, an entry with no usable or unknown
`id`, or no `confirm`/`refute` under its expected key. stderr says which (`found key 'verdict' on
X-002`). No report is written. You may rename a wrong key or delete an entry, which leaves its
finding unjudged. Otherwise ask the judge that wrote the file again; never set a verdict value yourself.

For the R3 outcomes, write `<RUN_DIR>/r3-decisions.json` from the `phase2-r3` record as `{"decisions":[{"id","status":"survivor|rejected","reason"}]}` (refuter backed down: `survivor`; origin gave up: `rejected`)
and re-run the command with `--decisions "<RUN_DIR>/r3-decisions.json"`. It prints the final counts. On exit 5, fix that file, never `report.json`. If no adversary model
is usable and you are doing the Claude-only self-cross-examination by hand, apply the whole rule
yourself and print the same counts.

Only the tiered lane adds `--guard-tiebreak` at T2 and `--tiebreak "<RUN_DIR>/r3-tiebreak.json"`
at T3, as `tiered-lane.md` describes.

