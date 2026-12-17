# Gemini Call Budget Implementation Plan

**Goal:** Enforce #478's user-approved Gemini invocation limit across a review run.

**Architecture:** Reserve each call at the shared Gemini launcher before starting the CLI. Keep consumption state separate from the usage log, which records completed invocations.

**Tech Stack:** Bash, Python 3.9 standard library, pytest.

**Spec:** docs/superpowers/specs/2026-12-17-gemini-call-budget-design.md

## Constraints

Use stubbed Gemini only. No paid calls. One implementation pass and Claude cross-examination. Preserve the sandbox, timeout handling and existing usage fields.

## Failure modes and review focus

- Fail-open paths: unreadable or malformed reservation state must stop a capped call before spawn. Test a damaged ledger.
- Exit codes: budget denial is exit 3 with the exact message. A nonzero CLI exit remains a logged invocation. Check both with the stub.
- Date boundaries: a run ID keeps its reservations across midnight. No calendar reset.
- Doc counts: estimate one call each for finder, judge and re-check, plus a possible retry per script invocation and an optional probe. Verify the docs distinguish expected from maximum calls.
- Broken Markdown: run review's doc tests on the updated instructions and shell examples.
- Unrelated changes: inspect changed paths and leave existing review flows and output contracts intact.
- Inputs: the approved decimal cap and stable run ID come from the caller. A private per-run file holds reservations. The existing JSONL remains usage evidence. Test zero, malformed caps, missing IDs, and stale or missing usage JSONL.
- Bypass routes: count all Gemini CLI invocations including direct launcher calls, failures, retries and probes. Exclude only local checks, denied attempts and a spawn proved absent. Test concurrent last-slot attempts, a forced parse retry and a probe sharing a one-call run with the reviewer. Fail closed on interrupted reservations with unknown launch status.
- Principles: boundary-discipline puts the guard at launch, model-the-domain separates reservations from usage, and explain-the-number compares rows with independent stub starts.

## Task 1: Enforce the shared budget

Delegate: codex — the launch boundary and stub tests form one change with a local check.

Files: gemini_budget.py, gemini-launch.sh, gemini-review.sh, run_bounded.py, and test_gemini_review.py in plugins/review/skills/adversarial/scripts.

- [ ] Add stub tests for a one-call malformed retry, shared cap across commands, concurrent last slot, zero, invalid cap, and usage row counts.
- [ ] Run the new cases against current code to verify the missing cap.
- [ ] Implement REVIEW_GEMINI_MAX_CALLS with REVIEW_RUN_ID at the launcher and --max-calls N for a standalone review. Use private locked durable reservations and preserve existing usage logging. Propagate exit 3 and ADVERSARY_UNAVAILABLE: call budget reached on exhaustion.
- [ ] Run python3 -m pytest -q plugins/review/skills/adversarial/scripts/test_gemini_review.py.

## Task 2: Add an explicit counted liveness probe

Delegate: codex — one launcher caller and its tests, with no workflow changes.

- [ ] Add a stub test that uses pick-adversary.sh --live-check --pr N under the same run ID and cap as a review, asserting one tagged probe row and denial of the next attempt.
- [ ] Run the probe test to prove it fails before the change.
- [ ] Route the opt-in probe through gemini-launch.sh. Keep default selection local. Use existing usage metadata with mode probe.
- [ ] Run the stub suite including the probe tests.

## Task 3: Wire the cap into review instructions

Delegate: codex — scoped Markdown changes checked by existing documentation tests.

- [ ] Inspect deep and adversarial invocation paths, including direct fallback and re-check. Cover them with a doc contract test for the shared run ID and cap.
- [ ] Describe the expected call counts before approval and apply the same cap on every Gemini path. Preserve the run ID on an approved increase. Stop with Not signed off: call budget, before retry or fallback.
- [ ] Run python3 -m pytest -q plugins/review/skills/adversarial/scripts/test_skill_docs.py and validate the review plugin.
