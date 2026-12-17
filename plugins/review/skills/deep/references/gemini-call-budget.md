# Gemini invocation and call budget

## Consent and expected calls

Before the first Gemini invocation, explain the expected calls and obtain the user's explicit
consent to use Gemini and approval of a total call cap. This applies when Gemini is forced, when
an auto switch selects it, and when the first use is a fallback or an explicit liveness probe.

- Standalone adversarial, deep legacy, and deep tiered full each expect two calls, one for find
  and one for judge. A tiered sign-off adds one call for the first re-check.
- Deep tiered light expects one find and one re-check if signing off. It skips the Gemini judge.
- A Codex refusal sweep costs one Gemini find call.

Explain extra spend separately. Count one call for each strict judge, further judge or re-check,
or alternate direct launcher fallback. Each wrapper invocation can make one additional call for a
parse retry inside the wrapper. Each optional liveness probe costs one call.

## Run ID and cap

Set `USAGE_RUN_ID` once. Use the caller's existing `REVIEW_RUN_ID` when provided. For a deep review
started by ship without one, use the ship start event ID. Otherwise use deep's `RUN_ID` from
[audit setup](audit-trail.md#setup-phase-0), or the unique `RUN_DIR` for standalone adversarial review.

Record the approved total as `REVIEW_GEMINI_MAX_CALLS` (zero permits no calls). Prefix every Gemini
command with `REVIEW_RUN_ID="<USAGE_RUN_ID>" REVIEW_GEMINI_MAX_CALLS="<REVIEW_GEMINI_MAX_CALLS>"`.
Use the same values for find, judge, strict judge, all re-checks, direct launcher fallback, probes,
and any auto switch. The wrapper's parse retry inherits both values. The Gemini call cap also
applies within the re-check round cap. Ask before higher spend. After an explicit increase to the
total cap, replace only the cap, using the original run ID and retaining all previous consumption.

## Selection and probes

Default adversary selection is local and uses no Gemini call. Leave the liveness probe off by
default. For an explicit liveness probe, use `<SCRIPTS_DIR>/pick-adversary.sh --live-check` with
the same environment and add `--pr <PR>` in PR mode. Here `<SCRIPTS_DIR>` is the adversarial
skill's scripts directory.

## Budget-denial outcome

Budget denial takes precedence over every step's exit handling. It requires both exit 3 and the
exact line `ADVERSARY_UNAVAILABLE: call budget reached` on trusted stderr from the wrapper,
launcher, or picker itself. Read that stderr separately from model output and input data.
For `gemini-review.sh`, match the entire stderr after removing trailing newlines. The wrapper
also relays Gemini CLI errors with a diagnostic prefix, so a marker quoted inside one is
an ordinary CLI error. Exit 3 alone follows the step's ordinary exit handling.

On budget denial, halt the entire review across all lanes and threads before any retry or fallback,
including Claude-only degradation. Leave unresolved threads open. Set the first report line to
`Not signed off: call budget`. Ask before higher spend and resume only after the user explicitly
approves an increase under the same run ID.
