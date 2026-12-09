# Step 2.0 — Pick the adversary

This reference is read from review:deep's SKILL.md at lane start before T0 in the tiered lane and at Phase 2 start in the legacy lane.

### Step 2.0 — Pick the adversary

```bash
"<SCRIPTS_DIR>/pick-adversary.sh"
```

When the user passed `--adversary codex|gemini`, add that flag to the command; call it
`ADVERSARY_FLAG`. The script prints `KEY='value'` lines: `ADVERSARY` (`codex`, `gemini` or
`claude-only`), `ADVERSARY_REASON`, and the install and auth hints. Read them; do not `eval` them.
Write the `ADVERSARY` value into the later commands. Exit code 3 means the user forced an adversary
that is not usable. Tell the user `ADVERSARY_REASON` in one line.

- `ADVERSARY=codex`: every adversary call below runs `codex-review.sh`. Codex ids are `X-001…`.
- `ADVERSARY=gemini`: every adversary call below runs `gemini-review.sh` in place of
  `codex-review.sh`. It numbers its ids `G-001…` itself.
  **Interactive Google login is NOT sufficient** — headless calls need an API key.
- `ADVERSARY=claude-only`: **PROMPT THE USER at runtime** (this skill's chosen policy): offer to
  (a) set up Codex (install it, then `codex login`) or Gemini (`npm i -g @google/gemini-cli@0.46.0`; add
  `GEMINI_API_KEY=<key>` to `~/.gemini/.env`), then run the Step 2.0 command again, or (b) proceed
  Claude-only (self-cross-examination: a second independent Claude agent judges the first's
  findings) with a loud banner that cross-model confirmation was skipped. Do not decide silently.
- Exit code 3: the user forced an adversary that is not usable. Show the `ADVERSARY_UNAVAILABLE`
  line and stop. Do not fall back.

Never call `codex` directly. `codex-review.sh` keeps your config, hooks and ChatGPT connectors out of
the run (see the `adversarial` skill's "Codex sandbox"). Every adversary command below passes
`--timeout 540`. Do not wrap either script in `timeout`: macOS has none (exit 127 at once).

