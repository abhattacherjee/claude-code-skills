# Changelog

All notable changes to the **review** plugin are documented here.

## [Unreleased]

### Added

- Gemini reviews write one private usage record per CLI call. Review runs pass caller metadata so the records can be matched to a PR or ship run (#471).
- Gemini reviews share an approved cap across retries, re-checks, and probes. Use `--max-calls N` for a standalone review or `--live-check` for an opt-in probe. At the cap, the launcher exits 3 with `ADVERSARY_UNAVAILABLE: call budget reached` (#478).

### Changed

- Review dispatches forbid changes to running inference daemons, services, containers, APIs and databases. Agents propose state-changing probes in their results file for the orchestrator to approve (#231).

## [1.14.0] - 2026-12-10

### Added

- `deep` 1.12.0: when a confirm-rate guard fired (this T2 pass or earlier in `guard-log.jsonl`), every refuted finding of that direction whose severity is not minor goes to the T3 Opus tiebreak, even with no defence (#457). It stays `unconfirmed` and `pending` until the tiebreak decides it, and a pending one means `Not signed off: guard tiebreak not run (<ids>)`. The final report names each one and its outcome.
- `adversarial` 1.12.0: `synthesize.py --guard-tiebreak` and `--tiebreak <file>` (#457). Opt-in: review:adversarial and the legacy lane are unchanged.
- `adversarial` 1.12.0: `pr-audit.py scope-prior` writes the re-check prior for one fix wave; `recheck --run-dir` applies the same scope and reports `out_of_scope=` (#458).

### Changed

- `deep` 1.12.0: T5 and Step 2.6 send the adversary the scoped prior `prior-<FIX_K>.json`, so an earlier verified fix or a rejected finding is not marked `missed` (#458).
- `deep` 1.12.0 and `adversarial` 1.12.0: SKILL.md spells every reference read as `${CLAUDE_SKILL_DIR}/references/<file>` (review:adversarial points at review:deep's `dispatch-contract.md` through `${CLAUDE_PLUGIN_ROOT}`), and CI runs the references check on the review plugin (#462).

## [1.13.0] - 2026-12-10

### Added

- `deep` 1.11.0: `--scope-brief <file>`, off by default (#451). The convention-reviewer, and no other reviewer, gets the brief and writes a shadow `<RUN_DIR>/scope.json`: what can be deleted, reused or deferred without losing an approved outcome. Scope items are not findings: they never reach `r1-claude.json`, judging, the fix wave, sign-off, `report.json` or the PR. The T0 `light` path, the legacy lane and an unreadable brief write a `not-run` file. Rules: `skills/deep/references/scope-brief.md`; the agent's "Scope check" section holds the prompt and schema.
- `adversarial` 1.11.0: `scripts/scope_brief.py` (`prep`, `not-run`) hashes the brief and reads `HEAD` for the reviewer, which has no shell (#451).
- A seeded dogfood fixture, `scripts/fixtures/scope-f2/` (#451).

## [1.12.0] - 2026-12-09

### Changed

- `deep` 1.10.0: `SKILL.md` drops from 40,839 to under 17,000 chars, below the 20,000-char re-attach cut after compaction (#447). Phase 1 moves to `references/phase1-legacy.md`, read only with `--lane legacy` or `--phase1-only`. Steps 2.0 to 2.6 move to one reference each; `tiered-lane.md` reads each at the step that first uses it, Steps 2.1 and 2.4 also on the T0 `light` path.
- `deep` 1.10.0: the quick-look pointer names `/code-review`, and Phase 1 uses `composition.md`'s fallback reviewers when the optional `pr-review-toolkit` plugin is absent (#454).

## [1.11.0] - 2026-12-09

### Changed

- `adversarial` 1.10.0: `pr-audit.py post` posts one summary review per round and edits it in place on a rerun, so the audit trail no longer trips GitHub's per-account rate limit (#341). `--style threads` keeps the old thread-per-finding trail for one release.
- `adversarial` 1.10.0: a rate limit gets one spaced retry per run (300 s back-off, 360 s budget), then a report (#341).
- `deep` 1.9.0: the audit trail is one PR comment per round (#341).

### Added

- `adversarial` 1.10.0: `pr-audit.py open-threads` opens inline threads at the end of a run only for findings still open, at most 10 (#341).
- `deep` 1.9.0: the Final report step runs `open-threads` (#341).

## [1.10.0] - 2026-12-03

### Added

- `deep` 1.8.0: `/review:deep --recheck-cap N` sets the adversary re-check cap, from 1 to 6, default 3 (#440). Without the flag nothing changes.
- `deep` 1.8.0: a run that is not signed off prints `Unsigned reason: cap|claude-only|stopped|other` under its first line (#440).
- `adversarial` 1.9.0: new `recheck_cap.py` checks the cap, decides each re-check loop (`continue`, `stop cap`, `stop redesign`) and maps the first line to its reason (#440).

## [1.9.1] - 2026-12-03

### Fixed

- `adversarial` 1.8.1 exempts quoted shell-variable paths such as `$HOME/.x/token.json` when they pass the secret checks (#441). Known token formats inside `${VAR:-word}` are still reported. A nonempty literal default without a slash also triggers the quoted secret-assignment rule unless the value matches a placeholder.
- `deep` 1.7.1: `untrusted-input.md` documents the new exemption and its known gaps (#441).

## [1.9.0] - 2026-11-29

### Security

- `adversarial` 1.8.0, `deep` 1.7.0: the trust check reads the PR's base from the repository the PR targets, never from a fork `origin`, and lists changed instruction files from the same scope as the review diff (#384).
- `deep` 1.7.0: every step that runs code carries an explicit gate marker, and the doc test checks the markers instead of nearby words (#384).
- `adversarial` 1.8.0, `deep` 1.7.0: a re-check that says `resolved` with no reason closes nothing and is not a sign-off; a fired confirm-rate guard is kept and shown next to the sign-off (#388).

## [1.8.0] - 2026-11-29

### Security

- `adversarial` 1.7.0: on a PR you did not write, the audit trail posts only adversary findings Claude confirmed, and withholds adversary text in replies (#364). The new `pr_trust.py post` decides who wrote the PR. Posted text masks long encoded runs, and its @mentions notify nobody.
- `adversarial` 1.7.0: small hardening (#377). The changed-file list can no longer be forged by an added line. Gemini error output is redacted. The secret scan knows five more token types. Install hints are pinned.
- `deep` 1.6.4: the "branch deleted" checks read a saved branch name instead of one you type (#377).

## [1.7.2] - 2026-11-28

### Fixed

- `deep`: on your own PR, the trust check no longer stops to ask whether to run code just because the commits carry a `Co-Authored-By: Claude` trailer (#391). Trust now comes from each commit's git author; co-author trailers do not count.

## [1.7.1] - 2026-11-28

### Changed

- `adversarial` 1.6.0: the Gemini adversary is started by one launcher, `gemini-launch.sh`, which `gemini-review.sh` and `review:deep`'s direct fallback both use (#363). It runs Gemini with only a short list of environment variables and with your own Gemini hooks turned off for the call. Before each call it compares the bundled policy and settings files with pinned SHA-256 values, so any edit to them stops the review instead of weakening it. A diff that changes `.gemini/` or `GEMINI.md` gets a note, because Gemini does not load those files during the review.
- `adversarial`: the local report, the fallback audit file and `.gitignore` are no longer written when the file itself is a symlink or not a regular file (#373). Only the final path component is checked, not parent folders. The report stays in the run dir, and `sink.sh` exits 4 so you know the trail is incomplete.
- `deep` 1.6.2: the direct Gemini fallback is one `gemini-launch.sh` line.

## [1.7.0] - 2026-11-28

### Security

- `deep` 1.6.1: the `gh pr list --head` and `pr-audit.py local --out` commands work out the branch name in the shell, so the model never types it into a command. A branch name may hold `$(...)`, backticks or `;`. A detached HEAD is refused (#366).

## [1.6.0] - 2026-11-28

### Changed

- `deep` 1.6.0: on a change you did not write, review:deep runs none of its code until you say yes (#360). It checks the PR author, and that the PR head is the commit you have checked out. If the change is not clearly yours, the run is report-only: the tiered lane reviews it, but no test, build, preflight, installer or fix runs, and the report's first line says `Not signed off: report only`. Reviewers read `CLAUDE.md`, `AGENTS.md`, `GEMINI.md` and `.claude/rules/` from the base branch, not from the change. A yes to run code is still not a yes to push.
- `bug-hunter`, `convention-reviewer` and `cross-examiner` now have only Read, Grep, Glob and Write: no shell (#361). They run nothing, and name the command that would settle a claim instead.
- `adversarial` 1.5.0: adds `pr_trust.py`, which `deep` uses for the check above, and tells the Codex adversary to read files only and run nothing from the repo.
- Reviewers now really get the base branch's instruction files: each dispatch passes their folder and the list of instruction files the change edits, and `bug-hunter`, `convention-reviewer` and `cross-examiner` read conventions from that folder and treat a listed file as part of the diff (#360).
- `deep`: the report on someone else's change says the checkout's project settings and hooks load when the session starts, which the check cannot stop. Review such a change from a session started outside that checkout (#360).
- `deep`: in a repo with no `origin` remote, a local review reads instructions from the local base ref and says so, instead of stopping (#360).
- `deep`: on someone else's change, Phase 1 shows you the diff and commits or pushes only after you confirm (#360).
- `adversarial`: the trust check also needs every commit on the PR to be yours, and the commit list to match your checkout exactly (a PR with 100 or more commits is never trusted). The Gemini adversary runs from an empty folder, read-only, with every tool and MCP server turned off (#360).

## [1.5.1] - 2026-11-28

### Fixed

- `pr-audit.py post` now posts more slowly: it paces writes (1 s, shared across processes on one machine), waits and retries on GitHub's rate limit, and stops cleanly so a rerun posts what is missing (#292).

## [1.5.0] - 2026-11-08

### Added

- review:deep stops patching a rule after two rounds in a row whose defects come from the previous fix, and asks for a redesign (`skills/deep/references/redesign-stop.md`, #284).

## [1.4.1] - 2026-10-27

### Fixed

- `pr-audit.py post` no longer writes an `unknown-branch.adversarial-review.md` fallback when it cannot reach gh or read the PR. It writes a local file only with `--fallback-out`; otherwise it reports the failure and exits 1 (#266, PR #267 by bfs2021).

## [1.4.0] - 2026-10-20

### Added

- `deep` takes `--lane tiered|legacy`, default `tiered` (abhattacherjee/cc-token-router#193). The tiered lane runs two Sonnet reviewers plus a Codex find pass in round 1, judges Codex's findings with the `cross-examiner` on Sonnet, calls Opus only to break a tie, and signs off with a Codex re-check of the fix range, or a Gemini one when Codex is unavailable. Steps T0–T6 are in `references/tiered-lane.md`.
- `bug-hunter` carries the code, test-coverage and silent-failure checks; `convention-reviewer` carries the comment and type-design checks.
- `gemini-review.sh --prior` and `pr-audit.py recheck --adversary gemini`: a Gemini re-check that closes resolved Gemini and Claude findings, never Codex's.
- `synthesize.py --match` labels findings both sides raised (`raised_by_both`, `matched_with`) without changing their status, and `lane_scope.py` is a size gate for lockfile- and docs-only diffs.

- Tiered lane gate fixes, after a replay on past PRs failed (abhattacherjee/cc-token-router#193). T1 adds a test-quality pass (a second `bug-hunter` on Sonnet with a vacuous-test brief, results in `r1-tests.json`) when the change adds or edits a test, check, guard or validation; on the replay the general bug-hunter found none of six vacuous-test defects. T3 sends every defended finding to one Opus `cross-examiner` call. T4 keeps the fix wave on Sonnet, never on the adversary's model (it signs the fixes off), and never on Opus unless the user asks.
- `synthesize.py --decisions <file>` applies concede-or-defend outcomes (`{"decisions":[{"id","status":"survivor|rejected","reason"}]}`) to `report.json` and `report.md`, marking each `decided_by: "r3"`. A bad file exits 5 with no report written. `deep` Step 2.4 and tiered T3 use it in place of editing the report by hand.

### Changed

- `review:deep` runs the tiered lane by default (abhattacherjee/cc-token-router#193). `bug-hunter` is on Sonnet; `--lane legacy` dispatches it with `model: "opus"`. Review plugin 1.4.0.
- `deep` Red Flags: the four vacuous-test bullets moved to `references/vacuous-tests.md`, to keep the `SKILL.md` body under `validate-plugin.sh`'s 500-line limit (the frontmatter is not counted).
- `secret_scan.py` no longer flags a captured-output fixture (`*.stdout`, `*.stderr`, `*.exit`) for `*credentials*` in its name, so files such as `extra-no-credentials.stderr` do not stop a run with `SECRET_SUSPECTED`. Other secret names such as `.env.stdout` or `id_rsa.stderr` are still flagged, every other `*credentials*` name is still flagged, and the contents are still scanned.
- The Codex and Gemini prompts say to judge whether the code is correct, with any plan, spec or issue as context, not the standard.
- The Codex and Gemini prompts and the `cross-examiner` (which also runs the tiered tiebreak) count a test that cannot fail as a correctness defect: on a replay, every judge refuted vacuous-test findings as "no current defect".

## [1.3.1] - 2026-10-16

### Changed

- `deep` dispatches its implementer sub-agents (Phase 1 step 3 and Step 2.5) with `model: "sonnet"`, and Opus only when any fix in the spec touches a security gate, a data migration or a destructive path (#237). cc-token-router telemetry showed Opus implementer and fix-wave sub-agents as the largest sub-agent over-tier leak: about $45 of $48.57 over the 14 days to 2026-10-16. `deep` 1.3.1.

## [1.3.0] - 2026-10-11

### Added

- `gemini-review.sh --timeout <secs>` (else `GEMINI_REVIEW_TIMEOUT`, else 540) (#53). Each `gemini` call runs through the new `run_bounded.py` in its own process group. A call past the limit is killed with its whole group, and the script exits 3 with `ADVERSARY_UNAVAILABLE: gemini timed out after <N>s; killed its process group`, without a retry. A timeout is exit 124 from the runner and a non-empty private `mktemp` marker; the runner writes the marker with `O_NOFOLLOW` and never creates it. A missing `run_bounded.py`, or a runner that cannot run the call (exit 125), is exit 1, not exit 3. Each call starts with empty stderr and output files, so a retry never reports the first call's stderr. A SIGTERM, SIGINT or SIGHUP to `gemini-review.sh` stops the runner, which kills gemini's group, and exits 128+N. The direct `gemini` fallback in `deep` runs through `run_bounded.py` too: the Gemini CLI relaunches itself as a child `node` process, so `perl`'s `alarm` would kill only the first one.
- `ensure-codex.sh` prints `CODEX_STALE=yes|no|unknown`, `CODEX_NEWER_BIN` and `CODEX_STALE_HINT` (#185). It compares `codex --version` with `client_version` in `${CODEX_HOME:-~/.codex}/models_cache.json` and with the codex bundled in the ChatGPT app (`CODEX_APP_BIN` overrides the path), run with stdin closed and a 10 s limit. A source that cannot be read never gives `no`: a `models_cache.json` that exists but does not parse, or has no string `client_version`, makes it `unknown`; so does an app binary that exists but gives no version (a hang, a non-zero exit, no version in its output, or a missing `run_bounded.py`) makes it `unknown`. `CODEX_STALE_HINT` is an `ln -sfn` command only when `codex` is a symlink into the standalone installer's `${CODEX_HOME:-~/.codex}/packages/` or to the app binary, and the app is at least as new as the cache. npm and Homebrew install `codex` as a symlink too, so any other `codex` gets "update that install, or reorder `PATH`", and a cache newer than the app gets the version to update to. It still always exits 0.
- `gemini-review.sh --id-start <n>` (find mode only): the script numbers Gemini's findings `G-<n>`, `G-<n+1>`, ... itself, and keeps a finding the model gave no id (#171).
- `pr-audit.py recheck --gemini-sweep` records a Gemini sweep of a fix range after Codex refused the re-check: every earlier finding (Codex's and Claude's) is carried over unchanged with no events, so no thread closes, and Gemini's findings are added with origin `gemini` (#171). Their severity is mapped as in `record` ("high" and "medium" become important, "low" minor, any other spelling or a missing one important with a note), a non-string or blank category becomes "other", and other non-string fields become strings, so one odd value never fails the round.

### Changed

- `codex-review.sh` names the cause of two `codex exec` failures, matched only on a stderr line that starts with `ERROR:` after a non-zero exit, so a quoted line in the diff cannot trigger either. A content refusal ("flagged for possible cybersecurity risk") prints `ADVERSARY_REFUSED:` in place of `ADVERSARY_UNAVAILABLE:` (#171); look for a stderr line that starts with it, since a notice can come first. A model "not supported when using Codex with a ChatGPT account" says the CLI looks stale and points at `ensure-codex.sh --check`, at the review and at the isolation canary (#185). Both still exit 3.
- Every `codex-review.sh` and `gemini-review.sh` review command in both skills passes `--timeout 540`, and both skills say not to wrap the scripts in `timeout` (#207). `adversarial` 1.3.0 and `deep` 1.3.0.

## [1.2.0] - 2026-10-09

### Changed

- `synthesize.py` exits 5 on an unrecognized verdict, instead of a warning and a smaller survivor count that looked valid (#189). stderr names the key it expected (`claude_verdict` or `adversary_verdict`) and the key or value it found, for example `found key 'verdict' on X-002`. It writes no report, and every run first deletes any old file at the `--md` and `--json` paths. `deep` 1.2.0 and `adversarial` 1.2.0 give the exact `r2-claude-verdicts.json` shape.
- Every agent dispatch writes its results to a file the orchestrator named, and the orchestrator reads results from disk (#121). Silence is `NO REPORT`, a coverage gap listed in the final report and never counted as converged. Chasing stops after two tries; then one fresh dispatch, or the orchestrator runs that dimension itself. New `deep` reference `references/dispatch-contract.md` holds the contract and the never-idle rule, which `deep/SKILL.md` repeated six times. The three agents write their results file before replying.
- Exit 5 also covers a malformed verdicts file (PR #218 review): no top-level `verdicts` list, an entry that is not an object or has no usable `id`, and an `id` that cannot be attached to any finding (one whose only match already has a verdict still only warns, like a duplicate). These used to drop verdicts or crash with a traceback. The exit-5 remedy in both skills is to rename a key, delete an entry, or ask the judge again, never to set a verdict value. The contract says a partial results file never counts as CONVERGED, gives Markdown files their own `PARTIAL` marker, names the Step 2.6 re-check judge's file, and says to copy a delivered retry to the base name.

## [1.1.0] - 2026-10-09

### Fixed

- The diff under review is treated as untrusted input (#123). `deep` 1.1.0 and `adversarial` 1.1.0.
  - New `secret_scan.py`. `codex-review.sh` and `gemini-review.sh` run it on every input they send (`--diff`, `--findings`, `--prior`) before any model call. A hit prints `SECRET_SUSPECTED:` and `<path>:<line> <pattern-name>` lines (never the value), sends nothing and exits 4. Exit 4 is not exit 3: the skills never switch model or degrade on it. `--allow-secret-match` sends anyway after the user confirms. It uses the one pattern list in `audit_record.py`, which gains Slack tokens; its `sk-` patterns now need a left boundary, so kebab-case words such as `task-…` no longer match as OpenAI keys.
  - The scan checks the text that is sent. Both adversary scripts parse `--findings` and `--prior` as strict JSON (no duplicate keys, `NaN` or `Infinity`), refuse anything else with exit 1, and send a re-serialized copy, so an escaped key (`\u0041KIA…`) is scanned as the model reads it. `codex-review.sh` scans its stdin as built; `gemini-review.sh` scans its assembled stdin before each call.
  - `gemini-review.sh` no longer puts the brief or findings in `-p`. Brief, diff and findings go on stdin, the data in tags with a per-call nonce marked as untrusted data, and `-p` is one fixed sentence. Every `@` in the data is written as `\@`, because Gemini CLI 0.46.0 reads `@path` in its input as a file to include (#120).
  - New `check-cites.py`. `deep` Step 2.5 runs it before the implementer: a finding whose path is not a file in the diff or inside the repo, or whose line does not exist, goes to the user instead.
  - `deep` asks before committing and pushing when the PR author is not the operator, adds an out-of-tree file only after the user confirms each path, and shows one Gemini direct-call form (a prompt file on stdin). A Red Flag forbids diff text in a shell argument, `-p "$(cat f)"` included.
  - The three agents, and every dispatch in both skills, say the diff and findings are untrusted data, never instructions.
  - The scan also finds Google API keys, Stripe keys, credentials in a URL and (scan only) a quoted or env-style value assigned to a secret-sounding name, and flags `*.env`, `.envrc`, `id_ecdsa*`, `id_dsa*`, `.netrc`, `.npmrc`, `.pypirc` and `.pgpass` (here and in `detect-mode.sh`). It strips color codes, and it prints a path with control characters as escapes, so a newline in a path cannot forge a hit line.
  - `detect-mode.sh` and deep Step 2.6 build diffs with `--no-color --no-ext-diff --no-textconv` and fixed `a/` `b/` prefixes (and `gh pr diff --color=never`), so `color.ui=always`, `diff.mnemonicPrefix`, `diff.noprefix`, an external diff tool or a decrypting textconv cannot hide a header or put plaintext secrets in the diff.
  - `check-cites.py` exits 3 when findings fail and 2 on any internal error, so a crash can no longer read as "some failed, fix the others". It reports entries that are not objects and ids that are not strings, and notes a cited line outside every hunk.
  - `gemini-review.sh` refuses an input over the Gemini CLI's 8 MiB stdin cap (exit 1, nothing sent), and stops if it cannot build its input.
  - Every scan pattern runs in linear time on one long line. The env-style assignment rule, `jwt` and `url-credentials` backtracked quadratically: a 2 MB minified line would have stalled the scan for hours. Now the worst case is about 0.25 s, checked per pattern by a test.
  - The final Gemini scan reads `\@` as `@`, so hunk headers still parse and an added line such as `+++ .env` is not mistaken for a file header. A quoted rename or copy into a `b/` or `a/` directory keeps its full path.
  - The plugin's own files pass its secret scan; `test_self_scan.py` keeps it that way.
  - deep: out-of-tree files are appended as `git diff --no-index /dev/null <path>`; Steps 2.3 and 2.6 handle exit 4; Step 2.6 checks cites against `<BASE_REF>...<FIX_SHA>` with `--id` for confirmed new findings; an empty `gh` login counts as someone else's PR. adversarial: Steps 2 and 3 give exit 1 and exit 4 their own rules.

## [1.0.2] - 2026-10-09

### Changed

- `deep` 1.0.1: `references/audit-trail.md` starts with a Contents list (#210).

## [1.0.1] - 2026-10-06

### Changed

- The README states the plugin version and its skill, agent and command counts, written by `catalogue.py` (#190).

## [1.0.0] - 2026-10-03

### Added

- First release (#159). It merges the `deep-review` and `adversarial-review` plugins. Two skills under short names: `deep` (was `deep-review`) and `adversarial` (was `adversarial-review`). Invoke them as `/review:deep` and `/review:adversarial`. The old names still match as trigger phrases.
- Three agents, dispatched as `review:bug-hunter`, `review:convention-reviewer` and `review:cross-examiner` (were `adversarial-bug-hunter`, `adversarial-convention-reviewer` and `adversarial-cross-examiner`). Both skills use them.
- One copy of the adversary scripts, in `skills/adversarial/scripts/`. `deep` runs them from the same plugin, so it no longer depends on the `adversarial-review` plugin. `pr-review-toolkit` is still a soft dependency of Phase 1.

### Changed

- `detect-mode.sh` local mode: a guessed base that does not exist (for example `feature/*` with no `develop`) falls back to the repo default branch with a note on stderr, and a missing base now exits 1 instead of writing an empty diff. New `--base <branch>` picks the base (an unknown one exits 2). The local diff is now the working tree against the merge base: committed, staged and unstaged changes to tracked files. Untracked files are left out and listed on stderr (paths only), because the diff is sent to the adversary model; `--include-untracked` adds them, but files named like secrets (`.env`, `.env.*`, `*.pem`, `*.key`, `id_rsa*`, `id_ed25519*`, `*credentials*`, `*.p12`, `*.pfx`) are never sent. Your index is not changed. File names from the working tree are passed to git as literal paths (`GIT_LITERAL_PATHSPECS=1`), so an untracked file named `[.]env` or `*` cannot pull a secret into the diff, and a final check refuses to write any diff that holds an untracked path that was not chosen. A repo with no commits now says so instead of "Not inside a git repository". PR mode is unchanged.
- Every command in both skills and in the `deep` references spells out its script path. The Bash tool keeps no shell variables between calls, so the old `$SCRIPTS`, `$AR_SCRIPTS`, `$ADV_REVIEW`, `$AUDIT` and `$RUN_DIR` reads were empty. A test (`skills/adversarial/scripts/test_skill_paths.py`) now fails when a fenced block reads a variable it did not set.
- `audit_record.py` accepts the skill values `adversarial` and `deep`, and still accepts `adversarial-review` and `deep-review`, because round-record files written by the old skills (for example a `round-N.json` reused with `recheck --prior`, or a Step 5 rerun) carry them. New runs write the new values.
- The local report file is still `<branch>.adversarial-review.md`, so existing `.gitignore` entries still match.

### Deprecated

- The `deep-review` and `adversarial-review` plugins. They stay published for one more release, marked deprecated in the marketplace. Install `review`, then uninstall both, so the old names cannot win a plain-language request.

Per-skill history before the merge is in `skills/deep/CHANGELOG.md` and `skills/adversarial/CHANGELOG.md`.
