# plan-week

A skill and script that keep a cross-repo "Weekly Focus" GitHub Project current, and answer "what do I work on next". Settings come from the github-board config (`plan-week init` writes it).

- `scripts/weekly-focus.py`: `sync`, `set <Focus> repo#N...` (`pick` = `set "This week"`), `start repo#N...` (This week plus Status In Progress; `/ship` runs it when a run starts), `show`, `ensure-week-field`, `backfill-week`, `init`, `config`. `sync`, `show`, `ensure-week-field` and `backfill-week` take `--json`; every command takes `--no-cache`.
- `SKILL.md`: `/github-board:plan-week` and questions like "what should I work on".
- `launchd/`: templates for two agents, labelled `<plan_week.launchd.label_prefix>-sync` (runs `scripts/run-sync.sh` at `plan_week.launchd.times`) and `<prefix>-watchdog` (runs `scripts/watchdog.sh` hourly and at load). No KeepAlive.

Next holds Security lane issues and P1/P2 issues in their repo's current milestone. Later holds everything else. `sync` files new cards and fills empty Focus fields by this rule. It never moves a card that already has a Focus, except to pull work in progress, or a completed issue closed this week, into This week. It clears the Focus of a Done card whose issue closed more than 7 days ago, at most 100 per run, so the card leaves every view. Set the Focus again to bring one back.

The watchdog reinstalls a missing plist, reloads an unloaded sync job, and sends a macOS notification if the last successful sync is more than 26 hours old (each alert, and each label's reinstall failure, at most once per 6 hours). Each sync run also reloads the watchdog if it is not loaded. With `plan_week.launchd.enabled` false, neither job reinstalls anything. If the config is missing or invalid, both jobs record it in `last-error` and notify ("config error", at most once per 6 hours) instead of failing silently.

## The Week field

`sync` keeps a 1-week Iteration field named `Week` on the board and stamps every closed issue's card with the week its issue closed in (the local date of `closedAt`, Monday to Sunday). It stamps any closed card, whoever closed it, and restamps a card that was reopened and closed again in another week. It never touches an open card. So the board view `status:Done week:@current` lists this week's finished work with no date to edit each Monday.

- `sync` creates the field when it is missing and keeps weeks from last Monday to 8 weeks ahead. Cards closed before the field's first week are left blank and counted in `week_skipped`.
- `weekly-focus.py backfill-week --since YYYY-MM-DD [--dry-run]` adds the older weeks and stamps closed cards from that Monday on. `--dry-run` writes nothing and prints the count.
- `weekly-focus.py ensure-week-field [--since YYYY-MM-DD] [--dry-run]` only creates or extends the field.
- Stamps are capped by the GraphQL budget like the drain; a capped run says how many are left, and the next run carries on.

GitHub's API replaces the whole iteration list on every edit. An iteration sent back without its id gets a new one, and every card stamped with it goes blank. plan-week always sends each existing id and checks them afterwards (exit 1 if one is lost). If you edit the field's iterations by hand, keep the existing weeks. A `Week` field that is not a 1-week Iteration field stops the Week step with exit 1 (the rest of `sync` still runs). Delete or rename it and `sync` makes a new one.

## Board setup

`sync` creates the board if it is missing. A new GitHub project starts with default workflows that GitHub's API cannot change, so turn two of them off by hand (board **⋯ → Workflows**):

- **Auto-add sub-issues to project**: when `sync` adds an epic, GitHub adds its sub-issues with no Focus or Lane.
- **Auto-close issue**: moving a card to Done here would close the real issue and skip that repo's own release flow.

Check with: `gh api graphql -f query='{user(login:"<owner>"){projectV2(number:<n>){workflows(first:20){nodes{name enabled}}}}}'`

## The copy and the stable link

The installed plugin lives under a versioned path (`~/.claude/plugins/cache/<marketplace>/github-board/<version>/`), and the plugin cache keeps only the current and the previous version. A link into it would dangle after two upgrades and both jobs would fail with nothing left to raise an alert. So `install-launchd.sh` copies what the jobs need (`skills/plan-week/scripts/`, `skills/plan-week/launchd/`, `lib/` and `plugin.json`) into `~/.local/share/github-board/<version>/` (`$GITHUB_BOARD_HOME`), points the link `~/.local/share/github-board/current` at that copy, and the plists run the scripts through the link. Upgrading or removing the plugin never breaks the jobs. **Re-run `install-launchd.sh` after a plugin update to move the jobs to the new code**; `--check` reports `STALE COPY` until you do. A re-install replaces the copy for that version and deletes older version copies, except the one the link pointed at before.

## Install

`PW` is this skill's directory in the installed plugin, for example:

```bash
PW="$(ls -d ~/.claude/plugins/cache/*/github-board/*/skills/plan-week | sort -V | tail -1)"
"$PW/scripts/install-launchd.sh"                       # copy + link + both agents
"$PW/scripts/install-launchd.sh" --only <prefix>-watchdog
```

It copies the scripts into `~/.local/share/github-board/<version>/`, points the link at that copy, renders the templates into `~/Library/LaunchAgents/`, creates the log and state directories, then runs `launchctl bootout` and `launchctl bootstrap` for each label.

If a plist with the same label already runs another copy's scripts (an older bare skill), it refuses with exit 3 and names that copy. Pass `--takeover` to hand the jobs to the plugin. An unreadable plist blocks the same way.

## Uninstall

```bash
for l in <prefix>-sync <prefix>-watchdog; do
  launchctl bootout gui/$(id -u)/$l; rm -f ~/Library/LaunchAgents/$l.plist
done
rm -r ~/.local/share/github-board      # the link and every copy
```

## Check

```bash
"$PW/scripts/install-launchd.sh" --check    # exit 1 if the link, the copy or a plist is missing, wrong,
                                            # out of date (STALE COPY) or not loaded
launchctl print gui/$(id -u)/<prefix>-sync
ls -l ~/.local/state/weekly-focus/            # last-success, last-error, alert-* stamps
tail ~/Library/Logs/weekly-focus/{sync,watchdog}.log
```

| What | Where |
|---|---|
| Config | `~/.config/github-board/config.json` (`plan_week`) |
| Cache | `~/.cache/github-board/` (board ids; safe to delete) |
| Copy | `~/.local/share/github-board/<version>/` (what the jobs run) |
| Link | `~/.local/share/github-board/current` → the copy |
| Logs | `~/Library/Logs/weekly-focus/{sync,watchdog}.log` and `.err.log` |
| State | `~/.local/state/weekly-focus/` (`last-success` mtime is the heartbeat; `last-error` holds the last failure) |
| Plists | `~/Library/LaunchAgents/<prefix>-{sync,watchdog}.plist` |

Tests override `LAUNCHCTL`, `OSASCRIPT`, `PYTHON`, `GB_PYTHON`, `LA_DIR`, `STATE_DIR`, `LOG_DIR`, `SKILL_DIR`, `GITHUB_BOARD_HOME`, `GITHUB_BOARD_LINK`, `XDG_CONFIG_HOME`, `XDG_CACHE_HOME` and `NOW`.
