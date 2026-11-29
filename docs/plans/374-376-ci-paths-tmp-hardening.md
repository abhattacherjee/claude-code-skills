# #374, #375, #376: CI pins, shipped templates, branch protection, personal paths, temp names

One branch (`feature/374-376-ci-paths-tmp`), one PR to `develop`. All three come from the
2026-11-28 security scan and sit in milestone v4.6. Line numbers below are current at
`0c94277`, not the ones in the issues.

## Scope decisions (approved by the user, 2026-11-29)

- #376 is widened to every fixed-`/tmp` install snippet the publish scripts print, not only
  the four named sites. `product-video-narrator.md` was already fixed in e338009.
- #375: home paths in `docs/` plus the mentions of one private repo name (6 files). Other mentions of
  the private config repo's name stay.
- #375 email: `user.email` is set to the GitHub noreply address in `~/.gitconfig` (the user
  chose global). Squash commits on `develop` take the GitHub account's email, so the user
  also turns on "Keep my email addresses private" on GitHub. No history rewrite.
- Left out: `scripts/commit-preflight.sh:26` keeps its fixed token path, because it pairs
  with a pinned hook that `/harden-repo` installs. `--help` usage examples that name a
  `/tmp` output file are left as they are: the user picks that path.

## Task 1: Hash-pinned pytest in CI (#374)

Delegate: claude — edits `.github/`, which `cx apply` refuses.

- New `.github/requirements/pytest.txt`: pytest 8.4.2 and the 7 packages CI installs with
  it today (exceptiongroup 1.3.2, iniconfig 2.1.0, packaging 26.3, pluggy 1.6.0, pygments
  2.21.0, tomli 2.5.0, typing-extensions 4.16.0), each with `--hash=sha256:` of its
  `py3-none-any` wheel.
- `validate-skill.yml:356` and `:395`: `python -m pip install --only-binary=:all: --require-hashes -r .github/requirements/pytest.txt`.
  The `run:` value is single-quoted, because an unquoted `:all: ` breaks YAML parsing.
- `dependabot.yml`: add a `pip` entry for `/.github/requirements` and fix the comment that
  says the repo has no pip manifests.
- Check: CI's github-board-tests and statusline-tests pass; locally, a 3.9-style install
  into a scratch venv with `--require-hashes` succeeds.

## Task 2: Shipped workflow templates (#374)

Delegate: codex — two files under `plugins/`, with a one-command check.

- `plugins/skill-kit/skills/publish/references/workflow-individual.yml` and
  `workflow-monorepo.yml`: top-level `permissions: contents: read`;
  `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1` (the pin this repo
  uses) with `persist-credentials: false`.
- Keeping the pins current: dependabot here only watches `.github/workflows`, so the
  templates follow this repo's own pin by hand. A test asserts the template pins equal the
  pin in `.github/workflows/validate-skill.yml`, so a Dependabot bump that leaves the
  templates behind fails CI.
- Check: `bash scripts/test-ci-skill-detect.sh` and the new pin-equality test.

## Task 3: `apply-branch-protection.sh` (#374)

Delegate: claude — a guard on a destructive path (a full-object PUT of a live ruleset).

- Required checks per layout: `claude-code-skills` (the monorepo) requires `validate-skills`
  and `validate-plugins`; any other repo requires `validate`, the individual template's job.
- Existing `main-protection` ruleset: fetch it, print current and proposed required checks,
  approvals and bypass mode, and change nothing. `--replace` overwrites with the proposed
  ruleset, after printing that it replaces the whole ruleset.
- Match the ruleset by exact name (`select(.name == "main-protection")`), not a substring.
- A failed `gh api` call (list, GET, POST, PUT) exits non-zero with the error on stderr.
  Today `gh api ... | sed` hides the failure and the script exits 0.
- Skip archived repos with a note. Fix the help text: the `--all` count and the repo list.
- Tests in `plugins/skill-kit/tests/run-tests.sh` with a stub `gh` on `CLEAN_PATH` that logs
  each call. They never reach the live API.

**Bypass routes.** The cheapest ways the overwrite could still happen without `--replace`:
1. The list call fails and reads as "no ruleset", so the script POSTs a second one. Test:
   the stub fails the list call; expect exit non-zero and no POST.
2. A ruleset named `main-protection-old` matches a substring, or the real one is missed.
   Test: the stub lists `main-protection-old` only; expect a POST (create), not a PUT.
3. `--dry-run --replace` writes. Test: expect no POST or PUT in the stub log.

## Task 4: Personal paths in docs (#375)

Delegate: claude — 15 changed lines in six files; a `cx` brief costs more than the edit.

- `docs/plans/61-62-publishing-tooling-and-discovery-guards.md:178,216,236` (3 lines),
  `docs/superpowers/plans/2026-10-02-github-board-plugin.md:15,89,90,372,373,1522,4263`
  (7 lines) and one line each in `2026-10-04-context-plugin.md:92`,
  `2026-10-04-skill-kit-plugin.md:101` and `2026-10-04-spec-plugin.md:85` (3 lines): the
  home prefix becomes `~`.
- `docs/superpowers/plans/2026-10-03-statusline-plugin.md:14,61` (2 lines): the rule line
  keeps its meaning without quoting the path or the private repo name.
- Check: `git grep -nF "$HOME" -- docs` and a grep for the private repo name print nothing.

## Task 5: Temp directories in promote-shipped and figma (#376)

Delegate: codex — three files, with a one-command check.

- `promote-shipped/SKILL.md`: a new first step runs
  `mktemp -d "${TMPDIR:-/tmp}/release-board.XXXXXX"`, and the model writes the printed path
  literally in place of `<run-dir>` from then on. Each Bash call is a fresh shell, so no
  shell variable can carry it. Every `/tmp/release-board-*.json` and `/tmp/cand-*.json`
  becomes `<run-dir>/<name>.json`.
- `promote-shipped/scripts/task-manifest.sh`: the same `<run-dir>` paths in the task text.
- `ui-design/skills/figma/SKILL.md:147`: `TOKENS_DIR="$(mktemp -d)"` in the same block, with
  the output going to `"$TOKENS_DIR/tokens.html"`.
- Check: `python3 scripts/check-skill-commands.py plugins/ui-design` and the github-board
  pytest suite; `git grep -n '/tmp/release-board\|/tmp/cand-\|/tmp/tokens'` prints nothing.

## Task 6: Install snippets the publish scripts print (#376)

Delegate: claude — more than 5 files (generators, templates, the root README and their tests).

- Each snippet becomes:

  ```bash
  CCS="$(mktemp -d)"
  git clone https://github.com/USER/claude-code-skills.git "$CCS"
  "$CCS/scripts/install-plugin.sh" "$CCS/plugins/PLUGIN_NAME"
  rm -rf "$CCS"
  ```

  `mktemp -d` makes a new empty directory, so nobody else can have planted it, and `git
  clone` into an empty directory works. Skill copies become `cp -r "$CCS"/<name> ...`.
- Files: `prepare-plugin.sh:649-651,669-671`, `sync-monorepo.sh:1511-1522,2280,2321-2335`,
  `prepare-skill-repo.sh:217-219`, `sync-individual-repos.sh:146-148`, publish
  `SKILL.md:333,468-470`, `references/monorepo-readme-template.md:28-52`, root
  `README.md:51-65`, and the literal asserts in `scripts/test-sync-hygiene.sh`.
- Check: `bash scripts/test-sync-hygiene.sh`, `bash plugins/skill-kit/tests/run-tests.sh`,
  and `git grep -n '/tmp/ccs\|/tmp/claude-code-skills' -- plugins README.md` prints nothing.

## Task 7: CHANGELOGs and versions

Delegate: claude — CHANGELOG and version text across plugins; the repo's changelog hook checks it.

- skill-kit 1.4.1 (publish 1.4.1), github-board 1.8.2 (promote-shipped), ui-design 1.1.3
  (figma). Root `CHANGELOG.md` under `[Unreleased]` / `### Security`, above the entries
  that land before this one. `python3 scripts/catalogue.py .` for the README table.

## Failure modes

1. **Fail-open paths:** `apply-branch-protection.sh` reading a failed list call as "no
   ruleset" (Task 3, bypass test 1). A pip install falling back to an unhashed package:
   `--require-hashes` refuses it.
2. **Exit codes:** `gh api | sed` exiting 0 after a failed PUT or POST (Task 3: stub
   returns 1, expect non-zero).
3. **Date boundaries:** none apply. No dates are computed; checked the six changed scripts.
4. **Doc counts:** the "7 packages", the help text's repo count and the CHANGELOG version
   numbers are counted from the diff before the commit.
5. **Broken Markdown:** CHANGELOG entries go inside the `[Unreleased]` block. The README
   code fences in the generator strings stay balanced (test-sync-hygiene renders them).
6. **Unrelated changes:** none planned; `git diff --stat origin/develop...HEAD` is checked
   against this task list.
7. **Inputs:** `apply-branch-protection.sh` reads the live ruleset (the source of truth) and
   never a cached copy. The requirements file is the one source for both CI jobs. The
   template pins are checked against the repo workflow (Task 2 test).
