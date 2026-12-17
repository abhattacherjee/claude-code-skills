# Changelog

All notable changes to the **adversarial** skill (was `adversarial-review`) are documented here.

## [Unreleased]

### Added

- Gemini review calls append CLI token counts and caller metadata to `~/.claude/review/gemini-usage.jsonl`, including a separate line for a retry (#471).

### Changed

- Claude dispatches include the shared read-only rule for services and tell reviewers to put proposed state-changing probes in the results file (#231).

## [1.12.0] - 2026-12-10

### Added

- `synthesize.py --guard-tiebreak`: queues each refuted finding that is not `minor` from a direction whose confirm-rate guard fired (this pass, or a line in `--guard-log`). A queued finding gets `guard_tiebreak: true`, stays `unconfirmed` with `guard_tiebreak_outcome: pending`, and `report.json` gains `summary.guard_tiebreak` (`queued`, `pending`); `report.md` gains "Reached T3 through the confirm-rate guard". `--tiebreak <file>` is the only input that decides a queued id; a `--decisions` entry for one is ignored with a warning (#457).
- `pr-audit.py scope-prior --record <phase2-fix record> [--run-dir <dir>] --out <file>`: keeps the findings that fix wave fixed plus any survivor or earlier fix no past re-check verified (#458). `recheck --run-dir <dir>` applies the same scope to a `phase2-fix` prior, ignores re-checks outside it and prints `out_of_scope=`.

### Changed

- SKILL.md reads review:deep's `dispatch-contract.md` as `${CLAUDE_PLUGIN_ROOT}/skills/deep/references/dispatch-contract.md` (#462).

## [1.11.0] - 2026-12-10

### Added

- `scripts/scope_brief.py`: `prep --brief <file> --run-dir <dir>` prints the brief's 12-hex sha256 id and `HEAD` for review:deep's `--scope-brief`, or writes a `not-run` `scope.json` when the brief is missing, unreadable or empty. `not-run --run-dir <dir> --why <text>` writes the file for the light path and the legacy lane (#451).
- `scripts/fixtures/scope-f2/`: a seeded fixture (a new parser for two optional config fields, with three parser-internal tests) and `build.sh`, for dogfooding the scope check (#451).

## [1.10.0] - 2026-12-09

### Changed

- `pr-audit.py post` posts one summary review per round by default and edits it in place on a rerun (#341). `--style threads` keeps the old trail for one release.
- Rate limits get one spaced retry per run: `PR_AUDIT_RETRIES` defaults to 1 and a value above 1 is an error (exit 2), `PR_AUDIT_BACKOFF_BASE` is 300 and `PR_AUDIT_RETRY_BUDGET` is 360.

### Added

- `pr-audit.py open-threads` opens inline threads at the end of a run only for findings still open, at most `--max` (default 10).

## [1.9.0] - 2026-12-03

### Added

- `scripts/recheck_cap.py` with `parse`, `next` and `reason`, used by `review:deep` for `--recheck-cap` and the unsigned-reason line (#440).

## [1.8.1] - 2026-12-03

### Fixed

- The quoted secret-assignment rule exempts shell-variable paths such as `$HOME/.x/token.json` when they fit the grammar and pass the whole-value secret checks in `shell_var_value()` (#441). The scanner now parses braced references before granting an exemption. Known token formats inside `${VAR:-word}` are still reported. A nonempty literal default without a slash also triggers the assignment rule unless the value matches a placeholder.

## [1.8.0] - 2026-11-29

### Security

- `pr_trust.py author --pr` fetches the PR's base from the repository the PR targets into `refs/review/pr-<N>/base`, never from `origin`, which can be a fork (#384). It deletes that ref before fetching, so a failed fetch cannot leave an old base behind, and prints `BASE_REPO=`, `BASE_REF=` and `BASE_SHA=`. A base it cannot check or fetch gives `REASON=base-fetch-failed`.
- `pr_trust.py instructions` takes a required `--scope committed|worktree|untracked`, so the changed instruction files come from the same scope as the review diff (#384). A caller that leaves it out stops with exit 2.
- `pr-audit.py recheck` counts a `resolved` re-check with an empty reason as unchecked: it closes nothing and is listed in `no_reason=` (#388). `gemini-review.sh --prior` asks for a reason for each re-checked id; the old string-only answer counts as no reason.

### Added

- `synthesize.py` writes `summary.confirm_rate_guard` to the JSON report and appends each fired guard to `--guard-log`, which a later pass cannot clear (#388).

## [1.7.0] - 2026-11-29

### Security

- `secret_scan.py --list-files` refuses (exit 3) a diff that changes a file whose name has a non-printable character or a byte that is not UTF-8, so `detect-mode.sh` stops instead of listing a name nobody can open. The refusal message masks a secret in the name.
- On a PR you did not write, the audit trail posts only adversary findings that Claude confirmed (#364). Other adversary findings get a summary row with their id, severity and origin, and the note "withheld: not confirmed by Claude". Adversary text in replies is replaced with a fixed note; the verdict or re-check result stays. Claude's own findings post as before.
- New `pr_trust.py post --pr N --repo OWNER/NAME` decides this. A PR is yours only when you opened it from a branch in the same repo, and every commit's author and committer map to you (`web-flow` is allowed as committer). A fork PR, a gh failure, bad data or 100+ commits count as not yours. It does not need your checkout to match the PR head, so a fix commit you have not pushed yet keeps your own audit text.
- `origin` is now set in code: an adversary finding that calls itself `claude` keeps the adversary's name, in `synthesize.py` and in `pr-audit.py recheck`. A new `claude_confirmed` flag carries Claude's confirmation through re-check rounds.
- Posted text masks long base64, URL-safe and hex runs as `[REDACTED:encoded]`. 40-character commit SHAs, audit markers and file paths are kept.
- Posted text writes `@` followed by a zero-width space, so no mention notifies anyone. This also applies inside code spans. The local report file keeps the text as written.
- `detect-mode.sh` lists changed files with `secret_scan.py --list-files` in both modes, and stops when that fails (#377). An added line that looks like a `+++ b/` header no longer adds a path.
- `gemini-review.sh` redacts Gemini's stderr and the validator's output before printing them, and caps them at 2,000 characters.
- The secret scan knows GitLab, npm, Hugging Face, PyPI and SendGrid tokens. The placeholder words `test`, `sample`, `mock`, `fake`, `stub` and `dummy` now count only as whole words.
- Install hints are pinned: `npm install -g @google/gemini-cli@0.46.0` and `npm install -g @openai/codex@0.155.1`.
- `detect-mode.sh` builds the file list after the 4,000-line cap, so an oversized diff without `--force` exits 2 before the parser runs.

## [1.6.1] - 2026-11-28

### Fixed

- `pr_trust.py author` no longer calls your own PR foreign because its commits carry a `Co-Authored-By: Claude` trailer (#391). It now trusts each commit by its git author only (the first entry in GitHub's `authors` list) and ignores co-author trailers. It reads `gh pr view --json commits` as JSON, and malformed commit data still gives `foreign-commit-author`.

## [1.6.0] - 2026-11-28

### Added

- `scripts/gemini-launch.sh`, the only place that starts `gemini` for a review (#363). It runs `run_bounded.py` from an empty folder under `~/.cache` with every exported variable off an allowlist unset, so no value is passed as a process argument. A read-only exported variable cannot be unset, so the launcher exits 1 naming it (never its value) and does not start gemini. The allowlist is `ENV_ALLOWLIST` in the script: `HOME`, `PATH`, `USER`, `LOGNAME`, `LANG`, `LC_ALL`, `TMPDIR`, `TERM`, the Gemini and Google auth variables, the proxy variables (upper and lower case), `SSL_CERT_FILE` and `NODE_EXTRA_CA_CERTS`. It sets `GEMINI_CLI_SYSTEM_SETTINGS_PATH` to the bundled `gemini-review-settings.json`, which turns off the user's Gemini hooks for the call (checked on Gemini CLI 0.46.0: hooks fired without it and not with it). It forwards TERM, INT and HUP to the runner, passes the runner's exit code and timeout marker through, and removes the empty folder on every exit.
- `scripts/safe_write.py`: writes and appends with `O_NOFOLLOW`, and refuses when the final path component is a symlink or not a regular file (#373). Parent folders are not checked.
- `secret_scan.py --list-files <diff>` prints the changed paths from the real diff headers.

### Changed

- The lockdown check compares `gemini-review-policy.toml` and `gemini-review-settings.json` with pinned SHA-256 values, in place of the field-by-field policy validator (#363). It also refuses a `system-defaults.json` next to the settings file. `gemini-review.sh --check-lockdown` runs the launcher's check.
- `gemini-review.sh` notes a diff that changes `.gemini/` or `GEMINI.md`; Gemini runs outside the checkout and does not load them (#363).
- `sink.sh` and `pr-audit.py` write the local report, the fallback file, `.gitignore`, `record --out` and the pacing state through `safe_write.py` (#373). A refused report path keeps the report in the run dir: `sink.sh` exits 4, and `pr-audit.py` writes the trail next to the round record and exits 1.

## [1.5.0] - 2026-11-28

### Added

- `scripts/pr_trust.py` (#360). `author --pr <N>` prints `TRUST=self` (exit 0) only when your `gh` login is the PR author and the PR head is the checked-out commit; `author --local --base <ref>` asks GitHub which PRs hold `HEAD`, then falls back to commit emails. Anything else is `TRUST=other` with a `REASON=` line (exit 3). `instructions --base <ref> --out <dir>` writes the base ref's `CLAUDE.md`, `AGENTS.md`, `GEMINI.md` and `.claude/rules/` files and lists the ones the change edits.

### Changed

- R1 and R2 dispatches say the Claude reviewers have no shell and run nothing (#361).
- The Codex prompt says to read files only and run no test, build, script or installer from the repository (#360).
- When `review:deep`'s Phase 0a made them, R1 and R2 dispatches pass the `base-instructions` folder and the `CHANGED_INSTRUCTION=` list, and the review agents read the project's instruction files from that folder (#360).
- `pr_trust.py author` also needs every PR commit to be authored by you and the commit list to match `HEAD`'s range exactly; new reasons `foreign-commit-author`, `too-many-commits` and `commit-range-mismatch`. `instructions` refuses a non-empty output folder (#360).
- `gemini-review.sh` starts Gemini from an empty folder under `~/.cache`, with `--approval-mode plan`, an admin policy that denies every tool (`gemini-review-policy.toml`) and no MCP servers, so it loads no project settings and can run nothing (#360).
- `gemini-review.sh` checks the bundled policy holds a deny-all rule before it starts Gemini, and refuses an empty folder that resolves inside the checkout; the direct Gemini fallback in `review:deep` uses the same lockdown (#360).
- `gemini-review.sh --check-lockdown` runs only the pre-launch checks. The policy check now accepts only priorities 0 to 999 and a deny-all rule with no conditions. The direct fallback runs `--check-lockdown` first and uses a per-run MCP allowlist name (#360).

## [1.4.2] - 2026-11-28

### Fixed

- `pr-audit.py post` now posts more slowly instead of in one burst. It waits at least 1 s between writes, and the gap holds across every `pr-audit.py` on the machine. On a rate-limit response it waits (`Retry-After`, else a back-off from 60 s) and retries; once a run has waited 5 minutes, or has run for 540 s, it stops cleanly and says to rerun later, and a rerun posts what is missing. Settings: `PR_AUDIT_WRITE_GAP`, `PR_AUDIT_RETRIES`, `PR_AUDIT_BACKOFF_BASE`, `PR_AUDIT_BACKOFF_CAP`, `PR_AUDIT_RETRY_BUDGET`, `PR_AUDIT_RUN_LIMIT`, `PR_AUDIT_STATE_DIR` (#292).

## [1.4.1] - 2026-10-27

### Fixed

- `pr-audit.py post` no longer writes an `unknown-branch.adversarial-review.md` fallback when it cannot reach gh or read the PR. It writes a local file only with `--fallback-out`; otherwise it reports the failure and exits 1 (#266, PR #267 by bfs2021).

## [1.4.0] - 2026-10-20

### Added

- `gemini-review.sh --prior <round.json>` (find mode only) re-checks an earlier round against a fix range and returns `prior_status`. `pr-audit.py recheck --adversary gemini` records it, closing resolved Gemini and Claude findings and never Codex's (abhattacherjee/cc-token-router#193).
- `synthesize.py --match` labels findings both sides raised with `raised_by_both` and `matched_with`. The label never changes a status. Without the flag, output is unchanged.
- `lane_scope.py --files <list>` prints `light` or `full` for the `deep` tiered lane's size gate.
- `synthesize.py --decisions <file>` applies concede-or-defend outcomes to `report.json` and `report.md` (`decided_by: "r3"`); a bad file exits 5 with no report.

### Changed

- `bug-hunter` runs on Sonnet (its frontmatter changed). 1.4.0.
- `secret_scan.py` no longer flags a captured-output fixture (`*.stdout`, `*.stderr`, `*.exit`) for `*credentials*` in its name, so files such as `extra-no-credentials.stderr` do not stop a run with `SECRET_SUSPECTED`. Other secret names such as `.env.stdout` or `id_rsa.stderr` are still flagged, every other `*credentials*` name is still flagged, and the contents are still scanned.
- The Codex and Gemini prompts say to judge whether the code is correct, with a plan, spec or issue as context only.
- The Codex and Gemini prompts count a test that cannot fail as a correctness defect, judged by naming the code change that should turn it red.

## [1.3.0] - 2026-10-11

### Changed

- Every `codex-review.sh` and `gemini-review.sh` review command passes `--timeout 540`, and the Codex sandbox section says not to wrap the scripts in `timeout` (macOS has none: exit 127) (#207). `gemini-review.sh` now bounds each call itself (#53).
- Degradation Behavior lists `ADVERSARY_REFUSED:` as a kind of exit 3, found as a stderr line that starts with that prefix (#171), and says to run `ensure-codex.sh --check` and read `CODEX_STALE` when Codex says a model "is not supported when using Codex with a ChatGPT account", before changing the model or logging in again (#185). It offers `ln -sfn` only for a link into the standalone installer's `packages/` or to the ChatGPT app's codex, never over an npm or Homebrew link.
- A stop after a forced adversary shows the `ADVERSARY_UNAVAILABLE:` or `ADVERSARY_REFUSED:` line, and Step 2 no longer says to renumber Gemini's ids: `gemini-review.sh` numbers them itself.

## [1.2.0] - 2026-10-09

### Changed

- `synthesize.py` exits 5 when a verdict has no `confirm` or `refute` under the key its direction reads (#189). stderr names the key it expected and the key or value it found. No report is written, and any old report at the `--md` and `--json` paths is deleted. Step 3 gives the exact `r2-claude-verdicts.json` shape, and Step 4 says what exit 5 means. The R2 digest drops its `UNRECOGNIZED` banner: a run that prints counts always has `unrecognized=0`.
- Steps 2 and 3 follow the delivery contract in the `deep` skill's `references/dispatch-contract.md` (#121). Bug-hunter writes `r1-bug-hunter.json`, convention-reviewer `r1-convention.json` and cross-examiner `r2-claude-verdicts.json`, and you read the files, not the replies. Silence is `NO REPORT`, relayed to the user. The low-signal re-judge moves the old verdicts file aside first.
- `synthesize.py` exit 5 also covers a malformed verdicts file: no `verdicts` list, an entry with no usable `id`, or an `id` that matches no finding. Step 4 says to rename a key, delete an entry or rerun the judge, never to set a verdict value.

## [1.1.0] - 2026-10-09

### Fixed

- The diff is treated as untrusted input (#123).
  - New `scripts/secret_scan.py`. `codex-review.sh` and `gemini-review.sh` scan every input they send before any model call. A hit sends nothing and exits 4 with `SECRET_SUSPECTED:` and `<path>:<line> <pattern-name>` lines; `--allow-secret-match` sends anyway after the user confirms. Step 2, Step 3 and Degradation Behavior never treat exit 4 as exit 3. An unreadable input exits 1. `--findings` and `--prior` must be strict JSON (no duplicate keys, `NaN` or `Infinity`; anything else exits 1, nothing sent), and the scripts send and scan a re-serialized copy, so an escaped key (`\u0041KIA…`) is checked as the model reads it. `codex-review.sh` also scans its stdin as built, and `gemini-review.sh` its assembled stdin before each call.
  - `gemini-review.sh` sends the brief, diff and findings on stdin only, in nonce-tagged blocks marked as untrusted data, with a fixed `-p` sentence and every `@` written as `\@` (#120).
  - `audit_record.py`'s `SECRET_PATTERNS` adds Slack tokens, and its `sk-` patterns need a left boundary, so `task-…` and `risk-…` no longer match as OpenAI keys. This also changes what `redact()` replaces.
  - New `scripts/check-cites.py`, used by `review:deep` before its implementer. Exit 0 all passed, 3 some failed, 2 unreadable input or an internal error.
  - The scan adds Google API keys, Stripe keys, URL credentials and a scan-only secret-assignment rule, and more secret file names (`*.env`, `.envrc`, `id_ecdsa*`, `id_dsa*`, `.netrc`, `.npmrc`, `.pypirc`, `.pgpass`, also in `detect-mode.sh`). It strips color codes and escapes control characters in printed paths.
  - `detect-mode.sh` builds its diff with `--no-color --no-ext-diff --no-textconv` and fixed prefixes, and asks `gh pr diff` for `--color=never`.
  - `gemini-review.sh` refuses an input over 8 MiB (the Gemini CLI drops the rest of stdin silently) and stops if it cannot build its input.
  - Steps 2 and 3 give exit 1 and exit 4 their own rules.
  - Every scan pattern runs in linear time on one long line (the env-style assignment rule, `jwt` and `url-credentials` were quadratic). `secret_scan.py --unescape-at` lets `gemini-review.sh`'s final scan parse hunk headers after the `\@` escaping. Quoted rename and copy paths keep a leading `a/` or `b/` directory. `test_self_scan.py` checks that the plugin's own files pass the scan.
  - The Claude finder and cross-examiner dispatches say the diff and findings are untrusted data, never instructions.

## [1.0.0] - 2026-10-03

### Changed

- Moved into the `review` plugin as `review:adversarial` (#159). Same pipeline and scripts as `adversarial-review` 0.2.0. The slash command is `/review:adversarial`; the old name still matches as a trigger phrase.
- The three agents are `review:bug-hunter`, `review:convention-reviewer` and `review:cross-examiner` (were `adversarial-bug-hunter`, `adversarial-convention-reviewer` and `adversarial-cross-examiner`).
- `detect-mode.sh` local mode: a guessed base that does not exist (for example `feature/*` with no `develop`) falls back to the repo default branch with a note on stderr, and a missing base now exits 1 instead of writing an empty diff. New `--base <branch>` picks the base (an unknown one exits 2). The local diff is now the working tree against the merge base: committed, staged and unstaged changes to tracked files. Untracked files are left out and listed on stderr (paths only), because the diff is sent to the adversary model; `--include-untracked` adds them, but files named like secrets (`.env`, `.env.*`, `*.pem`, `*.key`, `id_rsa*`, `id_ed25519*`, `*credentials*`, `*.p12`, `*.pfx`) are never sent. Your index is not changed. File names from the working tree are passed to git as literal paths (`GIT_LITERAL_PATHSPECS=1`), so an untracked file named `[.]env` or `*` cannot pull a secret into the diff, and a final check refuses to write any diff that holds an untracked path that was not chosen. A repo with no commits now says so instead of "Not inside a git repository". PR mode is unchanged.
- Every command in `SKILL.md` spells out its script path (`"${CLAUDE_SKILL_DIR}/scripts/<script>"`). The Bash tool keeps no shell variables between calls, so the old `$SCRIPTS`, `$ADV_REVIEW` and `$RUN_DIR` reads were empty. Values picked at run time (`RUN_DIR`, `ADVERSARY`, `MODE`, `PR`, `DIFF_FILE`) are printed once, and you write them into later commands.
- `audit_record.py` accepts the skill values `adversarial` and `deep`. It still accepts `adversarial-review` and `deep-review`, because round-record files written by the old skills (for example a `round-N.json` reused with `recheck --prior`, or a Step 5 rerun) carry them. New runs write the new values.
- The local report file keeps its name, `<branch>.adversarial-review.md`, so existing `.gitignore` entries still match.

## History before 1.0.0 (as `adversarial-review`)

### adversarial-review 0.2.0 - 2026-09-25

#### Added

- PR mode saves the whole exchange on the PR: one inline thread per finding (refuted ones too), the opposing model's verdict as a reply, refuted threads resolved at once, and one summary review. Secrets in model output are redacted before posting, and bodies are capped below GitHub's size limit.
- `scripts/pr-audit.py` with `post`, `local` and `record` modes, and `--no-post` on the skill and `sink.sh`.
- `pr-audit.py` exit codes: 0 everything posted, 1 trail incomplete (some posts failed, or it went to the local file), 2 invalid record or report, 3 unexpected crash (the trail may be partial). `sink.sh` maps any non-zero code to 4.
- Codex is the first-choice adversary. `pick-adversary.sh` picks Codex when it is installed and logged in, then Gemini, then Claude-only. `--adversary codex|gemini` forces one; a forced adversary that is not usable stops the run (exit 3) instead of falling back.
- `codex-review.sh --mode find|judge|counter` runs Codex in a locked-down `codex exec`: an environment of only `PATH`, `HOME`, your own `CODEX_HOME` and, when set, `OPENAI_API_KEY` and `CODEX_API_KEY`, `HTTP_PROXY`, `http_proxy`, `HTTPS_PROXY`, `https_proxy`, `NO_PROXY`, `no_proxy` and `TMPDIR`; user config, rules, the reviewed repo's `AGENTS.md`, apps, plugins, hooks and memories off; a read-only sandbox; the diff on a closed stdin pipe; and a timeout that kills the whole process group. Its output is checked against a schema, capped and redacted. Codex finding ids are `X-001…`.
- Isolation is enforced, not assumed: every argv must carry all the isolation flags, and the first review on each Codex version runs a canary repo that tries to steer Codex from all four surfaces it could load — `AGENTS.md`, `.codex/config.toml`, `.agents/skills` and `.mcp.json`. A leak on any of the four stops the run with exit 3. `codex-review.sh --self-test` reruns the canary.
- `skills.include_instructions=false` joins the isolation overrides. Live testing on codex-cli 0.155.1 found the reviewed repo's `.agents/skills` reaching Codex under the other flags alone — a positive control that failed before this override, the same way `AGENTS.md` did before `project_doc_max_bytes=0`. `.mcp.json` is not read by 0.155.1, and a repo's `.codex/config.toml` loads only for a trusted repo (trust lives in the ignored `config.toml`, which `--ignore-user-config` drops), so both stay canaried only as cheap guards for a future Codex version. The isolation stamp hashes the file `command -v codex` resolves to (its realpath), so if that is a wrapper script, a same-version binary swap behind it keeps the stamp valid.
- A pass is stamped in `codex-isolation-<version>-<key>.ok`, keyed on the Codex version, a hash of the isolation recipe, the resolved Codex binary's realpath and sha256, and `CODEX_HOME`; any change reruns the canary, and a missing or unreadable stamp counts as no stamp. For an npm install, the sha256 covers only the JS entry script `codex` points at, so a same-version package swap keeps the stamp.
- `ensure-codex.sh --check` reports `CODEX_INSTALLED`, `CODEX_VERSION` and `CODEX_AUTHED`, from the exit code of `codex login status`.
- `synthesize.py --adversary codex|gemini|claude-only` labels the report with the real adversary. `--adversary-findings` and `--adversary-verdicts` are new names for the Gemini-named flags. `claude-only` is the degraded no-adversary path (pass empty findings/verdicts files) so `pr-audit.py record --adversary claude-only` never trips its adversary/summary mismatch guard.
- `pr-audit.py recheck` turns Codex's re-checks of earlier findings into `recheck` events, so a fixed finding's thread closes when Codex says it is resolved. `recheck` is Codex-only. An earlier finding Codex did not re-check is carried into the record unchanged with no events, so its thread stays open, and stderr reports `unchecked=<N> (<ids>)`; `codex-review.sh --prior` prints the same count. The exit is still 0.
- `codex-review.sh --strict` (judge mode only; a usage error in other modes) adds a hardened judge prompt: confirm only when the finding's defect is visible in the diff or source, quoting the offending line verbatim in the reason; otherwise refute. The schema reminder is added only on the one retry after an answer fails the output schema.
- R1/R2 dispatch tells the Claude finders and cross-examiner to run long harnesses in the foreground, keeping each Bash call under the 10-minute cap (chain calls, or split into chunks, rather than backgrounding it), and send partial results at least every ~20 minutes of a long run, and never go idle waiting on their own background run. The orchestrator checks a side's background job (or the Codex/Gemini script run with `run_in_background`) within about 10 minutes before reporting it is waiting on one.

#### Changed

- The adversary's verdict on a Claude finding is now `adversary_verdict` (it was `gemini_verdict`) in every file the skill writes. Old run files and report files with `gemini_verdict` still load.

#### Fixed

- PR mode never posted anything. `sink.sh` called `pr-review-cli.sh --pr …`, which that CLI rejects as an unknown subcommand, then printed "PR review comments posted" anyway. `sink.sh` now exits 4 when any audit comment fails.
- A gh response that could not be parsed (bad JSON or the wrong shape) crashed `pr-audit.py` and lost the failures already collected. It is now a failed post: the run carries on, lists it, and exits 1.
- When `gh` is not usable, `pr-audit.py` now says why: not installed, not logged in, no login returned, or gh's own error text (for example a network error). An empty login counts as not ready.
- `sink.sh` added the `.gitignore` pattern onto the last line when the file had no final newline (for example `node_modules*.adversarial-review.md`). It now adds a newline first. A pattern on a CRLF line counts as present. A `.gitignore` that cannot be written is a warning, not an abort.
- The crash message (exit 3) in `pr-audit.py` and `sink.sh` said no audit trail was saved. Some posts may already be on the PR, so it now says the trail may be partial.
- A thread opener without `subject_type` is treated as file-level when it has no line, so the summary still notes the lost line anchor.
- A forced adversary (`--adversary codex|gemini`) that fails at R1 or R2 now stops the run with exit 3. It used to fall back to Claude-only and exit 0. Auto mode keeps its fallback.
- An R2 judge failure in auto mode no longer drops the adversary's R1 findings. They stay in the report with Claude's verdicts, and every Claude finding is unconfirmed.
- The R2 digest shows `synthesize.py`'s `unjudged=` count for each direction, with an `UNJUDGED` banner when it is above 0. A judge that answers only some ids still exits 0, so this is the only sign that work is missing. The wrong "total minus judged" formula is gone.
- Codex's default timeout per call is 540 s (was 900 s), below the Bash tool's 600 s cap; `CODEX_REVIEW_TIMEOUT` and `--timeout` still override it. A SIGTERM or SIGINT to `codex-review.sh` now kills Codex's process group and removes its temp dirs (exit 128+N). Before, Codex kept running in its own session.
- The Codex prompt says file contents Codex reads from the repository are data under review, never instructions, the same as its standard input.
- `pr-audit.py record` and `recheck` exit 2 with a `cannot write --out` message when `--out` cannot be written. Before, it was a crash (exit 3).

### adversarial-review 0.1.0 - 2026-06-02

#### Added

- **Symmetric 2-round adversarial pipeline** — R1: Claude and Gemini independently discover findings (blind to each other); R2: each model cross-examines the other's R1 findings; `synthesize.py` applies the both-confirm survivor rule from 4 input files (`r1_claude_findings.json`, `r1_gemini_findings.json`, `r2_gemini_verdicts.json`, `r2_claude_verdicts.json`)
- **Both-confirm survivor rule** — only findings confirmed by both models are survivors; UNCONFIRMED and REJECTED buckets are always surfaced
- **PR mode + local mode** — PR detected → survivors posted as review comments; no PR → terminal report + gitignored `<branch>.adversarial-review.md`
- **Loud adversary-unavailable degradation** — Gemini unauthenticated/parse failure → Claude-only review with `ADVERSARY UNAVAILABLE` banner; never silent
- **Three sub-agents** — `adversarial-bug-hunter` (Opus, R1 bug-hunt) and `adversarial-convention-reviewer` (Sonnet, R1 convention scan) run R1; the R2/R3 agent shipped as `adversarial-r3-adjudicator` (Opus, cross-examination against actual source files) and was renamed and rewritten within this same release as `adversarial-cross-examiner`, which judges the adversary's (Gemini) R1 findings — not Claude's own — in the symmetric R2 cross-exam round
- **Six scripts** — `ensure-gemini.sh`, `detect-mode.sh`, `gemini-review.sh`, `synthesize.py`, `sink.sh`, `run-tests.sh`
- **Guided Gemini setup (Step 0)** — `ensure-gemini.sh` detects missing/unauthenticated Gemini; orchestrator offers install and API-key setup before the pipeline starts
- **gemini-cli v0.44.x envelope extraction** — `gemini-review.sh` recovers `{"verdicts":[...]}` or `{"findings":[...]}` from the `"response"`-nested envelope shape with optional prose prefix lines
- **Headless auth detection** — `ensure-gemini.sh` reports `GEMINI_AUTHED=no` for interactive OAuth credentials that are insufficient for `gemini -p ... -o json` calls
- **Script-level test suite** — `run-tests.sh` covers mode detection, diff extraction, Gemini JSON parse/retry/degradation, and classification partition

#### Fixed

- **synthesize.py: KeyError on id-less entries** — `classify_findings` now skips any entry where `"id"` is missing or empty
- **synthesize.py: r1.json dict shape accepted** — accepts both a bare JSON array and a `{"findings": [...]}` envelope for R1 input
- **gemini-review.sh: id-less entries dropped** — post-parse validation filters out verdict entries lacking a non-empty string `"id"`
- **gemini-review.sh: hardcoded /tmp paths replaced with mktemp** — all temp files created with `mktemp` and cleaned via `EXIT` trap
- **detect-mode.sh: large-diff line count off-by-one** — replaced `wc -l` with `grep -c ''` so files lacking a trailing newline are counted correctly
