# Safety checks (#370, #379)

What the publish scripts refuse, and what to do about it. Every refusal below exits 1 before anything is written, unless it says otherwise.

## Allowed source roots

A `skills[].source`, `commands[].source`, `agents[].source` or non-empty `hooks.source` in `plugin-manifest.json` must resolve (by physical path, after `..` and links are followed) to a place under one of these:

- the manifest's own directory
- the `SKILLS_HOME` directory (default `~/.claude/skills`)
- the `MONOREPO_DIR` directory, when set
- `~/.claude/commands`
- `~/.claude/agents`

A root that does not exist is skipped. A path inside a `.git` directory is refused even under an allowed root. `prepare-plugin.sh` and `sync-monorepo.sh` both check this first, on `--dry-run` too, and print `<field>: source is outside the allowed roots`.

If a source does not exist, `prepare-plugin.sh` stops before it clears the output directory and prints `<kind> source not found: <path>`.

## Symlinks

- A source file that is a symlink (a command, an agent, `SKILL.md`, `LICENSE`) is refused: `refusing to copy a symlink`.
- A symlink anywhere inside a skill source directory or the hooks directory is refused the same way. A source directory that is itself a link is fine if it resolves inside an allowed root.
- `sync-monorepo.sh` refuses a symlink anywhere under `plugins/`, not only a direct entry.

## Excluded files

Every build and sync leaves out `.git`, `.claude`, `.DS_Store`, `.env*`, `*.pem`, `*.key`, `__pycache__`, `*.pyc` and `node_modules`. One list in `_lib.sh` (`PUBLISH_EXCLUDES`) serves every copy, and the drift check ignores the same files. A sync removes the cache files (`__pycache__`, `*.pyc`, `node_modules`) that an older copy left (`.git`, `.claude` and `.DS_Store` there are kept), and makes a copied folder writable first, so a read-only source folder (mode `0555`) does not stop it. A secret-like file (`.env*`, `*.pem`, `*.key`, any letter case, any file type) already in a published copy is not removed: the sync names every one and exits 1 before anything is written, on `--dry-run` too. Remove the files and re-run (#401). It checks all of `plugins/` and every top-level skill copy, hidden ones included, skipping only `.git` folders. A top-level skill copy counts even when its `SKILL.md` is missing. A monorepo root that cannot be read also stops the run with exit 1 and nothing written. A top-level folder that is its own source (an in-repo skill) is a source, not a copy, and is not checked. In a plugin-only monorepo, only the `--add-plugin` destination is checked. A command or agent source file with a `.env*`, `*.pem` or `*.key` name, in any letter case, is refused with exit 1 before anything is written. Symlinks inside the excluded directories are not copied and do not block a run.

## Names

Skill names typed into `sync-individual-repos.sh`, the `name` in a skill's frontmatter and the GitHub user given to `prepare-skill-repo.sh` and `sync-individual-repos.sh` may only use letters, digits, `.`, `_` and `-`. They may not start with `-`.

## `--init`: `--public` and a secret scan

The `--init` mode of the monorepo sync script creates a public GitHub repo, so it needs `--public`. Without it the script exits 1 before writing anything. `--dry-run --init` still previews without the flag.

After `git add` and before the first commit, the script checks the staged file names and added lines with the same patterns as `scripts/pre-commit.sh` (`SECRET_PATTERN`, `.env` files, key files). On a hit, or if the scan cannot run, it removes the `.git` it just made, prints the file names and the kind of match (never the matched text) and exits 1. There is no override. Fix or remove the flagged file and run `--init` again; the scan runs again on every attempt.

## Installing

`install-plugin.sh` writes `skills/<name>/.installed-by` with the plugin name after it copies a skill.

- A same-named skill with no receipt, or a receipt naming another plugin, is skipped: `SKIP skills/<name>/ (not installed by <plugin>; use --force to replace)`. `--force` replaces it on install.
- Skills installed before receipts existed have no receipt, so they are skipped on install until you use `--force`.
- `--uninstall` removes only a skill whose receipt names this plugin, and skips the rest with a message, `--force` or not.

`scripts/install-plugin.sh` and the copy in this skill's `scripts/` must stay byte-identical.

## Release

`release-monorepo.sh` pushes `main` and the new tag only (`git push --no-follow-tags origin main refs/tags/<tag>`), never every local tag, even with `push.followTags` set.
