# Gemini call budget for #478

The caller supplies the approved cap through REVIEW_GEMINI_MAX_CALLS and keeps the same REVIEW_RUN_ID across find, judge, re-check and any probe. A standalone invocation can use --max-calls. A cap of zero permits no Gemini call. The review workflow discloses its expected calls and retries before asking for a cap.

## Approaches

- A retry switch limits a single shell invocation. The approved limit spans several commands and their retries.
- Counting completed JSONL rows reuses the current log. Concurrent callers can both see one slot left, and a killed launcher can lose a row after spending the call.
- Use a private reservation immediately before the shared launcher starts Gemini. Reserve under a lock for the run and keep the reservation durable. Use the existing usage log for one row per started invocation, with outcome and model metadata. Release a reservation only if the runner establishes that the CLI failed to start. An interruption with unknown launch status keeps its slot.

## Workflow and evidence

Use the same launch boundary for direct review fallback calls and any explicit liveness probe. Keep the default adversary selection check local. Budget exhaustion exits 3 with the agreed message and stops the review lane before retry or fallback. A higher cap needs new approval and keeps earlier usage under the same run ID.

Use stub Gemini processes to verify the cap across commands, a malformed-output retry, parallel attempts at the last slot, probe metadata, failed calls, and a denied call with no usage row. Check that an interrupted call cannot give its slot back while a call may have started.
