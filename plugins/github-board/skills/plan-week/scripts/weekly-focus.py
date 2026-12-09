#!/usr/bin/env python3
"""Cross-repo "Weekly Focus" GitHub Project, driven by the github-board config.

Script: <github-board plugin>/skills/plan-week/scripts/weekly-focus.py
Config: ${XDG_CONFIG_HOME:-~/.config}/github-board/config.json gives the owner, board title,
lanes, schedule, frozen and always lists, capacity and launchd settings.
launchd runs `sync` at the configured times. The skill (/github-board:plan-week, or a question
like "what do I work on next") is the normal way to use this.

  weekly-focus.py sync [--json]   create the board if missing, add every open
                                  issue in each active repo's current milestone, plus
                                  P1/security issues from any milestone. New cards go to Next
                                  for the Security lane or P1/P2 in the current milestone;
                                  everything else goes to Later. Work already in
                                  progress (a Status of In progress / In review on any of your
                                  boards, or an open non-draft PR that closes the issue) is pulled in as
                                  Focus=This week with Status=In Progress, and reported as
                                  unplanned when it is outside the plan. Reports what started,
                                  what is new since Monday and what closed since Monday.
                                  A closed issue's card whose Status is not Done is set to
                                  Done (marked_done).
                                  Completed issues closed this week are backfilled into This week.
                                  Focus of other existing items is never changed, except by that
                                  backfill.
                                  Stamps closed cards with the Week in which they closed.
                                  Exits 3 without writing anything when the GitHub GraphQL
                                  budget is under MIN_BUDGET (skipped, not a failure).
  weekly-focus.py set FOCUS REPO#N...
                                  set Focus (This week / Next / Later) on those issues
                                  (adds them if needed). `pick` = `set "This week"`.
  weekly-focus.py start REPO#N...
                                  set Focus to This week and Status to In Progress
                                  (adds missing cards). `sync` resets Status to Todo later
                                  unless another board shows the issue In Progress / In review
                                  or an open non-draft PR closes it.
  weekly-focus.py show [--json]   print open items by Focus and Lane, with milestone;
                                  flags This week items outside their repo's current milestone
                                  and in-progress items outside the plan (unplanned)
  weekly-focus.py ensure-week-field [--since YYYY-MM-DD] [--dry-run] [--json]
                                  create or extend the board's Week iterations, starting
                                  with last week's Monday by default
  weekly-focus.py backfill-week --since YYYY-MM-DD [--dry-run] [--json]
                                  stamp cards closed from that week's Monday onward.
                                  Use --dry-run to count the cards due.
  weekly-focus.py init [--force] [--from FILE]
                                  write the config from a JSON payload ({"owner", "plan_week",
                                  optional "create_board"}) on stdin, or from FILE. Refuses
                                  (exit 3) to replace a different existing section without --force.
  weekly-focus.py config          print the current config as JSON (exit 4 when there is none)
  --no-cache (any command)        never read or write the board-id cache (~/.cache/github-board)
  weekly-focus.py --help          this text (needs no config)

  --json on show also carries the config's schedule, capacity, lanes and default_lane.
  sync --json and show --json carry config_warnings: frozen or always entries that match no
  open issue (a renamed or deleted repo, or a closed issue).

Exit codes: 0 ok; 1 error (including a board without a Lane or Focus option the config names);
2 usage or invalid config (names the key); 3 sync or backfill-week skipped (low budget) or init refused;
4 no config yet, or a config without a plan_week section (run `plan-week init`).

"Current milestone" = the lowest-versioned open milestone that still has open issues
(titles starting with a version: v0.6, V1.2, 0.4, v2.0 — ...). Backlog/theme milestones, and any
milestone whose title or description says "paused", never count. Frozen repos
(plan_week.frozen) are skipped by sync. Edit the config to thaw one.
"""
import datetime
import importlib.util
import json
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def _load_github_board_lib():
    """lib/config.py of the plugin this script ships in (found from this file, never from HOME)."""
    path = Path(__file__).resolve().parents[3] / "lib" / "config.py"
    spec = importlib.util.spec_from_file_location("github_board_config", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


gbconfig = _load_github_board_lib()

# Filled in from the github-board config by apply_config(); main() calls it. Nothing here
# carries a user's values; tests call apply_config() with their own.
CONFIG = {}
OWNER = ""
TITLE = "Weekly Focus"
FROZEN = set()
ALWAYS = set()          # repo#N pulled in even though the repo is frozen
LANES = []              # [{"name", "labels_containing"?, "repos"?}]; first match wins
DEFAULT_LANE = "Product"
SECURITY_LANE = "Security"
SCHEDULE = None         # {"mon": [lane, ...], ...}, or None for no fixed days
CAPACITY = {"max_repos_besides_security": 3, "hours": [10, 20]}
LAUNCHD = {"enabled": False, "times": [], "label_prefix": ""}
FIELDS = {
    "Focus": ["This week", "Next", "Later"],
    "Lane": [],
}
DAY_NAMES = (("mon", "Mon"), ("tue", "Tue"), ("wed", "Wed"), ("thu", "Thu"), ("fri", "Fri"),
             ("sat", "Sat"), ("sun", "Sun"))
IN_PROGRESS_STATUSES = {"in progress", "in review"}
GH_TIMEOUT = 120
GH_RETRY_DELAY = 3
STALE_DAYS = 21          # a board card counts as in progress only if its issue moved this recently
DRAIN_DAYS = 7
DRAIN_MAX = 100          # limit writes to avoid secondary rate limits
WEEK_FIELD = "Week"
WEEK_AHEAD = 8
WEEK_MIN_AHEAD = 2
MIN_BUDGET = 300         # sync skips (exit 3) when fewer GraphQL points than this are left
EXIT_SKIPPED = 3
KEY_RE = re.compile(r"^[A-Za-z0-9_.-]+#\d+$")
VERSIONED = re.compile(r"^[vV]?(\d+(?:\.\d+)*)")


def board_readme():
    """The README sync writes to the board, built from the config."""
    lo, hi = CAPACITY["hours"]
    if SCHEDULE:
        days = [f"- {label}: {', '.join(SCHEDULE[key])}" for key, label in DAY_NAMES if SCHEDULE.get(key)]
    else:
        days = ["- No fixed days: Security first, then priority order."]
    if LAUNCHD.get("enabled"):
        sync_line = f"- launchd runs `weekly-focus.py sync` at {' and '.join(LAUNCHD['times'])}."
    else:
        sync_line = "- Run `weekly-focus.py sync` (or ask the skill) to refresh the board."
    return "\n".join([
        "Cross-repo weekly plan. Per-repo boards stay the source of truth for their lifecycle.",
        "",
        "Rules:",
        "- This week takes work only from each repo's current milestone (the lowest-versioned open",
        "  milestone with open issues). `show` flags any This week item outside it.",
        "- Security may jump ahead. Move that issue into the current milestone so it ships in the",
        "  next release. Key rotations with no code change are the exception.",
        "- Next holds Security lane issues and P1/P2 issues in their repo's current milestone.",
        "  Later holds everything else. Sync files new cards by this rule and never moves a card",
        "  that already has a Focus, except to pull work in progress, or a completed issue closed",
        "  this week, into This week.",
        "- Sync clears the Focus of a Done card whose issue closed more than 7 days ago, so it "
        "leaves every view (set the Focus again to bring it back).",
        f"- At most {CAPACITY['max_repos_besides_security']} repos per week besides Security. "
        "Everything else stays Next or Later.",
        "",
        "- Work already in progress (Status In progress / In review on any of your boards, or an open PR",
        "  that closes the issue) is pulled in automatically. It is marked unplanned when it is outside",
        "  the plan, and never hidden or demoted. A draft PR does not count: it is parked work.",
        "",
        f"Weekly rhythm ({lo}-{hi}h):",
        sync_line,
        "- Ask the skill (`/github-board:plan-week`, or \"what do I work on next\") for the next item;",
        "  plan the week on its first day, 30 min: clear the Security lane, pick the week.",
        *days,
        "",
        f"Frozen (not synced; issues kept open): {', '.join(sorted(FROZEN)) or 'none'}.",
        "",
    ])


class GhError(RuntimeError):
    pass


class BoardSetupError(RuntimeError):
    """The board lacks something the config needs (e.g. a Lane option). Exit 1, never a warning
    that repeats on every run."""


RATE_RE = gbconfig.RATE_RE      # shared with move-card (lib/config.py)
SCOPE_RE = gbconfig.SCOPE_RE
CACHE_MODE = "use"      # "use" | "refresh" (skip reads, write fresh) | "off" (--no-cache)
_CACHE_USED = False


def _local_hm(ts):
    d = _parse_ts(ts)
    return d.astimezone().strftime("%H:%M") if d else "unknown"


def _reset_hint():
    """Local reset time of the GraphQL budget, or None. Best effort: never raises, never retries."""
    try:
        out = subprocess.run(["gh", "api", "graphql", "-f", "query=query{rateLimit{resetAt}}",
                              "--jq", ".data.rateLimit.resetAt"], check=True, capture_output=True,
                             text=True, timeout=20).stdout.strip()
        return _local_hm(out) if _parse_ts(out) else None
    except Exception:
        return None


def gh(*args, parse=True):
    """Run gh. One retry after GH_RETRY_DELAY s on a non-zero exit (not on timeout).

    A rate-limit failure is never retried: it raises GhError("GitHub GraphQL rate limit
    exhausted ..."). `gh project ...` reports an exhausted budget as "unknown owner type",
    so that text is treated the same way.
    """
    for attempt in (1, 2):
        try:
            out = subprocess.run(["gh", *args], check=True, capture_output=True, text=True,
                                 timeout=GH_TIMEOUT).stdout
            break
        except subprocess.CalledProcessError as e:
            err = " ".join((e.stderr or "").split())
            body = " ".join((e.stdout or "").split()) if isinstance(e.stdout, str) else ""
            if SCOPE_RE.search(err) or SCOPE_RE.search(body):
                raise GhError("GitHub token lacks the project scope; run "
                              f"`gh auth refresh -s read:project,project` (gh {' '.join(args[:2])}: "
                              f"{err[:200]})") from e
            probable = args[:1] == ("project",) and "unknown owner type" in err.lower()
            if RATE_RE.search(err) or RATE_RE.search(body) or probable:
                reset = _reset_hint()
                msg = "GitHub GraphQL rate limit exhausted"
                if reset:
                    msg += f", resets {reset}"
                if probable:
                    msg += " (gh said 'unknown owner type', which it prints when out of budget)"
                raise GhError(f"{msg}: gh {' '.join(args[:2])}") from e
            if attempt == 1:
                time.sleep(GH_RETRY_DELAY)
                continue
            raise GhError(f"gh {' '.join(args[:2])} failed (exit {e.returncode}): {err}") from e
    return json.loads(out) if parse else out


def rate_limit():
    """{remaining, used, resetAt} of the GraphQL budget. Raises GhError."""
    return gh("api", "graphql", "-f", "query=query{rateLimit{remaining used resetAt}}",
              "--jq", ".data.rateLimit")


def _safe_rate_limit():
    try:
        return rate_limit()
    except (GhError, subprocess.SubprocessError, OSError, ValueError):
        return None


_CACHE = {}


def _cached(key, fn):
    """Per-process memo: each board read happens once per command."""
    if key not in _CACHE:
        _CACHE[key] = fn()
    return _CACHE[key]


def _cache_key(*parts):
    """The one cache key shape for plan-week: ("plan-week", OWNER, kind, ...), via lib's
    cache_key(), so owner `a` and owner `a-b` never share or drop each other's entries."""
    return ("plan-week", OWNER, *(str(p) for p in parts))


_WRITTEN = []           # keys this run wrote, dropped again if the run ends on a scope error


def _cache_read(*parts):
    """A cached board lookup, or None. Records that cached ids were used this run."""
    global _CACHE_USED
    if CACHE_MODE != "use":
        return None
    value = gbconfig.cache_get(_cache_key(*parts))
    if value is not None:
        _CACHE_USED = True
    return value


def _cache_write(value, *parts):
    if CACHE_MODE != "off" and gbconfig.cache_put(_cache_key(*parts), value):
        _WRITTEN.append(_cache_key(*parts))


def _drop_written():
    """A missing-scope error means this token cannot be trusted to see the whole board, so
    nothing it looked up this run is kept."""
    for key in _WRITTEN:
        gbconfig.cache_drop(key)
    _WRITTEN.clear()


def _run_with_refetch(fn):
    """Run fn. If it fails while ids from the disk cache are in use, drop the cache and run it
    once more with fresh lookups.

    Any gh failure counts, not only "Could not resolve ...": a stale Lane or Focus option id
    fails with other text, and would otherwise fail every run until the entry ages out.
    Rate-limit and missing-scope errors are never retried. A missing-scope error, on either
    run, also drops every entry this run wrote. Each command is idempotent (sync adds only
    what is missing; set re-sets the same Focus), so a rerun is safe.
    """
    global CACHE_MODE
    try:
        try:
            return fn()
        except GhError as e:
            msg = str(e)
            if not (_CACHE_USED and CACHE_MODE == "use") or RATE_RE.search(msg) or SCOPE_RE.search(msg):
                raise
            first = e
        print(f"weekly-focus: cached board ids look stale ({first}); refetching once",
              file=sys.stderr)
        gbconfig.cache_drop_scope(("plan-week", OWNER))
        _CACHE.clear()
        CACHE_MODE = "refresh"
        try:
            return fn()
        except SystemExit as e:
            # The retry skipped itself (exit 3: budget low). That must not turn the first
            # failure into a "skipped" run that run-sync.sh logs and forgets.
            if e.code == EXIT_SKIPPED:
                raise GhError(f"{first} (the refetch was then skipped: GraphQL budget low)") from None
            raise
    except GhError as e:
        if SCOPE_RE.search(str(e)):
            _drop_written()
        raise


_PROJECTS_Q = (
    'query($endCursor:String){user(login:"%s"){projectsV2(first:100,after:$endCursor){'
    "pageInfo{hasNextPage endCursor} nodes{id number title url closed}}}}")
_FIELDS_Q = (
    'query{user(login:"%s"){projectV2(number:%%d){fields(first:100){nodes{'
    "... on ProjectV2SingleSelectField{id name options{id name}} ... on ProjectV2Field{id name}}}}}}")
_WEEK_FIELDS_Q = (
    'query{user(login:"%s"){projectV2(number:%%d){fields(first:100){nodes{'
    "__typename ... on ProjectV2FieldCommon{id name dataType} "
    "... on ProjectV2IterationField{configuration{duration startDay iterations{id startDate duration title} "
    "completedIterations{id startDate duration title}}}}}}}}")
_BOARD_ITEMS_Q = (
    'query($endCursor:String){user(login:"%s"){projectV2(number:%%d){items(first:100,after:$endCursor){'
    "pageInfo{hasNextPage endCursor} nodes{id "
    'focus:fieldValueByName(name:"Focus"){... on ProjectV2ItemFieldSingleSelectValue{name}} '
    'lane:fieldValueByName(name:"Lane"){... on ProjectV2ItemFieldSingleSelectValue{name}} '
    'status:fieldValueByName(name:"Status"){... on ProjectV2ItemFieldSingleSelectValue{name}} '
    'week:fieldValueByName(name:"Week"){... on ProjectV2ItemFieldIterationValue{iterationId}} '
    "content{... on Issue{number title state closedAt repository{name owner{login}}}}}}}}}")
PROJECTS_Q = FIELDS_Q = WEEK_FIELDS_Q = BOARD_ITEMS_Q = PR_LINKED_Q = ""   # set by apply_config()


def apply_config(cfg):
    """Set this module's settings from a validated github-board config (gbconfig.load())."""
    global CONFIG, OWNER, TITLE, FROZEN, ALWAYS, LANES, DEFAULT_LANE, SCHEDULE, CAPACITY, LAUNCHD
    global PROJECTS_Q, FIELDS_Q, WEEK_FIELDS_Q, BOARD_ITEMS_Q, PR_LINKED_Q
    pw = cfg["plan_week"]
    CONFIG = cfg
    OWNER = cfg["owner"]
    TITLE = pw["board_title"]
    FROZEN = set(pw["frozen"])
    ALWAYS = set(pw["always"])
    LANES = [dict(lane) for lane in pw["lanes"]]
    DEFAULT_LANE = pw["default_lane"]
    SCHEDULE = pw["schedule"]
    CAPACITY = dict(pw["capacity"])
    LAUNCHD = dict(pw["launchd"])
    FIELDS["Lane"] = [lane["name"] for lane in LANES] + [DEFAULT_LANE]
    PROJECTS_Q = _PROJECTS_Q % OWNER
    FIELDS_Q = _FIELDS_Q % OWNER
    WEEK_FIELDS_Q = _WEEK_FIELDS_Q % OWNER
    BOARD_ITEMS_Q = _BOARD_ITEMS_Q % OWNER
    PR_LINKED_Q = _PR_LINKED_Q % OWNER


def list_projects():
    """OWNER's open user projects as [{id, number, title, url, closed}] (one lean query)."""
    def read():
        raw = gh("api", "graphql", "--paginate", "-f", f"query={PROJECTS_Q}",
                 "--jq", ".data.user.projectsV2.nodes[]", parse=False)
        return [p for p in (json.loads(l) for l in raw.splitlines() if l.strip())
                if not p.get("closed")]
    return _cached("projects", read)


def find_or_create_project(dry_run=False):
    def lookup():
        return next((q for q in list_projects() if q["title"] == TITLE), None)

    if dry_run:
        return lookup()

    def find():
        hit = _cache_read("project", TITLE)
        if isinstance(hit, dict) and all(k in hit for k in ("id", "number", "url")):
            return hit
        p = lookup()
        if p is None:
            p = gh("project", "create", "--owner", OWNER, "--title", TITLE, "--format", "json")
        _cache_write({k: p.get(k) for k in ("id", "number", "url", "title")}, "project", TITLE)
        return p
    return _cached("project", find)


def write_readme(num):
    gh("project", "edit", str(num), "--owner", OWNER, "--readme", board_readme(),
       "--description", "Cross-repo weekly focus", "--format", "json")


def field_map(num):
    raw = gh("api", "graphql", "-f", f"query={FIELDS_Q % int(num)}",
             "--jq", ".data.user.projectV2.fields.nodes[]", parse=False)
    fields = (json.loads(l) for l in raw.splitlines() if l.strip())
    return {f["name"]: f for f in fields if f.get("name")}


def monday(d):
    return d - datetime.timedelta(days=d.weekday())


def week_title(start):
    return f"Week of {start}"


def week_field(num):
    body = gh("api", "graphql", "-f", f"query={WEEK_FIELDS_Q % int(num)}")
    nodes = body["data"]["user"]["projectV2"]["fields"]["nodes"]
    field = next((node for node in nodes if node.get("name") == WEEK_FIELD), None)
    if field is None:
        return None

    hint = f"Delete or fix the {WEEK_FIELD} field on the board."
    if field["dataType"] != "ITERATION":
        raise BoardSetupError(f"board #{num}: {WEEK_FIELD} has type {field['dataType']}. {hint}")
    config = field["configuration"]
    if config["duration"] != 7:
        raise BoardSetupError(f"board #{num}: {WEEK_FIELD} must use 7-day iterations. {hint}")

    weeks = []
    for it in config["iterations"] + config["completedIterations"]:
        try:
            start = datetime.date.fromisoformat(it["startDate"])
        except (TypeError, ValueError):
            raise BoardSetupError(f"board #{num}: invalid Week start {it['startDate']!r}. {hint}") from None
        if start.weekday() != 0 or it["duration"] != 7:
            raise BoardSetupError(f"board #{num}: iteration {it['id']} must start on a Monday "
                                  f"and last 7 days. {hint}")
        weeks.append({"id": it["id"], "start": start.isoformat(), "duration": it["duration"],
                      "title": it["title"]})
    return {"id": field["id"], "iterations": sorted(weeks, key=lambda it: it["start"])}


def _week_input(it):
    """GraphQL iteration input. Omitting an existing id would clear that week's item values."""
    iteration_id = f'id:{json.dumps(it["id"])},' if "id" in it else ""
    return (f'{{{iteration_id}startDate:{json.dumps(it["start"])},duration:{it["duration"]},'
            f'title:{json.dumps(it["title"], ensure_ascii=False)}}}')


def ensure_week_field(num, pid, since, today=None, dry_run=False):
    start = monday(since)
    this_week = monday(today or datetime.date.today())
    end = this_week + datetime.timedelta(weeks=WEEK_AHEAD)
    # A missing board in a dry run has no fields to query.
    field = None if dry_run and num is None else week_field(num)
    existing = field["iterations"] if field else []
    if existing:
        first = datetime.date.fromisoformat(existing[0]["start"])
        last = datetime.date.fromisoformat(existing[-1]["start"])
        if start >= first and last >= this_week + datetime.timedelta(weeks=WEEK_MIN_AHEAD):
            return field, "unchanged"
        start, end = min(start, first), max(end, last)
    elif field is not None and start > end:
        return field, "unchanged"

    starts = {it["start"] for it in existing}
    weeks = list(existing)
    for offset in range(0, (end - start).days + 1, 7):
        day = (start + datetime.timedelta(days=offset)).isoformat()
        if day not in starts:
            weeks.append({"start": day, "duration": 7, "title": week_title(day)})
    weeks.sort(key=lambda it: it["start"])
    if dry_run:
        virtual = [it if "id" in it else dict(it, id="new:" + it["start"]) for it in weeks]
        return ({"id": field["id"] if field else None, "iterations": virtual},
                "would-extend" if field else "would-create")

    inputs = ",".join(_week_input(it) for it in weeks)
    config = f'iterationConfiguration:{{startDate:"{start}",duration:7,iterations:[{inputs}]}}'
    if field is None:
        query = ('mutation($projectId:ID!){createProjectV2Field(input:{projectId:$projectId,'
                 f'dataType:ITERATION,name:{json.dumps(WEEK_FIELD)},{config}'
                 '}){projectV2Field{__typename}}}')
        gh("api", "graphql", "-f", f"query={query}", "-f", f"projectId={pid}")
    else:
        query = ('mutation($fieldId:ID!){updateProjectV2Field(input:{fieldId:$fieldId,'
                 + config + '}){projectV2Field{__typename}}}')
        gh("api", "graphql", "-f", f"query={query}", "-f", f"fieldId={field['id']}")

    refreshed = week_field(num)
    by_id = {it["id"]: it["start"] for it in refreshed["iterations"]} if refreshed else {}
    lost = [it["id"] for it in existing if by_id.get(it["id"]) != it["start"]]
    if lost:
        raise BoardSetupError(f"board #{num}: Week iteration ids lost or moved: {', '.join(lost)}. "
                              "Item stamps may be lost.")
    if refreshed is None:
        raise BoardSetupError(f"board #{num}: {WEEK_FIELD} field missing after writing it")
    return refreshed, "extended" if field else "created"


def _fields_complete(out):
    """A cached field map is usable only if it has every field and option FIELDS needs."""
    return isinstance(out, dict) and all(
        isinstance(out.get(name), dict) and all(o in out[name].get("opts", {}) for o in opts)
        for name, opts in FIELDS.items())


def ensure_fields(num):
    def read():
        hit = _cache_read("fields", num)
        if _fields_complete(hit):
            return hit
        have = field_map(num)
        created = False
        for name, opts in FIELDS.items():
            if name not in have:
                gh("project", "field-create", str(num), "--owner", OWNER, "--name", name,
                   "--data-type", "SINGLE_SELECT", "--single-select-options", ",".join(opts),
                   "--format", "json")
                created = True
        if created:
            have = field_map(num)
        # FIELDS_Q also returns plain fields (text, number, date) without options. A Focus or
        # Lane field of that kind would otherwise crash below with KeyError 'options'.
        absent = [n for n in FIELDS if n not in have]
        if absent:
            raise BoardSetupError(
                f"board #{num}: the {', '.join(absent)} field(s) are still missing after "
                "field-create. Add them on the board as single-select fields, then re-run sync.")
        wrong = [n for n in FIELDS if not isinstance(have[n].get("options"), list)]
        if wrong:
            raise BoardSetupError(
                f"board #{num}: the {', '.join(wrong)} field(s) exist but are not single-select. "
                "Delete or rename them on the board, then re-run sync; plan-week creates them "
                "as single-select fields.")
        out = {n: {"id": have[n]["id"], "opts": {o["name"]: o["id"] for o in have[n]["options"]}}
               for n in FIELDS}
        missing = {n: [o for o in opts if o not in out[n]["opts"]] for n, opts in FIELDS.items()}
        missing = {n: m for n, m in missing.items() if m}
        if missing:
            # Not added automatically: updateProjectV2Field replaces the whole option list, and a
            # slip there disables the board's workflows for good (see create-board's
            # references/graphql-snippets.md). Fail loudly instead of warning on every run.
            what = "; ".join(f"{n} field has no option(s) {', '.join(repr(o) for o in m)}"
                             for n, m in missing.items())
            raise BoardSetupError(
                f"board #{num}: {what}. Add them on the board (field menu > Edit options), or "
                "remove them from plan_week.lanes / default_lane in the config.")
        if isinstance(have.get("Status", {}).get("options"), list):
            out["Status"] = {"id": have["Status"]["id"],
                             "opts": {o["name"]: o["id"] for o in have["Status"]["options"]}}
        _cache_write(out, "fields", num)
        return out
    return _cached(("fields", num), read)


def board_items(num):
    """{repo#N: {id, focus, lane, status, week, title, content}} for the board's issues."""
    def read():
        nodes = gql(BOARD_ITEMS_Q % int(num), ".data.user.projectV2.items.nodes[]")
        out = {}
        for n in nodes:
            c = n.get("content") or {}
            r = c.get("repository") or {}
            repo = r.get("name")
            if not (repo and c.get("number")):
                continue
            owner = (r.get("owner") or {}).get("login")
            if (owner or "").lower() != OWNER.lower():   # logins are case-insensitive
                print(f"weekly-focus: warning: skipping card {owner}/{repo}#{c['number']} "
                      f"(not owned by {OWNER})", file=sys.stderr)
                continue
            out[f'{repo}#{c["number"]}'] = {
                "id": n["id"],
                "focus": (n.get("focus") or {}).get("name"),
                "lane": (n.get("lane") or {}).get("name"),
                "status": (n.get("status") or {}).get("name"),
                "week": (n.get("week") or {}).get("iterationId"),
                "title": c.get("title") or "",
                "content": {"number": c["number"], "state": c.get("state"), "repository": repo,
                            "closed_at": c.get("closedAt")},
            }
        return out
    return _cached(("items", num), read)


def set_opt(pid, item_id, field, opt):
    gh("project", "item-edit", "--project-id", pid, "--id", item_id, "--field-id", field["id"],
       "--single-select-option-id", field["opts"][opt], parse=False)


def clear_opt(pid, item_id, field):
    gh("project", "item-edit", "--project-id", pid, "--id", item_id, "--field-id", field["id"],
       "--clear", parse=False)


def set_iteration(pid, item_id, field_id, iteration_id):
    gh("project", "item-edit", "--project-id", pid, "--id", item_id, "--field-id", field_id,
       "--iteration-id", iteration_id, parse=False)


def label_lane(labels):
    """The first lane whose labels_containing matches a label (case-insensitive), else None."""
    low = [l.lower() for l in labels]
    for lane in LANES:
        subs = [s.lower() for s in lane.get("labels_containing", [])]
        if any(s in l for l in low for s in subs):
            return lane["name"]
    return None


def _first_rule(repo, labels):
    """(lane, matched_by_label) for the first matching lane rule, else (DEFAULT_LANE, False)."""
    low = [l.lower() for l in labels]
    for lane in LANES:
        subs = [s.lower() for s in lane.get("labels_containing", [])]
        by_label = any(s in l for l in low for s in subs)
        if by_label or repo in lane.get("repos", []):
            return lane["name"], by_label
    return DEFAULT_LANE, False


def lane_for(repo, labels):
    """First matching lane rule (a label rule or a repo list), else DEFAULT_LANE."""
    return _first_rule(repo, labels)[0]


def add(num, pid, fields, key, labels, focus):
    repo, n = key.split("#")
    url = f"https://github.com/{OWNER}/{repo}/issues/{n}"
    item = gh("project", "item-add", str(num), "--owner", OWNER, "--url", url, "--format", "json")
    lane = lane_for(repo, labels)
    if lane in fields["Lane"]["opts"]:
        set_opt(pid, item["id"], fields["Lane"], lane)
    else:
        print(f"warning: board has no Lane option {lane!r} ({key}); add it to the board's Lane field",
              file=sys.stderr)
    set_opt(pid, item["id"], fields["Focus"], focus)
    return item["id"]


def open_issues():
    q = ("query($endCursor:String){search(query:\"user:%s is:issue is:open\",type:ISSUE,first:100,"
         "after:$endCursor){issueCount pageInfo{hasNextPage endCursor} nodes{... on Issue{id number "
         "createdAt url repository{name} milestone{title} labels(first:20){totalCount nodes{name}}}}}}") % OWNER
    out = {}
    for i in gql_search(q, "open issues"):
        repo = i["repository"]["name"]
        lab = i["labels"]
        if (lab.get("totalCount") or 0) > len(lab["nodes"]):
            print(f"weekly-focus: warning: {repo}#{i['number']} has {lab['totalCount']} labels "
                  f"but only {len(lab['nodes'])} were read; lane matching may miss the rest",
                  file=sys.stderr)
        out[f'{repo}#{i["number"]}'] = {
            "repo": repo,
            "labels": [l["name"] for l in i["labels"]["nodes"]],
            "milestone": (i.get("milestone") or {}).get("title"),
            "created": i.get("createdAt") or "",
            "url": i.get("url") or "",
        }
    return out


def gql(query, jq, **variables):
    """Run a paginated GraphQL query; return the parsed nodes `jq` selects."""
    args = ["api", "graphql", "--paginate", "-f", f"query={query}"]
    for k, v in variables.items():
        args += ["-f", f"{k}={v}"]
    raw = gh(*args, "--jq", jq, parse=False)
    return [json.loads(line) for line in raw.splitlines() if line.strip()]


SEARCH_CAP = 1000   # GitHub search returns at most this many results, however many match
SPLIT_MAX_PROBES = 64


def _search_results(query):
    rows = gql(query, ".data.search | ({__issueCount: .issueCount}, .nodes[])")
    total, nodes = None, []
    for r in rows:
        if isinstance(r, dict) and list(r) == ["__issueCount"]:
            total = max(total or 0, r["__issueCount"] or 0)
        else:
            nodes.append(r)
    return total, nodes


def _node_key(node):
    """What makes a search node the same node: its GraphQL id, else its whole JSON."""
    if isinstance(node, dict) and node.get("id"):
        return node["id"]
    return json.dumps(node, sort_keys=True)


def _split_search(query):
    search = re.search(r'search\(query:"([^"]*)"', query)
    if not search:
        return None, False, 0
    type_match = re.search(r"\btype\s*:\s*(\w+)", query[search.end():])
    search_type = type_match[1] if type_match else "ISSUE"

    day = datetime.timedelta(days=1)
    pending = [(datetime.date(2008, 1, 1), _now().date() + day)]
    nodes, seen = [], set()
    short_ranges = 0   # ranges whose own fetch counted more matches than it returned
    for _ in range(SPLIT_MAX_PROBES):
        if not pending:
            break
        start, end = pending.pop()
        qualifier = f" created:{start}..{end}"
        probe = (f'query{{search(query:"{search[1]}{qualifier}",type:{search_type},'
                 'first:1){issueCount}}')
        raw = gh("api", "graphql", "-f", f"query={probe}", "--jq", ".data.search.issueCount",
                 parse=False)
        try:
            count = int(raw)
        except (TypeError, ValueError):
            return None, False, 0
        if count == 0:
            continue
        if count > SEARCH_CAP and start < end:
            mid = start + (end - start) // 2
            pending.extend([(mid + day, end), (start, mid)])
            continue

        insert_at = search.end(1)
        range_total, range_nodes = _search_results(query[:insert_at] + qualifier + query[insert_at:])
        if range_total is not None and range_total > len(range_nodes):
            short_ranges += 1   # the range grew after its probe, or was cut off
        for node in range_nodes:
            key = _node_key(node)
            if key not in seen:
                seen.add(key)
                nodes.append(node)
    return nodes, bool(pending), short_ranges


class SearchNodes(list):
    """Search nodes. `complete` is False when some matches were not read."""
    complete = True


def gql_search(query, what):
    """Return nodes from a search that selects issueCount, splitting over-cap searches
    into inclusive UTC creation-date ranges. A split that reads fewer than the total
    keeps the first search's nodes too, so it never returns less than before. Warn, and
    set `complete` False, when fewer rows were read than matched (a short range counts),
    or, with no count, when SEARCH_CAP rows came back.
    """
    total, nodes = _search_results(query)
    split_nodes, budget_spent, short_ranges = None, False, 0
    if total is not None and total > SEARCH_CAP:
        try:
            split_nodes, budget_spent, short_ranges = _split_search(query)
        except (GhError, subprocess.SubprocessError) as err:   # incl. TimeoutExpired
            print(f"weekly-focus: warning: the search split for {what} failed ({err}); "
                  f"using the first {len(nodes)} results", file=sys.stderr)
        if split_nodes is not None:
            if len(split_nodes) < total:
                # The split's copy is newer, so it wins; add only what it missed.
                seen = {_node_key(n) for n in split_nodes}
                split_nodes = split_nodes + [n for n in nodes if _node_key(n) not in seen]
            nodes = split_nodes
    nodes = SearchNodes(nodes)
    # With a known count, only the count decides. Without one, SEARCH_CAP rows may be a cut-off.
    if total is not None:
        incomplete = total > len(nodes) or short_ranges > 0
    else:
        incomplete = len(nodes) >= SEARCH_CAP
    if incomplete:
        nodes.complete = False
        print(f"weekly-focus: warning: the search for {what} matched "
              f"{total if total is not None else 'at least ' + str(len(nodes))} "
              f"but only {len(nodes)} were read (GitHub search stops at {SEARCH_CAP}); "
              f"the rest are missing from this run", file=sys.stderr)
    if budget_spent:
        print(f"weekly-focus: warning: the search split stopped after {SPLIT_MAX_PROBES} probes",
              file=sys.stderr)
    return nodes


def _issue_key(c):
    """repo#N for an OPEN issue owned by OWNER, else None."""
    repo = c.get("repository") or {}
    if not c.get("number") or c.get("state") != "OPEN":
        return None
    if ((repo.get("owner") or {}).get("login") or "").lower() != OWNER.lower():
        return None
    return f'{repo["name"]}#{c["number"]}'


PROJECT_ITEMS_Q = (
    "query($id:ID!,$endCursor:String){node(id:$id){... on ProjectV2{items(first:100,"
    "after:$endCursor){pageInfo{hasNextPage endCursor} nodes{fieldValueByName(name:\"Status\"){"
    "... on ProjectV2ItemFieldSingleSelectValue{name}} content{... on Issue{number state updatedAt "
    "repository{name owner{login}}}}}}}}}")
_PR_LINKED_Q = (
    "query($endCursor:String){search(query:\"is:pr is:open author:%s\",type:ISSUE,first:100,"
    "after:$endCursor){issueCount pageInfo{hasNextPage endCursor} nodes{... on PullRequest{id body isDraft "
    "repository{name owner{login}} "
    "closingIssuesReferences(first:20){nodes{number state repository{name owner{login}}}}}}}}")
# GitHub fills closingIssuesReferences only for PRs into the default branch. Feature PRs
# target develop, so the closing keywords are read from the PR body too.
# Keyword and reference must sit on one line ([ \t], not \s). GitHub also accepts the
# full issue URL. Code and HTML comments are stripped first, as GitHub ignores them.
#
# Comments, as GitHub renders them (checked with `gh api markdown`, #400): a <!-- that starts
# a line (up to 3 spaces) hides everything up to the next -->, or to the end. A mid-line <!--
# is a comment only when --> closes it in the same paragraph; otherwise GitHub shows it as
# text, and a Closes #N after it counts.
# A line-start <!-- may follow block quote and list markers ("> <!-- x", "- <!-- x",
# "1. <!-- x"): up to 3 spaces, any run of markers, up to 3 spaces.
# Known limits: a stripped region becomes a space, so "Fixes `#1` #44" marks #44. Only a
# blank line or a line-start <!-- ends a paragraph here; GitHub also ends one at a heading,
# list item or fence. Indented code (4 spaces or a tab) is never stripped.
CLOSING_RE = re.compile(
    r"(?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)[ \t]*:?[ \t]+"
    r"(?:(?:([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+))?#|"
    r"https?://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/issues/)(\d+)\b")
NON_TEXT_RE = re.compile(r"<!--.*?(?:-->|\Z)|```.*?```|~~~.*?~~~|`[^`\n]*`", re.S)
# Each marker is followed by its own run of up to 3 spaces, so the pattern cannot match the same
# text two ways (no backtracking blow-up).
LINE_PREFIX = r" {0,3}(?:(?:>|[-*+](?= )|\d{1,9}[.)](?= )) {0,3})*"
LINE_PREFIX_RE = re.compile(LINE_PREFIX)
PREFIX_CHARS = frozenset(" >-*+0123456789.)")
PARAGRAPH_END_RE = re.compile(r"\n[ \t\r]*\n|\n(?=" + LINE_PREFIX + r"<!--)")


def _unclosed_mid_line_openers(text):
    """Offsets of each mid-line <!-- that no --> closes within its paragraph. Linear time."""
    found = []
    start = 0
    ends = [m.start() for m in PARAGRAPH_END_RE.finditer(text)] + [len(text)]
    for end in ends:
        last_close = text.rfind("-->", start, end)
        at = text.find("<!--", start, end)
        while at != -1:
            # Walk back over the characters a line prefix can hold, then match that run.
            before = at
            while before > start and text[before - 1] in PREFIX_CHARS:
                before -= 1
            line_start = ((before == 0 or text[before - 1] == "\n")
                          and LINE_PREFIX_RE.fullmatch(text, before, at) is not None)
            if not line_start and at + 4 > last_close:
                found.append(at)
            at = text.find("<!--", at + 4, end)
        start = end
    return found


def strip_non_text(body):
    """The body with comments and code replaced by a space, as text GitHub would not show."""
    text = body or ""
    parts, done = [], 0
    for at in _unclosed_mid_line_openers(text):
        # GitHub shows this <!-- as text: break it so NON_TEXT_RE does not hide the rest.
        parts += [text[done:at], "<!- -"]
        done = at + 4
    return NON_TEXT_RE.sub(" ", "".join(parts) + text[done:])
CLOSED_Q = (
    "query($endCursor:String){search(query:\"user:%s is:issue is:closed closed:>=%s\",type:ISSUE,"
    "first:100,after:$endCursor){issueCount pageInfo{hasNextPage endCursor} nodes{... on Issue{id number closedAt "
    "stateReason labels(first:20){nodes{name}} repository{name}}}}}")


def _now():
    return datetime.datetime.now(datetime.timezone.utc)


def _parse_ts(ts):
    """UTC ISO timestamp -> aware datetime, or None."""
    if not isinstance(ts, str):
        return None
    try:
        return datetime.datetime.fromisoformat(ts.replace("Z", "+00:00"))
    except ValueError:
        return None


def local_date(ts):
    """Local calendar date of a UTC ISO timestamp (None if unparsable)."""
    d = _parse_ts(ts)
    return d.astimezone().date() if d and d.tzinfo else (d.date() if d else None)


def _scan_board(p):
    """[(key, issue updatedAt)] for open issues at In progress / In review on one board."""
    rows = []
    for n in gql(PROJECT_ITEMS_Q, ".data.node.items.nodes[]", id=p["id"]):
        status = ((n.get("fieldValueByName") or {}).get("name") or "").lower()
        c = n.get("content") or {}
        key = _issue_key(c)
        if key and status in IN_PROGRESS_STATUSES:
            rows.append((key, c.get("updatedAt") or ""))
    return rows


def board_in_progress(pr_keys=None, now=None):
    """Scan OWNER's other boards for cards at In progress / In review.

    Returns (keys, stale, failed). A card counts only if its issue was updated within
    STALE_DAYS or an open, non-draft PR closes it (pr_keys); older ones go to `stale` as
    [{key, board, updated}]. `failed` names boards that could not be read.
    """
    pr_keys = pr_linked() if pr_keys is None else pr_keys
    now = now or datetime.datetime.now(datetime.timezone.utc)
    cutoff = now - datetime.timedelta(days=STALE_DAYS)
    boards = [p for p in list_projects()
              if not p.get("closed") and p.get("title", "") != TITLE
              and not p.get("title", "").startswith("TEMPLATE")]
    keys, stale, failed = set(), {}, []
    with ThreadPoolExecutor(max_workers=8) as ex:
        futs = [(p, ex.submit(_scan_board, p)) for p in boards]
        for p, f in futs:
            title = p.get("title", "")
            try:
                rows = f.result()
            except Exception as e:  # one bad board must not abort the sync
                failed.append(title)
                print(f"warning: could not read board {title!r}: {e}", file=sys.stderr)
                continue
            for key, updated in rows:
                ts = _parse_ts(updated)
                if key in pr_keys or ts is None or ts >= cutoff:
                    keys.add(key)
                else:
                    stale.setdefault(key, {"key": key, "board": title, "updated": updated[:10]})
    stale_list = [v for k, v in sorted(stale.items()) if k not in keys]
    return keys, stale_list, failed


def body_closing_keys(pr):
    """repo#N for each closing keyword in a PR body that points at an OWNER repo."""
    repo = pr.get("repository") or {}
    owner, name = (repo.get("owner") or {}).get("login"), repo.get("name")
    keys = set()
    text = strip_non_text(pr.get("body"))
    for m in CLOSING_RE.finditer(text):
        o = m.group(1) or m.group(3) or owner
        r = m.group(2) or m.group(4) or name
        if o and r and o.lower() == OWNER.lower():
            keys.add(f"{r}#{m.group(5)}")
    return keys


def pr_linked(open_keys=None):
    """Open issues that one of OWNER's open, non-draft PRs closes (see _pr_linked)."""
    return _pr_linked(open_keys)[0]


def _pr_linked(open_keys=None):
    """(keys, complete): open issues that one of OWNER's open, non-draft PRs closes, and
    whether the PR search read every match.

    Uses GitHub's closing references and the closing keywords in the PR body. Body
    matches carry no state, so they count only when they are in open_keys (all of
    OWNER's open issues); with open_keys None they are skipped. A draft PR is parked
    work, so it does not count (#234): otherwise it pins its issue to This week.
    """
    keys = set()
    prs = gql_search(PR_LINKED_Q, "open pull requests")
    for pr in prs:
        if pr.get("isDraft"):
            continue
        for c in ((pr.get("closingIssuesReferences") or {}).get("nodes") or []):
            key = _issue_key(c)
            if key:
                keys.add(key)
        if open_keys is not None:
            # Match case-insensitively, but return the issue's own spelling of the repo.
            canon = {k.lower(): k for k in open_keys}
            keys |= {canon[k.lower()] for k in body_closing_keys(pr) if k.lower() in canon}
    return keys, getattr(prs, "complete", True)


def in_progress_keys(open_keys=None):
    """(keys, stale, failed): work in progress, stale board cards, what failed to read.

    An incomplete PR search adds a label to `failed`: a PR may have been missed, so
    sync must not reset a card to Todo.
    """
    pr, complete = _pr_linked(open_keys)
    keys, stale, failed = board_in_progress(pr)
    if not complete:
        failed = list(failed) + ["open pull requests (search incomplete)"]
    return keys | pr, stale, failed


def week_start(today=None):
    """Date of the most recent Monday (today, if today is Monday)."""
    return monday(today or datetime.date.today())


def closed_since(start):
    # `closed:` filters on the UTC date, so ask from a day earlier and filter on the local date.
    q = CLOSED_Q % (OWNER, (start - datetime.timedelta(days=1)).isoformat())
    out = {}
    for n in gql_search(q, "closed issues"):
        day = local_date(n.get("closedAt"))
        if day is None or day >= start:
            out[f'{n["repository"]["name"]}#{n["number"]}'] = {
                "reason": n.get("stateReason"),
                "closed_at": n.get("closedAt"),
                "labels": [l["name"] for l in (n.get("labels") or {}).get("nodes", [])],
            }
    return out


def out_of_plan(repo, milestone, current):
    return repo in FROZEN or (milestone or "-") != current.get(repo)


def current_milestones(repos):
    cur = {}
    for repo in sorted(repos):
        best = None
        for m in gh("api", f"repos/{OWNER}/{repo}/milestones?state=open&per_page=100"):
            v = VERSIONED.match(m["title"])
            paused = "paused" in (m["title"] + " " + (m.get("description") or "")).lower()
            if v and m["open_issues"] > 0 and not paused:
                ver = tuple(int(x) for x in v.group(1).split("."))
                if best is None or ver < best[0]:
                    best = (ver, m["title"])
        if best:
            cur[repo] = best[1]
    return cur


def issue_in_current(issue, current):
    return issue["milestone"] is not None and issue["milestone"] == current.get(issue["repo"])


def candidates(issues, current):
    for key, i in issues.items():
        repo = i["repo"]
        low = [l.lower() for l in i["labels"]]
        hot = any(l.startswith("p1") or l == "priority: p1" or "security" in l for l in low)
        in_current = issue_in_current(i, current)
        if key in ALWAYS or (repo not in FROZEN and (hot or in_current)):
            yield key, i["labels"]


def config_warnings(issues):
    """Config entries that match no open issue: usually a renamed or deleted repo."""
    repos = {i["repo"] for i in issues.values()}
    out = [f"frozen repo {r!r} has no open issues (renamed or deleted? check plan_week.frozen)"
           for r in sorted(FROZEN - repos)]
    out += [f"always issue {k!r} is not an open issue (closed, moved, or its repo renamed? "
            "check plan_week.always)" for k in sorted(ALWAYS - set(issues))]
    return out


def refresh_lanes(pid, fields, have, issues):
    """Fill an empty Lane, and lift an item to a label lane (e.g. Security) once it gains a matching label.

    Any other non-empty Lane is left alone (no downgrade, no overwrite of a hand-set lane).
    Returns [{key, from, to}].
    """
    changed = []
    for key, it in sorted(have.items()):
        if key not in issues:
            continue
        cur = it.get("lane") or ""
        labels = issues[key]["labels"]
        # Lift only when the FIRST matching rule (the order lane_for uses) is a label rule. A
        # repo rule listed before the label rule wins, so it must not be overridden here.
        first, by_label = _first_rule(issues[key]["repo"], labels)
        lifted = first if by_label else None
        if not cur:
            new = lane_for(issues[key]["repo"], labels)
        elif lifted and cur != lifted:
            new = lifted
        else:
            continue
        if new not in fields["Lane"]["opts"]:
            print(f"warning: board has no Lane option {new!r} ({key})", file=sys.stderr)
            continue
        set_opt(pid, it["id"], fields["Lane"], new)
        it["lane"] = new
        changed.append({"key": key, "from": cur, "to": new})
    return changed


def _read_budget():
    """The rateLimit dict. An explicit rate-limit error counts as 0 left; any other GhError
    gives None (unknown)."""
    try:
        return rate_limit()
    except GhError as e:
        if RATE_RE.search(str(e)):
            return {"remaining": 0, "resetAt": None}
        return None


def _skip_low_budget():
    """Exit 3 (nothing written) if fewer than MIN_BUDGET GraphQL points are left.

    Returns the preflight rateLimit dict (None if it could not be read).
    """
    rl = _read_budget()
    if rl is None:
        return None
    remaining = rl.get("remaining")
    if isinstance(remaining, int) and remaining < MIN_BUDGET:
        print(f"weekly-focus: skipped: GraphQL budget low ({remaining} left, resets "
              f"{_local_hm(rl.get('resetAt'))})", file=sys.stderr)
        sys.exit(EXIT_SKIPPED)
    return rl


def _graphql_cost(before):
    """Points this run used, or None when unknown. A drop in `used` means the hourly window
    reset during the run, so the difference is not the cost."""
    after = _safe_rate_limit()
    try:
        cost = int(after["used"]) - int(before["used"])
    except (TypeError, KeyError, ValueError):
        return None
    return cost if cost >= 0 else None


def _within_write_budget(cards, total, verb):
    if not cards:
        return cards
    try:
        remaining = (_read_budget() or {}).get("remaining")
    except (subprocess.SubprocessError, OSError, ValueError):
        remaining = None
    if isinstance(remaining, int) and remaining - MIN_BUDGET < len(cards):
        cards = cards[:max(0, remaining - MIN_BUDGET)]
        print(f"weekly-focus: warning: {verb} {len(cards)} of {total} card(s): "
              f"GraphQL budget low ({remaining} left)", file=sys.stderr)
    return cards


def iteration_for(field, day):
    for iteration in field["iterations"]:
        start = datetime.date.fromisoformat(iteration["start"])
        if 0 <= (day - start).days < iteration["duration"]:
            return iteration
    return None


def week_due(have, field, since=None):
    due, skipped = [], []
    for key, item in sorted(have.items()):
        content = item.get("content") or {}
        if content.get("state") != "CLOSED":
            continue
        day = local_date(content.get("closed_at"))
        if day is None or (since is not None and day < since):
            continue
        target = iteration_for(field, day)
        if target is None:
            skipped.append(key)
        elif target["id"] != item.get("week"):
            due.append((key, target))
    return due, skipped


def stamp_weeks(pid, field, have, due):
    stamped = []
    for key, target in _within_write_budget(due, len(due), "week stamped"):
        set_iteration(pid, have[key]["id"], field["id"], target["id"])
        have[key]["week"] = target["id"]
        stamped.append(key)
    return stamped, len(due) - len(stamped)


def sync(as_json=False):
    before = _skip_low_budget()
    p = find_or_create_project()
    num, pid = p["number"], p["id"]
    write_readme(num)
    fields = ensure_fields(num)
    have = board_items(num)
    issues = open_issues()
    warnings = config_warnings(issues)
    current = current_milestones({i["repo"] for i in issues.values()} - FROZEN)
    added = []
    for key, labels in candidates(issues, current):
        if key not in have:
            lane = lane_for(issues[key]["repo"], labels)
            focus = focus_for(lane, labels, issue_in_current(issues[key], current))
            item_id = add(num, pid, fields, key, labels, focus)
            added.append(key)
            have[key] = {"id": item_id, "focus": focus, "status": None, "title": "", "lane": lane}

    lane_changed = refresh_lanes(pid, fields, have, issues)

    # A card whose Focus update failed after item-add has no Focus and would never be retried.
    focus_filled = []
    for key, labels in candidates(issues, current):
        it = have.get(key)
        if it is not None and key not in added and not it.get("focus"):
            lane = lane_for(issues[key]["repo"], labels)
            if it.get("lane") == SECURITY_LANE:
                lane = SECURITY_LANE
            focus = focus_for(lane, labels, issue_in_current(issues[key], current))
            set_opt(pid, it["id"], fields["Focus"], focus)
            it["focus"] = focus
            focus_filled.append(key)

    # Work already in progress: pull onto the board as This week / In Progress.
    started = []
    in_prog, stale_cards, failed_boards = in_progress_keys(set(issues))
    for key in sorted(in_prog):
        it = have.get(key)
        if it is None:
            labels = issues.get(key, {}).get("labels", [])
            item_id = add(num, pid, fields, key, labels, "This week")
            added.append(key)
            it = {"id": item_id, "focus": "This week", "status": None}
        elif it.get("focus") != "This week":
            set_opt(pid, it["id"], fields["Focus"], "This week")
        if it.get("status") != "In Progress":
            started.append(key)
            if "In Progress" in fields.get("Status", {}).get("opts", {}):
                set_opt(pid, it["id"], fields["Status"], "In Progress")
            else:
                print(f"warning: board has no Status option 'In Progress' ({key})", file=sys.stderr)
    # Sticky In Progress: a card that is no longer in progress goes back to Todo (Focus stays).
    # Skipped when a board could not be read, since its work would look stopped.
    stopped = []
    if not failed_boards:
        for key, it in sorted(have.items()):
            if key in issues and key not in in_prog and it.get("status") == "In Progress":
                stopped.append(key)
                if "Todo" in fields.get("Status", {}).get("opts", {}):
                    set_opt(pid, it["id"], fields["Status"], "Todo")
                else:
                    print(f"warning: board has no Status option 'Todo' ({key})", file=sys.stderr)
    # A closed issue's card goes to Done. The board's "Item closed" workflow can be undone by a
    # later workflow run (#264). A key in the open-issue list was reopened after the board read.
    marked_done = []
    for key, it in sorted(have.items()):
        content = it.get("content") or {}
        if content.get("state") != "CLOSED":
            continue
        if key in issues:
            content["state"] = "OPEN"
            continue
        if it.get("status") == "Done":
            continue
        if "Done" in fields.get("Status", {}).get("opts", {}):
            set_opt(pid, it["id"], fields["Status"], "Done")
            it["status"] = "Done"
            marked_done.append(key)
        else:
            print(f"warning: board has no Status option 'Done' ({key})", file=sys.stderr)
    start = week_start()
    closed = closed_since(start)
    backfilled = []
    pending = []
    for key in sorted(closed):
        if closed[key]["reason"] != "COMPLETED" or key in issues:
            continue
        if key.split("#")[0] in FROZEN and key not in ALWAYS:
            continue
        if key not in have or have[key].get("focus") != "This week":
            pending.append(key)
    # About 4 writes per card, and the budget was only checked at the start.
    if pending:
        try:
            remaining = (_read_budget() or {}).get("remaining")
        except (subprocess.SubprocessError, OSError, ValueError):
            remaining = None
        if isinstance(remaining, int) and remaining - MIN_BUDGET < 4 * len(pending):
            print(f"weekly-focus: warning: skipped backfill of {len(pending)} card(s): "
                  f"GraphQL budget low ({remaining} left)", file=sys.stderr)
            pending = []
    for key in pending:
        if key not in have:
            item_id = add(num, pid, fields, key, closed[key]["labels"], "This week")
            if "Done" in fields.get("Status", {}).get("opts", {}):
                set_opt(pid, item_id, fields["Status"], "Done")
            else:
                print(f"warning: board has no Status option 'Done' ({key})", file=sys.stderr)
            have[key] = {"id": item_id, "focus": "This week", "status": "Done", "title": ""}
        else:
            set_opt(pid, have[key]["id"], fields["Focus"], "This week")
            have[key]["focus"] = "This week"
            # A stale board read (closed after it) leaves the card out of marked_done.
            if have[key].get("status") != "Done":
                if "Done" in fields.get("Status", {}).get("opts", {}):
                    set_opt(pid, have[key]["id"], fields["Status"], "Done")
                    have[key]["status"] = "Done"
                else:
                    print(f"warning: board has no Status option 'Done' ({key})", file=sys.stderr)
        have[key].setdefault("content", {}).update(state="CLOSED", closed_at=closed[key].get("closed_at"))
        backfilled.append(key)

    cutoff = _now() - datetime.timedelta(days=DRAIN_DAYS)
    due = []
    for key, it in have.items():
        content = it.get("content") or {}
        if not it.get("focus") or it.get("status") != "Done":
            continue
        if content.get("state") != "CLOSED" or key in issues:
            continue
        closed_at = _parse_ts(content.get("closed_at"))
        if closed_at and closed_at.tzinfo and closed_at < cutoff:
            due.append((closed_at, key))
    due.sort()
    drain = _within_write_budget(due[:DRAIN_MAX], len(due), "drained")
    drained = []
    for _, key in drain:
        it = have[key]
        clear_opt(pid, it["id"], fields["Focus"])
        it["focus"] = None
        drained.append(key)
    drain_left = len(due) - len(drained)

    week_action = week_error = None
    week_pending, week_skipped = [], []
    try:
        field, week_action = ensure_week_field(num, pid, start - datetime.timedelta(weeks=1))
        week_pending, week_skipped = week_due(have, field)
        week_stamped, week_left = stamp_weeks(pid, field, have, week_pending)
    except (BoardSetupError, GhError) as exc:
        week_error = str(exc)
        # A write can fail after earlier cards have already been stamped.
        week_stamped = [key for key, target in week_pending if have[key].get("week") == target["id"]]
        week_left = len(week_pending) - len(week_stamped)

    unplanned = [k for k in started
                 if out_of_plan(k.split("#")[0], issues.get(k, {}).get("milestone"), current)]

    board_open = set(have) | set(added)
    new_since = sorted(k for k in board_open
                       if k in issues and (local_date(issues[k]["created"]) or datetime.date.min) >= start)
    closed_since_monday = sorted(set(closed) & board_open)
    done_this_week = [k for k in closed_since_monday if (have.get(k) or {}).get("focus") == "This week"]
    cost = _graphql_cost(before)

    if as_json:
        print(json.dumps({"url": p["url"], "current": current, "added": added, "started": started,
                          "stopped": stopped, "lane_changed": lane_changed,
                          "focus_filled": focus_filled, "stale_in_progress": stale_cards,
                          "unplanned": unplanned, "new_since_monday": new_since,
                          "closed_since_monday": closed_since_monday, "done_this_week": done_this_week,
                          "marked_done": marked_done, "backfilled": backfilled,
                          "drained": drained, "drain_left": drain_left,
                          "week_field": week_action, "week_stamped": week_stamped, "week_left": week_left,
                          "week_skipped": len(week_skipped), "week_error": week_error,
                          "graphql_cost": cost, "config_warnings": warnings},
                         indent=2))
        return _finish_sync(failed_boards, week_error)
    for repo, title in current.items():
        print(f"current  {repo:26} {title}")
    print(f"{p['url']}\nadded {len(added)}: {' '.join(added) or '-'}")
    print(f"started {len(started)}: {' '.join(started) or '-'}")
    print(f"focus filled {len(focus_filled)}: {' '.join(focus_filled) or '-'}")
    print(f"stopped {len(stopped)}: {' '.join(stopped) or '-'}")
    print(f"lane changed {len(lane_changed)}: "
          f"{' '.join(c['key'] + ' ' + (c['from'] or '-') + '->' + c['to'] for c in lane_changed) or '-'}")
    for c in stale_cards:
        print(f"stale in progress: {c['key']} (last updated {c['updated']}) - "
              f"move the card back on {c['board']}")
    print(f"unplanned {len(unplanned)}: {' '.join(unplanned) or '-'}")
    print(f"new since {start} {len(new_since)}: {' '.join(new_since) or '-'}")
    print(f"closed since {start} {len(closed_since_monday)}: {' '.join(closed_since_monday) or '-'}")
    print(f"done this week {len(done_this_week)}: {' '.join(done_this_week) or '-'}")
    print(f"marked done {len(marked_done)}: {' '.join(marked_done) or '-'}")
    print(f"backfilled {len(backfilled)}: {' '.join(backfilled) or '-'}")
    left = f" ({drain_left} left for the next run)" if drain_left else ""
    print(f"drained {len(drained)}: {' '.join(drained) or '-'}{left}")
    left = f" ({week_left} left for the next run)" if week_left else ""
    print(f"week stamped {len(week_stamped)}: {' '.join(week_stamped) or '-'}{left}")
    print("graphql cost: " + (f"{cost} points" if cost is not None else "unknown"))
    for w in warnings:
        print(f"warning: {w}", file=sys.stderr)
    _finish_sync(failed_boards, week_error)


def _finish_sync(failed_boards, week_error):
    if failed_boards:
        print("weekly-focus: error: sync finished but could not read: "
              + ", ".join(failed_boards), file=sys.stderr)
    if week_error is not None:
        print(f"weekly-focus: error: week field: {week_error}", file=sys.stderr)
    if failed_boards or week_error is not None:
        sys.exit(1)


def set_focus(focus, keys):
    if focus not in FIELDS["Focus"] or not keys:
        print(f"usage: set <{'|'.join(FIELDS['Focus'])}> repo#N...  (got Focus={focus!r}, {keys})",
              file=sys.stderr)
        sys.exit(2)
    bad = [k for k in keys if not KEY_RE.match(k)]
    if bad:
        print(f"weekly-focus: bad issue key(s) {bad}: expected repo#N, e.g. app#12", file=sys.stderr)
        sys.exit(2)
    p = find_or_create_project()
    num, pid = p["number"], p["id"]
    fields = ensure_fields(num)
    have = board_items(num)
    ids = {}
    for key in keys:
        if key in have:
            ids[key] = have[key]["id"]
            set_opt(pid, ids[key], fields["Focus"], focus)
        else:
            repo, n = key.split("#")
            labels = [l["name"] for l in gh("issue", "view", n, "--repo", f"{OWNER}/{repo}",
                                              "--json", "labels")["labels"]]
            ids[key] = add(num, pid, fields, key, labels, focus)
        print(f"{focus}:", key)
    return ids


def pick(keys):
    set_focus("This week", keys)


def start(keys):
    if not keys:
        print("usage: start repo#N...", file=sys.stderr)
        sys.exit(2)
    ids = set_focus("This week", keys)
    p = find_or_create_project()
    num, pid = p["number"], p["id"]
    fields = ensure_fields(num)
    for key in keys:
        if "In Progress" in fields.get("Status", {}).get("opts", {}):
            set_opt(pid, ids[key], fields["Status"], "In Progress")
            print(f"In Progress: {key}")
        else:
            print(f"warning: board has no Status option 'In Progress' ({key})", file=sys.stderr)


def priority(labels):
    """1-4 from P1..P4 / "priority: pN" labels (lowest number wins), else None."""
    found = [int(m.group(1)) for l in labels
             if (m := re.match(r"^(?:priority:\s*)?p([1-4])(?!\d)", l.strip().lower()))]
    return min(found) if found else None


def focus_for(lane, labels, in_current):
    return "Next" if lane == SECURITY_LANE or (in_current and priority(labels) in (1, 2)) else "Later"


def show_items(p, issues=None):
    issues = open_issues() if issues is None else issues
    current = current_milestones({i["repo"] for i in issues.values()} - FROZEN)
    out = []
    for k, it in board_items(p["number"]).items():
        if it.get("status") == "Done" or k not in issues:
            continue
        repo, raw_ms = issues[k]["repo"], issues[k]["milestone"]
        frozen = repo in FROZEN
        focus = it.get("focus") or ""
        in_prog = it.get("status") == "In Progress"
        off = out_of_plan(repo, raw_ms, current)
        labels = issues[k]["labels"]
        out.append({
            "key": k, "repo": repo, "number": int(k.split("#")[1]), "url": issues[k].get("url", ""),
            "title": it.get("title", ""), "focus": focus, "lane": it.get("lane") or "",
            "status": it.get("status") or "", "milestone": raw_ms,
            "current_milestone": current.get(repo), "labels": labels, "priority": priority(labels),
            "in_current": issue_in_current(issues[k], current),
            "frozen": frozen, "in_progress": in_prog,
            "not_current": focus == "This week" and off and not frozen,
            "unplanned": in_prog and off,
        })
    return out


def show(as_json=False):
    p = find_or_create_project()
    issues = open_issues()
    items = show_items(p, issues)
    warnings = config_warnings(issues)
    if as_json:
        print(json.dumps({"url": p["url"], "week_start": week_start().isoformat(),
                          "schedule": SCHEDULE, "capacity": CAPACITY,
                          "lanes": [lane["name"] for lane in LANES], "default_lane": DEFAULT_LANE,
                          "config_warnings": warnings, "items": items}, indent=2))
        return
    order = {"This week": 0, "Next": 1, "Later": 2}
    for it in sorted(items, key=lambda r: (order.get(r["focus"], 3), r["lane"] or "-", r["key"])):
        flag = ""
        if it["not_current"]:
            flag += f"  <- not current ({it['current_milestone'] or 'none'})"
        if it["unplanned"]:
            flag += "  <- unplanned (in progress)"
        print(f"{it['focus'] or '-':10} {it['lane'] or '-':9} {it['key']:32} "
              f"{(it['milestone'] or '-')[:22]:22} {it['title'][:60]}{flag}")
    print(p["url"])
    for w in warnings:
        print(f"warning: {w}", file=sys.stderr)


COMMANDS = ("sync", "set", "pick", "start", "show", "init", "config", "ensure-week-field", "backfill-week")


def _week_since(cmd, args, today):
    if cmd == "ensure-week-field" and not args:
        return monday(today) - datetime.timedelta(weeks=1)
    if len(args) != 2 or args[0] != "--since":
        option = "[--since YYYY-MM-DD]" if cmd == "ensure-week-field" else "--since YYYY-MM-DD"
        print(f"usage: {cmd} {option} [--dry-run] [--json]", file=sys.stderr)
        sys.exit(2)
    try:
        since = datetime.date.fromisoformat(args[1])
        if since.isoformat() == args[1]:
            return since
    except ValueError:
        pass
    print(f"weekly-focus: expected --since YYYY-MM-DD, got {args[1]!r}", file=sys.stderr)
    sys.exit(2)


def ensure_week_field_cmd(since, today, dry_run, as_json):
    project = find_or_create_project(dry_run=dry_run) or {}
    field, action = ensure_week_field(project.get("number"), project.get("id"), since, today, dry_run)
    weeks = field["iterations"]
    first = weeks[0]["start"] if weeks else None
    last = weeks[-1]["start"] if weeks else None
    if as_json:
        print(json.dumps({"action": action, "id": field["id"], "first": first, "last": last,
                          "weeks": len(weeks)}))
    else:
        print(f"week field: {action} ({first or '-'} .. {last or '-'}, {len(weeks)} weeks)")


def backfill_week(since, dry_run=False, as_json=False):
    _skip_low_budget()
    since = monday(since)
    project = find_or_create_project(dry_run=dry_run) or {}
    num, pid = project.get("number"), project.get("id")
    field, action = ensure_week_field(num, pid, since, dry_run=dry_run)
    have = board_items(num) if num is not None else {}
    due, skipped = week_due(have, field, since)
    if dry_run:
        stamped, left = [], len(due)
    else:
        stamped, left = stamp_weeks(pid, field, have, due)
    if as_json:
        print(json.dumps({"action": action, "since": since.isoformat(), "due": [key for key, _ in due],
                          "stamped": stamped, "left": left, "skipped": skipped}))
    else:
        print(f"week field: {action}")
        print(f"due {len(due)}\nstamped {len(stamped)}\nleft {left}\nskipped {len(skipped)}")


def init_cmd(args):
    """init [--force] [--from FILE]: merge the payload into the config through lib/config.py."""
    force = "--force" in args
    rest = [a for a in args if a != "--force"]
    from_file = None
    if rest[:1] == ["--from"]:
        if len(rest) < 2:
            raise gbconfig.ConfigError("--from needs a file", "--from")
        from_file, rest = rest[1], rest[2:]
    if rest:
        raise gbconfig.ConfigError(f"unknown init argument(s): {' '.join(rest)}", "init")
    path = gbconfig.init_config(gbconfig.read_payload(from_file), require="plan_week", force=force)
    print(f"wrote {path}")


def main(argv):
    global CACHE_MODE
    args = [a for a in argv if a not in ("--json", "--no-cache", "--dry-run")]
    cmd = args[0] if args else "show"
    dry_run = "--dry-run" in argv
    if dry_run and cmd not in ("ensure-week-field", "backfill-week"):
        print("weekly-focus: --dry-run works only with ensure-week-field and backfill-week",
              file=sys.stderr)
        sys.exit(2)
    if argv[:1] and argv[0] in ("-h", "--help", "help"):
        print(__doc__)
        return
    as_json = "--json" in argv
    if "--no-cache" in argv:
        CACHE_MODE = "off"
    if cmd not in COMMANDS:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    if cmd == "init":
        init_cmd(args[1:])
        return
    if cmd in ("ensure-week-field", "backfill-week"):
        today = datetime.date.today()
        since = _week_since(cmd, args[1:], today)
    apply_config(gbconfig.load(require=("plan_week",)))
    if cmd == "config":
        print(json.dumps(CONFIG, indent=2))
        return

    def run():
        if cmd == "sync":
            sync(as_json)
        elif cmd == "set":
            set_focus(args[1] if len(args) > 1 else "", args[2:])
        elif cmd == "pick":
            pick(args[1:])
        elif cmd == "start":
            start(args[1:])
        elif cmd == "ensure-week-field":
            ensure_week_field_cmd(since, today, dry_run, as_json)
        elif cmd == "backfill-week":
            backfill_week(since, dry_run, as_json)
        else:
            show(as_json)
    _run_with_refetch(run)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except gbconfig.ConfigError as e:
        print(f"weekly-focus: error: {e}", file=sys.stderr)
        sys.exit(e.exit_code)
    except BoardSetupError as e:
        print(f"weekly-focus: error: {e}", file=sys.stderr)
        sys.exit(1)
    except (GhError, subprocess.SubprocessError, OSError, ValueError, KeyError) as e:
        print(f"weekly-focus: error: {' '.join(str(e).split()) or type(e).__name__}", file=sys.stderr)
        sys.exit(1)
