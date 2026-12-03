# Environment and toolchain coverage gaps

Read this in Phase 0, step 5. Moved here unchanged from SKILL.md (#440).

5. Record any **environment or toolchain coverage gaps** relevant to the diff. If a portability
   concern depends on a toolchain the review host cannot execute (for example GNU `tar` or `gawk`
   behaviour from a macOS/BSD environment), label it explicitly as **not executed locally** and
   **deferred to CI** — after confirming a CI job actually covers that environment
   (`ls .github/workflows`, check the job's `runs-on`). If none does, label it **UNCOVERED**, not
   deferred. Recommend a concrete cross-platform check when feasible (`gtar`, `gawk`, or a
   Linux container), and never treat the local suite as covering the unavailable environment.
