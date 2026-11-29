# Plan: PR B of review hardening 2 (#364, #377)

> For agentic workers: one implementation pass, tasks in order. Each `Delegate: codex` task is one `cx run` brief.

This is PR B of `docs/plans/363-364-373-377-review-hardening-2.md` (its Tasks 3 to 5). PR A (#363, #373) merged as #395. This file replaces those tasks. It adds what a live check on 2026-11-29 found:

- `pr_trust.py author --pr` requires local `HEAD` to equal the PR head (`pr_trust.py:171`). That is false between a local fix commit and its push. Posting gets its own mode, `pr_trust.py post`, which keeps #364's criterion ("`pr_trust.py` exit not 0, or it fails").
- `origin` can be forged. `synthesize.py:545` does `setdefault("origin", adversary)`, so an adversary finding that says `"origin": "claude"` keeps that label. `cmd_recheck` takes `nf.get("origin") or by` from adversary output. Both must set `origin` in code.
- On 2026-11-29 the REST API showed every commit of #390, #394, #395 and #396 with author and committer `abhattacherjee`. #392 (Dependabot) has author `dependabot[bot]` and committer `web-flow`. So the rule gives "self" on the user's own PRs and "other" on Dependabot.
- `gh api markdown` (gfm) renders `@` + U+200B + `octocat` with no `user-mention` link. Bare `@octocat` gets one.
- `npm view` lists `@google/gemini-cli@0.46.0` and `@openai/codex@0.155.1`.
- `secret_scan.py --list-files` also lists deleted files by their old path. Local mode's `git diff --name-only` already does that, so PR mode now matches it.
- From the handoff: `deep/references/delegated-verification.md:31,45` has the model type `<branch>` into a command (the #366 class), and develop's #392 merge has no CHANGELOG line.

**Split:** if Task 1's authored diff is over ~900 lines (`wave_check.py --diff-only`), Task 1 ships alone with `Closes #364`, and Tasks 2 and 3 follow as their own PR with `Closes #377`.

## Failure modes (one line per self-check class)

- **Fail-open paths:** any gh error, timeout, bad JSON, null field, 100+ commits, a fork head, or a crash in `pr_trust.py post` must give "other". Tests: one per case. A missing or odd `origin` counts as an adversary finding, and only `origin == "claude"` set in code is trusted. Test: a forged `"origin": "claude"` in adversary JSON is withheld. A `--list-files` failure in `detect-mode.sh` is a hard error, never an empty list. Test: unreadable diff file gives exit non-zero and no `FILES_FILE`. A failure of the Gemini redaction helper prints a fixed message, never the raw text. Test.
- **Bypass routes (gate):** (1) Forge `origin` in adversary JSON. Test in `synthesize` and `recheck`. (2) A fork contributor sets the user's email so commits map to the user. Test: fork PR with all logins equal to the user gives "other". (3) A null `head.repo` (deleted fork). Test. (4) A committer other than the user (rebase or cherry-pick by someone else). Test. (5) An env var or flag that forces "self". There is none; a test checks that `PR_AUDIT_TRUST=self` (or similar) changes nothing. (6) An encoded secret in a Claude-confirmed finding still posts. The mask catches long base64 and hex runs; chunked encodings and paraphrase remain a documented residual. (7) An adversary event's text on a Claude finding. It is replaced with the fixed note.
- **Exit codes:** `pr_trust.py post` exits 0 = self, 3 = other, 2 = usage. `pr-audit.py` reads only exit 0 as self. `detect-mode.sh` keeps its documented exits; a `--list-files` failure exits 1 after cleanup. Tests.
- **Date boundaries:** none. No dates are read or compared.
- **Doc counts:** SKILL.md and README text names no counts. The CHANGELOG lists items, not numbers.
- **Broken Markdown:** the posted body gets U+200B after `@` everywhere, inline code and fenced blocks included. A test checks that a fenced block and an inline span get it too. Docs are checked by `test_skill_docs.py` and the validators.
- **Unrelated changes:** only the files listed per task. `cx` reports out-of-scope files; read every one before `cx apply`.
- **Inputs:** `pr-audit.py post` reads the local record (written by `cmd_record` or `cmd_recheck`, source of truth for `origin`, `status` and events) and GitHub's REST API (source of truth for trust). `detect-mode.sh` reads the diff it fetched. `gemini-review.sh` reads Gemini's stderr and the validator's output. A missing record file already fails in `load_record` (test exists). A stale record (from an earlier run) is posted under the trust computed now, never a stored one.

## Task 1 (#364 + @mentions from #377): posting gate for other people's PRs

Delegate: codex — self-contained: `pr_trust.py`, `pr-audit.py`, `audit_record.py`, `synthesize.py` and their tests, one check command (`run-tests.sh`). More than 5 files, but every one is under `adversarial/scripts/` and one suite checks them all.

- `pr_trust.py post --pr N --repo OWNER/NAME`: "self" only when the PR author login equals `gh api user`, `head.repo` is non-null with the same `full_name` as `base.repo`, and every REST commit's `.author.login` and `.committer.login` is the user (committer `web-flow` allowed when the author is the user), with fewer than 100 commits. Exit 0 / 3 as `author`. gh api only.
- `pr-audit.py post` runs it once and prints `pr-audit: trust=self` or `pr-audit: trust=other (<reason>)`.
- With "other": an adversary finding (origin not exactly `claude`) posts only when `status == survivor` and it has a `by: claude`, `kind: verdict`, `verdict: confirm` event. Otherwise no thread, and its summary row shows only id, severity, origin and `withheld: not confirmed by Claude`. Non-Claude event text is replaced with `(adversary text not posted on a PR you did not write)`.
- `synthesize.py` and `cmd_recheck` set `origin` in code.
- `redact()` masks encoded runs. `finalize()` writes `@` + U+200B before login-shaped names everywhere, code included.

## Task 2 (#377 rest)

Delegate: codex — small, independent edits with tests, under `adversarial/` and `deep/references/`, one check command.

- `detect-mode.sh` builds `FILES_FILE` with `secret_scan.py --list-files`.
- `gemini-review.sh` redacts and caps captured stderr and validation output.
- Install hints pinned in `ensure-gemini.sh`, `ensure-codex.sh`, `adversarial/SKILL.md` and `plugins/review/README.md`.
- `SECRET_PATTERNS` gains GitLab, npm, Hugging Face, PyPI and SendGrid. Placeholder words count only as whole words. Re-measure develop history.
- `delegated-verification.md` stops having the model type a branch name; `test_branch_in_command.py` walks `deep/**/*.md`.

## Task 3: docs, CHANGELOGs, versions

Delegate: claude — cross-file prose and version rules across three CHANGELOGs and the root one.

- Adversarial, deep and review plugin CHANGELOG entries. Versions from develop at the time: review 1.8.0, adversarial 1.7.0, deep 1.6.4 (re-check before the merge gate).
- Root CHANGELOG `[Unreleased]` → `### Changed`: "CI: bump actions/checkout to v7.0.1 and actions/setup-python to v7.1.0, still SHA-pinned (#392)."
