# #366 + #371: pass untrusted text to shell commands safely; pin and ask before installing

One branch, one PR: `feature/366-371-safe-shell-and-pins` → `develop`. Both issues come from
the 2026-11-28 security scan (v4.6). Batch caps: well under 1,500 authored lines and 25 tasks,
one milestone.

Left out on purpose: the scan's M3 also names `github-board` triage-issues
`verification-patterns.md` and plan-milestones step 5. They are not in #366, and another session
owns github-board (#378).

Peer splits (agreed by message):
- review: 1.7.0 belongs to the #363/#364/#373/#377 batch; this PR takes **review 1.7.1**. #373
  does not touch `deep/references/audit-trail.md:73` or `deep/SKILL.md:68`.
- demo-video: #379 owns the `.gitignore` block in `scaffold-project.sh`, `zoom-qa-verifier.md`,
  `record.sh` and the capture-notice sentence in `record/SKILL.md`. This PR owns the install and
  pin lines. The demo-video version goes to whichever PR lands second (planned **1.2.0**).
- context **1.4.0**, ui-design **1.1.2** are free.

## Task 1: review:deep computes the branch inside the command (#366)

Delegate: claude — two doc lines in a plugin another session is editing; needs care with hunks.

- `plugins/review/skills/deep/SKILL.md:68`: `gh pr list --head "$(git branch --show-current)"`.
- `plugins/review/skills/deep/references/audit-trail.md:73`: compute the name in the command:
  `b=$(git branch --show-current) && [ -n "$b" ] || { echo "detached HEAD: pass --out yourself" >&2; false; }`
  then `--out "./$(printf '%s' "$b" | tr / -).adversarial-review.md"`. The `./` prefix stops a
  name that starts with `-` from being read as a flag.
- Bump review to 1.7.1 (plugin.json, marketplace.json, CHANGELOGs).
- Test: a grep check in `plugins/review/tests` (or the repo's skill-command check) that neither
  line holds `<branch`.

## Task 2: shield passes summaries and reasons by file (#366)

Delegate: codex — one script plus its test file, a clear Check command.

- `manage-manifest.sh`: `mark-done` accepts `--summary-file PATH`; `mark-failed` accepts
  `--reason-file PATH`. Read with `jq --rawfile`. Refuse (exit 1, manifest byte-identical):
  both `--summary` and `--summary-file`; a missing file; a file that is a symlink; an empty or
  whitespace-only file. `--summary`/`--reason` keep working.
- `SKILL.md` Step 3 item 4 and the ralph-loop prompt: write the agent's reply with the **Write
  tool** to `<OUTPUT_DIR>/reply-<N>.md`, then pass `--summary-file` / `--reason-file`. Never
  `echo` or a heredoc. Usage text and README row list the new flags.
- Tests in `plugins/context/tests/run-tests.sh`: store a summary holding `` `x` $(y) "z" ``
  byte-exactly; each refusal path above leaves the manifest unchanged.
- context 1.4.0.

## Task 3: music curator returns a URL; fetch-music.sh downloads it (#366)

Delegate: claude — new script with a refuse path and an allow-list parser.

- `agents/product-video-music-curator.md`: replace `downloadCommand` with `downloadUrl`
  (a direct https URL to the audio file). No shell text.
- New `skills/produce/scripts/fetch-music.sh --url-file <f> --out <path>`.
  - Input alphabet: the file must hold one line matching
    `^https://[a-z0-9.-]+(:443)?/[A-Za-z0-9._~/%+=&?-]*$` on the raw bytes (no `@`, no quotes,
    no `$`, no backticks, no spaces, no CR). Anything else fails closed. The host is the text
    between `https://` and the next `/` or `:`, so `user@host` cannot match at all.
  - Host allow-list, exact match: `assets.mixkit.co` (seen live on mixkit.co),
    `cdn.pixabay.com` (pixabay blocked a live check: hypothesis), `freemusicarchive.org`,
    `files.freemusicarchive.org`. Uppbeat needs a login: the user downloads it by hand.
  - `curl -fsS --proto =https --proto-redir =https --max-redirs 5 --max-filesize 50M
    -w '%{url_effective}' -o <tmp>`. Re-check the effective URL's host against the list; off-list
    → delete the temp file and exit 1. Move into `--out` only on success.
- `produce/SKILL.md` Phase 6: write the chosen URL with the Write tool, run fetch-music.sh.
- Tests with a stub `curl` on PATH: http URL, off-list host, `https://cdn.pixabay.com@evil/`,
  quote/`$`/backtick in URL, two lines, empty file, redirect ending off-list → exit 1 and no
  output file; an allowed URL → output file written.

## Task 4: narrator goes through generate-voiceover.sh (#366)

Delegate: claude — agent prose and the produce dispatch line.

- `agents/product-video-narrator.md`: drop the inline Node and `say ... "Your script here"`
  examples. Write the narration JSON with the Write tool, then run the
  `generate-voiceover.sh` path the orchestrator passes. On exit 3 (package missing) report it
  back; never pass `--install`.
- `produce/SKILL.md:172`: pass the absolute `${CLAUDE_SKILL_DIR}/scripts/generate-voiceover.sh`
  path in the dispatch.
- Test: grep check that the narrator holds no `say -v` with a quoted literal.

## Task 5: pin versions and ask before installing (#371)

Delegate: claude — four scripts and three docs share one contract (flag, exit 3, wording).

Contract: a script that would install something does nothing unless `--install` is given.
Without it, it prints `Would install: <pkg@version> ...`, then
`Ask the user, then run again with --install.`, and exits **3**. Docs tell the model to run
without the flag, show the list, ask, then re-run with `--install`. A sub-agent never passes
`--install`.

- `scaffold-project.sh`: `lucide-react` → `1.72.0`. Files are written without `--install`
  (success, exit 0, prints the install line to run). `--install` runs `npm install`.
  `--skip-install` stays accepted and means the default.
- `capture-screenshots.sh`: `playwright@1.65.1` + `npx playwright install chromium`, only with
  `--install`; else exit 3.
- `generate-voiceover.sh`: `openai@7.57.0`, only with `--install`; else exit 3. Check the
  `audio.speech.create` call still exists in 7.57.0.
- `record/scripts/install-deps.sh`: check python3 ≥ 3.12 first (exit 1 with a clear message).
  Pins: `pyobjc-framework-Quartz==13.0`, `opencv-python==4.14.0.94`, `numpy==2.5.4`, installed
  with `--only-binary :all:`. Without `--install`: report what is missing and exit 3, or 0 when
  nothing is. `brew install ffmpeg` also needs `--install`.
- Pins are the newest releases at least two weeks old on 2026-11-28 (npm `time`, PyPI
  `upload_time`).
- Docs: `produce/SKILL.md`, `record/SKILL.md` Quick Check (install lines only; #379 owns the
  notice sentence), README.
- Tests with stub `npm`/`npx`/`pip`/`brew` on PATH: no install without the flag (exit 3, stub log
  empty), pinned spec with the flag, Python 3.11 refused.
- demo-video 1.2.0.

## Task 6: figma serves with python3 on loopback (#371)

Delegate: codex — one doc line plus version bump.

- `plugins/ui-design/skills/figma/SKILL.md:119`:
  `python3 -m http.server 8080 --bind 127.0.0.1 --directory /path/to/mockup`.
- ui-design 1.1.2.

## Failure modes

1. **Fail-open paths:** fetch-music.sh with curl failing mid-download must not leave a partial
   `--out` (temp + move; test). A `--summary-file` that cannot be read must not store an empty
   summary (test). install-deps.sh when `python3 -c` for the version fails → treat as too old
   (test with a stub python3).
2. **Exit codes:** exit 3 = "would install, not asked"; 1 = refused or failed; 2 = usage. Tests
   assert each. Scaffold without `--install` exits 0 (files written is success).
3. **Date boundaries:** none; no date logic. Checked: no script reads a clock.
4. **Doc counts:** CHANGELOG and PR body counts come from the diff; versions checked against
   plugin.json and marketplace.json by `scripts/validate-plugin.sh`.
5. **Broken Markdown:** CHANGELOG entries go inside the existing blocks; markdownlint in
   preflight.
6. **Unrelated changes:** `git diff --stat origin/develop...HEAD` and
   `--diff-filter=D` checked before the PR; only the files named above.
7. **Inputs:** manage-manifest.sh reads the summary file (source of truth: the file the lead
   wrote; tests for missing, symlink, empty). fetch-music.sh reads the URL file (tests for
   empty, two lines, bad bytes). install-deps.sh reads `python3 --version` from PATH (test with
   a stub).

Bypass routes (gates: `--install`, the URL allow-list, the file flags):
- `--install` passed by the docs themselves → a check that no doc example passes `--install`
  without the ask step (grep test).
- URL: `user@host`, `host.evil.com` suffix match, `:8443` port, uppercase host, trailing `.`,
  redirect off-list, `http://` redirect → exact host match on a restricted alphabet; tests for
  each.
- Summary file: a symlink to a secret file would store its contents in the manifest → refuse
  symlinks (test).
