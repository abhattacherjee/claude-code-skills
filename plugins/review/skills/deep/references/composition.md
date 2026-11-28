# Prerequisites & composition

The full text for SKILL.md's section of the same name.

This skill ORCHESTRATES two existing capabilities; it does not reimplement them:

- **Phase 1** uses the `pr-review-toolkit` reviewer sub-agents
  (`pr-review-toolkit:code-reviewer`, `:pr-test-analyzer`, `:silent-failure-hunter`,
  `:type-design-analyzer`, `:comment-analyzer`). If that plugin is absent, fall back to the
  `feature-dev:code-reviewer` / `Explore` agents or a `general-purpose` reviewer with the same
  per-dimension prompts.
- **Phase 2** uses the `review:adversarial` skill's engine and this plugin's agents
  (`review:bug-hunter`, `review:convention-reviewer`, `review:cross-examiner`), and the scripts in
  `skills/adversarial/scripts/` (`pick-adversary.sh`, `codex-review.sh`, `gemini-review.sh`,
  `synthesize.py` and `pr-audit.py`). They ship in this plugin, so they are always there.

Check that `pr-review-toolkit` is installed before relying on it; if it is not, use the stated
fallback. Never silently skip a phase.
