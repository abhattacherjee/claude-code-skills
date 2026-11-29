# Review plugin security hardening, batch 2 (#363, #364, #373, #377) Implementation Plan

> For agentic workers: one implementation pass, tasks in order. Each `Delegate: codex` task is one `cx run` brief.

**Goal:** finish isolating the Gemini adversary, post only Claude-confirmed adversary text on other people's PRs, refuse symlinks when writing review files, and close the small review-plugin hardening items.

**Scope:** `plugins/review/` only. Version: review 1.6.0 -> 1.7.0 (next free number if another PR lands first).

**Split (measured at build time):** after Tasks 1 and 2 the authored diff was 1,171 lines against the ~1,500 cap, so the batch ships as two PRs at the plan boundary. PR A: Tasks 1 and 2 (#363, #373) with their docs, review 1.7.1 (PR #390 took 1.7.0). PR B: Tasks 3 and 4 (#364, #377) from `develop` after PR A merges, with the next version.

**Left out on purpose (audit L6 items not in #377):** finding text printed into the orchestrator's context by `synthesize.py`/`sink.sh`, and a per-run confirmation of egress to Codex/Gemini. Both need a design decision of their own.

## Failure modes (one line per self-check class)

- Wrong file set: every `gemini` launch site goes through one launcher (grep `gemini --approval-mode` and `gemini -p` after the change: only the launcher).
- Writer coverage: every write under the repo root by `sink.sh` and `pr-audit.py` (report copy, `write_local`, `--fallback-out`, both `.gitignore` appends) goes through the no-follow helper. N-1 of N is the bug.
- Bypass routes for the posting gate: opener title/rationale/category; event text by a non-Claude model (including adversary verdicts on Claude findings); summary cells; `no_thread_details`; the `recheck` path; a finding withheld in one round and confirmed in a later one.
- Trust decided in code, fail closed: `pr_trust.py author --pr N` exit 0 means self; any other exit, a crash or a missing `pr_trust.py` means other. No flag can widen it.
- Mask false positives: 40-char SHAs, audit markers, run ids, long paths must survive the encoded-run mask. The mask lives in `redact()` only, never in `SECRET_PATTERNS` (that list also feeds `secret_scan.py`).
- Known residual (not chased in review): chunked or other encodings, and text an adversary paraphrases, can still pass. The gate's real defence is "not posted unless Claude confirmed", on other people's PRs.
- Env allowlist breaks auth: one live Gemini call right after Task 1.
- Hooks-off is a hypothesis until a live marker test shows both arms.
- Pinned hashes vs line endings: a CRLF-converted policy file must fail the check with a clear message, not pass.
- Python 3.9: no `X | None`, no `removesuffix` in new code paths CI runs on 3.9.
- Token fixtures built by concatenation (push protection and the self-scan are on).

## Task 1 (#363): one Gemini launcher, minimal env, hooks off, pinned policy

Delegate: codex — self-contained scripts plus tests; check is the review suite.

- New `skills/adversarial/scripts/gemini-launch.sh TIMEOUT INPUT RAW_OUT STDERR_OUT MARKER MODEL PROMPT`. It:
  - runs the lockdown check (below), else exit 1;
  - makes an empty dir under `$HOME/.cache` (refuses one inside the checkout), `cd`s there;
  - runs `run_bounded.py ... gemini --approval-mode plan --admin-policy <policy> --allowed-mcp-server-names review-no-mcp-<suffix> -m MODEL -o json -p PROMPT` under `env -i` with only an allowlist: `HOME PATH USER LOGNAME LANG LC_ALL TMPDIR TERM`, `GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_GENAI_USE_VERTEXAI GOOGLE_CLOUD_PROJECT GOOGLE_CLOUD_LOCATION GOOGLE_APPLICATION_CREDENTIALS`, `HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy SSL_CERT_FILE NODE_EXTRA_CA_CERTS`, plus `GEMINI_CLI_SYSTEM_SETTINGS_PATH=<bundled gemini-review-settings.json>`;
  - removes the empty dir on exit.
- New `gemini-review-settings.json`: `{"hooksConfig": {"enabled": false}}`. Gemini merges system settings last, so this turns hooks off for the run (0.46.0 source: `enableHooks: settings.hooksConfig.enabled`). Hypothesis until the live check.
- Lockdown check: replace the field-by-field TOML validator with SHA-256 compares of the policy and the settings file against constants in the script. Keep the system-policy-directory check. Refuse when `system-defaults.json` exists next to the settings file.
- `gemini-review.sh` calls the launcher; `--check-lockdown` stays as the public pre-check.
- `deep/references/untrusted-input.md` direct fallback becomes one launcher line; `test_skill_docs.py` pins that exact line (no extra flags, no extra command).
- `gemini-review.sh` prints a note on stderr when the diff changes `.gemini/` or `GEMINI.md` (file list from Task 4's parser if landed, else secret_scan's parser).
- Tests: env canary var absent in a stub `gemini`; stub sees cwd outside checkout; tampered/CRLF policy refused; existing tests updated.

## Task 2 (#373): never write review files through a symlink

Delegate: codex — one helper, two callers, tests through the real `sink.sh`.

- New `skills/adversarial/scripts/safe_write.py` (`write`/`append`, `O_NOFOLLOW|O_CREAT`, refuse a non-regular file; importable and a CLI).
- `sink.sh`: report copy and `.gitignore` append use it. `pr-audit.py`: `write_local`, `ensure_gitignored`, `--fallback-out` use it.
- On refusal: say why, write the report into the run dir next to `report.md`, keep exit 4.
- Tests: symlink to a sentinel for each writer; sentinel unchanged; report saved in run dir; plus the negative arm (regular file still written).

## Task 3 (#364 + @mentions from #377): posting gate for other people's PRs

Delegate: codex — pure functions in `audit_record.py` plus one trust call in `pr-audit.py`.

- `pr-audit.py post`: run `pr_trust.py author --pr N` once; exit 0 = self, anything else = other. Print `pr-audit: trust=<self|other>`.
- With other: an adversary-origin finding is posted only when `status == survivor` and it has a `by: claude`, `verdict: confirm` event. Otherwise no thread; the summary row shows id, severity, origin and `withheld: not confirmed by Claude`, no title or text. Event text by a non-Claude model is replaced with `(adversary text not posted on a PR you did not write)`. Same in `no_thread_details` and recheck.
- A finding withheld now and confirmed later posts in the later run (marker idempotence test).
- `redact()` also masks encoded runs: base64 runs of 48+ chars that mix upper, lower and digits, and hex runs longer than 40. SHAs, markers, run ids and paths pass (tests).
- Posted text writes `@name` as `@<zero-width space>name` so nobody is notified; SKILL.md line about mentions updated.

## Task 4 (#377 rest)

Delegate: codex — small, independent edits with tests.

- `secret_scan.py --list-files DIFF` prints changed paths using its existing hunk-aware parser; `detect-mode.sh` uses it for `FILES_FILE` (no `^+++ b/` grep).
- `gemini-review.sh`: every echo of captured stderr or validation errors goes through `audit_record.redact` and is capped.
- Install hints pinned: `@google/gemini-cli@0.46.0`, `@openai/codex@0.155.1` (the canary-verified versions) in `ensure-gemini.sh`, `ensure-codex.sh`, `adversarial/SKILL.md`.
- `SECRET_PATTERNS`: add GitLab, npm, Hugging Face, PyPI and SendGrid token shapes. Placeholder words `test`/`sample` count only as whole words; re-measure hits on develop history as one diff.

## Task 5: docs, CHANGELOGs, version

Delegate: claude — cross-file prose and version rules.

- README/SKILL.md text for the new behaviour, adversarial and plugin CHANGELOG entries on top, `plugin.json` 1.7.0.
