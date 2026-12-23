# Changelog

All notable changes to the **claude-code-skills** monorepo are documented here.
Each plugin and each skill also keeps its own `CHANGELOG.md`: `plugins/<group>/CHANGELOG.md` and `plugins/<group>/skills/<name>/CHANGELOG.md`.

Format: Monorepo-level events only. For per-skill change details, see `plugins/<group>/skills/<name>/CHANGELOG.md`.

## [Unreleased]

### Changed

- Synced harden-repo hooks to v1.6.1 (fleet-sync).

### Added

- **Gemini reviews can enforce an approved call cap (#478).** The shared launcher counts retries, re-checks, and opt-in liveness probes against the same limit. A review stops before it would exceed the cap.
- **Gemini reviews record one private usage line per CLI call (#471).** The review plugin records the CLI's token counts, timing, and caller metadata in `~/.claude/review/gemini-usage.jsonl`.
- **The docs-drift guard fails when a plugin version has no plugin CHANGELOG section (#460).** `scripts/check-docs.sh` runs a fourth check, `scripts/check-plugin-changelogs.py`: every `plugin.json` version needs a `## [<version>]` heading in its `plugins/<p>/CHANGELOG.md`. Preflight and the `docs-drift` CI job name the missing section, so a missed bump file shows up before review.
- **review 1.14.0: review:deep sends refuted non-minor findings to the Opus tiebreak when the confirm-rate guard fires (#457); re-checks see only the latest fix wave (#458); SKILL.md reads its own reference files (#462).** When a judge refutes almost everything, its refuted findings that are not minor no longer reach a "signed off" line unseen: they stay open until the T3 Opus tiebreak decides them. A second fix wave no longer marks an earlier fix or a rejected finding `missed`. Both SKILL.md files now spell reference paths `${CLAUDE_SKILL_DIR}/references/...`, and CI checks the review plugin too.
- **review 1.13.0: review:deep `--scope-brief <file>`, a default-off shadow scope check (#451).** The convention-reviewer also says what in the diff can be deleted, reused or deferred without losing an approved outcome, in a separate `scope.json`. It is never a finding, never judged or fixed, and never posted. Part 1 of the scope-check pilot; the ship side is in claude-code-config.
- **review 1.12.0: review:deep's SKILL.md fits under the 20,000-char re-attach cut (#447).** After compaction the harness re-attaches a skill cut at 20,000 chars, which used to land inside Step 2.2. Phase 1 (never run on the default tiered lane) and Steps 2.0 to 2.6 now live in references, each read at the step that first uses it. The quick-look pointer names `/code-review`, and Phase 1 says `pr-review-toolkit` is optional (#454).
- **review 1.11.0: the review audit trail posts one PR comment per round, not a thread per finding (#341).** Several reviews at once had tripped GitHub's per-account rate limit and blocked every session for up to 50 minutes. Each round is one summary review, edited in place on a rerun; `pr-audit.py open-threads` opens inline threads at the end only for findings still open (at most 10); a rate limit gets one spaced retry per run, then a report. `post --style threads` keeps the old trail for one release.
- **github-board 1.9.0: a `Week` iteration field on Weekly Focus, stamped on every closed card (#455).** `sync` stamps each closed issue's card with the week it closed in, so `status:Done week:@current` shows this week's finished work. `backfill-week --since` stamps older weeks.
- **review 1.10.0: `/review:deep --recheck-cap N` and an unsigned-reason line (#440).** Callers set the re-check cap (1 to 6, default 3), and a run that is not signed off prints why: `cap`, `claude-only`, `stopped` or `other`.
- **skill-kit 1.4.5: Plugin validation warns about unlisted dependencies (#64).** Both validator copies report the skill path, line and identifier for references to plugins outside the marketplace.

### Fixed

- **statusline 1.0.4 disables Git hooks on every statusline Git call (#469).** Rendering the statusline in a checkout cannot run its Git hooks when Git refreshes the index.
- **Review dispatches now forbid changes to running services (#231).** Reviewers propose probes that need a state change and leave execution to the orchestrator.
- **A statusline version bump no longer fails `statusline-tests` (#465).** `plugins/statusline/tests/test_structure.py` checks that `plugin.json` and each skill's `metadata.version` are semver and that `plugin.json` matches the CHANGELOG's top version, instead of pinning literal versions.
- **demo-video 1.3.1, github-board 1.9.1, skill-kit 1.4.4, spec 1.0.8, statusline 1.0.3: skills read their own reference files, never a same-named file in your project (#70).** Every `references/<file>` read site in a SKILL.md is now spelled `${CLAUDE_SKILL_DIR}/references/<file>`, which Claude Code turns into the skill's own path. `scripts/check-skill-commands.py` fails on a bare one, and CI runs that rule (`--only references`) on every plugin except `review` (#462).
- **review 1.9.1: the secret scan no longer flags a quoted `$VAR` file path as a secret (#441).** A value made only of shell variables and path text is exempt unless part of it looks like a secret; a `${VAR:-default}` holding a token is now reported.
- **github-board 1.8.4: promote-shipped's `inventory-board.sh` exits 6 on a short board read (#316).** It checks the items it collected against the board's `totalCount`, so a partial board no longer passes as complete.

## [4.6.1] - 2026-12-01

### Security

- **`pytest.txt` pins pytest 9.0.3 for Python 3.10+; the Python 3.9 CI jobs still install 8.4.2 (#422).** The file holds two hash-pinned sets split by `python_version` markers, so the 3.10+ set gets the GHSA-6w46-j5rx-g56g fix and the iniconfig 2.3.1, packaging 26.4 and pluggy 1.7.0 bumps. The github-board-tests and statusline-tests jobs run Python 3.9, so they keep pytest 8.4.2, iniconfig 2.1.0, packaging 26.3 and pluggy 1.6.0.

### Changed

- CI: bump pytest to 9.2.0 for Python 3.10+, still hash-pinned (#425).

## [4.6.0] - 2026-11-29

### Added

- **Skills pass untrusted text to the shell by file, and installs are pinned and asked for (#366, #371).** review:deep works out branch names in the shell; context:shield takes `--summary-file`/`--reason-file`; demo-video's curator returns a URL that the new `fetch-music.sh` checks against an allow-list, and its narrator runs `generate-voiceover.sh`. demo-video pins every package and installs nothing without `--install`; figma serves with `python3 -m http.server` on 127.0.0.1. review 1.7.0, context 1.4.0, demo-video 1.2.0, ui-design 1.1.2.

### Changed

- CI: bump actions/checkout to v7.0.1 and actions/setup-python to v7.1.0, still SHA-pinned (#392).

### Fixed

- **review:deep no longer treats your own PR as someone else's because of a `Co-Authored-By: Claude` trailer (#391).** The trust check reads each commit's git author only. review 1.7.2

### Security

- **skill-kit 1.4.3: the workflow templates and `apply-branch-protection.sh` are safer, and printed install snippets use a private temp directory (#374, #376).** The templates grant `contents: read`, pin checkout by SHA and do not persist credentials. `apply-branch-protection.sh` requires the checks each layout reports, never changes an existing ruleset without `--replace`, exits non-zero when a `gh` call fails, and skips archived repos. `--replace` keeps the live required checks and their app binding, adds the proposed ones, and takes approvals and bypass from the proposal. Rulesets inherited from an organization are ignored. Install and uninstall snippets clone into `mktemp -d`, not `/tmp/ccs`.
- **github-board 1.8.3: promote-shipped keeps its temp files in a private run directory (#376).** It no longer writes fixed `/tmp/release-board-*.json` names.
- **ui-design 1.1.3: figma Workflow C writes `tokens.html` into a `mktemp -d` directory (#376).** It no longer uses `/tmp/tokens.html`.
- **CI installs pytest from a hash-pinned requirements file, and docs no longer carry home paths (#374, #375).**
- **skill-kit 1.4.2: publish stops when a published copy holds a secret-like file, instead of cleaning it up (#401).** A sync names every `.env*`, `*.pem` or `*.key` file (any letter case) in `plugins/` or a top-level skill copy and exits 1 with nothing written. A rebuild over a read-only folder now finishes and keeps the plugin README. The `--skills` scope and symlink time-of-check items moved to #409.
- **github-board 1.8.2: prune-branches checks PRs in origin's repo, not gh's default repo (#400).** In a fork whose gh default is upstream, an upstream PR no longer counts as proof that a branch merged, and PR closes go to origin. Origin must be a remote URL: a local path, a `file://` URL or an origin gh cannot read (an SSH host alias) stops the run before the audit. A push URL for another repo or host, or one gh cannot read, makes `--delete` refuse. plan-milestones and plan-week: a mid-line unclosed `<!--` no longer hides a later `Closes #N`, as on GitHub.
- **review 1.9.0: the trust check reads the PR's base from the PR's own repository, and a re-check with no reasons is not a sign-off (#384, #388).** A fork `origin` no longer supplies the base, changed instruction files come from the same scope as the review diff, and every run-code step in review:deep's docs carries an explicit gate marker. A `resolved` re-check with an empty reason closes nothing, and a fired confirm-rate guard is shown next to the sign-off. skill-kit 1.4.1: `validate-plugin.sh` reads YAML tags, anchors and aliases in agent `tools:` lines. See `plugins/review/CHANGELOG.md`.
- **review 1.8.0: on a PR you did not write, the audit trail posts only adversary findings Claude confirmed (#364), plus small hardening (#377).** Other adversary findings get a summary row with no text, and adversary text in replies is withheld. A new `pr_trust.py post` decides who wrote the PR: you opened it from a branch in this repo, and every commit maps to you. Posted text masks long encoded runs, and its @mentions notify nobody. The changed-file list can no longer be forged by an added line. Gemini error output is redacted. The secret scan knows GitLab, npm, Hugging Face, PyPI and SendGrid tokens. Install hints are pinned. See `plugins/review/CHANGELOG.md`.
- **review 1.7.1: one locked-down way to start Gemini, and no review file written when the file itself is a symlink (#363, #373).** New `gemini-launch.sh` is the only place that starts `gemini` for a review. It runs Gemini with a minimal environment and your own Gemini hooks turned off, and stops when the bundled policy or settings bytes differ from their pinned SHA-256 values. New `safe_write.py` refuses to write the local report, the fallback audit file or `.gitignore` when the file itself is a symlink or not a regular file (parent folders are not checked). See `plugins/review/CHANGELOG.md`.
- **skill-kit 1.4.0: publish refuses sources outside its allowed roots and symlinks in what it copies; `--init` needs `--public` and a clean secret scan (#370).** `prepare-plugin.sh` and `sync-monorepo.sh` stop with exit 1, before writing, on a skill, command, agent or hooks source outside the manifest dir, `$SKILLS_HOME`, `$MONOREPO_DIR`, `~/.claude/commands` and `~/.claude/agents`, and on any symlink in what they copy or under `plugins/`. `.env*`, `*.pem`, `*.key`, `__pycache__`, `*.pyc` and `node_modules` are left out. Typed skill names and GitHub users in `sync-individual-repos.sh` and `prepare-skill-repo.sh` are limited to letters, digits, `.`, `_` and `-`. `sync-monorepo.sh --init` needs `--public` and stops on a likely secret in the first commit, with no override.
- **skill-kit 1.4.0, dev-flow 1.2.0, demo-video 1.3.0: small hardening (#379).** `install-plugin.sh` replaces or removes only skills it installed (a receipt per skill; `--force` replaces; skills installed before receipts existed are skipped on install until `--force`). `release-monorepo.sh` pushes `main` and the new tag only. `dev-flow:worktree create` installs dependencies only with the new `--install` flag. demo-video writes verifier frames under the analysis directory, the scaffold ships a `.gitignore`, and `record` tells you the whole screen is captured.
- **github-board: small hardening items (#378).** prune-branches deletes a finished hotfix or release branch only when a merged PR from this repo has its exact tip. Config and cache files are written mode 600. A PR body full of unclosed `<!--` no longer takes seconds to read. `gh api` gets ids with `-f`, and every `-F` value is checked as a number first. github-board 1.8.1.

## [4.5.0] - 2026-11-28

### Added

- **review:deep runs no code from someone else's change before a yes, and every agent declares its tools (#360, #361).** review 1.6.0, context 1.2.0, demo-video 1.1.0, github-board 1.7.0, ui-design 1.1.0, skill-kit 1.3.1. `validate-plugin.sh` now fails an agent without a `tools:` line.
- **CI: Dependabot keeps the GitHub Actions in `.github/workflows/` up to date (#356).** New `.github/dependabot.yml` opens one grouped weekly PR against `develop`, labelled `dependencies`. Dependabot alerts and security updates are now on for the repo.

### Security

- **Contributor PRs can be reviewed without running their hooks, and CI checks the hook files (#365).** New `scripts/review-untrusted-pr.sh <PR>` fetches a PR into a worktree outside the repo, checks its hook files against `develop`'s pins without running anything from the PR, and prints the `claude --safe-mode` launch line. New `scripts/hook-pins.json` pins the four `.claude/hooks/` files, `scripts/pre-commit.sh`, `.claude/settings.json` and `.codex/hooks.json` by sha256. `scripts/check-hook-pins.py` checks them, and the new `hook-pins` CI job runs it. New `.github/CODEOWNERS` covers `.claude/`, `.codex/`, `scripts/` and `.github/`. CONTRIBUTING.md now says what each of these does and doesn't enforce.
- **context:shield checks manifest numbers and uses a private run directory (#367).** `manage-manifest.sh` and `visualize.sh` refuse numbers that are not plain whole numbers. `create` makes a mode-700 directory when `--output-dir` is left out, and refuses symlinked run directories and manifests. context 1.3.0.
- **spec and figma treat issue and design text as data (#372).** `spec:create`, `spec:implement` and `ui-design:figma` say not to follow instructions found in issues, specs or designs. `spec:implement` asks before running a command from the spec and before pushing. spec 1.0.7, ui-design 1.1.1.
- Publishing now stops before writing output if a plugin, skill, command or agent name in `plugin-manifest.json` is empty, is `.` or `..`, or contains `/` or a control character. The error names the manifest and field. `--skills` and `--add` names that are `.` or `..` or contain `/` or a control character are refused the same way (#94).
- **CI: workflow actions are pinned to commit SHAs, and the workflow token is read-only (#358).** `validate-skill.yml` pins `actions/checkout` (v4.4.0) and `actions/setup-python` (v5.6.0) by SHA and sets `permissions: contents: read`. New `SECURITY.md` asks for private vulnerability reports.
- **github-board 1.8.0: `triage-issues` and `prune-branches` ask before they write (#368, #369).** `triage-issues` treats issue text as data and shows one preview of every close, comment, edit and label before a single yes. `prune-branches` deletes a remote branch only when its tip is merged, uses a lease on the audited SHA, and needs the dry run's `--confirm <token>`. See `plugins/github-board/CHANGELOG.md`.

## [4.4.0] - 2026-11-28

### Changed

- Synced harden-repo hooks to v1.5.0 (fleet-sync).

### Added

- **`github-board` 1.6.0: `plan-milestones` asks for the shortest path to the next release first (#350).** `milestone-report.sh --release` reports the last tag, the commits since it and the numbered milestones. `milestones.max_numbered_open` caps how many carry version numbers. `apply-plan.sh` can rename and close milestones. See `plugins/github-board/CHANGELOG.md`.
- **`github-board` 1.5.0: `weekly-focus.py start REPO#N...` sets This week and Status In Progress (#322).** claude-code-config's `/ship` calls it when a run starts. See `plugins/github-board/CHANGELOG.md`.

### Fixed

- **`github-board` 1.5.1: `plan-week` `sync` reads every open issue past GitHub's 1,000-result search cap (#347).** An over-cap search is split into `created:` date ranges and merged. See `plugins/github-board/CHANGELOG.md`.
- **`review` 1.5.1: `pr-audit.py post` paces writes and retries on GitHub's secondary rate limit (#292).** `post` now posts more slowly: a 1 s gap is shared by every run on the machine, it waits and retries on the limit, and it stops cleanly so a rerun posts what is missing. See `plugins/review/CHANGELOG.md`.
- **CI: jobs run on `ubuntu-24.04`, not `ubuntu-latest`.** `ubuntu-latest` moved to Ubuntu 26.04, which `actions/setup-python` has no Python 3.9 for, so every Python job failed at setup (found on PR #331).
- **Repo hooks: refreshed to harden-repo 1.3.2, so a worktree `/ship` can push and open PRs (#335).** The four hooks in `.claude/hooks/` (`prevent-direct-push.py`, `require-preflight.py`, `update-changelog-before-pr.py`, `validate-branch-name.py`) now read the tool payload's `cwd`. Before, they judged a worktree push or PR against the main checkout. `scripts/commit-preflight.sh` now writes `head`, `tree` and `worktree` into its token, which the new `require-preflight.py` requires. It reads the staged tree before the staged file list, refuses to write a token when the tree changes during the run, and takes the hook's token lock while it writes. New `scripts/test-commit-preflight.sh` runs the real script and hook in a throwaway clone (8 cases) in `validate-plugin-tests`. A branch whose `commit-preflight.sh` predates this change must merge `develop` before it can commit.

## [4.3.0] - 2026-11-08

### Added

- **`github-board` 1.4.0: `plan-week sync` drains old Done cards out of This week, Next and Later (#290).** It clears the Focus of a Done card closed more than 7 days ago, at most 100 per run. See `plugins/github-board/CHANGELOG.md`.
- **`github-board` 1.3.0: `plan-week sync` files new cards into Next or Later, and backfills issues closed this week (#280, #281).** Next holds Security lane cards and P1/P2 issues in the current milestone. Completed issues closed since Monday land in This week. See `plugins/github-board/CHANGELOG.md`.
- **`review` 1.5.0: `review:deep` stops patching a rule after two fix-caused rounds in a row and asks for a redesign (#284).** With Codex as the adversary, implementer dispatches carry `cx-declined: codex-adversary` so fixes are not sent to Codex (#276). See `plugins/review/CHANGELOG.md`.
- **CI: a red test job now blocks a merge to `develop` (#291).** New `required-checks` job in `validate-skill.yml` needs the other 17 jobs, runs even when one fails, and fails unless each passed or skipped. The `develop` ruleset requires it next to `validate-skills` and `validate-plugins`. `scripts/check-required-checks.py` fails the job when its `needs` list misses a workflow job or a job line it cannot read. `scripts/check-needs-results.sh` reads the job results and fails closed on empty or invalid input. Their tests, `scripts/test-check-required-checks.sh` and `scripts/test-check-needs-results.sh`, run in `validate-plugin-tests`.

## [4.2.1] - 2026-10-27

### Fixed

- **`github-board` 1.2.5: `plan-week sync` sets a closed issue's card to Done (#264).** The board's own "Item closed" workflow can be undone by a later workflow run, which left closed cards in Todo. `sync --json` lists the moved cards in `marked_done`. See `plugins/github-board/CHANGELOG.md`.
- **`scripts/bump-version.sh` reads the highest `vX.Y.Z` tag, not the nearest one (#255).** `git describe` found an older release on develop (3.20.0 after v4.2.0), so `patch` would have made 3.20.1. Pre-release and partial tags are ignored. New `scripts/test-bump-version.sh` runs in CI as `bump-version-tests`.
- **`review` 1.4.1: `pr-audit.py post` no longer invents an `unknown-branch.adversarial-review.md` fallback (#266, PR #267 by bfs2021).** It writes a local file only with `--fallback-out`. See `plugins/review/CHANGELOG.md`.

## [4.2.0] - 2026-10-21

### Added

- **`review`: tiered lane for `deep` (`--lane tiered`; abhattacherjee/cc-token-router#193).** Two Sonnet reviewers plus Codex in round 1, and a Sonnet test-quality pass when tests or guards change. A Sonnet judge, one Opus call per pass to break ties, fixes on Sonnet, and a Codex re-check as the sign-off (Gemini when Codex is unavailable). It became the default in 1.4.0 (see Changed). See `plugins/review/CHANGELOG.md`.

### Fixed

- **`review`: concede-or-defend outcomes reach `report.json`, and fixture names no longer trip the secret scan (abhattacherjee/cc-token-router#193).** `synthesize.py --decisions` applies the R3 outcomes, so findings the tiebreak upheld no longer read `rejected`. A captured-output fixture (`*.stdout`, `*.stderr`, `*.exit`) such as `extra-no-credentials.stderr` is no longer flagged for `*credentials*` in its name; other secret names such as `.env.stdout` still are, and its contents are still scanned. The adversary prompts say to judge correctness, with a plan or spec as context only. Every judge, the tiebreak included, now counts a test that cannot fail as a defect. See `plugins/review/CHANGELOG.md`.
- **`review` 1.3.0: bounded Gemini calls, a stale Codex CLI named, and a Gemini sweep when Codex refuses a re-check (#53, #207, #185, #171).** `gemini-review.sh` takes `--timeout` (default 540 s) and kills a hung call's process group, exiting 3. Every review command in both skills passes `--timeout 540`. `ensure-codex.sh` prints `CODEX_STALE`, and `codex-review.sh` says the CLI looks stale on a "not supported when using Codex with a ChatGPT account" error. A Codex content refusal exits 3 as `ADVERSARY_REFUSED:`; `deep` (1.3.0) then has Gemini sweep the fix range and leaves the Codex threads open. `adversarial` 1.3.0. See `plugins/review/CHANGELOG.md`.
- **`github-board` 1.2.3: a draft PR no longer pins its issue to This week (#234).** `plan-week` (2.0.1) `sync` skips draft PRs when it looks for work in progress, so a card moved to Later stays there while its PR is a draft. See `plugins/github-board/CHANGELOG.md`.
- **`github-board` 1.2.4: the 2026-10-20 deep-review fixes, ported onto develop (#249).** Six skills: a NOT_FOUND user lookup reaches the organization fallback, `apply-plan.sh` does not repost a rationale, `Fixes:#N` with no space counts, `cleanup-branches.sh` keeps a local branch with commits the merged PR did not have, truncated searches warn, and the docs' flags and exit codes match the scripts. See `plugins/github-board/CHANGELOG.md`.

### Changed

- **`review` 1.3.1: `deep` dispatches its implementer sub-agents on Sonnet (#237).** Phase 1 step 3 and Step 2.5 say `model: "sonnet"`, with Opus only when any fix in the spec touches a security gate, a data migration or a destructive path. Reviewer dispatches keep their models. See `plugins/review/CHANGELOG.md`.
- **`review` 1.4.0: `deep` runs the tiered lane by default (abhattacherjee/cc-token-router#193).** A replay on five past PRs passed its gate. `bug-hunter` is on Sonnet; `--lane legacy`, `--phase1-only` and `--phase2-only` run the old two-phase flow, which dispatches `bug-hunter` with `model: "opus"`. `adversarial` 1.4.0 runs `bug-hunter` on Sonnet. See `plugins/review/CHANGELOG.md`.

## [4.1.0] - 2026-10-11

### Fixed

- **`review` 1.2.0: `synthesize.py` stops on an unrecognized verdict, and dispatched agents deliver to a file (#189, #121).** `synthesize.py` exits 5, names the key it expected and what it found, and writes no report, instead of reporting fewer survivors as if the run were valid. `deep` 1.2.0 and `adversarial` 1.2.0 give the exact `r2-claude-verdicts.json` shape. Every review dispatch writes its results to a named run-directory file before replying and the orchestrator reads that file; silence is `NO REPORT` in the final report, with a chase cap of two. New `deep` reference `references/dispatch-contract.md`. See `plugins/review/CHANGELOG.md`.
- **`review` 1.1.0: the diff under review is untrusted input (#123).** `codex-review.sh` and `gemini-review.sh` run the new `secret_scan.py` on everything they send and exit 4 (`SECRET_SUSPECTED`) on a hit, which the skills never treat as an unavailable adversary. `gemini-review.sh` sends the brief, diff and findings on stdin in nonce-tagged blocks with a fixed `-p`, and escapes `@` so the Gemini CLI does not include files (#120). `deep` (1.1.0) runs the new `check-cites.py` before its implementer, asks before pushing someone else's PR, confirms each out-of-tree file, and forbids diff text in a shell argument. `adversarial` 1.1.0. See `plugins/review/CHANGELOG.md`.
- **`github-board` 1.2.1: `GH_HOST` in `find-promotable.sh` issue URLs, and an RE2 guard that allows named captures (#208).** `promote-shipped` (2.1.2) matches a closing keyword's issue URL on `$GH_HOST` (else github.com), like `release-reconcile.sh`. The `--jq` regex test flags look-around and backreferences only, not `(?<name>...)`. See `plugins/github-board/CHANGELOG.md`.

### Added

- **`github-board` 1.2.0: the next-release milestone on merge, and a release check on every plan (#204, part of #180).** `move-card` (2.1.0) sets the next-release milestone when an issue moves to a post-merge column. `plan-milestones` (2.2.0) step 0, `release-reconcile.sh`, checks each closed issue a merged PR names against the release tag that shipped it, flags issues closed through an unmerged PR, and writes `closed_moves` for `apply-plan.sh`. Both use one shared helper in `lib/config.py`, which `promote-shipped` (2.1.1) now uses too. See `plugins/github-board/CHANGELOG.md`.
- **`github-board` 1.1.0: release milestones where the release is known (#203, part of #180).** `plan-milestones` (2.1.0) writes every milestone through REST by number, so an issue can move into a closed milestone, and takes `closed_moves` (closed issues only) with no rationale or comment. It checks the whole plan before any write; a failed write prints gh's error and exits 1. `promote-shipped` (2.1.0) sets the release milestone of each shipped `merged` item: the exact `vX.Y.Z` title, else `vX.Y`. See `plugins/github-board/CHANGELOG.md`.

### Changed

- **`validate-skill.sh` enforces Anthropic's skill authoring rules (#214).** It fails a SKILL.md body of 500 lines or more (exactly 500 used to pass), a `name` containing `anthropic` or `claude`, a `.md` file in the skill that SKILL.md does not name and no script reads, and a `.md` file over 100 lines with no `## Contents` heading in its first 30 lines. The last three use the rules of `scripts/check-skill-structure.py`, and a parity case in `scripts/test-check-skill-structure.sh` runs both scripts on 57 fixtures and fails if their verdicts differ. Both skip `CONTRIBUTING.md` and dot-directories, which individual skill repos carry, and a top-level `tests/` directory (test fixtures). The Python checker now ends lines on LF only, treats only ASCII as whitespace, reads files as bytes, does not enter symlinked directories, and reports an unreadable file or directory as a violation instead of a traceback. `skill-kit` 1.3.0: `author` 1.1.0 teaches gerund names, a reason for every script constant, the `head -100` reason for one-level references, and evaluations first. The validator copies bump `context` 1.1.0 and `dev-flow` 1.1.0. See each plugin's `CHANGELOG.md`.
- **Skill authoring audit (#210): a structure checker, contents lists, linked references, safe git steps and shorter SKILL.md files.** `scripts/check-skill-structure.py` checks every plugin skill: a SKILL.md body under 500 lines, every `.md` file in a skill directory linked from its SKILL.md (or read by one of its scripts), and a `## Contents` list in the first 30 lines of every such file over 100 lines. `scripts/check-docs.sh` runs it, so `commit-preflight.sh` and the `docs-drift` CI job do too, and `scripts/test-check-skill-structure.sh` tests it. `skill-kit` 1.2.0: `publish` syncs on a branch and opens a PR instead of `git add -A` and a push to `main`; `release-monorepo.sh` releases only from an up-to-date `main` and takes `--co-author` instead of a hard-coded trailer; `extract` calls the new `scripts/find-skills.sh`. `spec` 1.0.6: `implement` stages named paths and uses the session's own commit attribution. Patch releases trim repeated or general text: `context` 1.0.4, `demo-video` 1.0.2, `dev-flow` 1.0.3, `github-board` 1.2.2, `review` 1.0.2, `statusline` 1.0.2, `ui-design` 1.0.2. See each plugin's `CHANGELOG.md`.

## [4.0.0] - 2026-10-07

### Added

- Plugin consolidation design (`docs/superpowers/specs/2026-10-03-plugin-consolidation-design.md`, epic #156): one plugin per workflow, no bare skill copies, and the four standalone skill repos archived.
- The `claudeception` skill's `examples/` and `resources/`, brought in from the standalone repo ahead of archiving it (#157). They now ship in `plugins/skill-kit/skills/extract/`; the bare `claudeception/` directory was removed in #167.
- **`statusline` plugin 1.0.0 (#158).** One install replaces `context-bar`, `custom-statusline` and `statusline-creator`, with three skills: `install` (was `install-statusline`), `create` (was `statusline-creator`) and `context-bar`. `install` and `create` no longer overwrite a statusline script they did not write: each script they write carries `# managed-by: statusline-plugin` on line 2, anything else is left alone (exit 3) unless `--force`, and every replaced file is backed up first. A `settings.json` that is not one JSON object stops the install before anything is written. `context-bar` finds the current session's transcript instead of one hardcoded project's. Security fixes in the shipped statuslines: a private per-directory git cache instead of a shared `/tmp` file, control characters stripped from printed names, constant printf formats, and git run with `core.fsmonitor` off. New CI job `statusline-tests` runs the suite on Ubuntu (bash 5) and macOS (bash 3.2).
- **`review` plugin 1.0.0 (#159).** One install replaces `deep-review` and `adversarial-review`, with two skills, `deep` (was `deep-review`) and `adversarial` (was `adversarial-review`), invoked as `/review:deep` and `/review:adversarial`. The three agents are `review:bug-hunter`, `review:convention-reviewer` and `review:cross-examiner` (were `adversarial-bug-hunter`, `adversarial-convention-reviewer` and `adversarial-cross-examiner`). Every command in both skills spells out its script path, because the Bash tool keeps no shell variables between calls and the old `$SCRIPTS`, `$AR_SCRIPTS`, `$ADV_REVIEW`, `$AUDIT` and `$RUN_DIR` reads were empty. `test_skill_paths.py` fails when a fenced block reads a variable it did not set. Round records accept the skill values `deep` and `adversarial`, and still accept `deep-review` and `adversarial-review`, because round-record files written by the old skills (for example a `round-N.json` reused with `recheck --prior`, or a Step 5 rerun) carry them. A `review-tests` CI job runs the moved suite.
- **`spec` plugin 1.0.0 (#160).** One install replaces `spec-creator`, `spec-review` and `spec-implement`, with three skills: `create` (was `spec-creator`), `review` (was `spec-review`) and `implement` (was `spec-implement`), invoked as `/spec:create`, `/spec:review` and `/spec:implement`. The old names still match as trigger phrases. Every script command in the three `SKILL.md` files now calls `"${CLAUDE_SKILL_DIR}/scripts/<name>.sh"`. The old `./scripts/<name>.sh` resolved against the user's project, not the skill, so the commands did not run as written. `spec:review` read `$SPEC_FILE` in a block that never set it; that is now a `<SPEC_FILE>` placeholder.
- `scripts/check-skill-commands.py`, with tests in `scripts/test-check-skill-commands.sh`. It checks, from the text alone, that every script path in a plugin's `SKILL.md` and `references/*.md` exists and is executable, and that no command reads a variable it did not set. It does not run the commands. It uses the `review` plugin's analyzer. CI runs it on `plugins/spec`, `plugins/review` and `plugins/skill-kit`; other plugins can opt in (#151).
- Smoke tests for every `spec` script in `plugins/spec/tests/run-tests.sh`, which also run every script command written in the three `SKILL.md` files, and a `spec-tests` CI job on ubuntu and macos (bash 3.2).
- **`skill-kit` plugin 1.0.0 (#161, #105).** One install replaces the `skill-authoring` plugin, the `skill-publishing` plugin and the bare `claudeception` skill, with three skills: `author` (was `skill-authoring`), `publish` (was `skill-publishing`) and `extract` (was `claudeception`), invoked as `/skill-kit:author`, `/skill-kit:publish` and `/skill-kit:extract`. Every command in the three `SKILL.md` files calls its scripts in a form that works from the project directory, checked statically (each skill was also run once through headless Claude): `check-skill-commands.py` went from 60 problems to 0. `claudeception-activator.sh` tells Claude to use `Skill(skill-kit:extract)` and stays opt-in. `plugins/skill-kit/skills/publish/` is the source of truth for the publishing scripts. The deprecated `plugins/skill-publishing/` copy is frozen until #167 and is not tested. The old loose `~/.claude/skills/skill-publishing` clone is removed at the post-merge cut-over (#105).
- Smoke tests for the `skill-kit` scripts in `plugins/skill-kit/tests/run-tests.sh` and a `skill-kit-tests` CI job on ubuntu (bash 5) and macos (bash 3.2). `check-skill-commands.py` runs on `plugins/skill-kit` in CI. `sync-individual-repos.sh` no longer dies after the first skill under bash 4.1+ (`((n++))` on a zero counter under `set -e`). `extract` keeps the upstream Claudeception MIT notice in `skills/extract/LICENSE`.
- **`AGENTS.md` (#177).** Codex now gets the repo's Git Flow and validation rules, the same as `CLAUDE.md` gives Claude Code.
- **`context` plugin 1.0.0 (#163, #176).** One install replaces the `context-shield` plugin and the bare `conversation-search` skill, with two skills, `shield` (was `context-shield`) and `search` (was `conversation-search`), invoked as `/context:shield` and `/context:search`, and two agents, `context:content-distiller` and `context:conversation-summarizer`. The summarizer was only in `~/.claude/agents/` and is now in the repo. Both skills start their agents by plugin agent type and run their scripts through `${CLAUDE_SKILL_DIR}`. The old names still match as trigger phrases.
- Smoke tests for the `context` scripts in `plugins/context/tests/run-tests.sh` and a `context-tests` CI job on ubuntu (bash 5) and macos (bash 3.2). `check-skill-commands.py` runs on `plugins/context` in CI. `search-conversations.sh` no longer stops with `unbound variable` on bash 3.2, reads `--deep` topics as literal text, escapes backslashes in filter values, and no longer keeps a conversation created exactly at the `--before` midnight (see `plugins/context/CHANGELOG.md`).
- `context` fixes found in review (#163). `shield`: `manage-manifest.sh` runs on jq 1.6 (an unquoted `label` key and a `$label` variable were syntax errors there), `next-batch` passes the manifest `task` to the distiller, `mark-done` rejects an index outside the manifest instead of padding it, the new `mark-failed --index N --reason TEXT` records a source the agent could not read (`next-batch` skips it, `summaries` lists it apart, `status` can report `BLOCKED`), and `visualize.sh` runs with empty `--labels` on bash 3.2. `search`: `--limit` and `--max-messages` must be integers (`--limit` used to run as jq code), `--after` and `--before` reject anything but `YYYY-MM-DD` or a full ISO timestamp (exit 2, was an empty list), a malformed `sessions-index.json` is skipped with a warning on stderr, and the summarizer example uses `Agent(...)`. Several tests that could not fail now can.
- **`dev-flow` plugin 1.0.0 (#165).** One install replaces the bare `worktree` and `changelog-keeper` skills, with two skills, `worktree` and `changelog` (was `changelog-keeper`), invoked as `/dev-flow:worktree` and `/dev-flow:changelog`. The old names still match as trigger phrases.
- **`ui-design` plugin 1.0.0 (#164).** One install replaces the `figma-ui-designer` plugin and the bare `figma-ui-designer` skill, with the skill `figma` (was `figma-ui-designer`), invoked as `/ui-design:figma`, and the `figma-ux-expert` agent. `figma` starts it as `ui-design:figma-ux-expert`; the old text started a general-purpose agent and pointed it at `~/.claude/agents/figma-ux-expert.md`.
- Smoke tests for both plugins in `plugins/dev-flow/tests/run-tests.sh` and `plugins/ui-design/tests/run-tests.sh`, and CI jobs `dev-flow-tests` and `ui-design-tests` on ubuntu (bash 5) and macos (bash 3.2). `check-skill-commands.py` runs on `plugins/dev-flow` and `plugins/ui-design` too. Every script command in the three `SKILL.md` files is written to run from your project directory, through `"${CLAUDE_SKILL_DIR}/scripts/<name>.sh"` (checked statically by `check-skill-commands.py`; each skill was also run once by explicit invocation from a temp project).
- `dev-flow` and `ui-design` fixes found while writing the tests and in review (#165, #164). `changelog`: a write replaced the whole `[Unreleased]` block, losing hand-written bullets, later sections not headed `## [` and footer links. It now only adds bullets to the matching `### <Category>` and checks that every old line is still there, in order, before it replaces the file. `--version` moves `[Unreleased]` into the new section, also when there are no new commits (exit 1, "nothing to release", when `[Unreleased]` is empty too), and refuses a version that exists. A bullet already in `[Unreleased]` under the same category is not added again, but a new commit whose subject is in a released section is, and a CRLF file stays CRLF. A run without `--since` starts at the tag of the newest versioned heading, whatever its form (`v1.1.0-rc1` too), and exits 1 instead of listing released commits again when that tag is not reachable from HEAD. A `CHANGELOG.md` heading such as `## [--output=x]` was passed to git as an option, and the write followed a symlinked `CHANGELOG.md` or went into a directory named `CHANGELOG.md`. All are closed. With no versioned heading, only final release tags (`v1.2.3`, `1.2.3`) set the start point, `--since` takes `HEAD~2` and `v1.0.0^`, a bad `--since` exits 1, backslashes in subjects stay as typed, the first commit is no longer dropped, and linked worktrees work. `worktree`: `remove` no longer forces, so it keeps uncommitted work, and git-ignored files outside `node_modules/` such as `.env`, unless you pass `--force`, also when `status.showUntrackedFiles=no` is set. Worktrees are found by branch, not by directory name. New branches start from `origin/develop`, else `develop`, `origin/HEAD`'s branch or `main`, with no upstream. Printed commands are quoted, and the `remove` and `install` lines use the absolute script path, and `npm install` runs wherever there is a `package.json` and exits 1 when it fails. `figma`: `extract-design-tokens.sh` no longer stops with `unbound variable` when a project has no CSS file, uses the first CSS file that has `:root` variables, keeps a dark `@media` `:root` and dark selectors such as `:root.dark` and `[data-theme="dark"]` out of the light set, reads tokens inside `@layer`, ignores braces in comments and quoted values, reads CRLF files, warns when it finds nothing, and its JSON is always valid, with `null` for each value not found.
- **`demo-video` plugin 1.0.0 (#162).** One install replaces the `smart-screen-recorder` plugin (4.3.0) and the `product-video-creation` plugin (2.0.0), with two skills, `record` (was `smart-screen-recorder`) and `produce` (was `product-video-creation`), invoked as `/demo-video:record` and `/demo-video:produce`, and all 9 agents. The old names still match as trigger phrases. Both skills start their agents by plugin agent type, `demo-video:<agent>`, where the old text named a file in `~/.claude/agents` or no type at all. The agent names are unchanged. Every skill command runs as written from your project directory, and `check-skill-commands.py` now covers `plugins/demo-video` (it found 24 problems in the two old skills).
- Smoke tests for the `demo-video` scripts and wiring in `plugins/demo-video/tests/run-tests.sh` and a `demo-video-tests` CI job on ubuntu (bash 5) and macos (bash 3.2). All 16 scripts run, with fakes for ffmpeg, opencv, `say`, the Node packages and the OpenAI API. They need no ffmpeg, opencv, screen or network; installers and npm are stubs, and the run fails if any was called.
- `demo-video` fixes found while writing the tests and in review (#162). Security: the `record` preview server bound `localhost:8111`, took any `POST /feedback` and sent `Access-Control-Allow-Origin: *`, so any web page could write the `feedback.json` the agent reads as the user's notes; it now binds 127.0.0.1, needs a per-run token in every URL, checks Host, Origin, content type and size, and the skill treats that file as data. `generate-tts.py` no longer puts the OpenAI key on a `curl` command line. `produce`: `generate-voiceover.sh` and `capture-screenshots.sh` failed with `ERR_MODULE_NOT_FOUND` (their ESM file in `/tmp` could not see the project's packages, and BSD `mktemp` runs collided); they now run from the project with no temp file and take every value as data, so quotes cannot break the JavaScript. `record`: Ctrl+C killed `record.sh` before it remuxed (exit 129); `record.sh`, `mix-audio.py`, `render-timeline.py`, `apply-zoom-script.py`, `generate-tts.py` and `install-deps.sh` reported success after failures; `smart-zoom.py` read window lines as cursor positions; the agent docs described other file formats than the scripts read, and SKILL.md built the timeline before the TTS it needs. `produce`: `scaffold-project.sh` reruns finish a failed install and write any name as valid JSON; `render-and-preview.sh` tells a missing eslint from lint errors and refuses to guess between several compositions; `--flow-script` (never used) is gone. Earlier fixes: `install-deps.sh --help` ran the installer; `record.sh -o` with no value stopped with `unbound variable`; `--help` of three opencv scripts failed when opencv was missing; Step 6b now starts the Voiceover Timing Fixer, which nothing started; three `produce` scripts exited 0 after "Error: ... is required"; `task-manifest.sh` with no workflow exited 0 and its help said 9 tasks for 10; an unknown provider with `--list-voices` exited 0 and printed nothing; a failed `npm install` in `scaffold-project.sh` still printed success; the OpenAI key check in Step 1 could never print "No OpenAI key found"; `alloy` was missing from the voice table; Phase 3 now names the narrator agent. Four `record` scripts (`generate-tts.py`, `build-timeline.py`, `render-timeline.py`, `mix-audio.py`) still use fixed paths from one earlier recording, as the `record` changelog says.
- **Docs drift guard (#190).** `plugins/skill-kit/skills/publish/scripts/catalogue.py` writes the plugin catalogue (the README plugin table, `.claude-plugin/marketplace.json` and a meta line in each plugin README) from each `plugin.json`, and `--check` reports drift. `scripts/check-doc-refs.py` checks that every link, repo path and `plugin:skill` name in `README.md`, `CONTRIBUTING.md`, `LOCAL-TESTING.md`, `AGENTS.md`, `CLAUDE.md` and the plugin READMEs exists. `scripts/check-docs.sh` runs both, and treats a checker that crashes as "could not run" (exit 2), never drift. It runs in `scripts/commit-preflight.sh` in every mode, `--docs-only` included, on an export of the index (so it checks what is being committed), and in a new `docs-drift` CI job with the tests `scripts/test-catalogue.sh`, `scripts/test-check-doc-refs.sh` and `scripts/test-check-docs.sh`. `check-doc-refs.py` also checks reference-style links (with `<…>` targets), `<…>` link targets, links with any of the three title forms, and HTML `href`/`src`; reports links and paths that leave the repo (a `..` segment in a path, or a glob match through a symlink); reports an unclosed code fence; and counts a plugin's skills, agents and commands with `catalogue.py`'s own code. The `docs-drift` job runs on Python 3.9. Closes #2 and #84 (#84 was fixed by #167's `list_top_level_candidates`).

### Changed

- The bare `worktree` skill 1.0.1: added the note on Python virtualenvs from the live copy, written without private repo names, ahead of archiving the standalone repo (#157). The note ships in `dev-flow:worktree`; the bare directory was removed in #167.
- `scripts/test-discovery-guards.sh` tests the discovery scripts in `plugins/spec` (it read the bare `spec-creator/` and `spec-review/` dirs).
- `context-shield` 1.3.1 and `figma-ui-designer` 3.2.1: the related-skill pointers say `spec:review` (were `spec-review`). The `figma-ui-designer` plugin manifest and marketplace entry now say 3.2.1; they were still at 3.1.0.
- `scripts/test-sync-hygiene.sh` tests `plugins/skill-kit/skills/publish/scripts/` and no longer compares the scripts with a copy at `~/.claude/skills/skill-publishing`. That comparison failed on any machine whose live copy was older than the repo (#105). The `github-board` structure test also checks the `skill-kit` copies of the files it already checked.
- `spec` 1.0.1: the See Also lines name `skill-kit:author` (was `skill-authoring`). `spec:create` is at 1.0.1.
- **`context-shield` 1.3.2 (#105).** The published plugin is rebuilt from its source with `prepare-plugin.sh`, so `plugins/context-shield/` matched its source, the bare `context-shield/` directory (removed in #167): the README follows the current `SKILL.md` and the per-skill `CHANGELOG.md` ships.
- `spec` 1.0.2 and `figma-ui-designer` 3.2.2: the See Also lines say `context:shield` (were `context-shield`). `spec:review` is at 1.0.1. The consolidation runbook's step 5 now says to run each new skill by explicit invocation before merge, to run the plain-language test only after the loose copies are removed, and to probe any skill that shows `${CLAUDE_SKILL_DIR}` as text (#176).
- `spec` 1.0.3, `context` 1.0.1 and `github-board` 1.0.1: they name `ui-design:figma` (was `figma-ui-designer`) and `dev-flow:worktree` (was the bare `worktree` skill). `spec:create` is at 1.0.2, `context:shield` at 1.0.1 and `prune-branches` at 2.0.1.
- The `worktree` row in the README was corrected from 1.0.0 to 1.0.1. The row went with the README "Skills" section in #167.
- `skill-kit` 1.1.0 (#190): `sync-monorepo.sh` syncs a plugin-only monorepo instead of refusing it: it validates every plugin, then `catalogue.py` writes the catalogue, and nothing else is written, except the plugin `--add-plugin` copies. `--skills`, `--add` and `--init` are refused there. `validate-pre-sync.sh` validates every plugin and runs `catalogue.py --check`. In every layout `catalogue.py` now writes `marketplace.json`.
- The 14 deprecated plugins carry their "Deprecated: …" description in `plugin.json`; only `marketplace.json` had it (#190). The 22 plugins other than `skill-kit` get a CHANGELOG line for the README meta line: 21 get a patch bump, and `skill-authoring` goes from 2.3.2 to 2.6.3, to match the version line of its CHANGELOG. The 14 deprecated plugins and `demo-video` keep each skill's version equal to the plugin's, so their 16 skills move with them and get a skill CHANGELOG entry (the same entry where the plugin and skill CHANGELOGs mirror each other). The skills of `context`, `dev-flow`, `github-board`, `review`, `spec`, `statusline` and `ui-design` keep their own versions.
- Docs fixed by the new checks (#190): the README plugin table has catalogue markers; `smart-screen-recorder`'s README names its five agents; broken references in `CONTRIBUTING.md` and the `product-video-creation` and `skill-kit` READMEs point at real paths. `LOCAL-TESTING.md` no longer names an old feature branch as its example.

### Removed

- The stale `plugins/obsidian-brain` mirror (2.5.1) and its marketplace entry (#166). obsidian-brain ships from its own repo and marketplace `obsidian-brain-repo`.
- The 11 bare top-level skill directories (75 files) and their README install steps (#167, epic #156): `changelog-keeper`, `claudeception`, `context-shield`, `conversation-search`, `deep-review`, `figma-ui-designer`, `skill-authoring`, `spec-creator`, `spec-implement`, `spec-review` and `worktree`. Every one has a plugin home and none had a commit after that home was created. The README "Skills" section and its count are gone, and CONTRIBUTING, `AGENTS.md` and `CLAUDE.md` now say skills live at `plugins/<group>/skills/<name>/`. The README facts the `spec` plugin lacked moved into `plugins/spec/README.md` (`spec` 1.0.4).
- **The 14 deprecated plugins (#198).** The directories under `plugins/` (222 files) and their marketplace entries are gone, one release earlier than the consolidation design planned, because v4.0.0 is a major release. Move to: `deep-review` and `adversarial-review` to `review`; `context-bar`, `custom-statusline` and `statusline-creator` to `statusline`; `context-shield` to `context`; `figma-ui-designer` to `ui-design`; `product-video-creation` and `smart-screen-recorder` to `demo-video`; `skill-authoring` and `skill-publishing` to `skill-kit`; `spec-creator`, `spec-review` and `spec-implement` to `spec`. The `adversarial-review-tests` CI job is removed with them.

### Fixed

- `skill-kit` 1.0.1 (#166): `sync-monorepo.sh` skips `obsidian-brain` as a standalone plugin and `--add-plugin` refuses standalone plugins, with the names in one variable. `--add-plugin` takes a bare lowercase name only, and it also checks the `name` in the built `plugin.json`, so `obsidian-brain/`, `Obsidian-Brain` or another build dir name cannot get past it. The README install note is generated from that variable, one line per standalone plugin (`git-flow` and `obsidian-brain`). The `--add-plugin` example shows `<plugin-name>`.
- `validate-plugin.sh` no longer hides a failing skill (#167). It took the exit code of `sed` at the end of a pipe, so a skill that failed `validate-skill.sh` printed PASS and the plugin passed. It takes the skill's own exit code now. A `skills/` directory with no skill in it is a FAIL, and so is a skill when `validate-skill.sh` is missing or not executable (it passed as "SKILL.md exists"). Two deprecated plugins had been hiding real frontmatter failures: `context-bar` 1.0.1 and `custom-statusline` 1.3.1 are fixed. New tests: `scripts/test-validate-plugin.sh`.
- CI scans plugin skills (#167). The validate-skills job matched only top-level `<name>/SKILL.md`, so it never saw `plugins/*/skills/*` and printed "No skill directories changed". It takes changed files under `plugins/<group>/skills/<name>/` now: a removed skill directory is skipped, one that is still there without `SKILL.md` fails. The `workflow-monorepo.yml` template that `skill-kit:publish` installs into other monorepos detects top-level `<name>/` skills as well, since sync still writes them. In both, a failing `git diff origin/main...HEAD` fails the job (it read as "no skill changed"), and a removed plugin directory is skipped with a note. New tests: `scripts/test-ci-skill-detect.sh`, which takes `DIRS` and `PLUGINS` from each step's `env:` mapping.
- `skill-kit` 1.0.2 (#167): `sync-monorepo.sh` and `validate-pre-sync.sh` refuse a plugin-only monorepo (`plugins/*/.claude-plugin/plugin.json` and no top-level skill directory, like this repo) in every mode, before writing anything: exit 1, one message, and a JSON error object for `validate-pre-sync.sh --json`. Before, `--add-plugin` on a copy of this repo rewrote its README, CHANGELOG, marketplace catalogue and CI workflow at exit 0. Other monorepos are handled as before. `--init` with no skill named exits 1 (the default set named deleted skills). `release-monorepo.sh` counts top-level and plugin skills, lists plugin skills as `<plugin>:<name>`, and refuses to release zero. `prepare-plugin.sh` exits 1 when the plugin it built fails `validate-plugin.sh` (it ran it with `|| true`). Sync for plugin-only monorepos is being redesigned in #190. A top-level symlink to a skill directory does not count as a top-level skill, because discovery skips symlinks; the refusal test and discovery now read one shared candidate list (`list_top_level_candidates` in `_lib.sh`). Before, such a symlink let a sync of an otherwise plugin-only monorepo through, and it rewrote README.md, CHANGELOG.md, validate-skill.yml and marketplace.json.
- `skill-publishing` 4.5.1 (deprecated): its `sync-monorepo.sh`, `validate-pre-sync.sh` and `release-monorepo.sh` print `deprecated: use skill-kit:publish (#161)` and exit 1 before reading any argument or file. On this repo they said "Safe to sync" over nothing and rewrote the README to 0 skills (#167).
- The `adversarial-review` doc tests fail instead of skipping when the deprecated `deep-review` copy they read is missing from the monorepo checkout, so removing it at the next release cannot silently turn 16 tests off (#167).
- `skill-kit` 1.1.1 (#92, #93, #106): the legacy sync path. `sync-monorepo.sh` finds plugin skills through the manifest's `source` when it checks for drift, so a plugin whose skill name differs from its source directory is rebuilt and resynced when its source changes, a manifest that cannot be read, or a published plugin whose source does not resolve, stops the sync (exit 1, nothing written), and a plugin built from a stale local source is refused on every run, `--skills` included (exit 3). `--skills <subset>` keeps every top-level skill in the README catalogue, count and install-all lines. `prepare-plugin.sh` leaves README sections with placeholder prose out, with a note, and no longer reads `## ` lines inside code blocks as headings. `test-sync-hygiene.sh` keeps plugin validation on, except for 9 description-parsing fixtures.

## [3.20.0] - 2026-10-02

### Added

- **`github-board` plugin 1.0.0 (#146).** One install for seven GitHub-workflow skills with short names — `create-board`, `triage-issues`, `plan-milestones`, `plan-week`, `move-card`, `promote-shipped`, `prune-branches` — and the four agents `create-board` dispatches (`github-board:template-inspector`, `board-creator`, `workflow-syncer`, `board-verifier`). Per-user values (owner, lanes, schedule, frozen repos, capacity, launchd labels, the board template) moved out of the code into `~/.config/github-board/config.json`, written by `plan-week init` / `create-board init`; nothing falls back to built-in values. Board ids are cached for 7 days under `~/.cache/github-board/`. plan-week's launchd jobs run through `~/.local/share/github-board/current`, so they survive plugin upgrades, and `install-launchd.sh` refuses (exit 3) to take over jobs another copy owns unless `--takeover` is passed. The repo-root `github-board-move/` moved into the plugin as `move-card`.
- **Portable Codex hooks** (`.codex/hooks.json`, #141). Codex now runs the four git-flow hooks in `.claude/hooks/` (`prevent-direct-push`, `require-preflight`, `validate-branch-name`, `update-changelog-before-pr`). Each path is found with `git rev-parse --show-toplevel`, and passed to the script as `CLAUDE_PROJECT_DIR`, so it works in any clone or worktree and from any subdirectory. There is no second copy of the scripts.

### Changed

- `validate-skill.sh` (repo root and skill-publishing 4.5.0) accepts the `disable-model-invocation` frontmatter field (#146).
- `github-board` README: the Phase 3 rollback through the bare `weekly-focus` installer works only before Phase 4; after that, re-run the plugin's `install-launchd.sh`. Phase 4 now says to move the callers of the old names before deleting anything (#147).

## [3.19.0] - 2026-09-25

### Added

- **Review audit trail on the PR (#135, part 1).** `adversarial-review` 0.1.0 -> 0.2.0 and `deep-review` 1.3.1 -> 1.4.0 save every model exchange on the PR, round by round. Each finding gets one thread, refuted ones included; refuted threads are resolved at once. Verdicts, counters, fixes and re-checks are replies in the thread. Each round gets one summary review. A fixed finding's thread closes only when the adversary's latest re-check says resolved. pr-audit.py trusts only markers written by its own gh user. Secrets are redacted and bodies capped before posting. A new shared script, `pr-audit.py`, does the posting. It keeps no local state, so a rerun posts only what is missing and updates its own summary.
- **Codex as the adversary (#135, part 2).** The unreleased `adversarial-review` 0.2.0 and `deep-review` 1.4.0 also use Codex as the opposing model when it is installed and logged in, then Gemini, then Claude-only. `--adversary codex|gemini` forces one, and a forced adversary that is not usable stops the run. Codex runs through `codex-review.sh` in a locked-down `codex exec`: an environment of only `PATH`, `HOME`, the user's own `CODEX_HOME` and, when set, `OPENAI_API_KEY` and `CODEX_API_KEY`, `HTTP_PROXY`, `http_proxy`, `HTTPS_PROXY`, `https_proxy`, `NO_PROXY`, `no_proxy` and `TMPDIR`; user config, rules, the reviewed repo's `AGENTS.md` and `.agents/skills`, apps, plugins, hooks and memories off; a read-only sandbox; and a timeout that kills its process group. Every argv is checked for the isolation flags, and each Codex version must pass an isolation canary before its first review. Its output is schema-checked, capped and redacted. In deep-review, Codex re-checks each fix, so fixed threads close when Codex says they are resolved; a finding Codex skips is carried over as `unchecked` and keeps the loop from converging. The adversary's verdict key is renamed `adversary_verdict`; old run files with `gemini_verdict` still load. Live testing on codex-cli 0.155.1 found the `.agents/skills` isolation canary reaching Codex under the other flags alone (proven by a positive control), the same way `AGENTS.md` leaked before `project_doc_max_bytes=0`; the fix is a third override, `skills.include_instructions=false`. `.mcp.json` and a repo's `.codex/config.toml` are not exercised the same way by 0.155.1 (unread, and trusted-repo-only with trust dropped by `--ignore-user-config`, respectively), so they stay canaried only as cheap guards for a future Codex version.
- **Reviewers and implementers never idle-wait on their own background jobs (#137).** `adversarial-review` 0.2.0 and `deep-review` 1.4.0: reviewer dispatch, re-review, the Fix/Step 2.5 implementer dispatch, and the Phase 2/R1/R2 agent briefs now tell reviewers and implementers to run long harnesses in the foreground, keeping each Bash call under the 10-minute cap (chain calls, or split into chunks, rather than backgrounding it), and send partial results at least every ~20 minutes of a long run, and never go idle waiting on their own background run — an idle teammate is not woken when its own job ends. The orchestrator now checks a reviewer's or implementer's background job (`ps -axo pid,etime,command`, or its scratch output) within about 10 minutes before reporting it is waiting on one.

### Fixed

- **`adversarial-review` PR mode never posted a comment.** `sink.sh` called `pr-review-cli.sh --pr …`, which that CLI rejects, then printed "PR review comments posted" anyway. The old test suite had no PR-mode test; it only ran `sink.sh --help`. It also never ran in CI. It now has PR-mode tests and runs in CI.
- **`adversarial-review` `pr-audit.py` and `sink.sh` edge cases (#135).** A gh response that could not be parsed crashed `pr-audit.py` and lost the failures it had collected; it is now a failed post (exit 1). The gh readiness check treats an empty login as not ready and prints the real reason. The exit-3 message now says the trail may be partial, not that nothing was saved. `sink.sh` no longer merges the `.gitignore` pattern into a last line with no newline, counts a CRLF line as present, and warns instead of aborting when `.gitignore` cannot be written.
- **`adversarial-review` and `deep-review` Codex adversary fixes (#135).** A forced adversary that fails at R1 or R2 stops the run instead of falling back to Claude-only. An R2 judge failure keeps the adversary's R1 findings. The R2 digest shows each direction's `unjudged=` count. Codex's default timeout is 540 s (was 900 s), and a SIGTERM or SIGINT to `codex-review.sh` kills Codex's process group. The Codex prompt treats repository files as data, not instructions. deep-review writes an empty verdicts file when the Codex judge fails, and stops Step 2.6 on `codex-review.sh` exit 1.

## [3.18.1] - 2026-09-24

### Changed

- **Refreshed the harden-repo hooks and scripts to the released v1.2.0 templates.** The installed copies predated upstream #43, #73, #83 and #84, so this repo was running guards with two live bypasses: a `cd` to a path that does not exist turned all four guards off while the command still ran here, and the secret scan could not see `scripts/`. Also gains the command parser, worktree-stable preflight identity, and the advisory drift check. One missing artifact is now installed: `scripts/check-assertion-strength.sh`. The doctor also offered `.github/workflows/ci.yml`, which `--fix` installs because it was MISSING; it was deliberately dropped from this PR rather than merged, because adding secret-scan and CHANGELOG gates to every pull request is a change this repo did not ask for. The existing `validate-skill.yml` is untouched. Left alone as locally modified: `scripts/bump-version.sh` (UNRECOGNIZED). `scripts/commit-preflight.sh` has no harden marker blocks so the doctor could not classify or repair it, and it was therefore left at its old generation apart from one necessary edit: its preflight token key (see below), without which the upgraded hook would have denied every commit.
  The preflight token key was updated to match: the v1.2.0 hook keys it on the repo's git common dir, so `commit-preflight.sh` had to key it the same way or every commit would be denied.

### Added

- **`deep-review` 1.3.0 -> 1.3.1: a Red Flag for a negative control that re-implements the assertion instead of invoking it.** A control built from the guard's own logic tests the copy, not the guard — gut the real assertion and the control still passes, so the suite stays green over an unguarded path. Measured on openclaw#336: a doc-contract test added specifically to prevent vacuous assertions carried three controls of this shape, and three mutations each gutting a real assertion all survived. The rule is that a control must call the same function the suite calls, or parametrize over the same table it does.

### Security

- **Refreshed the harden-repo hooks to the released v1.2.2 templates.** The installed copies were
  v1.2.0, which the doctor classified as `DRIFTED-BEHIND` with no local edits, so the repair
  overwrote nothing of this repo's own. All four hooks are now byte-identical to the v1.2.2
  templates and compile clean. Only `prevent-direct-push.py` changed between v1.2.1 and v1.2.2.

  v1.2.1 closes nineteen ways to push a protected branch past the guard, every one of them open in
  the copies this repo was running. The guard judged a push by how it was **spelled** rather than by
  what it would do, so `git push origin HEAD:refs/heads/main` was allowed while the short `main`
  spelling was denied. Also closed: `heads/main`, globs and the matching refspec, `--all`,
  `--branches`, `--mirror` and any unambiguous abbreviation git accepts (`--al`, `--b`, `--mir`),
  the bare `:` and `+:` refspecs, `--tags HEAD` from a protected branch, a shell substitution or
  `$VAR` hiding the destination until after the guard had decided, `git -C` and subshell scope
  escapes, four shapes of the failed-`cd` hole, and the two git-config cases
  (`push.default = matching`, `remote.<remote>.mirror = true`) that make a plain `git push` push
  everything.

  Separately, the Git Flow finish block had never been executed by a single test on any generation:
  every fixture built HEAD with `commit --allow-empty`, so `rev-parse HEAD^2` always failed and the
  block was skipped. Four mutations inside it survived a fully green suite, one allowing ANY push to
  `main` or `develop` whenever HEAD is a merge commit.

  v1.2.2 closes two more bypasses that v1.2.1 still had (harden-repo #93, #94). Brace expansion:
  `git push origin {main,develop}` split into a bare `git push origin` plus a stray statement, so
  it was allowed, and bash then pushed `main` and `develop`. Any unquoted brace group in a push is
  now denied. The Git Flow exemptions: on `develop` with a Git Flow merge HEAD, which is the normal
  state after every PR merge, the hook allowed the whole command, so `git push --force origin main`
  and `git push --mirror origin` got through. The same held on `release/*` and `hotfix/*` branches,
  and on `develop` when a recent subject named a release or hotfix. The exemptions now only allow
  non-destructive pushes.

  Verified in this repo, not taken from upstream. Each command below went through the installed
  hook, with `CLAUDE_PROJECT_DIR` set to the repo under test and the `develop` rows run in a
  `develop` worktree whose HEAD is the #129 merge. v1.2.2 denies all 13 bypass shapes: the brace
  forms, the refspec, mirror, abbreviation, substitution and failed-`cd` forms, and on `develop`
  `--force origin main` and `--mirror`. It still allows a feature push, `-u`, a tag push and a bare
  `git push`. As a control, the v1.2.1 hook allowed 5 of those 13. Two behaviours are by design
  and are not bypasses: a brace group naming only unprotected branches is also denied, and on
  `develop` with a Git Flow merge HEAD a non-destructive push of `main` is allowed, because that is
  the finish push the exemption exists for.

  **Still open in v1.2.2**, all tracked upstream in harden-repo. Measured here: an apostrophe in a
  `#` comment or heredoc turns the brace fix off (#105), and a `remote.<name>.push` refspec from
  config or `git -c` pushes into `main` from any branch, forced or not (#106). Reported upstream,
  not re-tested here: `${IFS}` defeats the command scanner (#98), and a tag push in the same
  command excuses a force push (#99). This refresh
  narrows the push guard. It does not make it complete.

- **`scripts/bump-version.sh`: hardening inherited from the harden-repo template, plus a real base-10 bugfix (harden-repo#55):** the shared template fed parsed version components into bash arithmetic without validating them, allowing an array-subscript payload in the version source to run as a command substitution. **This repo was not exploitable by that route** — it has no version file, deriving the version from `git describe --tags`, and the only payload shape that executes in bash arithmetic (an array subscript) cannot be a tag name, because `git check-ref-format` refuses any ref containing `[`. Both halves of that were verified rather than assumed. The guard is therefore defense-in-depth here.

  The base-10 half is a live bug regardless: without `10#`, a zero-padded tag such as `v1.08.09` was read as an invalid octal literal, and the bump silently produced an empty version and exited 0. It now yields `1.08.10`.

  Also included: `CURRENT_VERSION` is semver-validated before any arithmetic with each core component bounded to 9 digits; any `-prerelease` / `+build` suffix is stripped before the components are split, so only digit runs reach `$(( ))`; and a symmetric guard refuses a `NEW_VERSION` that is not semver-shaped, which converts the silent empty-version exit 0 above into a clean failure.

## [3.18.0] - 2026-08-09

### Added

- **deep-review** 1.2.1 -> 1.3.0: Phase 0 gained a fifth scoping step to record environment/toolchain coverage gaps (e.g. GNU `tar`/`gawk` behaviour unreachable from a macOS/BSD review host), labeling them **not executed locally**, then either **deferred to CI** after confirming a CI job actually covers that environment, or **UNCOVERED** when none does, with a recommended cross-platform check; the Final report gained a matching portability-coverage bullet; and Red Flags gained "Imply portability coverage from an unavailable toolchain." Re-applied from closed PR #98, which targeted `main` from a docs branch whose head branch no longer exists and had patched the generated plugin copy rather than this authoring source — a rebuild would have silently discarded it. Motivating case, from this repo: `_lib.sh:44` (shipped in #107) asserts "POSIX awk only, so this runs on macOS BSD awk and gawk alike" — a portability claim the review host could not execute, because `gawk` is not installed on it. Original change proposed by @lntutor in #98. (#50)

### Fixed

- **skill-publishing** 4.3.0 -> 4.4.0: `extract_field()` read a frontmatter field as raw text rather than as a YAML scalar, producing three defects at once — a block scalar (`>-`/`|-`) returned the literal indicator into the generated README (#37, invisible because `>-` renders as an empty blockquote); a double-quoted scalar kept every internal `\"` (#102); and a plain scalar that merely began or ended with a quote silently lost that character (previously unfiled). One awk-based scalar reader closes all three, since they share the root cause. Measured across all 44 monorepo `SKILL.md` files: **42 extract byte-identically, 2 change** — the `deep-review` pair, which is the bug. `short_desc()`'s `echo "$1"` also replaced with `printf` (mangled values starting with `-n`/`-e`). Minor rather than patch because previously-mangled output now differs. Two further parser corrections found in review: `description: >-2` (chomping written before the indentation indicator, which YAML permits) still returned the literal `>-2` — #37's own failure inside #37's fix — and the reader could return **multi-line** output, which `sync-monorepo.sh:604` would splice into a Markdown table row and break the table at exit `0`. Single-line output is now a stated contract: a literal `|` block folds to spaces rather than preserving newlines (matching `validate-skill.sh:121-131`), and `\n`/`\t`/`\r` decode to a space. (#37, #102)
- **skill-publishing** 4.3.0 -> 4.4.0, round-2 review findings. Four more defects in the same parser, plus one it had just introduced. (1) An **unrecognized** block header still FAILED OPEN — `description: >10` measured as `[>10]`, `>--` as `[>--]`, the indicator becoming the description, which is #37 arrived at from a third direction. `extract_field()` now writes a diagnostic to stderr and **exits 3**, which under `set -eu` stops the build at `prepare-plugin.sh:420` — deliberately, because a description the reader cannot decode must stop the build rather than publish a corrupt artifact at exit `0`. (2) The whitespace collapse was **non-local**: `"Cost:  100  USD."` kept its double spaces, but `"Cost:  100  USD.\tNote."` had its *beginning* reformatted because a `\t` appeared at the *end*. Decoded whitespace now carries an internal marker so only what the decode introduced is collapsed; the `sawws` flag is gone. (3) Folding a multi-line literal `|` block can change meaning and did so silently — it now emits a stderr note naming the file and field and suggesting `>`. (4) A literal CR/VT/FF byte in the source line travelled into the value and into a Markdown table cell; a single `emit()` point now maps all three to a space. (5) This change had itself **diverged** `_lib.sh` from `validate-skill.sh`, which still carried the old header regex, so the same file could pass CI validation and publish corrupt; the alternation is ported to all three `validate-skill.sh` copies. (#37, #102)
- **skill-publishing** 4.3.0 -> 4.4.0: `scripts/test-sync-hygiene.sh` gains **108 assertions** across folded (`>`, `>-`, `>+`, `>2`, `>-2`), literal (`|-`), double-quoted (escaped, escape-free, and carrying `\n`/`\t` escapes), single-quoted, plain, plain-opening-with-a-quote, absent, empty, percent-bearing, `echo`-option-shaped, unrecognized-block-header, deliberate-double-space and literal-CR descriptions; the suite is 434 assertions and green. **Three** broad mutation arms were run, because no single one covers the section (both copies of `_lib.sh` mutated together, so the authoring-parity assertion contributes no spurious red): develop's `extract_field` restored reds 44; an empty-returning stub reds 70 and is the only arm that trips the descriptionless-fallback guards; an awk compile error inside `extract_field` reds 214 and is the only arm that trips the run-level `assert_eq "…fixture builds" "0"` checks. **Ten** targeted arms were run on top, each reverting one guarantee and each turning at least two assertions red: block-scalar terminator (5), header regex narrowed to `/^>-$/` (14), trailing-whitespace trim (3), literal-scalar newline join (2), pre-fix header regex (3), `\n` decoded to `"XX"` (2), the fail-closed header guard (3), the marker-based collapse reverted to `sawws` (3), the literal-fold stderr note (2), and the control-byte scrub (3). Every style carries a positive control alongside its leaked-syntax negative, since an absence-only assertion passes identically for a working parser and one that emits nothing.

- **skill-publishing** 4.3.0 -> 4.4.0, round-3 review findings. (1) The `exit 3` fail-closed guard was **swallowed at two of its ten call sites**: `sync-monorepo.sh`'s CHANGELOG-inventory read and `release-monorepo.sh`'s release-inventory read were both `X=$(extract_field … | sed …)`, and a pipeline's rc is its last command's with no script here setting `pipefail`, so `exit 3` arrived as rc `0` with an empty description — a description-less inventory row published at exit `0`, the exact fail-open shape the guard exists to remove. Both are now two statements (`extract_field`, then `short_desc`), which also removes two of the three inline reimplementations of `short_desc`'s sed. Measured and recorded in `_lib.sh`: the terser `X=$(short_desc "$(extract_field …)")` **does not work** — the assignment takes the outer substitution's rc and discards the inner `3`. Output change, stated: `short_desc` keeps the sentence's period where the inline seds dropped it, so those inventory rows now match the README catalogue row exactly. (2) `_lib.sh`'s header comment now carries a **caller-analysis table for all ten call sites** (`ABORTS` for the seven bare assignments, `SUPPRESSED` for `prepare-plugin.sh:462/481/502`), plus an explicit statement of which rows the suite covers and which it does not; the previous version analysed `prepare-plugin.sh`'s four reads only. (3) `scripts/test-sync-hygiene.sh` gains **21 assertions** (**455** total, green): a block-scalar fixture with a **blank line** between two content lines, asserted as a whole row — deleting `_lib.sh`'s blank-line skip previously left the whole suite green — and three runs driving a bad-header skill through the **sync** and **release** paths, which the `badblock` fixture had never reached. Mutation-verified: blank-line skip deleted reds **3** (was **0**); sync inventory read reverted to the pipeline reds **2**; release inventory read reverted reds **4** (rc `128` instead of `3` — the release ran past the bad header and published an empty description); both reverts red **6**; against the pre-round-3 suite each of these reds **0**. (#37, #102)

### Changed

- `plugins/deep-review/README.md` **stays hand-curated** — the explicit decision #102 asked for. The generated form is a bare section-heading list where the curated one has written feature bullets; it stays curated because the generated output is *worse*, not because a sync would clobber it. **Correction:** the 3.17.0 entry below, and this repo's plan file, claimed a routine `sync-monorepo.sh` run would `rsync --delete` over it. It would not — `sync-monorepo.sh:1053-1068` and `:1177-1193` copy any existing `plugins/<name>/README.md` aside, rsync, then restore it, unconditionally for every plugin. Side effect worth naming: that blanket preserve means **no plugin README is ever refreshed by a generator improvement**; every already-published one is frozen until deleted or hand-edited. (#102)
- `plugins/skill-publishing/README.md` was **also** excluded from its rebuild in this change, for an unrelated defect filed as **#106**: the generator inlines SKILL.md body sections verbatim, and `skill-publishing`'s body documents a template, so regenerating emits a literal `https://github.com/<github-user>/<skill-name>`. Two manual README exclusions is a pattern — the generator is not yet safe to run unattended. (#106)

## [3.17.0] - 2026-08-05

### Changed

- Authoring source for **deep-review** moved into the monorepo, completing the plugin-only migration the `spec-*` family received in #59. `deep-review/` is now a top-level source directory whose manifest uses the in-repo `"source": "."` form; `plugins/deep-review/` is regenerated from it and the local bare skill at `~/.claude/skills/deep-review` has been removed, so the marketplace plugin is the single distribution channel and the plugin is rebuildable from a clone. This also retires deep-review's instance of the resolve-by-`source` vs resolve-by-`name` detector mismatch tracked in #92 — nothing now depends on `$SKILLS_HOME/deep-review` existing. **Not a general fix for #92:** `custom-statusline` remains affected and that issue stays open. (#101)
- **deep-review** 1.2.0 -> 1.2.1: skill-relative reference links disambiguated — both `references/delegated-verification.md` links are now `./references/…` under a Path-convention note, and the Step 2.1 `scripts/gemini-review.sh` note names the `adversarial-review` plugin that owns it, so bare `scripts/`/`references/` unambiguously means the project under review. (#101)

### Fixed

- `plugins/deep-review/README.md` is hand-curated (written at #33, never regenerated) and was **deliberately excluded** from the #101 rebuild rather than overwritten. `prepare-plugin.sh`'s generator reads the SKILL.md `description:` line raw instead of YAML-parsing it, so a double-quoted scalar containing `\"` escapes — which deep-review's is — emits literal backslash-quote sequences into the README body. Same class as #37 (folded `>-` leak), filed as #102; until it is fixed, a full `sync-monorepo.sh` auto-build would regress this README. (#101, #102)

## [3.16.0] - 2026-07-30

### Fixed

- **spec-creator** 2.4.1 -> 2.4.2: `detect_epic_structure`'s `| head -1 > /dev/null &&` guard always exited `0`, so every project was reported as using `epic-subdirs` regardless of actual layout, silently losing epics for flat-layout `story-*.md` projects. `discover-conventions.sh` now tests the glob directly and a regression harness covers both layouts. (#62)
- **spec-review** 2.2.1 -> 2.2.2: `detect_data_flow`, `detect_i18n`, and `detect_security_patterns` used the same broken `grep -rlq PATTERN | head -1 > /dev/null &&` idiom, so every one of the 13 patterns reported present on every project, including this one. All three detectors now test the pipeline's real result; positive controls added for all 9 previously-uncovered guards. (#62)
- **skill-publishing** 4.0.0 -> 4.2.0: `prepare-plugin.sh` resolved a relative in-repo manifest `source` against the caller's cwd instead of the manifest's own directory, so assembling `spec-creator`/`spec-review`/`spec-implement` failed from any directory other than the monorepo root; `sync-monorepo.sh` now falls back to an in-repo top-level source directory when `$SKILLS_HOME/<name>` is absent, so drift detection and auto-rebuild cover the in-repo-source arrangement. The in-repo-source manifest form is now documented in the SKILL.md manifest schema. (#61)
- **skill-publishing** 4.2.0 -> 4.2.1: `sync-monorepo.sh` treated every top-level monorepo directory as a skill, so `docs/` and `build/` entered the sync loop and emitted a spurious `ERROR: no SKILL.md` line on every run; the plugin auto-build stage assembled into `./build/<name>` in the caller's cwd, leaving an untracked `build/` tree that the script's own `git add -A` next-step banner would commit; and neither `.gitignore` site — the template written into a freshly `--init`-ed monorepo, nor this repo's own file — listed `build/`. Discovery now filters non-skill directories at **both** scan sites, including the `--add` branch (announcing each drop on stderr), auto-builds go to a `mktemp -d` stage cleaned up by an EXIT trap, and both `.gitignore` sites list `/build/`, root-anchored so a plugin shipping its own `build/` subdirectory is not silently excluded from that `git add -A`. (#74)
- **skill-publishing** 4.2.1: `sync-monorepo.sh` printed `echo: write error: Broken pipe` to stderr when run against a large CHANGELOG — a latent `| head -1` that only became visible once an auto-build EXIT trap was registered, which stops bash from leaving SIGPIPE at its default disposition in the command-substitution subshell so `echo`'s failed write is reported instead of silently killing it. It is a write/reader race rather than a hard threshold: measured 0/50 reproductions below 64 KiB, ~53% at 84 KiB, and 10/10 at 154 KiB. Replaced with a parameter expansion; generated output is byte-identical. An empty skill list also reported `Skills to sync (1)` and a bare `  - ` bullet, and the two remaining `echo` sites in `discover_skills()` ate a skill named `-n`: `--skills -n` synced nothing while exiting 0, and `--add -n` into a monorepo with no skills yet aborted the run with an empty stderr. (#74)
- **skill-publishing** 4.2.1: the `--add -n` fix above cured the cause, not the shape — an `--add` argument that reduces to nothing after comma-splitting (the literal argument `,`) still left the discovery pipeline's trailing `grep -v '^$'` with nothing to match, so it exited 1 and `set -e` killed the run with rc=1 and an empty stderr. `discover_skills()` now detects the empty result itself and exits with a message naming the offending argument. (#74)
- **skill-publishing** 4.2.1: a failed plugin auto-build was left undiagnosable. `prepare-plugin.sh` ran under `>/dev/null 2>&1` and the only output on failure was `Warning: prepare-plugin.sh failed for <manifest>`. That was survivable while the partial `./build/<name>/` tree stayed in the caller's cwd to inspect and re-run by hand; the temp-stage fix above deletes the stage on every path including this one, which left the discarded child output as the only evidence a failure ever produced. The child's output is now captured to a log in the stage root — not inside the build directory, which `prepare-plugin.sh` `rm -rf`s on entry — and echoed to stderr on failure. The run still exits 0; that is tracked separately as #73 and deliberately unchanged here. (#74)
- **skill-publishing** 4.2.1: the `.gitignore` template fix above reaches only a freshly `--init`-ed monorepo. `write_file` does not overwrite, so every already-published monorepo takes the `SKIP    .gitignore (already exists)` branch, which reads identically whether the existing file carries the rule or not — the operator got no signal that theirs lacks it. A non-fatal `NOTE` naming the missing `/build/` pattern is now emitted for that case. (#74)
- **skill-publishing** 4.2.1 -> 4.3.0: six defects surfaced by dogfooding #74, five of them the same shape — a write path that reported success while not doing its job. `prepare-plugin.sh` silently skipped a declared `hooks.source` that does not exist, after which `sync-monorepo.sh`'s `rsync -a --delete` removed the previously published `hooks/` from the plugin; a declared, non-empty source that does not resolve is now a manifest error, while an absent `hooks` key and an explicitly `null` source both remain legal no-ops. **Latent guardrail, not an active repair here:** all 14 `plugin-manifest.json` files on the authoring machine were audited and none declares `hooks.source`, so nothing in this repo was losing hooks — the fix protects other repos using this tooling that do ship them. (#77)
- **skill-publishing** 4.2.1 -> 4.3.0: the plugin auto-build stage invoked `prepare-plugin.sh` without `--github-user`, so the child re-derived the value via `gh api user` and fell back to the literal `USERNAME` when unauthenticated — one run could advertise the resolved account in the monorepo README and `USERNAME` in every auto-built plugin's own README. `GITHUB_USER` is resolved well before that stage and is now forwarded, which also removes one `gh` call per sync. (#79)
- **skill-publishing** 4.2.1 -> 4.3.0: a legacy manifest declaring skills as bare strings (`"skills": ["name"]`) aborted every one of `prepare-plugin.sh`'s eight `.skills[…]` reads with `jq: error … Cannot index string with "name"`, and `sync-monorepo.sh` read the same shape at two sites under `2>/dev/null`, so its reversion guard saw no skills and its drift check saw no first skill — the plugin was never rebuilt at all. (That class is **not fully closed**: `custom-statusline` is still never rebuilt, for the unrelated reason filed as **#92** — the drift detectors resolve plugin skills by `name` while `prepare-plugin.sh` resolves them by `source`. Pre-existing and out of scope here; do not read this entry as shutting the class.) Manifests are now shape-normalised once into a temp copy that every read is pointed at, with `MANIFEST_DIR` deliberately left on the *original* manifest's directory so relative `source` values still resolve; bare strings in `commands[]`/`agents[]` are refused rather than guessed at, since those sources are files. A failed plugin auto-build is now fatal — the run names every broken manifest in one pass and exits 1 before any catalogue-regenerating stage, instead of publishing a README, CHANGELOG and marketplace entry describing a plugin it could not build. **Consequence worth stating plainly:** `github-release-board-promote`, the only real legacy-shape manifest, has no `plugins/` directory and no marketplace entry today — it was never published *at all*, not merely left stale. The next real sync run will publish it for the first time; this release deliberately does not. (#73)
- **skill-publishing** 4.2.1 -> 4.3.0: `validate-pre-sync.sh` hardcoded each skill's source as `$SKILLS_HOME/<name>` and `continue`d when that path had no `SKILL.md`, counting the skill as neither examined nor failed — i.e. as a pass. Every skill whose only source is its in-repo directory was therefore never validated while the summary still printed "Safe to sync". It now resolves through the same `skill_source_dir()` the sync uses, hoisted from `sync-monorepo.sh` into `_lib.sh` so there is one definition of where a skill's source lives instead of two that can disagree. A skill with no source anywhere is still skipped rather than failed, but the skip is now announced on stderr. (#78)
- **skill-publishing** 4.2.1 -> 4.3.0: a `--skills` value resolving to zero names republished an empty catalogue, silently. `--skills ,` produced no names at all, exited 0 and regenerated the README with an empty catalogue table plus a CHANGELOG entry claiming "Synced 0 skills"; `--skills nosuchskill` printed one inline `ERROR: no SKILL.md` line and did the same destructive rewrite. `discover_skills()` now refuses the first by name, and a second guard sited immediately after the main sync loop — ahead of the auto-build, which `rsync --delete`s into `plugins/` — refuses the second. A discovery-driven run against a monorepo that genuinely holds no skills stays a legitimate zero and still exits 0. `--add` and `--skills` are now rejected as mutually exclusive rather than one silently winning. (#80)
- **skill-publishing** 4.2.1 -> 4.3.0: unquoted `for` iteration over newline-delimited lists IFS-split any skill or plugin name containing a space into fragments, none of which resolved — `filter_skill_candidates` accepted `my skill` as one entry, then the loop emitted two `ERROR:` lines and a closing summary still claiming the full count had synced, with rc=0. All five sites in `sync-monorepo.sh` — and a sixth in `validate-pre-sync.sh`, converted by the same issue in a different task — are now `while IFS= read -r … done <<< "$LIST"` (here-strings, not pipes, so the loops keep assigning in the current shell), and the closing count is resolved-minus-refused. The same honest figure is used at every past-tense result site — the README template's `{{SKILL_COUNT}}`, the minimal-README fallback, the CHANGELOG's "Synced N skills" entry and the `--init` commit message; only the pre-loop "Skills to sync (N):" line keeps the requested count, being a plan rather than a claim. (#81)
- **skill-publishing** 4.2.1 -> 4.3.0: #81's own conversion introduced a truncation the old `for` loops could not have. `done <<< "$LIST"` binds the list to the loop **body's** stdin, and those bodies shell out to `gh`, `rsync`, `cp`, `diff`, `find`, `jq`, `sed` and `grep` — any child that reads stdin consumes the rest of the skill list and the loop exits early, reporting success. #81's count fix makes the truncation self-consistent: `{{SKILL_COUNT}}` is `SKILLS_RESOLVED_COUNT`, which counts the loop's own iterations, so the catalogue, the published count and the CHANGELOG inventory all agree with each other while the rest of the catalogue silently disappears. Demonstrated with a `gh` shim that drains stdin: a three-skill monorepo synced **one** skill, rewrote the README to a single catalogue row and exited **0**. Latent in production only because the real `gh repo view --json url` happens not to read stdin. All five sites in `sync-monorepo.sh` and the one in `validate-pre-sync.sh` now bind the list to **fd 3** (`read … <&3` / `done 3<<<`), leaving the body's stdin inherited so no child can reach it. The harness was structurally blind to this — its `gh` shim never touched stdin — so a draining shim is now part of it. (#81)
- **skill-publishing** 4.2.1 -> 4.3.0: consolidating the two `.skills[]` reads in the plugin auto-build stage onto one `manifest_skill_names … 2>/dev/null || true` was documented as preserving "the pre-existing tolerance of an unreadable manifest", and only half of that was true. The reversion guard's read was a command substitution in a `for` word-list, which does not trip `set -e`; the drift check's was an **assignment**, which did. The consolidation silently downgraded the second from fatal to skipped, on the destructive path — with the name list empty the reversion guard cannot fire, so a plugin is rebuilt from the stale local source the main loop just refused and `rsync -a --delete`'d over the published copy under an `AUTO-SYNCED` line; and an already-published plugin is never rebuilt at all. Reachable via `"skills": [123]`, which makes `jq` exit 5 while the `.name` read earlier in the same stage succeeds. A failed read is now recorded as a build failure and joins the collected-failure exit. Side effect, deliberate: `--dry-run` now also fails on a structurally unreadable manifest, since that is a defect a dry run can genuinely see. (#73)
- **skill-publishing** 4.2.1 -> 4.3.0: the collected-failure record was written *after* a command that can abort. `_BUILD_LOG` is named from the manifest's `.name`, which is free text; a `/` in it makes the log redirect fail, so the `sed` that reports the failure fails too, and `set -e` killed the run before `_FAILED_BUILDS=` was ever assigned — losing the whole point of collecting failures, since the summary naming every broken manifest in one pass then never printed. The assignment now precedes the `sed`, and the `sed` carries `|| true`. (#73)
- **skill-publishing** 4.2.1 -> 4.3.0: #73's bare-entry rejection landed in `prepare-plugin.sh` only, and `sync-monorepo.sh`'s main sync loop runs **first** — so a manifest carrying `"agents": ["x"]` killed the sync at `jq -r ".agents[$ai].name"` with a raw `jq: error … Cannot index string with "name"` and rc=5, and `prepare-plugin.sh`'s friendly explanation never printed because the run never reached the auto-build stage. The same `manifest_bare_entries` check, with the same message text, now runs in the main loop too, scoped to `agents[]` — the only array that loop indexes. (#73)
- **skill-publishing** 4.2.1 -> 4.3.0: `--add <unresolvable>` against a **populated** monorepo printed one inline `ERROR: no SKILL.md` and exited **0** having regenerated the README, CHANGELOG and marketplace — the same shape #80 closed for `--skills`, on the flag that is the documented way to introduce a new skill. #80's post-loop guard cannot catch it: it fires only when *zero* names resolve, and a populated monorepo always contributes resolvable ones through the existing-directory scan. `discover_skills()` now rejects any `--add`-contributed name with no `SKILL.md`, before anything is written, splitting on commas so a legitimate `--add a,b` is unaffected. This also closes #85, which tracked the narrower empty-monorepo case. (#80, closes #85)
- **skill-publishing** 4.2.1 -> 4.3.0: the `--skills` branch used `sort` where the `--add` branch used `sort -u`, under a comment claiming it mirrored `--add`. `--skills alpha,alpha` therefore synced one skill twice: two `--- alpha ---` stanzas, two identical catalogue rows, two identical `cp -r` lines published as install instructions, and a doubled count in the summary, the README and the CHANGELOG — every figure agreeing with every other. Now `sort -u`. (#80)

### Changed

- **skill-publishing** 4.2.1 -> 4.3.0: minor rather than patch because the batch above introduces new **refusals** — `prepare-plugin.sh` and `sync-monorepo.sh` invocations that previously exited 0 while quietly skipping work now exit 1. The exit-status contract is now documented in `--help`: `0` success; `1` usage/setup error (including a `--skills` value that resolves to no valid skill) or a failed plugin auto-build; `3` completed, but skills were refused by the reversion guard. `1` wins over `3`. `--dry-run` cannot predict a `1` from a failed build — plugins are not assembled at all under `--dry-run` — but it does still predict a `3`. (#73, #77, #78, #79, #80, #81)

### Added

- **deep-review** 1.1.1 -> 1.2.0: a Red Flag covering the hardcoded-**false** direction. The existing vacuous-test warning catches a guard stuck ON — the absent-pattern fixture fails — but says nothing about one stuck OFF, where an "expect nothing" assertion passes precisely *because* the detector is dead. The new entry requires both directions, prefers proving it by mutation over inspection, and adds a third axis independent of both: **fixture reachability**. PR #76 supplied the counterexample: its `--add ,` assertion had a fail-first negative genuinely attached to the comma case, and a working-`--add` positive control existed elsewhere in the suite — and it was still blind, because `MONOREPO_ADDCOMMA_FIXTURE` was created bare, so it exercised only the half that already worked (`--add ,` refused against an empty monorepo, exited 0 with a "Sync complete" banner against a populated one). No stricter assertion against that fixture could have caught it; PR #91 is where the blindness was found and fixed. Also reconciles the version sites **forward**: the live `plugin-manifest.json` was still 1.0.0 while the derived `plugin.json`/`marketplace.json` read 1.1.1 and the README row read 1.0.0, so the first sync that *rebuilds* the plugin would regress the published version to 1.0.0 — latent rather than pending, since the rebuild is gated on drift between the live `SKILL.md` and the in-repo copy and those were byte-identical; bumping the live manifest to 1.2.0 removes the trap before anything can spring it. `~/.claude/skills/deep-review/CHANGELOG.md` is created for the first time for the same reason: without it the publishing tooling fabricates a stub that would overwrite the real entry once anything triggers a rebuild (#82). `ship`'s duplicated Phase 4 wording is deliberately left alone — it is unversioned, out-of-tree, and was the orchestrator of the session that made this change. (#69)
- `scripts/test-discovery-guards.sh` — regression harness for the `spec-creator`/`spec-review` discovery-guard fixes above, with positive and negative controls. (#62)
- CI job `discovery-guards` in `.github/workflows/validate-skill.yml` runs the harness unconditionally on every PR — the existing path filters never matched `scripts/test-discovery-guards.sh`, and the detectors scan the whole tree, so path-filtering it would miss regressions. (#62)
- `scripts/test-sync-hygiene.sh` — regression harness for the `skill-publishing` sync-hygiene fixes above. Builds two throwaway `SKILLS_HOME`s and nine throwaway monorepos and runs the real `sync-monorepo.sh` against them from a throwaway cwd, one run per monorepo — a plain sync; an `--add` sync (the second, otherwise-uncovered discovery site); a sync of a monorepo holding no skills at all; three carrying a skill named `-n` reached in turn by discovery, by `--skills`, and by `--add` into an empty monorepo, one per `echo`-eats-`-n` site; an `--add ,` run, the only one expected to exit non-zero, which must fail with an explanation rather than an unexplained abort; a run against the second `SKILLS_HOME`, whose one manifest names a source that does not exist, so the auto-build fails (kept in a `SKILLS_HOME` of its own so the deliberate failure cannot print into the other eight runs); and a monorepo whose `.gitignore` already exists without `/build/`, the only way to reach `write_file`'s "already exists" branch. Asserts the non-skill filtering at both sites, the absent `build/` leftover in the caller's cwd, the auto-build temp stage's cleanup, the failing child's own error text reaching the operator, all three `.gitignore` surfaces (the template, this repo's own pattern staying root-anchored, and the advisory for an existing file — with a negative case proving the advisory is conditional), CHANGELOG top-entry preservation, the empty-list count, and authoring-copy parity across the whole skill tree rather than the sync script alone, so that a `SKILL.md` version or `CHANGELOG.md` left stale in the live copy is caught too — each behind a positive control that the corresponding stage actually ran and wrote to disk. The temp-stage leak scan attributes stages by a plugin name carrying the run's PID, so two copies of the harness running concurrently cannot claim each other's in-flight stage as a leak, and `comm`'s exit status is checked rather than discarded so the scan cannot degrade to a vacuous pass. `gh` is shimmed off `PATH` so the run reaches no network. Every assertion was proven red against a build with the matching fix reverted. (#74)
- CI job `sync-hygiene` in `.github/workflows/validate-skill.yml` runs that harness unconditionally, for the same reason `discovery-guards` is unconditional. (#74)
- `scripts/test-sync-hygiene.sh` grew from 59 to 194 **assertion call sites** in the source (198 executed at runtime; the difference is call sites inside loops) covering the six fixes above, across twenty throwaway monorepos and eight throwaway `SKILLS_HOME`s, with `prepare-plugin.sh` and `validate-pre-sync.sh` also driven directly (neither is reachable from a sync run in the shapes under test). Every new assertion was proven in both directions — red against a build with the matching fix reverted, *and* red against a positive control patched to a no-op — so a guard stuck OFF and a guard stuck ON are both caught. A closing mutation audit re-ran the whole suite against a scratch copy of each fix individually reverted and confirmed all 194 still execute under a combined revert of all six, so nothing goes green by not running. (#73, #77, #78, #79, #80, #81)
- `scripts/test-sync-hygiene.sh` grew again to 317 **assertion call sites** (326 executed at runtime), across thirty-four throwaway monorepos and eighteen throwaway `SKILLS_HOME`s, covering the fixes above. The headline addition is a second `gh` shim that **drains stdin**, closing the instrument gap that made the suite structurally unable to see the fd-3 defect: the shim reports how many bytes it consumed, and the run asserts every invocation read **zero** — a direct measurement that the skill list is out of any child's reach, not an inference from the skill count. That shim is itself controlled (fed four bytes, it must report four), so a shim broken to always report zero cannot make the assertion pass vacuously. Each fix was proven red against a scratch build with only that fix reverted (8 / 5 / 4 / 1 / 7 / 3 assertions red respectively), and two guards were separately proven red when patched *stuck ON* — one of which exposed a real gap: the bare-agent control read stdout only, where the message goes to stderr, and passed against a guard that suppressed all agent copying. It now reads both streams and asserts a well-formed agent actually lands on disk. Two assertions that do **not** discriminate for the fd-3 defect (the install-all and CHANGELOG-inventory loops re-read the list and spawn nothing) are labelled as controls on the conversion rather than left implying a fail-first they do not have. (#73, #80, #81)
- **skill-publishing** 4.2.1 -> 4.3.0: the bare-`agents[]` guard added above was itself non-fatal, and its own comment's safety net did not hold. It set `AGENT_COUNT=0` and left the run to the auto-build stage, which invokes `prepare-plugin.sh` only when the drift check sets `_NEEDS_BUILD`. Adding `"agents": ["x"]` to an already-published plugin's manifest without touching its `SKILL.md` — the natural way to add an agent, in the legacy bare-string form this batch exists to tolerate — therefore printed one `ERROR`, copied no agents, regenerated README/CHANGELOG/marketplace and exited **0**; the standalone-marketplace, `--add-plugin` and shadowed-manifest skips bypass the claimed net identically. A loudness regression: before the guard, that manifest died at `jq` with rc=5 and wrote nothing. Now collected and exited on through the shared refusal gate, which also moved out of the `[[ -x "$PREPARE_SCRIPT" ]]` block so a missing `prepare-plugin.sh` cannot disarm it. (#73)
- **skill-publishing** 4.2.1 -> 4.3.0: the refusal summary claimed more than had happened on two of the three paths it now serves — `plugin build failed` for a manifest whose `skills[]` merely could not be *read*, and "Skills synced before this point are already written" under `--dry-run`, which writes nothing. Each reason now has its own labelled row and `--dry-run` says plainly that nothing was written. `manifest_skill_names`' stderr is also captured separately rather than merged into the variable that *is* the skill-name list on the success path, where a diagnostic accompanying a zero exit would become a phantom skill name and silently suppress the rebuild. That last one is hardening, not a repair — no such warning is reachable today — and it carries no assertion for exactly that reason. (#73)
- **skill-publishing** 4.2.1 -> 4.3.0: `SKILL.md`'s Quick Reference asserted that `--skills` and `--add` both refuse an unresolvable name. They do not: `--skills good,typo` exits 0 and publishes a one-row catalogue, while `--add good,typo` exits 1 and writes nothing. This was the *second* false claim on that one sentence — the first promised `--skills` would not publish a "partial" catalogue, and its correction introduced this one — so the whole block was re-read for the same shape rather than the named clause patched. The correct asymmetry already existed in `--help`; it had not propagated to the line users skim. (#80)
- `scripts/test-sync-hygiene.sh` also gained coverage for #81's **sixth** conversion site. #81 is described throughout as five sites in `sync-monorepo.sh`; the sixth, in `validate-pre-sync.sh`, was converted by the same issue in a different task, and the space-name fixtures were then built entirely sync-side — so reverting *that loop alone* to `for SKILL_NAME in $SKILLS` left the harness at 248 PASS / 0 FAIL. Every earlier N-1-of-N on this branch was within one file; this is the first that crossed a file boundary, with the fix in one task's scope and the coverage in another's. Closed with a third presync monorepo carrying a space-named skill on **each** side of the report — one that must FAIL (mismatched CHANGELOG) and one that must PASS — because "examined" has two correct outcomes and a fix reaching only one list would otherwise look complete. The failing one makes the run's exit status a discriminator too: word-split, its fragments never enter `TOTAL` and the run prints "Safe to sync" at exit 0 over a genuinely broken skill. A dedicated fixture rather than growing the two existing presync monorepos, whose exact Total/Pass/Fail assertions are #78's evidence. Proven red (11 assertions) against a build with only that loop reverted, and separately against a build patched to examine nothing (19 red, including the ordinary-named control). The two proofs are kept apart: the word-splitting revert leaves all eight fd-3 assertions green, and the fd-3 revert leaves all twelve presync assertions green — the presync loop's only children are `grep`, `sed` and `head`, none of which read its stdin, so the fd-3 change is defence in depth there and the mutants say so. (#81)
- **skill-publishing** 4.2.1 -> 4.3.0: an adversarial pass found four of the six issues this PR closes were closed incompletely, each an N-1 of its own fix. #77's fatal `else` was nested inside the present-and-unresolvable test, so a `hooks` object with no `source` key (`{"src": "./hooks"}`) still fell through silently, printed a `--- Hooks ---` header as if it had worked, and let `rsync -a --delete` strip the published `hooks/`; `.hooks | has("source")` now separates that from the deliberate `{"source": null}` no-op, which is preserved. #79 forwarded `--github-user` but not `--author` on the same command line, so one run wrote two different names into a distributed MIT licence and the marketplace entry beside it. #78 fixed skill resolution but not discovery, leaving `validate-pre-sync.sh` structurally blind to every `--add <new-skill>` — the highest-risk case for the mismatch it exists to catch — now addressable via its own `--add`. And #81's `--add` path round-tripped the machine-discovered list through a comma-joined string, deleting a legitimately comma-named skill from the published catalogue at rc=0. Two smaller ones alongside: `printf "$RESULTS"` interpreted the report as a format string, and `_lib.sh` carried a `SKILLS_HOME` claim that contradicted the paragraph five lines below it. (#77, #78, #79, #81)
- **skill-publishing** 4.2.1 -> 4.3.0: the `--add ,` guard in `sync-monorepo.sh` tested emptiness on the union of discovered plus typed names, so it fired only when the monorepo was also empty. Against a populated one the run completed at rc=0 with the next-steps banner having added nothing — this PR's own defect class, in the function the same round had just rewritten. The root cause was the fixture: `MONOREPO_ADDCOMMA_FIXTURE` is created bare, so the `--add ,` assertion looked like coverage while testing only the half that already worked, which is how the bug survived into the commit that fixed its identical twin in `validate-pre-sync.sh`. Fixed on both sides, with a second populated fixture, and the two comments claiming the sync "already refuses by name for this exact argument" corrected — it did not. (#81)
- **skill-publishing** 4.2.1 -> 4.3.0: `--add ""` was the same silent no-op via a shorter argument — both `--add ,` guards sit inside `if [[ -n "$ADD_SKILL" ]]`, so an empty value skipped the branch wholesale and the run was byte-identical to one with no `--add`, at rc=0. Both scripts now gate on whether the flag was *passed* rather than on whether its value is non-empty. Pre-existing, landed rather than filed: shipping the previous entry's fix for one degenerate value only would re-instantiate its own finding. Also corrected a falsified absolute in the `.gitignore` comment — "only ever reaches a freshly `--init`-ed monorepo" is false, since any monorepo without a `.gitignore` gets the template; the error was pessimistic, so unlike the others on this branch it suppressed no audit. (#81)
- **skill-publishing** 4.2.1 -> 4.3.0: `--help`'s `Stdin:` block claimed "**Every** list-driven loop reads its list from fd 3". False, and a live trap rather than a documentation nit: `filter_skill_candidates()` reads stdin and *must*, being a pipeline filter invoked as `find … | filter_skill_candidates | sort`. A maintainer converting it for the consistency that sentence promised gets `Skills to sync (0)`, `Sync complete. 0 skills synced`, an emptied catalogue and **exit 0** — measured, not theorised. `--help` now scopes the rule to loops iterating a captured list in the current shell and names both deliberate exceptions, and the function itself carries a do-not-convert comment at the trap site, so the warning is where the edit happens rather than only in `--help`. Found by re-running the absolutes sweep over the **whole file** instead of the diff: a diff-scoped sweep structurally cannot catch a false absolute introduced by the commit immediately before it, and this one was. A whole-file pass over 124 absolute-bearing lines found no others. (#81)
- The `marketplace.json` builder was the one converted loop with no control, and a botched conversion of it is invisible. It is the only one reached through a process substitution rather than a here-string, and the newest of the eight. Reverting `3< <(…)` to `< <(…)` — the same botched-conversion mode the install-all and CHANGELOG-inventory loops already had controls for — writes an empty `"plugins": []` and exits **0**: the marketplace catalogue silently emptied, #80's shape on the marketplace side. The suite's only marketplace assertion tested existence, and the file *is* written, just empty; the README's plugin row comes from a different loop and survives. Measured: that mutant passed all 279 assertions at rc=0. One assertion on the catalogue's **contents** closes it, and it is red against the mutant and green against shipped code. (#81)
- **skill-publishing** 4.2.1 -> 4.3.0: the comment justifying that fd-3 conversion over-claimed, and it was the third half-true safety comment on this branch — inside the fix for the second. It said "no child can reach the list at all"; file descriptors are inherited across `exec`, so a child that deliberately reads `<&3` truncates the list exactly as a stdin-reading child did (measured: a 4-line list drove 2 iterations). fd 3 is a **convention** — stdin is read by filters by nature, fd 3 by nothing unless written to — not a barrier. Every such loop now also runs its body with `</dev/null`, which is the unconditional half, and the comment states the convention and its limit instead of swapping one absolute for another. A new assertion feeds the sync a known non-empty stdin and requires every `gh` invocation to still read **zero** bytes, which the run-level `</dev/null` of the existing drain fixture could not have discriminated. (#81)

## [3.15.0] - 2026-07-25

### Added

- `spec-implement` published as a marketplace plugin (#59).

### Fixed

- **deep-review** 1.1.0 -> 1.1.1: bundled `delegated-verification.md` into the plugin + relative reference path, so the verification step resolves for third-party installers (no longer a dangling `~/.claude/...` pointer). (#57)
- `spec-creator`, `spec-review`, and `spec-implement` no longer reference
  `~/.claude/skills/` paths; all three resolve their scripts and references
  relative to the skill directory, making them installable by third parties (#59).

### Changed

- **deep-review** 1.0.0 -> 1.1.0: synced skill from maintainer live copy — delegated-verification wiring (Story 1.4) + gemini-review.sh usage corrections. (#55)
- Authoring source for the `spec-*` family moved into the monorepo.

## [3.14.0] - 2026-06-15

### Added
- adversarial-review: regression fixture + extractor test for the fenced-JSON-inside-`.response` envelope shape in gemini-review.sh (#41)
- adversarial-review: judge passes now apply refutation pressure (default-to-refute-unless-grounded prompt hardening for both Gemini `--mode judge` and Claude's cross-examiner) and `synthesize.py` surfaces a per-direction confirm-rate with a `low_signal` flag that detects a rubber-stamping (near-unanimous) judge. (#31)

### Fixed
- adversarial-review: `synthesize.py` now recovers cross-examiner verdicts keyed by a descriptive slug — or via a `file:line` token in the verdict reason — instead of the canonical `G-NNN`/`C-NNN` id, so a refuted finding is reported as **rejected** rather than silently mis-filed as **unconfirmed**; truly-unmatched verdict ids now emit a loud stderr warning. The `adversarial-cross-examiner` agent contract is hardened to echo the canonical id verbatim. (#30)

## [2026-06-06] — Monorepo sync

Synced 7 skills from local source.

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

## [3.13.0] - 2026-06-08

### Added

- **deep-review** plugin (v1.0.0) — two-phase convergence harness for high-assurance changeset review: Phase 1 drives the `pr-review-toolkit` reviewers in fix→re-review rounds until they converge to zero actionable (Critical/Important) findings; Phase 2 runs an adversarial Claude↔Gemini cross-examination so only findings the *opposing* model confirms survive. Orchestrates the existing `pr-review-toolkit` and `adversarial-review` capabilities rather than reimplementing them, and degrades to Claude-only self-cross-examination (with a loud banner) when the Gemini adversary is unavailable. (#33)
- **github-board-move** skill (v1.0.0) — moves an issue/PR's Project (v2) card to a target Status column (`scripts/board-move.sh`): board discovery, Status field/option lookup, fuzzy column matching, `--list-status`, `--dry-run`, `--add`, and the `updateProjectV2ItemFieldValue` mutation. Fills the mid-lifecycle gap between `create-gh-board` and `github-release-board-promote`. (#28)

### Fixed

- **Publishing scripts** — `validate-skill.sh` now parses folded YAML block-scalar descriptions (`description: >-`) by folding continuation lines, instead of reading only the `description:` line and failing the mandatory `Use when:` check on a 2-char value. `prepare-plugin.sh` no longer emits phantom `` `Command: /null` `` entries: the `seq 0 $((COUNT-1))` loops (which run twice at COUNT=0 under BSD/macOS `seq`) were replaced with C-style `for ((i=0; i<COUNT; i++))` loops. (#34)

## [3.12.0] - 2026-06-02

### Added

- adversarial-review plugin (v0.1.0) — Claude↔Gemini **symmetric** adversarial PR review: both models discover findings independently in round 1, then cross-examine each other's findings in round 2; only findings the opposing model confirms survive (both-confirm rule). Unconfirmed (single-model) and rejected (with refuter + reason) findings are always surfaced, never silently dropped. PR + local modes; loud degradation to Claude-only when the Gemini adversary is unavailable. Guided Gemini setup with headless-credential detection.

## [3.11.0] - 2026-06-01

### Changes

- chore: harden repo — added Git Flow (develop branch + rules), quality-gate hooks, a commit preflight that validates changed skills/plugins, a git-tag-based release pipeline, and branch protection on `main` and `develop`
- docs: refreshed README to reflect current skills & plugins — removed the extracted `git-flow` plugin (now its own repo) and corrected `obsidian-brain` to v2.5.1 / 18 skills

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `obsidian-brain` v2.5.1 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.10.0] - 2026-05-16

### Changes

- sync: obsidian-brain v2.5.1 — /check-items reliability & ergonomics

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `obsidian-brain` v2.5.1 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.9.0] - 2026-05-14

### Changes

- sync: obsidian-brain v2.5.0 — smarter /check-items v2 pipeline

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `obsidian-brain` v2.5.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.8.0] - 2026-05-05

### Changed

- remove git-flow plugin (now distributed standalone) (#13)

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `obsidian-brain` v2.4.3 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.7.0] - 2026-04-26

### Changes

- Sync obsidian-brain v2.4.2 (8 fixes since v2.4.1):
  - #105 cwd-gone session-id resolution
  - #101+#86+#110 source-session basename stability
  - #93 (+8 follow-ups) vault-doctor immutable capture-time signals
  - #81 vault-doctor duplicate session_id collision detection
  - #50 E2E snapshot to /recall integration tests
  - #68 vault-doctor snapshot_migration cross-midnight backlink
  - #45 /compress rank-gap delta guard
  - #78 /recall N=1 picker

## [3.6.0] - 2026-04-22

### Changes

- Sync obsidian-brain v2.4.1 (recall checkoff verify hardening)

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v2.4.1 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.5.0] - 2026-04-21

### Changes

- sync(obsidian-brain): v2.4.0

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v2.4.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.4.0] - 2026-04-16

### Changes

- sync: obsidian-brain v2.3.0 — ACT-R access tracking, 7-signal scorer, /vault-stats

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v2.3.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.3.0] - 2026-04-14

### Changes

- Sync obsidian-brain v2.2.0: FTS5 hybrid reranking

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v2.2.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.2.0] - 2026-04-13

### Changes

- Sync obsidian-brain v2.1.0 + skills (2026-04-13)

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v2.1.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.1.0] - 2026-04-12

### Added

- sync obsidian-brain v2.0.1 — wikilink escaping + revert-merge fix

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v2.0.1 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [3.0.0] - 2026-04-12

### Added

- sync obsidian-brain v2.0.0 — security hardening, vault index, vault-config

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v2.0.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.20.0] - 2026-04-11

### Added

- sync v1.9.0

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.9.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.19.0] - 2026-04-10

### Changes

- sync: obsidian-brain v1.8.2

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.8.2 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.18.0] - 2026-04-10

### Changes

- sync: obsidian-brain v1.8.1

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.8.1 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.17.0] - 2026-04-10

### Changes

- sync obsidian-brain v1.8.0 — recall performance + bug fixes

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.8.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.16.2] - 2026-04-09

### Changes

- sync: obsidian-brain v1.7.2 — Haiku summarization timeout retry

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.7.2 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.16.1] - 2026-04-09

### Changes

- sync: obsidian-brain v1.7.1 — sub-agent summary fallback

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.7.1 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.16.0] - 2026-04-09

### Changed

- sync to v1.6.2
- sync obsidian-brain to v1.6.1 (#1)

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.7.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.15.0] - 2026-04-07

### Changes

- sync: obsidian-brain v1.6.0 — open items dashboard + auto-checkoff

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.6.0 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.14.3] - 2026-04-06

### Changes

- sync: obsidian-brain v1.5.3 — permission-aware setup + README troubleshooting

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.5.3 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.14.2] - 2026-04-06

### Changes

- sync: obsidian-brain v1.5.2 — Python 3.9 compat, deferred summarization, standup highlights

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.5.2 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.14.1] - 2026-04-06

### Fixed

- register obsidian-brain in marketplace.json

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.5.2 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.14.0] - 2026-04-06

### Added

- add obsidian-brain plugin (v1.5.2)

### Fixed

- enforce changelog/version discipline across skills

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (13 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `obsidian-brain` v1.5.2 — Persistent brain for Claude Code sessions using Obsidian. Auto-logs sessions, captures curated insights, enables project-scoped context resume, and provides fast cross-project search via tags and metadata.
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.13.0] - 2026-04-05

### Added

- add GitHub release creation to /finish for release/hotfix branches

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.12.0] - 2026-03-20

### Changes

- Sync skill-authoring v2.6.0 — MCP Tool Constraint section

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.6.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.11.0] - 2026-03-17

### Added

- add Agent Teams support to 6 skills/plugins

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.2.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.5.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.3.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.10.0] - 2026-03-16

### Added

- add spec-review plugin v2.1.0 — 4-agent parallel spec review with codebase verification, architecture checks, simplification, Bruno test plans

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (12 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.2.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `spec-review` v2.1.0 — Reviews and enriches story specifications with codebase-verified sub-tasks, architecture alignment, design simplification, and API test plans.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.9.0] - 2026-03-16

### Added

- add spec-creator plugin v2.3.0 — TDD implementation steps, success metrics, Figma UX gates, brainstorming

### Changed

- remove project-specific screenshots and references, use generic examples
- detailed README with workflow, screenshots, agent descriptions

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (11 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.2.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `spec-creator` v2.3.0 — Creates detailed story specifications with TDD implementation steps, success metrics, Figma UX design gates, and vertical splitting from various inputs (plans, requirements, GitHub issues).
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.8.0] - 2026-03-16

### Added

- v4.2.0 — storyteller agent, progress tracking, preview improvements

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (10 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.2.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.7.0] - 2026-03-15

### Added

- add smart-screen-recorder plugin v4.1.0

### Changed

- remove bare skill for product-video-creation (plugin-only)

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (10 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `smart-screen-recorder` v4.1.0 — AI-driven screen recording and demo production pipeline for macOS. Records screen + cursor, analyzes with AI vision, generates zoom scripts and voiceover narration, and produces polished demo videos.
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.6.0] - 2026-03-15

### Added

- add product-video-creation skill and plugin v2.0.0

### Changed

- restore custom-statusline README with screen examples

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion (React) with AI-crafted storytelling (Opus 4.6), real app screenshots, animated phone mockups, brand-aligned styling, and TTS voiceover (OpenAI or macOS)
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (9 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `product-video-creation` v2.0.0 — Creates polished, narrated product demo videos using Remotion with AI-crafted storytelling, real app screenshots, animated phone mockups, brand-aligned styling, TTS voiceover, and background music.
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.5.0] - 2026-03-15

### Added

- add statusline-creator plugin, update custom-statusline to v1.3.0

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (8 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.3.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos
- `statusline-creator` v1.0.0 — Creates and customizes Claude Code statusline scripts from composable items

## [2.4.0] - 2026-03-15

### Added

- custom-statusline v1.2.0 — double-arrow git indicators + comprehensive README

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (7 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.0.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos

## [2.3.1] - 2026-03-14

### Changed

- add preview examples to custom-statusline README
- remove bare skill copy of custom-statusline (plugin-only)

### Fixed

- update custom-statusline plugin to v1.1.0

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (7 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.0.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos

## [2.3.0] - 2026-03-14

### Added

- custom-statusline v1.1.0 — tmux-aware width detection

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `custom-statusline` v1.1.0 — Install a custom 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (7 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.0.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos

## [2.2.0] - 2026-03-14

### Added

- add custom-statusline plugin v1.0.0
- add custom-statusline skill v1.0.0

### Changed

- update context-bar README with install instructions and statusline setup

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `custom-statusline` v1.0.0 — Install a custom 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (7 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `custom-statusline` v1.0.0 — 4-tier adaptive statusline with icons for folder, git branch, and context usage
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos

## [2.1.0] - 2026-03-13

### Added

- add context-bar plugin v1.0.0 — color-coded context window statusline

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (6 plugins)

- `context-bar` v1.0.0 — Color-coded context window usage bar for Claude Code statusline and /context-bar command
- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos

## [2.0.0] - 2026-03-13

### Added

- migrate skill-publishing from bare skill to plugin format

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v4.0.0 — Plugin-first publishing for Claude Code skills. Auto-assembles and syncs plugins from plugin-manifest.json files. Also supports bare skills and individual repos

## [1.14.0] - 2026-03-06

### Added

- v3.6.0 — mandatory pre-sync validation gate and release enforcement

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.4.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.6.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.13.2] - 2026-03-05

### Added

- v3.5.1 — fix plugin CHANGELOG sync drift

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.1 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.13.1] - 2026-03-05

### Fixed

- sync plugin CHANGELOGs from source skill

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.13.0] - 2026-03-05

### Added

- v2.3.0 — add progress tracking for long-running workflows

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.3.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.12.1] - 2026-02-28

### Changed

- sync CHANGELOGs for context-shield, figma-ui-designer, skill-publishing

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.12.0] - 2026-02-28

### Added

- auto-resync plugins when bare skill content changes

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.11.2] - 2026-02-28

### Fixed

- sync plugin SKILL.md cross-references for context-shield and figma-ui-designer

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.11.1] - 2026-02-28

### Added

- sync skill-publishing plugin to v3.5.0 (auto GitHub releases)

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.11.0] - 2026-02-28

### Added

- auto-create GitHub releases in release-monorepo.sh

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.5.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.10.3] - 2026-02-28

### Changed

- add conversation-search ↔ context-shield cross-references

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.4.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.10.2] - 2026-02-28

### Added

- v1.3.0 — 6 new common patterns and expanded triggers

### Changed

- add bidirectional context-shield cross-references across skills

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.3.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.4.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.3.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed. Covers: documentation sites, code audits, dependency research, large PR reviews, competitive analysis, security advisories.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.10.1] - 2026-02-28

### Changed

- sync context-shield plugin to v1.2.0 (auto-ralph)

### Fixed

- preserve plugin CHANGELOGs like READMEs + enrich bare-bones entries

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.2.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count and activates it transparently
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.4.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.2.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed for large workloads.
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.10.0] - 2026-02-28

### Added

- auto-detect ralph-loop for large workloads (v1.2.0)

### Fixed

- unbound variable with empty array under set -u

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.2.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Auto-detects when ralph-loop is needed based on batch count and activates it transparently
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.4.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.1.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.9.0] - 2026-02-28

### Added

- add figma-ui-designer as bare skill (+ agents)

### Skill Inventory (8 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.1.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Supports ralph-loop iterations for workloads too large for a single session
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with UX-expert brainstorming, progress tracking, and design-to-code bridging. Spawns a specialized UX designer agent that researches real-world references before proposing design directions. Four workflows: (A) capture running app, (B) new project design, (C) enhancement mockup, (D) extract existing Figma designs as input for specs/plans/code
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.4.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.1.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.8.1] - 2026-02-28

### Changed

- bump skill-publishing to v3.4.0 (agent auto-discovery in sync)

### Fixed

- auto-discover agents from plugin-manifest.json in bare skill sync
- include content-distiller agent in context-shield bare skill

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.1.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Supports ralph-loop iterations for workloads too large for a single session
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.4.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.1.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.8.0] - 2026-02-28

### Added

- add context-shield skill and plugin (v1.1.0)

### Skill Inventory (7 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `context-shield` v1.1.0 — Prevents context window overflow when processing large content (Figma designs, web pages, GitHub wikis, large codebases). Delegates token-heavy reads to isolated sub-agents that return distilled summaries. Supports ralph-loop iterations for workloads too large for a single session
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.3.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (5 plugins)

- `context-shield` v1.1.0 — Prevents context window overflow by delegating token-heavy reads to isolated sub-agents that return distilled summaries
- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.7.0] - 2026-02-28

### Added

- re-assemble skill-authoring & skill-publishing plugins with enriched READMEs
- rich plugin README generation (v3.3.0)

### Changed

- replace barebones figma-ui-designer README with enriched version

### Fixed

- remove stale build/ artifacts, add --exclude='build' to rsync

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.3.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (4 plugins)

- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.6.1] - 2026-02-28

### Added

- add agent cross-reference validation to validate-plugin.sh (v3.2.3)
- add figma-ux-expert agent to figma-ui-designer plugin

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.3 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (4 plugins)

- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.6.0] - 2026-02-28

### Added

- v3.1.0 — UX expert agent for brainstorming
- add figma-ui-designer plugin v3.0.0

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (4 plugins)

- `figma-ui-designer` v3.1.0 — Interactive Figma UI design skill with brainstorming, progress tracking, and design-to-code bridging via Figma MCP
- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.5.3] - 2026-02-27

### Changes

- Sync all plugins with source CHANGELOGs

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (3 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.5.2] - 2026-02-27

### Fixed

- preserve plugin CHANGELOG.md during sync, bash 3.2 compat

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (3 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.2 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.5.1] - 2026-02-27

### Fixed

- preserve plugin READMEs during --add-plugin sync

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.1 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (3 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.1 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.5.0] - 2026-02-27

### Changes

- Sync skill-publishing v3.2.0: auto-sync on publish

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (3 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.2.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.4.1] - 2026-02-27

### Changed

- enrich plugin READMEs with detailed feature descriptions and usage

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.1.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (3 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.1.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.4.0] - 2026-02-27

### Added

- add skill-authoring and skill-publishing as plugins

### Changed

- remove stale individual repo links for skill-authoring and skill-publishing

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.1.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (3 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.1.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo, and plugin assembly/distribution

## [1.3.0] - 2026-02-27

### Added

- add interactive publishing flow with target selection

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.1.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (1 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools

## [1.2.1] - 2026-02-27

### Added

- add plugin marketplace support

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.0.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (1 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools

## [1.2.0] - 2026-02-27

### Added

- add plugin support + git-flow plugin (skill-publishing v3.0.0)

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.2.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v3.0.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), versioned monorepo releases with semver tags, and plugin assembly/distribution
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

### Plugin Inventory (1 plugins)

- `git-flow` v2.0.0 — Git Flow branching workflow with slash commands and diagnostic tools

## [1.1.2] - 2026-02-24

### Fixed

- sync changelog-keeper v1.1.1 + release-monorepo.sh newline fix

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.1 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.1.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v2.1.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), and versioned monorepo releases with semver tags
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

## [1.1.1] - 2026-02-24

### Added

- sync validate-skill.sh with version-mismatch check

### Changed

- sync skill-authoring v2.1.0 CHANGELOG entry
- sync changelog-keeper v1.1.0 — multi-script CHANGELOG coordination

### Skill Inventory (6 skills)

- `changelog-keeper` v1.1.0 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history in ~/.claude/projects/ by topic, date, branch, or project. Provides verbatim conversation content and AI-generated summaries
- `skill-authoring` v2.1.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices with emphasis on agent parallelization and script-first determinism
- `skill-publishing` v2.1.0 — Makes any Claude Code skill shareable on GitHub by adding README, LICENSE, CHANGELOG, .gitignore, initializing a git repo, and pushing to GitHub. Supports individual repos, a monorepo (claude-code-skills), and versioned monorepo releases with semver tags
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions, each on its own branch

## [1.1.0] - 2026-02-24

### Added

- `worktree` v1.0.0 — creates isolated git worktrees for parallel Claude Code sessions
- `claudeception` v3.2.0 — extracts reusable knowledge from work sessions into skills
- `changelog-keeper` v1.0.0 — keeps CHANGELOG.md up to date from git commit history
- `release-monorepo.sh` — versioned release workflow with semver tags (patch/minor/major)
- Contribution workflow for all repos: CONTRIBUTING.md, PR template, CI validation, branch protection rulesets
- "Install all skills" section in monorepo README

### Changed

- CHANGELOG rewritten as audit log (was duplicating per-skill changelogs on every sync)
- `sync-monorepo.sh` generates compact skill inventory instead of dumping full per-skill changelogs
- `sync-individual-repos.sh` skips READMEs with custom sections (preserves claudeception fork attribution)
- `skill-authoring` v2.0.0 → v2.1.0 (added `((var++))` bash pitfall docs)
- `skill-publishing` v2.0.0 → v2.1.0 (added release-monorepo.sh, Workflow D)

### Fixed

- `validate-skill.sh` — `((var++))` arithmetic bug with `set -e`, missing `--help` flags
- `sync-monorepo.sh` — copy local READMEs instead of generating generic ones
- Restored `claudeception/README.md` with original fork attribution and research references

### Skill Inventory (7 skills)

- `changelog-keeper` v1.0.0 — Keeps CHANGELOG.md up to date by generating categorized entries from git commit history
- `claudeception` v3.2.0 — Extracts reusable knowledge from work sessions and codifies it into Claude Code skills
- `conversation-search` v1.1.0 — Searches Claude Code conversation history by topic, date, branch, or project
- `skill-authoring` v2.1.0 — Creates and optimizes Claude Code skills following Anthropic's official best practices
- `skill-publishing` v2.1.0 — Publishes skills to GitHub repos and monorepo with versioned releases
- `worktree` v1.0.0 — Creates isolated git worktrees for parallel Claude Code sessions

## [1.0.0] - 2026-02-24

### Added

- Initial monorepo with 3 skills:
  - `conversation-search` v1.1.0 — searches Claude Code conversation history
  - `skill-authoring` v2.0.0 — creates and optimizes Claude Code skills
  - `skill-publishing` v2.0.0 — publishes skills to GitHub repos and monorepo
- Auto-generated root README with skill catalog table
- MIT license
