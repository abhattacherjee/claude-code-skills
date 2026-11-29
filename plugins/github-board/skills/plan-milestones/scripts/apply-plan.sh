#!/usr/bin/env bash
# apply-plan.sh — rename milestones, create targets, move issues, then close empty
# milestones. Renames and closes identify milestones in the original listing. Moves
# use the resulting titles and assign by REST number, even for closed milestones.
# Each move gets a rationale comment. closed_moves fix a closed issue without one.
#
# The rationale comment is not optional decoration. Six months later the milestone
# assignment is visible but the reasoning is not, and "why isn't this in the release?"
# gets re-litigated from scratch. The comment is where the decision survives.
#
# Validation script: set -euo pipefail.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: apply-plan.sh --plan FILE [--apply] [--repo OWNER/REPO]

Applies a milestone re-organisation plan. Dry-run by default — pass --apply to write.

Options:
  --plan FILE     Plan JSON (see shape below). Required.
  --apply         Actually perform the changes (default: dry-run)
  --repo O/R      Override the repo named in the plan
  -h, --help      This message

Plan shape:
  {
    "repo": "owner/repo",
    "rename_milestones": [
      {"number": 13, "new_title": "Fitness coach", "description": "Theme: ..."}
    ],
    "create_milestones": [
      {"title": "v3.7", "description": "Theme: ... (why these belong together)"}
    ],
    "moves": [
      {"issue": 337, "to": "v3.7", "rationale": "Why it does not fit the source theme."}
    ],
    "closed_moves": [
      {"issue": 181, "to": "v3.6"}
    ],
    "keep": [
      {"issue": 336, "note": "Why it stays (optional, not written anywhere)"}
    ],
    "close_milestones": [
      {"number": 11}, {"title": "Old backlog"}
    ]
  }

Every move REQUIRES a rationale of at least 10 characters, posted as a comment; the
script refuses the plan otherwise. closed_moves set the release milestone of a closed
issue: no rationale, no comment. The target may be a closed milestone.

Each of the six action keys takes a list of objects. The repo must be OWNER/REPO
with no . or .. part. Each moved issue needs a positive integer number and may
appear only once across moves and closed_moves. Each create needs a non-empty
string title. Each move target must exist or be created by the plan. An ambiguous
target, an unreadable milestone listing, or an open or unreadable closed_moves
issue causes the script to refuse the plan before any write.

Renames and closes each require exactly one positive integer number or non-empty
string title matching one milestone in the original listing (all states). Each list
may name a milestone only once. A rename needs a non-empty string new_title, a
string description, or both. Milestone titles and rename descriptions passed to
gh cannot contain NUL. Renames must leave unique titles. Rename the holder of a
desired title first. To swap titles, use an interim title in a separate plan.
Use numbers for plans you may retry, since each run resolves titles anew.

Renames run in list order, followed by creates, moves (including closed_moves),
then closes. Create and move targets use the titles after all renames. An existing
title skips creation. A move into a milestone being closed is refused. Every open
item in a closing milestone must move out via moves. An unreadable list refuses
the plan. A close also requires a fresh open_issues count of zero at apply time.

A failed rename stops all further writes. Other write failures are collected and
reported at the end. Already renamed and already closed milestones skip their PATCH.

Exit codes: 0 ok · 1 error, or any write failed ("completed with N failure(s): #11 #12")
            · 2 usage
USAGE
}

PLAN=""; APPLY=0; REPO_OVERRIDE=""
while [ $# -gt 0 ]; do
  case "$1" in
    # `shift 2` with one argument left fails under set -e: exit 1 and no message.
    --plan|--repo)
      [ $# -ge 2 ] || { echo "ERROR: $1 needs a value" >&2; usage >&2; exit 2; }
      if [ "$1" = "--plan" ]; then PLAN="$2"; else REPO_OVERRIDE="$2"; fi
      shift 2 ;;
    --apply) APPLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ -n "$PLAN" ] || { echo "ERROR: --plan is required" >&2; usage >&2; exit 2; }
[ -f "$PLAN" ] || { echo "ERROR: plan file not found: $PLAN" >&2; exit 1; }
command -v gh >/dev/null 2>&1 || { echo "ERROR: gh not found on PATH" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "ERROR: jq not found on PATH" >&2; exit 1; }
# Preflight and writes must read the same single plan, even if FILE is edited.
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ERRF="$WORK/gh.err"
if ! jq -ces 'if length == 1 then .[0] else error("expected one plan") end' "$PLAN" > "$WORK/plan.json"; then
  echo "ERROR: the plan must contain a single valid JSON object" >&2
  exit 1
fi
PLAN="$WORK/plan.json"

# --- validate the plan's shape before anything reads it ---------------------
# A list where an object belongs, or the other way round, used to crash a jq filter below
# (exit 5) instead of saying which key is wrong. Legacy keys accept null as absent.
SHAPE=$(jq -r '
  if type != "object" then "  the plan is a \(type), not an object"
  else
    [ ("moves", "closed_moves", "create_milestones", "keep", "rename_milestones", "close_milestones") as $k
      | .[$k] as $v
      | if (has($k) | not) or ($v == null and $k != "rename_milestones" and $k != "close_milestones") then empty
        elif ($v | type) != "array" then "  \($k) is a \($v | type), not a list"
        else ($v | to_entries[] | select((.value | type) != "object")
              | "  \($k)[\(.key)] is a \(.value | type), not an object")
        end ]
    | join("\n")
  end' "$PLAN")
if [ -n "$SHAPE" ]; then
  echo "ERROR: the plan has the wrong shape:" >&2
  printf '%s\n' "$SHAPE" >&2
  exit 1
fi

REPO="${REPO_OVERRIDE:-$(jq -r '.repo // empty' "$PLAN")}"
[ -n "$REPO" ] || { echo "ERROR: no repo in plan and --repo not given" >&2; exit 1; }

# The repo goes into REST paths: extra segments, or a `.` or `..` part, would send the
# calls below to another endpoint.
if ! printf '%s' "$REPO" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'; then
  echo "ERROR: repo must be OWNER/REPO, got: $REPO" >&2
  exit 1
fi
case "/$REPO/" in
  */./*|*/../*) echo "ERROR: repo must be OWNER/REPO with no . or .. part, got: $REPO" >&2; exit 1 ;;
esac

# --- validate before touching anything -------------------------------------
BAD=$(jq -r '[.moves // [] | .[] | select((.rationale // "") | tostring | length < 10)
              | "  #\(.issue) -> \(.to): missing or too-short rationale"] | join("\n")' "$PLAN")
if [ -n "$BAD" ]; then
  echo "ERROR: every move needs a real rationale (>=10 chars):" >&2
  printf '%s\n' "$BAD" >&2
  exit 1
fi

# The issue number goes into a REST path, so it must be a plain positive integer: "11/lock"
# would PATCH another endpoint. A target must be a non-empty title.
BAD=$(jq -r '
  [((.moves // []) + (.closed_moves // []))[]
   | select(((.issue | tostring | test("^[1-9][0-9]*$")) and ((.to | type) == "string")
             and ((.to // "") != "")) | not)
   | "  \(.issue // "(no issue)") -> \(.to // "(no target)")"] | join("\n")' "$PLAN")
if [ -n "$BAD" ]; then
  echo "ERROR: each move needs an issue number and a target milestone title:" >&2
  printf '%s\n' "$BAD" >&2
  exit 1
fi

BAD=$(jq -r '[.create_milestones // [] | to_entries[]
              | select((.value.title | type) != "string" or .value.title == "")
              | "  create_milestones[\(.key)]: \(.value.title // "(no title)")"] | join("\n")' "$PLAN")
if [ -n "$BAD" ]; then
  echo "ERROR: each create_milestones entry needs a non-empty string title:" >&2
  printf '%s\n' "$BAD" >&2
  exit 1
fi

# One issue in two entries has no single right answer; refuse rather than apply both.
DUP=$(jq -r '[((.moves // []) + (.closed_moves // []))[] | .issue | tostring]
             | group_by(.) | map(select(length > 1) | "#\(.[0])") | join(", ")' "$PLAN")
if [ -n "$DUP" ]; then
  echo "ERROR: issue(s) listed more than once across moves and closed_moves: $DUP" >&2
  exit 1
fi

# No --jq here: gh applies --jq to each page, so past 100 milestones it printed one array per
# page and `jq --argjson` below failed. `jq -s add` joins the pages whether gh merged them into
# one array or printed them back to back. A failed read stops the script: an empty list would
# report real milestones as unknown, or try to create them again. Empty output with exit 0 is
# not an empty list either (gh prints [] for that).
if ! MS_RAW=$(gh api "repos/$REPO/milestones?state=all&per_page=100" --paginate) || [ -z "$MS_RAW" ]; then
  echo "ERROR: could not list milestones for $REPO (see above); nothing was changed." >&2
  exit 1
fi
# Keep descriptions until the no-op check. Passing the unabridged listing as a
# command-line argument can exceed the OS argument size limit.
BEFORE=$(jq -cs 'if length > 0 and all(.[]; type == "array")
                  then add | map({title, number, state, description})
                  else error("expected milestone pages") end' <<< "$MS_RAW") || {
  echo "ERROR: could not read the milestone list for $REPO; nothing was changed." >&2
  exit 1
}

# Resolve *both* lists before simulating anything. A title freed and reused
# during this plan must still identify its original owner in these two lists.
MILESTONE_PLAN=$(jq -c --slurpfile plans "$PLAN" '
  def refuse: "ERROR: \(.)\n" | halt_error(1);
  def positive_number: type == "number" and (tostring | test("^[1-9][0-9]*$"));
  def nonempty_title: type == "string" and length > 0;
  def identified($entries; $key):
    . as $before |
    [$entries[] | . as $e |
     if has("number") == has("title") then
       "\($key): give exactly one of number or title" | refuse
     elif has("number") and (.number | positive_number | not) then
       "\($key): number must be a positive integer" | refuse
     elif has("title") and (.title | nonempty_title | not) then
       "\($key): title must be a non-empty string" | refuse
     elif has("title") and
          ((([$plans[0].create_milestones // [] | .[].title?]
             + [$plans[0].rename_milestones // [] | .[] | select(. != $e) | .new_title?])
            | index($e.title)) != null) then
       # After a partial apply, a re-run would bind this title to a different milestone.
       "\($key): title \"\($e.title)\" is also claimed by this plan; identify the milestone by number" | refuse
     else
       [$before[] | select(if $e | has("number") then .number == $e.number
                           else .title == $e.title end)]
     end |
     if length == 0 then "\($key): unknown milestone \($e.number // $e.title)" | refuse
     elif length > 1 then "\($key): ambiguous milestone \($e.number // $e.title)" | refuse
     else .[0] end |
     if (.number | positive_number | not) or (.title | nonempty_title | not)
        or (.state != "open" and .state != "closed") then
       "\($key): invalid milestone in listing: \(.)" | refuse
     else {ms: ., entry: $e} end] |
    (group_by(.ms.number) | map(select(length > 1)) | first) as $dup |
    if $dup then "\($key): milestone #\($dup[0].ms.number) listed more than once" | refuse
    else . end;

  $plans[0] as $p |
  identified($p.rename_milestones // []; "rename_milestones") as $renames |
  identified($p.close_milestones // []; "close_milestones") as $closes |
  reduce $renames[] as $r ({milestones: map({title, number, state}), renames: []};
    $r.entry as $e | $r.ms as $ms |
    if ($e | has("new_title") or has("description") | not) then
      "rename #\($ms.number) needs new_title and/or description" | refuse
    elif ($e | has("new_title")) and ($e.new_title | nonempty_title | not) then
      "rename #\($ms.number): new_title must be a non-empty string" | refuse
    elif ($e | has("description")) and ($e.description | type != "string") then
      "rename #\($ms.number): description must be a string" | refuse
    else . end |
    ($e.new_title // $ms.title) as $title |
    (first(.milestones[] | select(.title == $e.new_title and .number != $ms.number)) // null) as $holder |
    if $holder then
      "rename \($ms.title) -> \($title): \($title) is still held by #\($holder.number); rename it first. For a swap, use an interim title in a separate plan." | refuse
    else
      (.milestones[] | select(.number == $ms.number)).title = $title |
      .renames += [{number: $ms.number, old_title: $ms.title, title: $title, description: $e.description,
                    noop: ($title == $ms.title and (($e | has("description") | not)
                                                    or $ms.description == $e.description))}]
    end) |
  .closes = [$closes[].ms.number as $n | .milestones[] | select(.number == $n)] |
  # NUL cannot occur in a gh argument. Truncating a move target here could
  # direct it into a milestone that passed the close check under another title.
  if (.renames != [] or .closes != []) and
     any((.renames[].title, (.renames[] | .description // ""), .closes[].title,
          $p.create_milestones[]?.title, $p.moves[]?.to, $p.closed_moves[]?.to);
         index("\u0000") != null) then
    "milestone titles and rename descriptions passed to gh cannot contain NUL" | refuse
  else . end
' <<< "$BEFORE") || exit 1
EXISTING=$(jq -c '.milestones' <<< "$MILESTONE_PLAN")
TOTAL_RENAMES=$(jq '.renames | length' <<< "$MILESTONE_PLAN")
RENAMES=$(jq -c '.renames[] | select(.noop | not)' <<< "$MILESTONE_PLAN")
CLOSING_TITLES=$(jq -c '[.closes[].title]' <<< "$MILESTONE_PLAN")
OPEN_CLOSES=$(jq -c '.closes[] | select(.state == "open")' <<< "$MILESTONE_PLAN")
UNKNOWN=$(jq -r --argjson have "$EXISTING" '
  ([.create_milestones // [] | .[].title]) as $new | [$have[].title] as $titles |
  [(.moves // []) + (.closed_moves // []) | .[].to] | unique
  | map(select((. as $t | $titles | index($t)) == null and (. as $t | $new | index($t)) == null))
  | map(@json) | join(", ")' "$PLAN")
if [ -n "$UNKNOWN" ]; then
  echo "ERROR: move targets that neither exist nor are being created: $UNKNOWN" >&2
  echo "       add them to create_milestones, or fix the title (titles are case-sensitive)." >&2
  exit 1
fi
# Resolve by exact title. GitHub rejects duplicate titles, so two milestones with one title
# should not exist; if they do (or one has no number), refuse instead of picking one.
AMBIGUOUS=$(jq -r --argjson have "$EXISTING" '
  [(.moves // []) + (.closed_moves // []) | .[].to] | unique
  | map(. as $t | [$have[] | select(.title == $t)] as $m
        | select(($m | length) > 1 or (($m | length) == 1 and ($m[0].number | type) != "number"))
        | if ($m | length) > 1 then "\($t) (\($m | map("#\(.number) \(.state)") | join(", ")))"
          else "\($t) (no number in the milestone list)" end)
  | join("; ")' "$PLAN")
if [ -n "$AMBIGUOUS" ]; then
  echo "ERROR: ambiguous move target(s), so no single milestone number: $AMBIGUOUS" >&2
  echo "       rename one of the milestones, then re-run." >&2
  exit 1
fi

if [ "$TOTAL_RENAMES" -gt 0 ]; then
  DUP=$(jq -r 'group_by(.title)[] | select(length > 1) | .[0].title | @json' <<< "$EXISTING")
  if [ -n "$DUP" ]; then
    echo "ERROR: duplicate milestone titles after renames: $DUP" >&2
    exit 1
  fi
fi

if [ "$CLOSING_TITLES" != '[]' ]; then
  INTO_CLOSE=$(jq -r --argjson titles "$CLOSING_TITLES" '
    (.moves // [])[] |
    select(.to as $t | $titles | index($t)) | "#\(.issue) -> \(.to)"' "$PLAN")
  if [ -n "$INTO_CLOSE" ]; then
    echo "ERROR: move targets a milestone being closed: $INTO_CLOSE" >&2
    exit 1
  fi

  # With moves into any closing milestone ruled out, every matched move goes
  # elsewhere. A closed_moves entry into a closing milestone is fine: its issue is closed
  # (checked below), so it never blocks the close. closed_moves cannot account for an
  # item on the open issues list.
  MOVED=$(jq -c '[.moves[]?.issue | tostring]' "$PLAN")
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    num=$(jq -r '.number' <<< "$row")
    if ! items=$(gh api "repos/$REPO/issues?milestone=$num&state=open&per_page=100" --paginate --jq '.[].number'); then
      echo "ERROR: could not list open issues for milestone #$num; nothing was changed." >&2
      exit 1
    fi
    [ -n "$items" ] || continue
    left=$(jq -Rnr --argjson moved "$MOVED" '
      [inputs | select(. as $n | $moved | index($n) == null) | "#\(.)"] | join(" ")' <<< "$items")
    if [ -n "$left" ]; then
      echo "ERROR: milestone #$num still has open issues: $left" >&2
      exit 1
    fi
  done <<< "$OPEN_CLOSES"
fi

# closed_moves skip the rationale comment, so they are for closed issues only. Read each
# issue's state now, before any write; an unreadable state is not "closed".
# Captured first: a jq failure inside `for ... in $(...)` would run zero checks silently.
CLOSED_ISSUES=$(jq -r '.closed_moves // [] | .[].issue | tostring' "$PLAN")
OPEN=""; UNREAD=""
for num in $CLOSED_ISSUES; do
  if ! ST=$(gh api "repos/$REPO/issues/$num" --jq .state 2>"$ERRF"); then
    UNREAD="$UNREAD
  #$num: $(tr '\n' ' ' < "$ERRF")"
  elif [ "$ST" != "closed" ]; then
    OPEN="$OPEN #$num"
  fi
done
if [ -n "$UNREAD" ]; then
  echo "ERROR: could not read the state of these closed_moves issues; nothing was changed:$UNREAD" >&2
  exit 1
fi
if [ -n "$OPEN" ]; then
  echo "ERROR: closed_moves are for closed issues, and these are open:$OPEN" >&2
  echo "       put an open issue in moves, with a rationale." >&2
  exit 1
fi

# --- report ----------------------------------------------------------------
echo "repo: $REPO"
[ "$APPLY" -eq 1 ] && echo "mode: APPLY" || echo "mode: DRY-RUN (pass --apply to write)"
echo

jq -r '.renames[] | "RENAME milestone #\(.number) \(.old_title)" +
  if .noop then ": already renamed"
  else " -> \(.title)" + (if .description != null then " (description)" else "" end) end' <<< "$MILESTONE_PLAN"
jq -r --argjson have "$EXISTING" '
  def closed($t): if ([$have[] | select(.title == $t and .state == "closed")] | length) > 0
                  then " [closed milestone]" else "" end;
  ((.create_milestones // [])
   | map(.title as $t | [$have[] | select(.title == $t)][0] as $e
         | if $e then "CREATE milestone \($t): EXISTS (\($e.state)), will not create"
           else "CREATE milestone \($t)" end)
   | join("\n")) as $c |
  ((.moves // []) | map("MOVE   #\(.issue) -> \(.to)\(closed(.to))") | join("\n")) as $m |
  ((.closed_moves // []) | map("FIX    #\(.issue) -> \(.to)\(closed(.to))  (closed_moves: no comment)")
   | join("\n")) as $f |
  ((.keep // []) | map("KEEP   #\(.issue)") | join("\n")) as $k |
  ($c, $m, $f, $k) | select(. != "")' "$PLAN"
jq -r '.closes[] | "CLOSE  milestone #\(.number) \(.title)" +
  if .state == "closed" then ": already closed" else "" end' <<< "$MILESTONE_PLAN"
echo

if [ "$APPLY" -eq 0 ]; then
  echo "(nothing written)"
  exit 0
fi

# title -> number for every milestone, plus each one created below.
MS_MAP=$(printf '%s' "$EXISTING" | jq -c 'map({key: .title, value: .number}) | from_entries')
FAILED=0
FAILED_LIST=""
fail() { FAILED=$((FAILED + 1)); FAILED_LIST="$FAILED_LIST $1"; }

# Preserve the existing argument handling for legacy plans. With milestone edits,
# gh must receive the exact string used in the simulation, including trailing newlines.
read_field() {
  if [ "$TOTAL_RENAMES" = 0 ] && [ "$CLOSING_TITLES" = '[]' ]; then
    REPLY=$(jq -r "$1" <<< "$row")
  else
    IFS= read -r -d '' REPLY < <(jq -j "$1"', "\u0000"' <<< "$row")
  fi
}

# --- rename milestones -----------------------------------------------------
applied=0
while IFS= read -r row; do
  [ -n "$row" ] || continue
  num=$(jq -r '.number' <<< "$row")
  read_field '.title'
  title=$REPLY
  fields=(-f title="$title")
  has_desc=$(jq '.description != null' <<< "$row")
  if [ "$has_desc" = true ]; then
    read_field '.description'
    fields+=(-f description="$REPLY")
  fi
  # Remove only the newline gh appends to the returned title.
  if gh api -X PATCH "repos/$REPO/milestones/$num" "${fields[@]}" --jq .title >"$WORK/reply" 2>"$ERRF" &&
     jq -Rse --arg title "$title" 'rtrimstr("\n") == $title' "$WORK/reply" >/dev/null; then
    applied=$((applied + 1))
    echo "renamed milestone #$num: $title"
  else
    echo "milestone #$num: FAILED to rename to $title — $(cat "$ERRF") $(cat "$WORK/reply")" >&2
    echo "stopped after a failed rename ($applied of $TOTAL_RENAMES renames applied); nothing else was written" >&2
    exit 1
  fi
done <<< "$RENAMES"

# --- create milestones -----------------------------------------------------
# Rows are captured first, not read from a process substitution: a jq failure there would
# feed zero rows and read as "nothing to do".
CREATES=$(jq -c '.create_milestones // [] | .[]' "$PLAN")
while IFS= read -r row; do
  [ -n "$row" ] || continue
  read_field '.title'
  title=$REPLY
  desc=$(printf '%s' "$row" | jq -r '.description // ""')
  state=$(printf '%s' "$EXISTING" | jq -r --arg t "$title" '[.[] | select(.title == $t)][0].state // empty')
  if [ -n "$state" ]; then
    echo "milestone $title: EXISTS ($state), will not create"
    continue
  fi
  # stdout and stderr apart: a gh warning on stderr must not become part of the number.
  # The whole of stdout must be digits (a newline is not one).
  if OUT=$(gh api "repos/$REPO/milestones" -X POST \
             -f title="$title" -f state="open" -f description="$desc" --jq '.number' 2>"$ERRF"); then
    case "$OUT" in
      ''|*[!0-9]*)
        echo "milestone $title: FAILED to create — unexpected reply: $(printf '%s' "$OUT" | tr '\n' ' ') $(tr '\n' ' ' < "$ERRF")" >&2
        fail "milestone:$title" ;;
      *)
        MS_MAP=$(printf '%s' "$MS_MAP" | jq -c --arg t "$title" --argjson n "$OUT" '. + {($t): $n}')
        echo "created milestone #$OUT: $title" ;;
    esac
  else
    echo "milestone $title: FAILED to create — $(tr '\n' ' ' < "$ERRF") $(printf '%s' "$OUT" | tr '\n' ' ')" >&2
    fail "milestone:$title"
  fi
done <<< "$CREATES"

# --- move (+ comment for moves) --------------------------------------------
# Each row is one JSON object, so a rationale keeps its newlines and tabs. (@tsv wrote them
# as the two characters \n and \t, and the comment showed the backslash.)
ROWS=$(jq -c '((.moves // []) | map(. + {kind: "move"}))
              + ((.closed_moves // []) | map(. + {kind: "closed"})) | .[]' "$PLAN")
while IFS= read -r row; do
  [ -n "$row" ] || continue
  num=$(printf '%s' "$row" | jq -r '.issue | tostring')
  read_field '.to'
  target=$REPLY
  kind=$(printf '%s' "$row" | jq -r '.kind')
  msnum=$(printf '%s' "$MS_MAP" | jq -r --arg t "$target" '.[$t] // empty')
  if [ -z "$msnum" ]; then
    echo "  #$num -> $target: FAILED — milestone $target was not created (see above)" >&2
    fail "#$num"
    continue
  elif ! [[ "$msnum" =~ ^[0-9]+$ ]]; then
    echo "  #$num -> $target: FAILED — milestone $target has a number that is not numeric ($msnum)" >&2
    fail "#$num"
    continue
  fi
  # Unlike `gh issue edit --milestone`, REST by number can assign a closed milestone.
  # The reply's milestone number must be the one sent. On an HTTP error gh prints the
  # response body on stdout (a 422 carries its errors[] there), so keep both streams.
  if GOT=$(gh api -X PATCH "repos/$REPO/issues/$num" -F milestone="$msnum" --jq '.milestone.number' 2>"$ERRF"); then
    if [ "$GOT" != "$msnum" ]; then
      echo "  #$num -> $target: FAILED — GitHub reports milestone '$(printf '%s' "$GOT" | tr '\n' ' ')', not $msnum" >&2
      fail "#$num"
      continue
    fi
  else
    echo "  #$num -> $target: FAILED to set milestone — $(tr '\n' ' ' < "$ERRF") $(printf '%s' "$GOT" | tr '\n' ' ')" >&2
    fail "#$num"
    continue
  fi
  if [ "$kind" = "closed" ]; then
    # closed_moves fix a closed issue's release milestone: no rationale, no comment.
    echo "  #$num -> $target (closed_moves: no comment)"
    continue
  fi
  rationale=$(printf '%s' "$row" | jq -r '.rationale')
  # A re-run must not post the same rationale twice.
  if gh issue view "$num" --repo "$REPO" --json comments 2>/dev/null \
      | jq -e --arg r "$rationale" 'def trim: gsub("^\\s+|\\s+$"; "");
                                    any(.comments[]?; (.body | trim) == ($r | trim))' >/dev/null 2>&1; then
    echo "  #$num -> $target (rationale already posted)"
    continue
  fi
  # Comment failure must not read as success: the move without its reason is the
  # exact half-state this script exists to prevent.
  if ! ERR=$(printf '%s' "$rationale" | gh issue comment "$num" --repo "$REPO" --body-file - 2>&1 >/dev/null); then
    echo "  #$num: milestone set to $target but RATIONALE COMMENT FAILED — add it by hand: $(printf '%s' "$ERR" | tr '\n' ' ')" >&2
    fail "#$num"
    continue
  fi
  echo "  #$num -> $target (rationale posted)"
done <<< "$ROWS"

# --- close milestones ------------------------------------------------------
# Recheck after moves. A failed move or new open issue can invalidate preflight.
while IFS= read -r row; do
  [ -n "$row" ] || continue
  num=$(jq -r '.number' <<< "$row")
  read_field '.title'
  title=$REPLY
  if ! OUT=$(gh api "repos/$REPO/milestones/$num" --jq .open_issues 2>"$ERRF") || [ "$OUT" != 0 ]; then
    echo "milestone #$num ($title): FAILED to close — expected open_issues=0, got '$OUT' $(cat "$ERRF")" >&2
    fail "milestone:$title"
    continue
  fi
  if ! OUT=$(gh api -X PATCH "repos/$REPO/milestones/$num" -f state=closed --jq .state 2>"$ERRF") || [ "$OUT" != closed ]; then
    echo "milestone #$num ($title): FAILED to close — expected closed, got '$OUT' $(cat "$ERRF")" >&2
    fail "milestone:$title"
    continue
  fi
  echo "closed milestone #$num: $title"
done <<< "$OPEN_CLOSES"

echo
if [ "$FAILED" -gt 0 ]; then
  echo "completed with $FAILED failure(s):$FAILED_LIST" >&2
  exit 1
fi
echo "done"
