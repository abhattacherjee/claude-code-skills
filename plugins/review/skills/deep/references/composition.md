# Prerequisites & composition

The full text for SKILL.md's section of the same name.

This skill ORCHESTRATES two existing capabilities; it does not reimplement them:

- **Phase 1** runs only in the legacy lane. When the optional `pr-review-toolkit` plugin is installed,
  Phase 1 uses its reviewer sub-agents
  (`pr-review-toolkit:code-reviewer`, `:pr-test-analyzer`, `:silent-failure-hunter`,
  `:type-design-analyzer`, `:comment-analyzer`). The plugin is often absent. The normal path uses
  `feature-dev:code-reviewer`, `Explore` or a `general-purpose` reviewer with the same per-dimension
  prompts.
- **Phase 2** uses the `review:adversarial` skill's engine and this plugin's agents
  (`review:bug-hunter`, `review:convention-reviewer`, `review:cross-examiner`), and the scripts in
  `skills/adversarial/scripts/` (`pick-adversary.sh`, `codex-review.sh`, `gemini-review.sh`,
  `synthesize.py` and `pr-audit.py`). They ship in this plugin, so they are always there.

For Phase 1 in the legacy lane, check whether the optional `pr-review-toolkit` plugin is installed.
If it is absent, use the fallbacks above. This is the normal path. Never silently skip a phase.
