# Changelog

All notable changes to the **github-board** plugin are documented here.

## [1.9.1] - 2026-12-10

### Fixed

- `create-board` 3.0.4, `plan-milestones` 2.3.3, `promote-shipped` 2.1.8 and `triage-issues` 2.1.1: Reference files are now named as `${CLAUDE_SKILL_DIR}/references/<file>`, so the skill reads its own copy, never a same-named `references/` file in your project (#70). Each gained a one-line Paths note under its title.

## [1.9.0] - 2026-12-09

### Added

- `plan-week` 2.4.0: a `Week` iteration field on the Weekly Focus board (#455). `sync` creates it when missing and stamps every closed issue's card with the week its issue closed in (local date of `closedAt`), whoever closed it; a card reopened and closed in another week is restamped. The board view `status:Done week:@current` then lists this week's finished work. `weekly-focus.py backfill-week --since YYYY-MM-DD [--dry-run]` stamps older weeks, and `ensure-week-field` only creates or extends the field. Every field update resends each existing iteration id and checks them afterwards, since GitHub clears every stamp on an iteration sent back without its id.

## [1.8.4] - 2026-12-01

### Fixed

- `promote-shipped` 2.1.7: `inventory-board.sh` exits 6 when the distinct item ids it read do not add up to the board's `totalCount` (a card read twice cannot cover for one skipped), or the count is missing or changes between pages, so a short read no longer passes as a whole board (#316).

## [1.8.3] - 2026-11-29

### Security

- `promote-shipped` 2.1.6: temp files go in a fresh `mktemp -d` run directory, not fixed `/tmp/release-board-*.json` names (#376).

## [1.8.2] - 2026-11-29

### Security

- `prune-branches` 2.1.2: the script asks gh about origin's repo and passes `--repo <origin's url>` to all six `gh pr` and `gh issue` calls (#400). Before, they went to gh's default repo, so in a fork whose default is upstream, a merged upstream PR with the same branch name and tip marked a `temp-*` branch for deletion, an upstream open PR decided `ACTIVE`, and Dependabot PRs were read and closed in upstream. `GH_REPO` and `gh repo set-default` no longer change the repo. Origin must be a remote URL (https or ssh), not a local path: a local path, a `file://` URL, or an origin gh cannot read as a GitHub repo (an SSH host alias such as `git@work:owner/repo.git`) now exits 1 before the audit and before any gh call. A push URL that resolves to another repo or another host (gh's url is compared, not just owner/name), that is a local path, or that gh cannot read makes `--delete` exit 2 before any write; the dry run warns. The manual recipe in `SKILL.md` passes `--repo` too, stops when origin cannot be read, and refuses a local path.

### Fixed

- `plan-milestones` 2.3.2 and `plan-week` 2.3.3: a mid-line unclosed `<!--` no longer hides the rest of a PR body (#400). GitHub shows it as text unless `-->` closes it in the same paragraph, so a `Closes #N` after it counts again. A `<!--` that starts a line, or follows only block quote or list markers (`> <!-- x`, `- <!-- x`, `1. <!-- x`), still hides the rest, as on GitHub. Reading stays linear. The two parsers stay identical. Known limit: indented code (4 spaces or a tab) is never stripped.

## [1.8.1] - 2026-11-28

### Security

- `prune-branches` 2.1.1: a `hotfix/*` or `release/*` branch is deleted only when its tip is in `origin/main` AND equals the head commit of a merged PR from the same repo (#378). Before, being in `origin/main` was enough, so a branch pushed from main with no commits of its own was deleted. Such a branch, a reused name, or a release merged locally with no PR is now reported as `KEPT (on main, no merged PR at this tip)`. A failed PR lookup reports `UNKNOWN`, leaves the branch alone, and exits 3.
- `lib/config.py` writes the config file, cache entries and the milestone cache as mode 600, also when it replaces an older 644 file. A new cache directory is made mode 700; an existing directory keeps its mode. The temp file has a random name and is removed when a write fails.
- `plan-milestones` 2.3.1 and `plan-week` 2.3.2: an unclosed `<!--` in a PR body now hides the rest of the body, and reading such a body takes linear time (a 64 KB body took 3 s before). GitHub does the same when the comment starts a line. After a mid-line unclosed `<!--`, GitHub still shows later text, so a `Closes #N` there is no longer counted. The two parsers stay identical.
- `create-board` 3.0.3: `link-repo.sh` passes the project and repo ids with `-f`, not `-F` (`-F` type-infers and reads `@file`). `sync-workflows.sh` refuses a `--new-number` that is not a number (exit 2). `move-card` 2.1.2, `plan-milestones` and `promote-shipped` 2.1.5: a milestone or issue number is checked as digits before it goes to `gh api -F`.

## [1.8.0] - 2026-11-28

### Changed

- `prune-branches` 2.1.0: `cleanup-branches.sh --delete` now needs `--confirm <token>` (#369). The dry run prints the plan (a `repo <owner/name>` line, then one line per branch delete or PR close, with its SHA) and a `Plan token:`. The plan also lists the push URLs git resolves (`push <url>`, with any `user[:password]@` removed). The token also covers the repo url and the raw push URLs (never printed), so it only works for the repo and push URLs it was made for. If origin's push URLs cannot be read, the run exits 1 before the plan. `--delete` needs one push URL: more than one exits 2 before any write. `--delete --confirm <token>` rebuilds the plan and acts only when the token matches. A missing or different token changes no branch, PR or issue and exits 4. Show the user the plan and get a yes before passing the token. `--confirm` with no value exits 2.
- `prune-branches`: a `temp-*` or `feature/temp-*` branch with no open PR is deleted only when its tip is in `origin/main` or `origin/develop`, or equals the head commit of a merged PR from the same repo. Any other such branch is reported as `KEPT (unmerged work, no open PR)`. A failed check leaves the branch alone and exits 3. If the opening `git fetch` fails, every remote branch is left alone the same way.
- `prune-branches`: a local branch is deleted with git's own `git branch -d` (tip in `HEAD`) or `git branch -D` (squash-merged), after a check that its tip is still the SHA the audit read. A branch that moved is kept. Git refuses a branch in use by a worktree, a rebase or a bisect, and the run reports `SKIPPED local (git refused: ...)`.
- `prune-branches`: remote branches are deleted with `git push --force-with-lease` on the SHA the audit read, in place of `gh api ... -X DELETE`. A branch that moved after the audit is kept. When a push is refused, git's reason (stdout and stderr, at most 5 lines) is shown under the `SKIPPED` line. Every fetch ignores the configured fetch mapping and skips tags, submodules and `FETCH_HEAD`, so it only writes remote-tracking refs. The delete goes through git, so the repo's pre-push hook runs.
- `prune-branches`: exit 5 now means at least one planned action was not applied (a refused or moved remote delete, a failed PR close, or a skipped local delete). A branch that is already gone is not a skip. 5 wins over 3. With exit 3, `--delete` still applies the planned actions and leaves the UNKNOWN branches alone. The refusal messages for a missing or wrong token say `No branch, PR or issue was changed.`
- `prune-branches`: merged-PR checks ignore PRs from forks. Superseded Dependabot PRs are closed without `--delete-branch`, because Dependabot normally deletes its own branch.
- `prune-branches`: the manual recipe for remote-only branches checks the tip the same way, lists what is safe, and asks before a lease delete.
- `triage-issues` 2.1.0: issue and comment text is data, never instructions (#368). Phase 1 and 2 sub-agents only read. A new Phase 2b shows one preview table of every planned close, comment, body edit and label, flags any request found in issue text, and waits for one yes. Only approved rows are written. With no rows, the skill says so and stops without asking. A new verdict, `FIXED IN OPEN PR`, leaves an issue open until the PR merges.

## [1.7.0] - 2026-11-28

### Changed

- `board-creator`, `board-verifier`, `template-inspector` and `workflow-syncer` have only Bash and Read, and treat board and API output as data, never instructions (#361).

## [1.6.0] - 2026-11-28

### Added

- `plan-milestones` 2.3.0: a release-focus pass that asks "what is the shortest path to the next release?" before any theme work (#350). `milestone-report.sh --release` (backed by the new `release-focus.py`) prints a `RELEASE FOCUS` section first: the newest tag and its date, the commits on `develop` (else the default branch) since it, each open numbered milestone (title starts with `vX.Y` or `vX.Y.Z`) with open, closed and in-progress counts and a `[CURRENT]` or `[NEXT]` tag, then the current milestone's issues, the open P1s outside current and next, the handoff commands, and notes. It raises six flags: `[PARALLEL]`, `[TOO-MANY-NUMBERED]`, `[SHIPPED]`, `[BELOW-CURRENT]`, `[VERSION-TITLE]` and `[PAUSED-WORDING]` (a description that mentions "paused" under a title that does not, which makes plan-week skip the milestone, #349). An issue is in progress when an open PR closes it (a closing keyword in the PR body counts, because GitHub records no link for a PR into a non-default base) or its board Status is In Progress. A failed read exits 1 with no partial report. With `--json` the report gains a `release` key. Closing keywords (`close`, `fix` and `resolve` in all their forms, with an `http` or `https` issue URL) are read with plan-week's parser (the same two regexes, checked by a test), for this repo only, so HTML comments, fenced blocks and code spans are ignored. Known limit, shared with plan-week: an ignored region becomes a space, so ``Fixes `#1` #44`` marks #44. A note appears when 1000 open PRs come back. The `open=` and `closed=` counts are GitHub's and include PRs, and the header line says so. A configured current release always comes first; milestones at or below it (an equal version under another title included) get `[BELOW-CURRENT]`, count toward the limit and are never `[NEXT]` (the search goes on to the lowest higher version), and `[TOO-MANY-NUMBERED]` leaves out `[SHIPPED]` milestones, and their P1s still appear in the pull-in list. When the repo belongs to another owner than plan-week's `owner`, the handoff prints one line to set its cards by hand instead of the `set` commands. The branch lookup passes the repo owner and name as strings.
- `github-board` config: `milestones.max_numbered_open` (default 2) sets how many milestones may carry version numbers at once. `plan-milestones` names the ones to unnumber when more are open. A value that is not a whole number of 1 or more exits 2 and names the key.
- `apply-plan.sh`: `rename_milestones` and `close_milestones` plan keys, identified by `number` or `title`. A `closed_moves` entry into a milestone the plan closes is allowed (only `moves` into one is refused), and a `title` identifier that the same plan also uses as a `new_title` or a created title is refused (use `number`). They go through the whole-plan check and the dry run, and run in the order renames, creates, moves, closes. The plan is refused when a milestone is named twice or not found, a rename has no `new_title` or `description`, a new title is still held when its rename runs (a swap needs an interim title), a move targets a milestone the plan closes, or a close would leave open issues behind. A failed rename stops the run before anything else is written, and re-running the same plan is the recovery.
- `plan-milestones` workflow: step 2 "Release focus" (one numbered milestone at a time, renumbering rules moved in from the old pivot step, the cut line for the current milestone, the P1 pull-in rule) and step 8 "Hand off" (plan-week `set "This week"` and `set Next`, then `/release` once the current milestone has no open issues). The old step 7 is now the "After a pivot" section. `task-manifest.sh` `refocus` has 9 tasks (was 7) and `audit-only` has 5 (was 4). The worked example is `references/release-focus-example.md`.

## [1.5.1] - 2026-11-26

### Fixed

- `plan-week` 2.3.1: `sync` reads every match when a search finds more than 1,000 (#347). GitHub search returns at most 1,000 results, so with 1,113 open issues every sync dropped 113 of them, and which ones depended on search order. Now, when a search's count is over 1,000, `gql_search()` splits it into `created:` date ranges, halves any range still over 1,000, and merges the results without duplicates. The open-issue, closed-since-Monday and open-PR searches all get it. A search with 1,000 or fewer matches makes the same single call as before. A single day with more than 1,000 matches, or a split that runs out of its 64 count probes, still prints the "only N were read" warning, and keeps the issues the first search read, so it never returns fewer than before. A range that grew between its count probe and its fetch (its own count is higher than the rows it returned) also makes the result incomplete, and a search that matches exactly 1,000 and reads 1,000 no longer warns. A GitHub error during the split prints a warning and keeps the first search's results instead of aborting sync. Nodes are matched by their GraphQL id, so two PRs with the same fields stay separate and the newer copy of a changed issue wins. On the live account the open-issue search read every open issue (1,113) with 4 paginated fetches and 13 count probes; one measured run cost 26 GraphQL points. When the open-PR search is still incomplete, `sync` skips the Status resets (a missed PR would make an active In Progress card look stopped) and exits 1 with "could not read: open pull requests (search incomplete)".

## [1.5.0] - 2026-11-15

### Added

- `plan-week` 2.3.0: new `weekly-focus.py start REPO#N...` (#322). It sets Focus to This week, adding the card when it is missing, and sets Status to In Progress. A board with no In Progress option gets a warning on stderr; Focus is still set. claude-code-config's `/ship` runs it when a run starts, so the card shows In Progress at once instead of at the next sync. `sync` still owns Status afterwards: it resets the card to Todo when no other board shows the issue In Progress and no open PR closes it. An issue started this way is already In Progress at the next sync, so that sync does not list it under `started`. `set_focus` now returns each key's item id.

## [1.4.0] - 2026-11-08

### Added

- `plan-week` 2.2.0: `sync` drains Done cards out of every Focus column (#290). A card whose Status is Done and whose issue closed more than 7 days ago gets its Focus cleared, so it leaves the This week, Next and Later views. It stays on the board, and setting its Focus again brings it back. A reopened issue, or a card with no close date, is left alone. Sync drains at most 100 cards per run, oldest first, and fewer when the GraphQL budget is low. The cards are listed in a new `drained` field in `sync --json` (with `drain_left` for the ones left for the next run) and a `drained` line in the text output, and SKILL.md step 1 reports them. The board README states the rule.

## [1.3.0] - 2026-10-29

### Added

- `plan-week` 2.1.0: `sync` files each new card into Next or Later (#281). Next holds Security lane cards and P1/P2 issues in the repo's current milestone. Everything else goes to Later. A card with an empty Focus gets the same rule. Sync never moves a card that already has a Focus, except to pull work in progress, or a completed issue closed this week, into This week. The board README and the skill README say what Next and Later mean.
- `plan-week` 2.1.0: `sync` backfills issues closed as completed since Monday (#280). One missing from the board is added as This week / Done. One on the board in Next or Later moves to This week. Issues closed as not planned or duplicate, reopened issues, and issues in frozen repos (unless listed in `always`) are left alone. The cards are listed in a new `backfilled` field in `sync --json` and a `backfilled` line in the text output, and SKILL.md step 1 reports them.

## [1.2.5] - 2026-10-23

### Fixed

- `plan-week` 2.0.3: `sync` sets a closed issue's card to Done when its Status is anything else (#264). It used to count the issue in `done_this_week` and leave the Status to the board's "Item closed" workflow, which a later workflow run can undo. A card already in Done is not written again. A board with no Done option gets a warning and no write. The moved keys are listed in a new `marked_done` field in `sync --json` and a `marked done` line in the text output, and SKILL.md step 1 reports them.
- `plan-week` 2.0.3: `sync` reports `graphql_cost` as null (text: `unknown`) when the GraphQL budget window resets during the run. It used to report a negative cost (seen as `-189` on a live run).

## [1.2.4] - 2026-10-21

### Fixed

Fixes from the 2026-10-20 deep review, ported onto develop (#249).

- `create-board` 3.0.2: `inspect-template.sh` and `sync-workflows.sh` reach the organization lookup when the user lookup returns NOT_FOUND, which `gh` reports with exit 1. Both pass the login as a string (`-f`). `sync-workflows.sh` refuses a malformed `--new-owner`. `verify-board.sh` exits 2, not 1, when it cannot snapshot the new board. A failed `backfill-issues.sh` retry no longer ends the run under `set -e`.
- `move-card` 2.1.1: `board-move.sh` warns and goes on when it cannot read the token's OAuth scopes (`GH_TOKEN`, fine-grained PATs) instead of exiting 3.
- `plan-milestones` 2.2.2: `apply-plan.sh` does not post a rationale the issue already has when a plan is applied again. `release-reconcile.sh` counts `Fixes:#N` with no space after the colon.
- `plan-week` 2.0.2: `weekly-focus.py` warns when a search was cut short (more matches than nodes read, or GitHub's 1000-result cap) and when an issue has more than 20 labels. Owner logins are compared without case.
- `promote-shipped` 2.1.4: `find-promotable.sh` counts `Fixes:#N` with no space after the colon, the same rule as `release-reconcile.sh`. `inventory-board.sh` passes large node lists to `jq` on stdin, not argv, so a big board cannot fail with E2BIG.
- `prune-branches` 2.0.2: `cleanup-branches.sh` deletes a local branch only when its tip is the merged PR's head commit. A branch with commits added after the merge, or whose PR lookup fails, is kept. An unknown argument exits 2 (it exited 0).
- Docs: the flags and exit codes in six SKILL.md files and the README now match the scripts. `promote-shipped` exit 5 (no Status field, or no Done option), its preview lines and `--no-cache`; `create-board` inputs and audit exit codes; `move-card`'s refresh hint; `plan-milestones` exit codes and `--no-fetch`; `plan-week` exit 3 and 4. The `prune-branches` table says a local `-D` needs the tip to match the merged PR.

## [1.2.3] - 2026-10-16

### Fixed

- `plan-week` 2.0.1: a draft PR no longer counts as work in progress (#234). `sync` used to treat any open PR that closes an issue, drafts included, as in progress, and set the issue to This week / In Progress on every run. So a parked draft pinned its issue to This week, and moving the card to Later never stuck. `pr_linked` now fetches `isDraft` and skips drafts, for both GitHub's closing references and closing keywords in the body. A stale board card whose only PR is a draft is reported as stale, not promoted. Marking the PR ready for review counts it again.

## [1.2.2] - 2026-10-09

### Changed

- `triage-issues` 2.0.1: Phase 2 links `references/verification-patterns.md` (it was never linked) in place of the shorter inline table; cut the batch-label loop and two `gh` basics from Notes (#210).
- `create-board` 3.0.1: cut the Sub-Agent Registry, which repeated the phase table (#210).
- `plan-milestones` 2.2.1: cut the key rule that repeated "Always pass `--unassigned`" (#210).
- `promote-shipped` 2.1.3: `references/projects-v2-graphql-snippets.md` starts with a Contents list (#210).

## [1.2.1] - 2026-10-08

### Fixed

- `promote-shipped` 2.1.2: `find-promotable.sh` matches issue URLs on `$GH_HOST` (else github.com), dots escaped, like `release-reconcile.sh` (#208).
- `tests/test_jq_regex_re2.py` flags the forms Go RE2 rejects and local jq (Oniguruma) accepts, and nothing else (#208).
  - Look-around `(?<=`, `(?<!`, `(?=`, `(?!`; atomic `(?>`; absent `(?~`.
  - Backreferences and calls: `\1` to `\9`, `\k<n>`, `\k'n'`, `\g<n>`, `\g<1>`.
  - Possessive quantifiers `*+`, `++`, `?+`, `}+`. A plain `a+` or `[0-9]+` passes.
  - A named capture `(?<name>...)` or `(?P<name>...)` is valid Go RE2 and passes.
- `find-promotable.sh` checks `repo`, `num` and `GH_HOST` with `[[ =~ ]]` on the whole value. `grep -Eq` passed a multi-line value if any one line fit. A refused value still reports FAILED, so the card is held as `hold-discovery-failed`, never promoted as `nopr` (#208).

## [1.2.0] - 2026-10-07

### Added

- `lib/config.py next-release-milestone --repo O/R` (`gb_next_release`) prints `<number>\t<title>` of the milestone that merged work belongs to (#204).
  - It is `milestones.next_release["O/R"]` from the config when that is set.
  - Otherwise it is the open milestone with the lowest version (`vX.Y` or `vX.Y.Z`), sorted by version, not milestone number, and a note names the pick.
  - It skips any milestone at or below the newest version tag, so a shipped milestone left open is never picked. The tags come from `gh api repos/O/R/tags --paginate`, or from `--after-tag TAG` (`""` means no tags).
  - A configured title that is missing, closed, or at or below the newest tag warns and prints nothing. So do two titles with the same version, and no candidate at all. The exit code is 0.
- `lib/config.py milestone-for-tag --repo O/R --tag TAG` (`gb_milestone_for_tag`) maps a release tag to its milestone with the #203 rules, or prints `skip\t<reason>` (#204).
- Both commands read `gh api repos/O/R/milestones?state=all&per_page=100 --paginate` and take `--cache FILE`. A milestone or tag list that fails, is empty, or is not a list exits 2 (#204).
- Config: optional `milestones.next_release` (a map of `"owner/repo"` to a milestone title) and `move_card.post_merge_columns` (a list of column names) (#204).
  - The validator refuses a `next_release` that is not a map, a key that is not `owner/repo` or has a `.` or `..` part, an empty title, and one repo listed twice in different case.
  - It refuses a `post_merge_columns` that is not a list of non-empty strings.
- `move-card` 2.1.0: an `--issue` moved to a post-merge column also gets the next-release milestone (#204).
  - Post-merge columns are "Development Complete", "Dev Complete" and "Done in develop" (any case), or `move_card.post_merge_columns`, which replaces them.
  - The card moves first. A milestone problem warns and keeps the exit code.
  - `--pr` moves and other columns make no milestone call.
- `plan-milestones` 2.2.0: step 0, `scripts/release-reconcile.sh --repo O/R [--json FILE] [--no-fetch]` (#204).
  - It refuses (exit 2) a checkout of another repo, a host other than github.com (`$GH_HOST` when set), and a shallow clone. Then it runs `git fetch --tags origin`.
  - It checks each closed issue that a merged PR into `develop` or the default branch names against the first release tag containing the merge commit. After the last tag, the target is the next-release milestone. The earliest release wins. Tags are ordered by version, with the leading `v` optional.
  - A merge commit that no tag contains but that is older than the newest release tag (`vX.Y.0` or `vX.Y`; a squashed release) gets a `NOTE` and no move. It applies only when the release tag's commit is not a merge (a squashed or direct-commit release). Hotfix tags (`vX.Y.Z`, Z > 0) are ignored for this date test. Known false NOTE: develop work merged during a squashed release's window; it fails safe, with no write.
  - Closing keywords are whole words ("Encloses #10" does not count). An issue URL counts only on the validated host: github.com, or `$GH_HOST`.
  - It flags a closed issue whose linked PRs never merged while a merged PR, or a commit on develop or the default branch, names it. The line names the branch.
  - It ends with `release check: N issues checked, M mismatches, K flagged`. "Checked" counts compared milestones; issues that only a commit names are counted apart.
  - `--json` writes `closed_moves` for `apply-plan.sh`. An old file is deleted at the start of every run.
  - Exit 1, with no JSON, when the result is incomplete: git, gh or jq is missing, the fetch fails, a merged-PR list fails, is empty or hits the 1000-PR limit, a merged PR has no merge commit, the milestone list fails, an issue cannot be read, or a merge commit is not in the clone.
  - `task-manifest.sh` lists step 0 first in `refocus` (7 tasks) and `audit-only` (4 tasks).

### Changed

- `promote-shipped` 2.1.1: `apply-promotions.sh` maps tags through the shared `milestone-for-tag`, not its own copy of the rules. The three skip warnings changed wording (#204).

### Fixed

- `find-promotable.sh` no longer reads a closing keyword inside a longer word ("Encloses #42") (#204).

## [1.1.0] - 2026-10-07

### Added

- `plan-milestones` 2.1.0: `apply-plan.sh` accepts `closed_moves: [{issue, to}]`, which set the milestone of a closed issue with no rationale and no comment. Each `closed_moves` issue's state is read before any write; an open issue, or one whose state cannot be read, is refused (#203).
- `promote-shipped` 2.1.0: `apply-promotions.sh` sets the release milestone of each promoted `merged` item. It maps the release tag (auto-detected, or `--release-tag`) to the milestone titled with the exact `vX.Y.Z`, else `vX.Y`, with the leading `v` optional. The dry run shows `would set milestone: <current|none> -> <target> (<tag>)`, or `milestone: skipped — <reason>` when no milestone matches, two match, or the tag is not a version; each skip also prints a warning and changes nothing. A `Milestones:` summary line appears when at least one item is `merged`. `nopr` and `wontfix` items keep their milestone (#203).

### Changed

- `apply-plan.sh` and `apply-promotions.sh` write milestones with `gh api -X PATCH repos/O/R/issues/N -F milestone=<number> --jq .milestone.number`. Unlike `gh issue edit --milestone`, this can assign a closed milestone. A reply that names another milestone counts as a failed write, and on an HTTP error the response body (a 422's `errors[]`) is printed with gh's error (#203).
- `apply-plan.sh` prints gh's error when a write fails, runs the rest of the plan, and exits 1 with `completed with N failure(s): #11 #12`. It used to send gh's error to `/dev/null` (#203).
- `apply-plan.sh` checks the whole plan before any write and exits 1 on: a `moves`, `closed_moves`, `create_milestones` or `keep` that is not a list, or an entry that is not an object (this used to crash jq with exit 5); a repo that is not `OWNER/REPO` or has a `.` or `..` part; an issue that is not a positive integer; a `create_milestones` entry without a non-empty string title; an issue listed more than once; a target title that two milestones share; and an empty milestone-list reply (#203).
- `apply-plan.sh` dry run marks a `create_milestones` title that already exists `EXISTS (<state>), will not create`, as `--apply` does (#203).
- `apply-promotions.sh --no-release-comment` still looks up the release, to set the milestone. A failed milestone write or milestone list is reported and counted, and never undoes the board move or changes the exit code. Its `ACTION NEEDED` text says to re-run against the same candidates file with `--apply --no-release-comment` (#203).
- `apply-promotions.sh` refuses a milestone write for a candidate repo with a `.` or `..` part (#203).
- `inventory-board.sh` fetches `milestone { number title state }` for issues and pull requests, and `find-promotable.sh` passes it through in each candidate (#203).
- `plan-milestones` `references/triage-criteria.md` no longer says a closed issue in the wrong milestone is harmless: it belongs in the milestone of the release that shipped it, fixed with `closed_moves` (#203).

### Fixed

- `apply-plan.sh` posted a rationale with a newline or a tab as the two characters `\n` or `\t`. The comment now keeps them (#203).
- `apply-plan.sh --plan` or `--repo` with no value exited 1 with no message. It now says which flag needs a value and exits 2, the documented usage code (#203).
- `apply-plan.sh` captured a milestone-create reply together with gh's stderr, so a warning on stderr crashed the run after the first create (exit 2). stderr is now read apart, the whole reply must be a number, and a failed create is printed, counted, and the run goes on (#203).

### Internal

- The two forced-tag test groups in `test_apply_promotions_reconcile.py` run with a `gh` stub that fails every call. The new milestone lookup would otherwise have called the real `gh` (#203).
- The `apply-plan.sh` test stubs list closed milestones only with `state=all`, and pages after the first only with `--paginate`, so dropping either flag fails a test (#203).

## [1.0.2] - 2026-10-06

### Changed

- The README states the plugin version and its skill, agent and command counts, written by `catalogue.py` (#190).

## [1.0.1] - 2026-10-04

### Changed

- `prune-branches` See Also names `dev-flow:worktree` (was the bare `worktree` skill), after the skill moved into the `dev-flow` plugin (#165). `prune-branches` is at 2.0.1.
- `test_marketplace_lists_the_plugin` checks that the marketplace and `plugin.json` versions agree. It compared both with the literal `1.0.0`, so every version bump failed it.

## [1.0.0] - 2026-10-02

### Added

- First release (#146). Seven skills under short names: `create-board` (was `create-gh-board`), `triage-issues` (was `github-issue-triage`), `plan-milestones` (was `github-milestone-planning`), `plan-week` (was `weekly-focus`), `move-card` (was `github-board-move`), `promote-shipped` (was `github-release-board-promote`) and `prune-branches` (was `git-branch-cleanup`). Four agents for `create-board`: `template-inspector`, `board-creator`, `workflow-syncer`, `board-verifier` (were `gh-board-*`).
- Per-user config at `${XDG_CONFIG_HOME:-~/.config}/github-board/config.json` (`plan_week`, `create_board`, optional `prune_branches.tracking_issue_authors`). A command whose section is missing exits 4 and names the init to run; a dangling config symlink exits 2.
- 7-day metadata cache at `${XDG_CACHE_HOME:-~/.cache}/github-board/`. Keys are tuples hashed into the file name; each entry stores its tuple and a mismatch is a miss.
- `plan-week` launchd jobs run from a copy in `~/.local/share/github-board/<version>/` reached through the link `current`, never from the plugin cache, so plugin upgrades cannot break them.

### Changed

- README: the Phase 3 rollback through the bare `weekly-focus` installer works only before Phase 4; after that, re-run the plugin's `install-launchd.sh`. Phase 4 now says to move the callers of the old names first (#147).

### Security

- `promote-shipped` credits only pull requests from the issue's own repository; a foreign PR that claims an issue, merged or not, holds it (`hold-foreign-pr`).
- `promote-shipped` credits every closing form GitHub accepts (`Fixes: #N`, the issue's own URL), so a develop-only merge is held as `hold-unreleased`, and an unmerged closing PR holds the issue as `hold-unmerged-pr`; neither falls through to `nopr`.
- `prune-branches` never deletes a temp branch when its open-PR lookup fails: the branch is reported as `UNKNOWN` and the script exits 3.
- `prune-branches` closes a Dependabot PR only for an issue that names it exactly (`PR #<n>` or its URL) and was written by the repo owner or an allowlisted login.
- `prune-branches` treats a Dependabot PR as superseded only by a newer PR for the exact same package name; `socket.io` no longer supersedes `socket-io`, and `foo` never matches `foo-bar` or `@scope/foo`, and numeric-looking names (X-010) such as `1e2` and `100`, or `1.0` and `1`, stay distinct.
