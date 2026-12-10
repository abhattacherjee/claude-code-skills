#!/usr/bin/env python3
"""
synthesize.py — symmetric convergence of Claude↔Gemini adversarial review rounds.

Usage:
  synthesize.py --claude-findings FILE --gemini-findings FILE
                --gemini-verdicts FILE --claude-verdicts FILE
                [--adversary gemini|codex|claude-only] [--match] [--decisions FILE]
                [--md FILE] [--json FILE] [--guard-log FILE]
                [--guard-tiebreak [--tiebreak FILE]] [--help]

  --adversary-findings and --adversary-verdicts are the same flags as
  --gemini-findings and --gemini-verdicts. The adversary's verdict on a Claude
  finding is adversary_verdict; files that still say gemini_verdict are read
  too. --adversary sets killed_by, the default origin of the adversary's
  findings, and the labels in the report and the direction lines.

  --match first pairs findings at the same path and lowercase category within
  three lines. A match only labels the pair with raised_by_both=true and
  matched_with=<other id>; it never skips or overrides a judge. In this mode
  the verdict flags may be left out (both findings then stay unconfirmed),
  but a verdict path that is given must exist.

  --adversary claude-only is for the degraded no-adversary path: pass
  {"findings":[]} for --adversary-findings and {"verdicts":[]} for
  --adversary-verdicts and --claude-verdicts. Every Claude finding then comes
  out status=unconfirmed (nothing to confirm it), and report.json's
  summary.adversary is "claude-only", matching what `pr-audit.py record
  --adversary claude-only` expects.

Convergence rule (mechanical):
  A finding survives iff its author asserts it AND the opponent confirms it.
  No model adjudicates the other's findings — verdicts are looked up by id.

  Claude finding (origin=claude):
    adversary_verdict=confirm   -> status=survivor
    adversary_verdict=refute    -> status=rejected, killed_by=<adversary> (gemini by default)
    missing/none             -> status=unconfirmed

  Adversary finding (origin=<adversary>, gemini by default):
    claude_verdict=confirm   -> status=survivor
    claude_verdict=refute    -> status=rejected, killed_by=claude
    missing/none             -> status=unconfirmed

  --decisions FILE applies R3 tiebreak decisions after classification. Each id
  must match exactly one finding; survivor or rejected overrides its status,
  records decided_by=r3 and decision_reason, and preserves kill_reason as history.

  --guard-tiebreak queues non-minor R2 refutations when the judge's confirm-rate
  guard fired in this pass or in --guard-log. They stay unconfirmed until
  --tiebreak FILE supplies an Opus decision. This file has the same shape as
  --decisions and takes precedence for any id it decides.

Exit codes:
  0  Success
  1  Error (file not found, parse error, etc.)
  2  Usage error or guard log append failure (reports are still written)
  5  A verdicts file the judge got wrong. Either file has no top-level
     "verdicts" list; an entry is not an object or has no non-empty string id;
     an entry's id cannot be attached to any finding (one whose only match
     already has a verdict is a duplicate and only warns); or an entry has no
     confirm or refute under the key its direction reads (claude_verdict for
     Claude judging the adversary, adversary_verdict for the adversary judging
     Claude). stderr names what was expected and what was found. No report is
     written. Invalid R3 decision entries also exit 5. 3 and 4 are skipped:
     other review scripts use them.

  Every run first deletes any file at the --md and --json paths, so a failed run
  never leaves an older report there that looks like this run's. A path that is
  also an input is never deleted; on exit 0 it is overwritten by the report.
"""

import argparse
import json
import os
import re
import sys
from typing import Any, Collection, Optional

# ---------------------------------------------------------------------------
# Confirm-rate guard: detects rubber-stamping (all-confirm) and
# rubber-rejecting (all-refute) judge behaviour, both of which are low-signal.
# ---------------------------------------------------------------------------
RUBBER_STAMP_MIN_JUDGED = 5            # below this, near-unanimity isn't meaningful signal
RUBBER_STAMP_CONFIRM_RATE_HIGH = 0.95  # >= this confirm-rate looks like rubber-stamping (all-confirm)
RUBBER_STAMP_CONFIRM_RATE_LOW = 0.05   # <= this looks like rubber-rejecting (all-refute), equally low-signal


def compute_confirm_rate(verdict_map: dict, verdict_field: str) -> dict:
    """Return {confirmed, refuted, judged, confirm_rate, low_signal, unrecognized} for one judge direction.

    judged = confirmed + refuted (verdicts that are neither are ignored for the rate).
    unrecognized = verdicts whose verdict_field is neither "confirm" nor "refute".
    confirm_rate = confirmed/judged (0.0 when judged==0).
    low_signal fires only with a meaningful sample AND near-unanimity in EITHER direction.
    """
    confirmed = sum(
        1 for v in verdict_map.values()
        if v.get(verdict_field) == "confirm"
    )
    refuted = sum(
        1 for v in verdict_map.values()
        if v.get(verdict_field) == "refute"
    )
    unrecognized = sum(
        1 for v in verdict_map.values()
        if v.get(verdict_field) not in ("confirm", "refute")
    )
    judged = confirmed + refuted
    confirm_rate = confirmed / judged if judged else 0.0
    low_signal = (
        judged >= RUBBER_STAMP_MIN_JUDGED
        and (
            confirm_rate >= RUBBER_STAMP_CONFIRM_RATE_HIGH
            or confirm_rate <= RUBBER_STAMP_CONFIRM_RATE_LOW
        )
    )
    return {
        "confirmed": confirmed,
        "refuted": refuted,
        "judged": judged,
        "confirm_rate": confirm_rate,
        "low_signal": low_signal,
        "unrecognized": unrecognized,
    }


def count_unjudged(findings, verdict_map):
    """Findings with an id but no entry at all in the judge's verdict map -- what a
    partial judge run (missing or unknown ids silently dropped, not defaulted)
    never answered. Distinct from "unrecognized" (an entry exists, its verdict
    value doesn't parse)."""
    return sum(1 for f in findings if f.get("id") and f["id"] not in verdict_map)


UNRECOGNIZED_EXIT = 5
# Keys a verdict entry carries besides the verdict itself.
NON_VERDICT_KEYS = {"id", "reason", "confidence"}


def describe_unrecognized(verdict_map: dict, verdict_field: str) -> dict[str, list[str]]:
    """Group the verdicts with no confirm/refute under verdict_field by what they hold
    instead: "value 'reject'", "key 'verdict'" or "no verdict key". Maps each to the
    finding ids, sorted."""
    found: dict[str, list[str]] = {}
    for fid, v in verdict_map.items():
        value = v.get(verdict_field)
        if value in ("confirm", "refute"):
            continue
        if verdict_field in v:
            what = f"value {value!r}"
        else:
            others = sorted(k for k in v if k not in NON_VERDICT_KEYS)
            if not others:
                what = "no verdict key"
            else:
                what = ("key " if len(others) == 1 else "keys ") + ", ".join(repr(k) for k in others)
        found.setdefault(what, []).append(fid)
    return {what: sorted(ids) for what, ids in found.items()}


def clear_outputs(args: argparse.Namespace) -> None:
    """Delete any file at the --md / --json paths, so a run that fails leaves no
    report behind that looks like its own. A path that is also an input is kept."""
    inputs = {os.path.realpath(p) for p in (args.claude_findings, args.gemini_findings,
                                            args.gemini_verdicts, args.claude_verdicts,
                                            args.decisions, args.tiebreak) if p}
    for path in (args.md, args.json_out):
        if path and os.path.realpath(path) not in inputs and os.path.lexists(path):
            os.remove(path)


def _kind(value: Any) -> str:
    """How a JSON value reads in an error message."""
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "a boolean"
    if isinstance(value, (int, float)):
        return "a number"
    return {str: "a string", list: "a list", dict: "an object"}.get(type(value), type(value).__name__)


def _keys(d: dict) -> str:
    keys = sorted(map(str, d))
    if not keys:
        return "no keys"
    return ("key " if len(keys) == 1 else "keys ") + ", ".join(repr(k) for k in keys)


def verdict_shape_errors(raw: dict, label: str, path: str) -> list[str]:
    """Errors for a verdicts file that is not {"verdicts":[{"id": "<non-empty string>", ...}]}.
    Each one would otherwise drop verdicts without a word and exit 0 (PR #218 review)."""
    where = f"{label} ({path})"
    if not isinstance(raw.get("verdicts"), list):
        found = (f"'verdicts' holding {_kind(raw['verdicts'])}" if "verdicts" in raw
                 else _keys(raw))
        return [f"{where}: expected top-level key 'verdicts' holding a list (found {found})"]
    errors = []
    for i, v in enumerate(raw["verdicts"]):
        if not isinstance(v, dict):
            errors.append(f"{where}: entry {i} is not an object (found {_kind(v)})")
        elif not (isinstance(v.get("id"), str) and v["id"].strip()):
            found = f"'id' holding {_kind(v['id'])}" if "id" in v else _keys(v)
            errors.append(f"{where}: entry {i} has no usable 'id' (found {found})")
    return errors


def stop_on_bad_verdicts(errors: list[str]) -> None:
    """Print each error and exit 5 with no report written."""
    if not errors:
        return
    for msg in errors:
        print(f"[synthesize] ERROR: {msg}", file=sys.stderr)
    print("[synthesize] ERROR: no report written. Rename a wrong key, or ask the judge that "
          "wrote the file to answer again; never set a verdict value yourself.", file=sys.stderr)
    sys.exit(UNRECOGNIZED_EXIT)


def validate_decisions(raw: Any, findings: list[dict], label: str) -> dict[str, tuple[dict, dict]]:
    """Resolve each decision to exactly one finding before applying any of them."""
    if not isinstance(raw, dict) or not isinstance(raw.get("decisions"), list):
        stop_on_bad_verdicts([f"{label} id '<unknown>': expected an object with a 'decisions' list"])
    errors = []
    seen = set()
    pending = {}
    for i, decision in enumerate(raw["decisions"]):
        if not isinstance(decision, dict):
            errors.append(f"{label} id '<unknown>' at entry {i}: expected an object")
            continue
        fid = decision.get("id")
        where = f"{label} id {fid!r}"
        if not isinstance(fid, str) or not fid.strip():
            errors.append(f"{where}: expected a non-empty string id")
            continue
        if fid in seen:
            errors.append(f"{where}: decided more than once")
        seen.add(fid)
        matches = [f for f in findings if f.get("id") == fid]
        if len(matches) != 1:
            errors.append(f"{where}: matches {len(matches)} findings; expected exactly one")
        if decision.get("status") not in ("survivor", "rejected"):
            errors.append(f"{where}: expected status survivor or rejected")
        if not isinstance(decision.get("reason"), str):
            errors.append(f"{where}: expected a string reason")
        if len(matches) == 1:
            pending[fid] = (matches[0], decision)
    stop_on_bad_verdicts(errors)
    return pending


def apply_decisions(raw: Any, findings: list[dict], queued_ids: Collection[str] = (),
                    tiebreak_path: Optional[str] = None) -> int:
    """Apply one final R3 decision per id. Only Opus can resolve a guard referral."""
    pending = validate_decisions(raw, findings, "decisions")
    for fid in queued_ids:
        if pending.pop(fid, None) is not None:
            _warn(f"{fid} queued for the guard tiebreak; only --tiebreak can decide it")
    if tiebreak_path is not None:
        opus = load_json(tiebreak_path, "tiebreak")
        pending.update(validate_decisions(opus, findings, "tiebreak"))
    for fid, (finding, decision) in pending.items():
        if fid in queued_ids:
            finding["guard_tiebreak_outcome"] = decision["status"]
        finding["status"] = decision["status"]
        finding["decided_by"] = "r3"
        finding["decision_reason"] = decision["reason"]
        if decision["status"] == "survivor":
            finding["killed_by"] = None
        elif not finding.get("killed_by"):
            finding["killed_by"] = "r3"
    return len(pending)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Symmetric convergence of Claude↔Gemini adversarial review: "
            "a finding survives iff its author asserts it AND the opponent confirms it."
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""
Convergence rule (mechanical):
  Claude finding: adversary_verdict=confirm -> survivor
                  adversary_verdict=refute  -> rejected (killed_by=<adversary>, gemini by default)
                  missing/none           -> unconfirmed

  Adversary finding (gemini by default): claude_verdict=confirm -> survivor
                  claude_verdict=refute  -> rejected (killed_by=claude)
                  missing/none           -> unconfirmed

Exit codes:
  0  Success
  1  Error (file not found, parse error, etc.)
  2  Usage error or guard log append failure (reports are still written)
  5  Bad verdicts file (shape, id, or no confirm/refute under the expected key) or invalid R3 decisions; no report
""",
    )
    parser.add_argument("--claude-findings", required=True, metavar="FILE",
                        help="Claude R1 findings JSON (bare list OR {\"findings\":[...]})")
    parser.add_argument("--gemini-findings", "--adversary-findings", dest="gemini_findings",
                        required=True, metavar="FILE",
                        help="Adversary (Gemini or Codex) R1 findings JSON ({\"findings\":[...]} OR bare list)")
    parser.add_argument("--gemini-verdicts", "--adversary-verdicts", dest="gemini_verdicts",
                        metavar="FILE",
                        help="Adversary judging Claude: {\"verdicts\":[{\"id\",\"adversary_verdict\",\"reason\",\"confidence\"}]}")
    parser.add_argument("--adversary", choices=("gemini", "codex", "claude-only"), default="gemini",
                        help="the adversary model: sets killed_by, the default origin of its "
                             "findings, and the report labels (default: gemini). claude-only "
                             "is the degraded no-adversary path: pass empty findings/verdicts")
    parser.add_argument("--claude-verdicts", metavar="FILE",
                        help="Claude judging the adversary: {\"verdicts\":[{\"id\",\"claude_verdict\",\"reason\"}]}")
    parser.add_argument("--decisions", metavar="FILE",
                        help="R3 tiebreak decisions JSON")
    parser.add_argument("--match", action="store_true",
                        help="Only label nearby pairs as raised by both; never skip or override a judge")
    parser.add_argument("--md", metavar="FILE",
                        help="Write human-readable markdown report to this file")
    parser.add_argument("--json", metavar="FILE", dest="json_out",
                        help="Write full structured JSON to this file")
    parser.add_argument("--guard-log", metavar="FILE",
                        help="Append a JSON line for each confirm-rate guard that fires")
    parser.add_argument("--guard-tiebreak", action="store_true",
                        help="Queue non-minor R2 refutations for Opus if their judge's guard "
                             "fired in this run or in --guard-log")
    parser.add_argument("--tiebreak", metavar="FILE",
                        help="Opus decisions JSON for queued and defended findings "
                             "(same format as --decisions, requires --guard-tiebreak)")
    args = parser.parse_args()
    if args.tiebreak is not None and not args.guard_tiebreak:
        parser.error("--tiebreak requires --guard-tiebreak")
    if args.guard_log is not None:
        guard_path = os.path.realpath(args.guard_log)
        for path in (args.md, args.json_out):
            if not path:
                continue
            try:
                same_file = os.path.samefile(path, args.guard_log)
            except OSError:
                same_file = False
            if same_file or os.path.realpath(path) == guard_path:
                parser.error("--guard-log must use a different file from --md and --json")
    if not args.match:
        missing = [flag for flag, path in (
            ("--gemini-verdicts/--adversary-verdicts", args.gemini_verdicts),
            ("--claude-verdicts", args.claude_verdicts),
        ) if path is None]
        if missing:
            parser.error("the following arguments are required: " + ", ".join(missing))
    return args


def load_json(path: str, label: str) -> Any:
    try:
        with open(path) as f:
            return json.load(f)
    except FileNotFoundError:
        print(f"Error: {label} file not found: {path}", file=sys.stderr)
        sys.exit(1)
    except json.JSONDecodeError as e:
        print(f"Error: {label} is not valid JSON: {e}", file=sys.stderr)
        sys.exit(1)


def unwrap_findings(raw: Any, label: str) -> list[dict]:
    """Accept a bare list OR {"findings": [...]}. Exit 1 on invalid shape."""
    if isinstance(raw, dict) and isinstance(raw.get("findings"), list):
        raw = raw["findings"]
    if not isinstance(raw, list):
        print(
            f"Error: {label} must be a JSON array of findings "
            "(or an object with a 'findings' list)",
            file=sys.stderr,
        )
        sys.exit(1)
    return raw


def _slugify(text: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", (text or "").lower()).strip("-")


def _warn(msg: str) -> None:
    print(f"[synthesize] WARNING: {msg}", file=sys.stderr)


def read_guard_log(path: Optional[str]) -> tuple[set[str], bool]:
    """Return prior fired directions and whether the last line needs a newline."""
    directions = set()
    needs_newline = False
    if path is None:
        return directions, needs_newline
    try:
        with open(path, "rb") as log:
            for number, line in enumerate(log, 1):
                needs_newline = not line.endswith(b"\n")
                try:
                    record = json.loads(line)
                except (ValueError, RecursionError):
                    record = None
                if isinstance(record, dict) and isinstance(record.get("direction"), str):
                    directions.add(record["direction"])
                else:
                    _warn(f"guard log {path!r} line {number}: expected a JSON object "
                          "with a string 'direction'; skipping")
    except FileNotFoundError:
        pass
    except OSError as exc:
        sys.exit(f"Error: could not read guard log {path!r}: {exc}")
    return directions, needs_newline


def queue_guard_refutations(findings: list[dict], refutations: list[tuple[str, dict]],
                            fired: set[str]) -> list[dict]:
    # R1 files may contain annotations from a previous synthesis.
    for finding in findings:
        finding.pop("guard_tiebreak", None)
        finding.pop("guard_tiebreak_outcome", None)
    queue = []
    for direction, finding in refutations:
        if direction in fired and str(finding.get("severity")).strip().lower() != "minor":
            finding["guard_tiebreak"] = True
            finding["guard_tiebreak_outcome"] = "pending"
            finding["status"] = "unconfirmed"
            finding.pop("decided_by", None)
            finding.pop("decision_reason", None)
            queue.append(finding)
    return queue


def reconcile_verdict_map(verdicts: list[dict], findings: list[dict], verdict_field: str,
                          lost: Optional[list] = None) -> dict[str, dict]:
    """Map finding-id -> verdict, recovering verdicts whose 'id' is a slug or
    other non-canonical value instead of the orchestrator's C-NNN/G-NNN id.

    Matching is layered and conservative:
      1. exact finding-id,
      2. slugified-title equality (ambiguous title slugs are dropped),
      3. a single unambiguous file:line token in the verdict's reason.
    A candidate already claimed by another verdict is never overwritten, and the
    reason-location heuristic abstains when the reason points at more than one
    finding. Recovery is heuristic, so every recovery and every unrecoverable
    verdict is logged to stderr for audit. Returns a finding-id -> verdict dict;
    recovered verdicts are keyed by the resolved finding id. Every recovery and
    every unrecoverable verdict is logged to stderr for audit.

    When `lost` is a list, each verdict that could not be attached is appended to
    it as (id, why). A verdict whose slug and cited locations all point at one
    finding that already has a verdict is a duplicate, not lost: it is only
    logged, like a repeated exact id.
    """
    findings = [f for f in findings if f.get("id")]
    finding_ids = {f["id"] for f in findings}
    resolved = {}
    leftover = []
    for v in verdicts:
        vid = v.get("id")
        if not vid:
            continue
        if vid in finding_ids:
            if vid in resolved:
                _warn(f"duplicate verdict for finding id '{vid}'; keeping first "
                      f"({resolved[vid].get(verdict_field)!r}), ignoring later "
                      f"({v.get(verdict_field)!r})")
            else:
                resolved[vid] = v
        else:
            leftover.append(v)

    def build_index(key_fn):
        idx, ambiguous = {}, set()
        for f in findings:
            k = key_fn(f)
            if not k:
                continue
            if k in idx and idx[k] != f["id"]:
                ambiguous.add(k)
            else:
                idx[k] = f["id"]
        for k in ambiguous:
            idx.pop(k, None)
        return idx

    slug_index = build_index(lambda f: _slugify(f.get("title")))
    loc_index = build_index(
        lambda f: f"{f.get('path')}:{f.get('line')}"
        if f.get("path") and f.get("line") is not None else None
    )

    for v in leftover:
        vid = v["id"]
        candidates = set()
        slug_cand = slug_index.get(_slugify(vid))
        if slug_cand and slug_cand not in resolved:
            candidates.add(slug_cand)
        reason = v.get("reason", "") or ""
        loc_cands = {
            loc_index[tok]
            for tok in re.findall(r"[\w./-]+:\d+", reason)
            if tok in loc_index and loc_index[tok] not in resolved
        }
        if len(loc_cands) == 1:
            candidates.add(next(iter(loc_cands)))
        # A duplicate only when every signal points at one finding and it already has
        # a verdict; a reason that also cites unjudged findings is lost (Codex X-002).
        pointed = {loc_index[tok] for tok in re.findall(r"[\w./-]+:\d+", reason) if tok in loc_index}
        if slug_cand:
            pointed.add(slug_cand)
        claimed = len(pointed) == 1 and next(iter(pointed)) in resolved
        if len(candidates) == 1:
            target = next(iter(candidates))
            resolved[target] = v
            _warn(f"verdict id '{vid}' did not match any finding id; recovered "
                  f"(heuristic) -> '{target}' — verify this association")
        elif len(candidates) > 1:
            _warn(f"verdict id '{vid}' has conflicting recovery signals "
                  f"(slug and reason-location point to different findings: "
                  f"{sorted(candidates)}); abstaining — the targeted finding stays "
                  f"'unconfirmed' (its {verdict_field} is ignored)")
            if lost is not None:
                lost.append((vid, "conflicting recovery signals"))
        else:
            _warn(f"verdict id '{vid}' did not match any finding id and could not "
                  f"be recovered; the targeted finding stays 'unconfirmed' "
                  f"(its {verdict_field} is ignored)")
            if lost is not None and not claimed:
                why = ("its reason cites more than one finding" if len(loc_cands) > 1
                       else "matches no single finding")
                lost.append((vid, why))
    return resolved


def match_cross_findings(claude, adversary, window=3):
    """Pair nearby findings greedily in Claude id order, breaking ties by adversary id."""
    pairs = []
    used = set()
    for finding in sorted(claude, key=lambda f: f["id"]):
        fid = finding["id"]
        line = finding.get("line")
        category = finding.get("category")
        if (fid in used or type(line) is not int or not isinstance(category, str)
                or category != category.lower()):
            continue
        candidates = [f for f in adversary
                      if f["id"] not in used and f["id"] != fid
                      and f.get("path") == finding.get("path")
                      and type(f.get("line")) is int
                      and abs(line - f["line"]) <= window
                      and f.get("category") == category]
        if candidates:
            nearest = min(candidates, key=lambda f: (abs(line - f["line"]), f["id"]))
            pairs.append((fid, nearest["id"]))
            used.update((fid, nearest["id"]))
    return pairs


def classify_findings(
    claude_findings: list[dict],
    gemini_findings: list[dict],
    gemini_verdicts_raw: dict,
    claude_verdicts_raw: dict,
    adversary="gemini",
    lost_adversary: Optional[list] = None,
    lost_claude: Optional[list] = None,
    match=False,
    refutations: Optional[list[tuple[str, dict]]] = None,
) -> tuple[list[dict], dict[str, dict], dict[str, dict]]:
    """Apply symmetric convergence and return (findings, gemini_verdict_map, claude_verdict_map).

    The verdict maps are returned alongside the classified findings so callers can
    reuse them for the confirm-rate guard without a second reconcile call.
    When requested, collect R2 refutations in finding order with their judge direction.
    """

    pairs = match_cross_findings(claude_findings, gemini_findings) if match else []
    matched_with = {}
    for claude_id, adversary_id in pairs:
        matched_with[claude_id] = adversary_id
        matched_with[adversary_id] = claude_id

    # Build verdict lookup maps with slug/location fallback matching (bug #30).
    # gemini_verdict_map: Gemini's verdicts on Claude findings, keyed by the
    # resolved Claude finding id (C-NNN); reconcile recovers slug/location-keyed
    # verdicts back to that id.
    gemini_verdict_map: dict[str, dict] = reconcile_verdict_map(
        gemini_verdicts_raw.get("verdicts", []), claude_findings, "adversary_verdict", lost_adversary
    )
    # claude_verdict_map: Claude's verdicts on Gemini findings, keyed by the
    # resolved Gemini finding id (G-NNN); same recovery applies.
    claude_verdict_map: dict[str, dict] = reconcile_verdict_map(
        claude_verdicts_raw.get("verdicts", []), gemini_findings, "claude_verdict", lost_claude
    )

    classified: list[dict] = []

    # --- Process Claude findings ---
    for finding in claude_findings:
        f = dict(finding)
        if not f.get("id"):
            continue  # skip id-less entries defensively
        f.setdefault("origin", "claude")
        f.setdefault("killed_by", None)
        f.setdefault("kill_reason", None)
        f.setdefault("claude_verdict", None)
        f.setdefault("adversary_verdict", None)
        f.setdefault("status", None)

        fid = f["id"]
        g_verdict = gemini_verdict_map.get(fid)

        if g_verdict is None:
            f["adversary_verdict"] = None
            f["status"] = "unconfirmed"
        elif g_verdict.get("adversary_verdict") == "confirm":
            f["adversary_verdict"] = "confirm"
            f["status"] = "survivor"
        elif g_verdict.get("adversary_verdict") == "refute":
            f["adversary_verdict"] = "refute"
            f["status"] = "rejected"
            f["killed_by"] = adversary
            f["kill_reason"] = g_verdict.get("reason", "")
            if refutations is not None:
                refutations.append((f"{adversary}_on_claude", f))
        else:
            f["adversary_verdict"] = g_verdict.get("adversary_verdict")
            f["status"] = "unconfirmed"
        if g_verdict is not None:
            f["verdict_reason"] = g_verdict.get("reason", "") or ""

        classified.append(f)

    # --- Process Gemini findings ---
    for finding in gemini_findings:
        f = dict(finding)
        if not f.get("id"):
            continue  # skip id-less entries defensively
        f["origin"] = adversary
        f.setdefault("killed_by", None)
        f.setdefault("kill_reason", None)
        f.setdefault("claude_verdict", None)
        f.setdefault("adversary_verdict", None)
        f.setdefault("status", None)

        fid = f["id"]
        c_verdict = claude_verdict_map.get(fid)

        if c_verdict is None:
            f["claude_verdict"] = None
            f["status"] = "unconfirmed"
        elif c_verdict.get("claude_verdict") == "confirm":
            f["claude_verdict"] = "confirm"
            f["status"] = "survivor"
        elif c_verdict.get("claude_verdict") == "refute":
            f["claude_verdict"] = "refute"
            f["status"] = "rejected"
            f["killed_by"] = "claude"
            f["kill_reason"] = c_verdict.get("reason", "")
            if refutations is not None:
                refutations.append((f"claude_on_{adversary}", f))
        else:
            f["claude_verdict"] = c_verdict.get("claude_verdict")
            f["status"] = "unconfirmed"
        if c_verdict is not None:
            f["verdict_reason"] = c_verdict.get("reason", "") or ""

        classified.append(f)

    for f in classified:
        if f["id"] in matched_with:
            f["raised_by_both"] = True
            f["matched_with"] = matched_with[f["id"]]

    return classified, gemini_verdict_map, claude_verdict_map


ADVERSARY_LABEL = {"gemini": "Gemini", "codex": "Codex", "claude-only": "Claude-only"}
VERDICT_KEY = "adversary_verdict"
LEGACY_VERDICT_KEY = "gemini_verdict"


def upgrade_verdict_key(items):
    """Accept run files written before the rename: move gemini_verdict to adversary_verdict."""
    for item in items:
        if isinstance(item, dict) and LEGACY_VERDICT_KEY in item:
            value = item.pop(LEGACY_VERDICT_KEY)
            if item.get(VERDICT_KEY) is None:
                item[VERDICT_KEY] = value
    return items


SEVERITY_ORDER = {"critical": 0, "important": 1, "minor": 2}


def sort_findings(findings: list[dict]) -> list[dict]:
    return sorted(
        findings,
        key=lambda f: (SEVERITY_ORDER.get(str(f.get("severity", "minor")), 99), f.get("id", ""))
    )


def format_markdown(
    survivors: list[dict],
    unconfirmed: list[dict],
    rejected: list[dict],
    adversary="gemini",
    guard_queue: Optional[list[dict]] = None,
) -> str:
    def severity_label(finding):
        value = finding.get("severity", "unknown")
        if guard_queue is not None:
            value = str(value if value is not None else "").strip() or "unknown"
        return value.upper()

    lines: list[str] = []

    lines.append("# Adversarial PR Review — Synthesis Report")
    lines.append("")
    lines.append(
        f"Survivors: {len(survivors)} | "
        f"Unconfirmed: {len(unconfirmed)} | "
        f"Rejected: {len(rejected)}"
    )
    lines.append("")
    lines.append(
        "> Convergence rule: a finding survives iff its author asserts it AND "
        "the opponent confirms it."
    )
    lines.append("")

    # SURVIVORS
    lines.append("---")
    lines.append("")
    lines.append("## Confirmed Findings (Survivors)")
    lines.append("")
    if survivors:
        for f in sort_findings(survivors):
            category = f.get("category", "unknown")
            origin = f.get("origin", "unknown")
            path = f.get("path", "")
            line = f.get("line")
            loc = f"{path}:{line}" if line is not None else path
            match_label = (f"(raised by both, with {f['matched_with']}) "
                           if f.get("raised_by_both") else "")
            lines.append(
                f"### [{severity_label(f)}] {f.get('title', '(no title)')} {match_label}"
                f"`{category}` *(origin: {origin})*"
            )
            if loc:
                lines.append(f"**Location:** `{loc}`")
            lines.append("")
            lines.append(f.get("rationale", ""))
            # Optionally append confirmer's reason
            if origin == "claude":
                g_v = f.get("adversary_verdict")
                if g_v == "confirm":
                    lines.append("")
                    lines.append(f"> Confirmed by {ADVERSARY_LABEL[adversary]}.")
            else:
                c_v = f.get("claude_verdict")
                if c_v == "confirm":
                    lines.append("")
                    lines.append("> Confirmed by Claude.")
            if f.get("decided_by") == "r3":
                lines.append("")
                lines.append(f"> Upheld in R3: {f.get('decision_reason') or '(no reason given)'}")
            lines.append("")
    else:
        lines.append("_No findings confirmed by both models._")
        lines.append("")

    # UNCONFIRMED
    lines.append("---")
    lines.append("")
    lines.append("## Unconfirmed Findings (Single-Model Only)")
    lines.append("")
    lines.append(
        "> These findings were raised by one model but not confirmed (or not addressed) "
        "by the other. Review manually."
    )
    lines.append("")
    if unconfirmed:
        for f in sort_findings(unconfirmed):
            category = f.get("category", "unknown")
            origin = f.get("origin", "unknown")
            path = f.get("path", "")
            line = f.get("line")
            loc = f"{path}:{line}" if line is not None else path
            match_label = (f"(raised by both, with {f['matched_with']}) "
                           if f.get("raised_by_both") else "")
            lines.append(
                f"### [{severity_label(f)}] {f.get('title', '(no title)')} {match_label}"
                f"`{category}` *(origin: {origin})*"
            )
            if loc:
                lines.append(f"**Location:** `{loc}`")
            lines.append("")
            lines.append(f.get("rationale", ""))
            lines.append("")
    else:
        lines.append("_No unconfirmed findings._")
        lines.append("")

    if guard_queue:
        lines.extend(["---", "", "## Reached T3 through the confirm-rate guard", ""])
        for f in guard_queue:
            lines.append(f"- {f['id']} [{severity_label(f)}] {f.get('title', '(no title)')}: "
                         f"{f['guard_tiebreak_outcome']}")
        lines.append("")

    # REJECTED
    lines.append("---")
    lines.append("")
    lines.append("## Rejected Findings")
    lines.append("")
    lines.append("> Findings that were raised by one model but explicitly refuted by the other.")
    lines.append("")
    if rejected:
        for f in sort_findings(rejected):
            category = f.get("category", "unknown")
            origin = f.get("origin", "unknown")
            killed_by = f.get("killed_by", "unknown")
            kill_reason = f.get("kill_reason", "")
            path = f.get("path", "")
            line = f.get("line")
            loc = f"{path}:{line}" if line is not None else path
            match_label = (f"(raised by both, with {f['matched_with']}) "
                           if f.get("raised_by_both") else "")
            lines.append(
                f"### [{severity_label(f)}] {f.get('title', '(no title)')} {match_label}"
                f"`{category}` *(origin: {origin})*"
            )
            if loc:
                lines.append(f"**Location:** `{loc}`")
            lines.append(f"**Killed by:** {killed_by}")
            # A tiebreak decision replaces the R2 reason; the R2 one stays in report.json.
            if f.get("decided_by") == "r3":
                lines.append(f"**Decided in R3:** {f.get('decision_reason') or '(no reason given)'}")
            elif kill_reason:
                lines.append(f"**Reason:** {kill_reason}")
            lines.append("")
            lines.append(f.get("rationale", ""))
            lines.append("")
    else:
        lines.append("_No rejected findings._")
        lines.append("")

    return "\n".join(lines)


def main() -> None:
    args = parse_args()
    clear_outputs(args)

    claude_findings_raw = load_json(args.claude_findings, "claude-findings")
    gemini_findings_raw = load_json(args.gemini_findings, "gemini-findings")
    verdicts = []
    for path, label in ((args.gemini_verdicts, "gemini-verdicts"),
                        (args.claude_verdicts, "claude-verdicts")):
        if args.match and path is None:
            verdicts.append({"verdicts": []})
        else:
            verdicts.append(load_json(path, label))
    gemini_verdicts_raw, claude_verdicts_raw = verdicts

    # Unwrap / validate findings inputs (accept bare list or {"findings":[...]})
    claude_findings = unwrap_findings(claude_findings_raw, "claude-findings")
    gemini_findings = unwrap_findings(gemini_findings_raw, "gemini-findings")

    # Validate verdicts inputs must be dicts
    if not isinstance(gemini_verdicts_raw, dict):
        print(
            "Error: gemini-verdicts must be a JSON object with a 'verdicts' key",
            file=sys.stderr,
        )
        sys.exit(1)
    if not isinstance(claude_verdicts_raw, dict):
        print(
            "Error: claude-verdicts must be a JSON object with a 'verdicts' key",
            file=sys.stderr,
        )
        sys.exit(1)

    stop_on_bad_verdicts(
        verdict_shape_errors(gemini_verdicts_raw, "adversary-verdicts", args.gemini_verdicts)
        + verdict_shape_errors(claude_verdicts_raw, "claude-verdicts", args.claude_verdicts))

    upgrade_verdict_key(claude_findings)
    upgrade_verdict_key(gemini_findings)
    upgrade_verdict_key(gemini_verdicts_raw["verdicts"])
    adv = args.adversary
    lost_adversary: list = []
    lost_claude: list = []
    refutations: list[tuple[str, dict]] = []
    classified, gemini_verdict_map, claude_verdict_map = classify_findings(
        claude_findings, gemini_findings, gemini_verdicts_raw, claude_verdicts_raw, adv,
        lost_adversary, lost_claude, match=args.match,
        refutations=refutations if args.guard_tiebreak else None,
    )

    # Warn on id collisions across origins (both are preserved in the list)
    seen_ids: dict[str, str] = {}
    for f in classified:
        fid = f.get("id", "")
        origin = f.get("origin", "")
        if fid in seen_ids and seen_ids[fid] != origin:
            print(
                f"Warning: id '{fid}' appears in both claude and {adv} findings; "
                "both are preserved in output",
                file=sys.stderr,
            )
        seen_ids[fid] = origin

    # An unrecognized verdict, or one that cannot be attached to a finding, stops the
    # run (#189, PR #218 review). Counting it as unconfirmed gave a smaller survivor
    # count that looked valid.
    errors = []
    for direction, verdict_map, field, lost in (
        (f"{adv}_on_claude", gemini_verdict_map, VERDICT_KEY, lost_adversary),
        (f"claude_on_{adv}", claude_verdict_map, "claude_verdict", lost_claude),
    ):
        if lost:
            detail = ", ".join(f"'{vid}' ({why})" for vid, why in lost)
            errors.append(f"{direction}: {len(lost)} verdict(s) could not be attached to a "
                          f"finding: {detail}")
        found = describe_unrecognized(verdict_map, field)
        if found:
            count = sum(len(ids) for ids in found.values())
            detail = "; ".join(f"found {what} on {', '.join(ids)}" for what, ids in found.items())
            errors.append(f"{direction}: {count} verdict(s) have no confirm or refute under "
                          f"the expected key '{field}' ({detail})")
    stop_on_bad_verdicts(errors)

    gem_stats = compute_confirm_rate(gemini_verdict_map, VERDICT_KEY)
    cla_stats = compute_confirm_rate(claude_verdict_map, "claude_verdict")
    confirm_rate_guard = {
        direction: {
            "fired": stats["low_signal"],
            "confirm_rate": stats["confirm_rate"],
            "judged": stats["judged"],
        }
        for direction, stats in ((f"{adv}_on_claude", gem_stats), (f"claude_on_{adv}", cla_stats))
    }
    guard_queue = None
    log_needs_newline = False
    if args.guard_tiebreak:
        fired, log_needs_newline = read_guard_log(args.guard_log)
        fired.update(direction for direction, guard in confirm_rate_guard.items() if guard["fired"])
        guard_queue = queue_guard_refutations(classified, refutations, fired)

    decided = 0
    if args.decisions or args.tiebreak is not None:
        raw = load_json(args.decisions, "decisions") if args.decisions else {"decisions": []}
        decided = apply_decisions(raw, classified, {f["id"] for f in guard_queue or ()}, args.tiebreak)

    survivors = [f for f in classified if f.get("status") == "survivor"]
    unconfirmed = [f for f in classified if f.get("status") == "unconfirmed"]
    rejected = [f for f in classified if f.get("status") == "rejected"]

    # Print summary counts to stdout
    print(f"survivors={len(survivors)} unconfirmed={len(unconfirmed)} rejected={len(rejected)}")

    # Findings whose id got no verdict entry at all from the judge (as opposed to
    # one with an unrecognized value): what a partial judge run (Task 4: Codex's
    # validate_judge drops missing/unknown ids, exit 0) silently skipped. These
    # findings are never confirmed by the convergence rule above -- they stay
    # "unconfirmed" -- but that count must be visible, not just implied.
    gem_unjudged = count_unjudged(claude_findings, gemini_verdict_map)
    cla_unjudged = count_unjudged(gemini_findings, claude_verdict_map)

    print(
        f"{adv}_on_claude: confirmed={gem_stats['confirmed']} refuted={gem_stats['refuted']} "
        f"judged={gem_stats['judged']} confirm_rate={gem_stats['confirm_rate']:.3f} "
        f"low_signal={'true' if gem_stats['low_signal'] else 'false'} "
        f"unrecognized={gem_stats['unrecognized']} unjudged={gem_unjudged}"
    )
    print(
        f"claude_on_{adv}: confirmed={cla_stats['confirmed']} refuted={cla_stats['refuted']} "
        f"judged={cla_stats['judged']} confirm_rate={cla_stats['confirm_rate']:.3f} "
        f"low_signal={'true' if cla_stats['low_signal'] else 'false'} "
        f"unrecognized={cla_stats['unrecognized']} unjudged={cla_unjudged}"
    )

    # Warn loudly when low_signal fires (Fix E)
    if gem_stats["low_signal"]:
        _warn(
            f"confirm-rate guard FIRED ({adv}_on_claude): "
            f"confirm_rate={gem_stats['confirm_rate']:.3f} over {gem_stats['judged']} judged "
            "— judge may be rubber-stamping/rubber-rejecting; treat survivors with caution"
        )
    if cla_stats["low_signal"]:
        _warn(
            f"confirm-rate guard FIRED (claude_on_{adv}): "
            f"confirm_rate={cla_stats['confirm_rate']:.3f} over {cla_stats['judged']} judged "
            "— judge may be rubber-stamping/rubber-rejecting; treat survivors with caution"
        )

    if guard_queue is not None:
        queued = [f["id"] for f in guard_queue]
        pending = [f["id"] for f in guard_queue if f["guard_tiebreak_outcome"] == "pending"]
        ids = ", ".join(map(str, pending))
        suffix = f" ({ids})" if pending else ""
        print(f"guard_tiebreak: queued={len(queued)} pending={len(pending)}{suffix}")
        if pending:
            _warn(f"guard tiebreak pending for {ids}: run the T3 Opus tiebreak and pass --tiebreak")

    # Write JSON output
    if args.json_out:
        output = {
            "summary": {
                "survivors": len(survivors),
                "unconfirmed": len(unconfirmed),
                "rejected": len(rejected),
                "total": len(classified),
                "decided": decided,
                "adversary": adv,
                "unjudged": {f"{adv}_on_claude": gem_unjudged, f"claude_on_{adv}": cla_unjudged},
                "confirm_rate_guard": confirm_rate_guard,
            },
            "findings": classified,
        }
        if guard_queue is not None:
            output["summary"]["guard_tiebreak"] = {"queued": queued, "pending": pending}
        with open(args.json_out, "w") as f:
            json.dump(output, f, indent=2)

    # Write markdown output
    if args.md:
        md_content = format_markdown(survivors, unconfirmed, rejected, adv, guard_queue)
        with open(args.md, "w") as f:
            f.write(md_content)

    if args.guard_log is not None:
        records = [
            {"direction": direction, "confirm_rate": guard["confirm_rate"], "judged": guard["judged"]}
            for direction, guard in confirm_rate_guard.items()
            if guard["fired"]
        ]
        if records:
            try:
                with open(args.guard_log, "a", encoding="utf-8") as f:
                    if log_needs_newline:
                        f.write("\n")
                    for record in records:
                        f.write(json.dumps(record, sort_keys=True) + "\n")
            except OSError as exc:
                _warn(f"could not append to guard log {args.guard_log!r}: {exc}")
                sys.exit(2)


if __name__ == "__main__":
    main()
