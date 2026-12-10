#!/usr/bin/env python3
"""pr-audit.py — save one review round's model exchange on a PR as an audit trail.

Usage:
  pr-audit.py post   --pr N --record ROUND.json [--style summary|threads] [--repo OWNER/NAME] [--fallback-out FILE]
  pr-audit.py open-threads --pr N --record R1.json [--record R2.json ...] [--repo OWNER/NAME] [--max N]
  pr-audit.py local  --record ROUND.json --out FILE
  pr-audit.py record --report-json REPORT.json --run-id ID --skill SKILL --phase PHASE
                     --round K --adversary ADV --head-sha SHA [--prev-head-sha SHA]
                     --out ROUND.json
  pr-audit.py scope-prior --record FIX.json [--run-dir DIR] --out PRIOR.json
  pr-audit.py recheck --prior ROUND.json --rechecks MODEL_OUT.json --round K
                      [--adversary codex|gemini] [--run-dir DIR]
                      --head-sha SHA [--phase PHASE] [--gemini-sweep] --out ROUND.json

By default, `post --style summary` uses one COMMENT review per round for the
finding table, public rationales and events. An earlier round's listed marker
identifies rationales already posted in full. A rerun skips an identical
review or edits the same review in place.

`open-threads` reads one run's records in round order and opens threads for
findings still open at the end. It applies the same posting trust and pacing as
`post`, uses the last round's head, and caps the list at --max (default 10),
with the most severe findings first. A rerun skips threads already on the PR.

With `--style threads`, each postable finding with a path gets one thread. It
is inline when GitHub accepts the line, file-level when GitHub rejects it (HTTP 422) or there is no line,
and none when GitHub rejects both. Findings with no thread appear only in the
summary. Each later event is a reply in the finding's thread. Each round gets
one COMMENT review with a summary table; a long table is split over several
numbered reviews. Earlier threads and summaries are found by a hidden marker.
A rerun updates its own summary in place.

`post` spaces writes by PR_AUDIT_WRITE_GAP seconds (default 1, 0 disables the
gap). Processes share pacing and rate-limit deadlines through PR_AUDIT_STATE_DIR
(default ~/.cache/pr-audit). PR_AUDIT_RETRIES permits one spaced retry per run
(default 1, 0 disables it). The next rate limit stops writes and is reported.
GitHub's wait time takes precedence over back-off starting at
PR_AUDIT_BACKOFF_BASE seconds (300). PR_AUDIT_BACKOFF_CAP (600 seconds) caps
each computed back-off; a wait GitHub names (Retry-After or x-ratelimit-reset)
is used in full. PR_AUDIT_RETRY_BUDGET (360 seconds) limits total rate-limit waits per run.
PR_AUDIT_RUN_LIMIT (540 seconds, 0 for no limit) stops a run from starting or
waiting for a write that would pass it, so `post` reports before the Bash tool's
600 s cap. After any of these limits is reached, rerun later to post missing items.

`scope-prior` writes the model's prior from a phase2-fix record. Every fix in
that wave is in scope. With --run-dir, earlier round-N.json records show which
survivors and previously fixed findings still need verification. An accepted
`resolved` re-check verifies a finding. A later fix or a `missed` or `partly`
re-check clears that verification. Without --run-dir, all survivors stay in scope.
`recheck` applies the same rule to the full fix record and reports excluded IDs
in `out_of_scope`. A Gemini sweep carries every earlier finding.

`recheck` builds the record for an adversary re-check round: each in-scope
finding the adversary re-checked gets one recheck event by the adversary, and
its new findings are added unconfirmed. An in-scope finding the adversary did
not re-check is carried over unchanged with no events (its thread stays open),
and stderr reports `unchecked=<N> (<ids>)`; the exit is still 0, since the
record is valid, so the caller must read that count. With `--style threads`, a "resolved"
re-check by the adversary closes the thread if it has a nonblank reason. A "resolved"
re-check with an empty reason closes nothing and counts as unchecked. Stderr also
reports `no_reason=<N> (<ids>)`, the resolved re-checks with no reason.
By default `recheck` is Codex-only: only
`codex-review.sh --mode find --prior` re-checks earlier findings against
current source, so a prior round whose adversary is not `codex` (Gemini or
Claude-only) is refused (exit 2). Pass --gemini-sweep when Codex refused the
re-check (ADVERSARY_REFUSED). --rechecks is then `gemini-review.sh --mode find`
output for the fix range: every earlier finding (Codex's and Claude's) is
carried over unchanged with no events, so no thread closes, and Gemini's
findings are added with origin gemini. Their severity is mapped as in `record`
(an unknown spelling becomes important and is noted in the rationale).
With --adversary gemini, --rechecks is Gemini find output with prior_status values
that are either legacy status strings or objects with "status" and "reason" fields.
Gemini can close Gemini and Claude findings with a "resolved" re-check and a
nonblank reason. Codex can close Codex and Claude findings. Gemini never closes a
Codex finding: those stay open and are named on stderr. This cannot be combined with
--gemini-sweep.

When gh is missing, not logged in, or cannot read the PR, `post` says why on
stderr and exits 1. It writes the same content to a local markdown file only
when --fallback-out is given; otherwise it writes nothing. A gh call that
fails, or returns output that cannot be parsed, is a failed post.
If a `local` or `post` output is a symlink or non-regular file, the command
tries to save the trail under the same basename next to --record and exits 1.

Exit codes:
  0  the command succeeded
  1  the trail is incomplete: some posts failed, the command could not reach the PR,
     or the requested local path was refused
  2  usage error (including a bad PR_AUDIT_* setting), invalid record, invalid report,
     unreadable round history, or `record`/`scope-prior`/`recheck` could not write --out
  3  unexpected error (one line on stderr, no traceback); the trail may be partial
"""
import argparse
import fcntl
import json
import math
import os
import re
import subprocess
import sys
import time
from collections import Counter
from contextlib import ExitStack, contextmanager
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audit_record as ar  # noqa: E402
import safe_write  # noqa: E402

LOCAL_SUFFIX = ".adversarial-review.md"


class GhError(RuntimeError):
    def __init__(self, message, status=None, *, rate_limited=False, retry_after=None):
        super().__init__(message)
        self.status = status
        self.rate_limited = rate_limited
        self.retry_after = retry_after


def finite_number(value):
    try:
        number = float(value)
    except (TypeError, ValueError, OverflowError):
        return None
    return number if math.isfinite(number) else None


RUN_LIMIT_MESSAGE = "not attempted: run time limit reached"


def _error_items(errors):
    """(message, type) for each item of a response's `errors` list. An item is a string
    (a message) or an object; a field that is not a string reads as ""."""
    items = []
    for item in errors if isinstance(errors, list) else []:
        if isinstance(item, str):
            items.append((item, ""))
        elif isinstance(item, dict):
            text, kind = item.get("message"), item.get("type")
            items.append((text if isinstance(text, str) else "", kind if isinstance(kind, str) else ""))
    return items


def is_rate_limited(code, headers, body):
    """Decide from the parsed response alone. Only these exact signs count; free text
    elsewhere (stderr, a file path echoed in an error) never does."""
    try:
        parsed = json.loads(body)
    except (ValueError, RecursionError):
        parsed = None
    parsed = parsed if isinstance(parsed, dict) else {}
    message = parsed.get("message")
    message = message.strip().lower() if isinstance(message, str) else ""
    errors = _error_items(parsed.get("errors"))
    exhausted = headers.get("x-ratelimit-remaining") == "0"
    if code == 429:
        return True
    if code == 403:
        return (exhausted or "retry-after" in headers
                or any(p in message for p in ("secondary rate limit", "abuse detection",
                                              "submitted too quickly"))
                or message.startswith("api rate limit exceeded"))
    if code == 200:  # GraphQL reports a rate limit as HTTP 200 with an error body
        return exhausted or any(kind == "RATE_LIMITED" for _, kind in errors)
    if code == 422:
        return any(text.strip().lower() == "was submitted too quickly" for text, _ in errors)
    return False


def write_response(proc):
    parts = re.split(r"\r?\n\r?\n", proc.stdout, maxsplit=1)
    body = parts[-1]
    if proc.returncode == 0:
        return body

    lines = parts[0].splitlines() if len(parts) == 2 else []
    status = re.match(r"HTTP/\S+\s+(\d{3})\b", lines[0]) if lines else None
    if not status:
        status = re.search(r"\(HTTP (\d{3})\)", proc.stderr)
    code = int(status[1]) if status else None
    headers = {}
    for line in lines[1:]:
        name, sep, value = line.partition(":")
        if sep:
            headers[name.lower()] = value.strip()
    message = proc.stderr.strip() or f"gh exited {proc.returncode}"
    if is_rate_limited(code, headers, body):
        wait = finite_number(headers.get("retry-after"))
        if wait is None or wait < 0:
            reset = (finite_number(headers.get("x-ratelimit-reset"))
                     if headers.get("x-ratelimit-remaining") == "0" else None)
            wait = max(0.0, reset - time.time()) if reset is not None else None
        raise GhError(message, rate_limited=True, retry_after=wait)
    raise GhError(message, 422 if code == 422 else None)


def gh(args, payload=None):
    """Return gh's output, stripping HTTP headers for writes. A 422 status on
    GhError identifies a validation failure eligible for file-level fallback."""
    try:
        proc = subprocess.run(
            ["gh", *args], input=None if payload is None else json.dumps(payload),
            capture_output=True, text=True, timeout=60)
    except FileNotFoundError as exc:
        raise GhError("gh not found on PATH") from exc
    except subprocess.TimeoutExpired as exc:
        raise GhError("gh timed out after 60s") from exc
    if args[:2] == ["api", "-i"]:
        return write_response(proc)
    if proc.returncode != 0:
        err = proc.stderr.strip() or f"gh exited {proc.returncode}"
        raise GhError(err, 422 if "(HTTP 422)" in err else None)
    return proc.stdout


# What went wrong in a gh call that returned output. A bad response (invalid
# JSON, or JSON of the wrong shape) counts as a failed post, the same as GhError.
POST_ERRORS = (GhError, ValueError, KeyError, TypeError)


def gh_ready():
    """Return (ready, reason). ready is True when gh can read the account that will
    post; reason says why not. `gh api user` tests the token gh will actually use,
    on every gh version, and is not fooled by a logged-in account on another host."""
    try:
        proc = subprocess.run(["gh", "api", "user", "-q", ".login"], capture_output=True,
                              text=True, timeout=30)
    except FileNotFoundError:
        return False, "gh is not installed"
    except subprocess.TimeoutExpired:
        return False, "gh timed out checking the login"
    except OSError as exc:
        return False, f"gh could not run ({exc})"
    if proc.returncode != 0:
        err = " ".join(proc.stderr.split()) or f"gh exited {proc.returncode}"
        if "401" in err or "auth login" in err:
            return False, f"gh is not logged in ({err})"
        return False, f"gh could not check the login ({err})"
    if not proc.stdout.strip():
        return False, "gh returned no login"
    return True, ""


def load_record(path):
    try:
        with open(path, encoding="utf-8") as fh:
            rec = json.load(fh)
        ar.validate(rec)
    except (OSError, ValueError, TypeError, RecursionError) as exc:
        print(f"pr-audit: invalid record {path}: {exc}", file=sys.stderr)
        sys.exit(2)
    return rec


GITIGNORE_PATTERN = "*.adversarial-review.md"


def ensure_gitignored(out):
    """When out is a *.adversarial-review.md file inside a git repo, make sure the
    pattern is in that repo's root .gitignore. No-op outside a git repo, or when
    out doesn't end with the local-fallback suffix. The deep skill writes local files
    without going through sink.sh's own gitignore step, so this covers that path."""
    if not str(out).endswith(LOCAL_SUFFIX):
        return
    folder = Path(out).parent
    try:
        proc = subprocess.run(["git", "-C", str(folder), "rev-parse", "--show-toplevel"],
                              capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as exc:
        print(f"pr-audit: could not run git ({exc}); not updating .gitignore", file=sys.stderr)
        return
    if proc.returncode != 0:
        print(f"pr-audit: {folder} is not in a git repo; not updating .gitignore", file=sys.stderr)
        return
    gitignore = Path(proc.stdout.strip()) / ".gitignore"
    try:
        try:
            existing = safe_write.read_text(gitignore)
        except FileNotFoundError:
            existing = ""
        if GITIGNORE_PATTERN in existing.splitlines():
            return
        prefix = "\n" if existing and not existing.endswith("\n") else ""
        safe_write.write_text(gitignore, prefix + GITIGNORE_PATTERN + "\n", append=True)
    except (OSError, UnicodeError) as exc:
        print(f"pr-audit: could not update {gitignore}: {exc}", file=sys.stderr)
        return
    print(f"pr-audit: added '{GITIGNORE_PATTERN}' to {gitignore}")


def write_local(rec, out, record_path):
    """Return redaction counts on normal delivery, or None on refusal."""
    text, counts = ar.markdown(rec)
    trail = "\n" + text + "\n"
    try:
        safe_write.write_text(out, trail, append=True)
    except safe_write.UnsafePath as exc:
        print(f"pr-audit: {exc}", file=sys.stderr)
        basename = Path(out).name
        if not basename:
            print("pr-audit: cannot save the audit trail next to --record without a basename.",
                  file=sys.stderr)
            return None
        record_path = Path(record_path)
        backup = record_path.with_name(basename)
        if backup == record_path:
            print(f"pr-audit: cannot save the audit trail to {backup}: it is the input record.",
                  file=sys.stderr)
            return None
        try:
            safe_write.write_text(backup, trail, append=True)
        except OSError as exc:
            print(f"pr-audit: could not save the audit trail to {backup}: {exc}", file=sys.stderr)
        else:
            print(f"pr-audit: saved the audit trail to {backup} instead.", file=sys.stderr)
        return None
    ensure_gitignored(out)
    return counts


def write_record(rec, out):
    """Write a built record to --out. On failure say why and return False; the
    caller exits 2, since no usable record was made."""
    try:
        safe_write.write_text(out, json.dumps(rec, indent=2))
    except OSError as exc:
        print(f"pr-audit: cannot write --out {out}: {exc}", file=sys.stderr)
        return False
    return True


def default_local_out():
    def git(*args):
        try:
            return subprocess.run(["git", *args], capture_output=True, text=True,
                                  timeout=10).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            return ""
    root = git("rev-parse", "--show-toplevel") or "."
    branch = (git("rev-parse", "--abbrev-ref", "HEAD") or "unknown-branch").replace("/", "-")
    return str(Path(root) / f"{branch}{LOCAL_SUFFIX}")


def cmd_local(args):
    rec = load_record(args.record)
    counts = write_local(rec, args.out, args.record)
    if counts is None:
        return 1
    print(f"pr-audit: wrote round {rec['round']} to {args.out} "
          f"(redacted {sum(counts.values())})")
    return 0


def local_fallback_or_note(rec, reason, args):
    """The post paths' failure sink. An explicit --fallback-out gets the audit
    trail written there; without one, only the error is printed — inventing an
    unknown-branch file next to an unusable run made a failed post look
    recorded (#266)."""
    if args.fallback_out is None:
        print(f"pr-audit: {reason}; pass --fallback-out to keep a local copy.",
              file=sys.stderr)
        return
    print(f"pr-audit: {reason}; writing the audit trail to {args.fallback_out} instead.",
          file=sys.stderr)
    write_local(rec, args.fallback_out, args.record)


def pacing_number(name, default):
    name = f"PR_AUDIT_{name}"
    kind = type(default)
    try:
        value = kind(os.environ.get(name, default))
        if value >= 0 and (kind is int or math.isfinite(value)):
            return value
    except ValueError:
        pass
    unit = "integer" if kind is int else "finite number"
    raise ValueError(f"{name} must be a non-negative {unit}")


class WritePacer:
    def __init__(self):
        self.gap = pacing_number("WRITE_GAP", 1.0)
        self.retries = pacing_number("RETRIES", 1)
        if self.retries > 1:
            raise ValueError("PR_AUDIT_RETRIES must be 0 or 1")
        self.base = pacing_number("BACKOFF_BASE", 300.0)
        self.cap = pacing_number("BACKOFF_CAP", 600.0)
        self.budget = pacing_number("RETRY_BUDGET", 360.0)
        self.run_limit = pacing_number("RUN_LIMIT", 540.0)
        self.started = time.monotonic()
        directory = os.environ.get("PR_AUDIT_STATE_DIR", "~/.cache/pr-audit")
        if not directory:
            raise ValueError("PR_AUDIT_STATE_DIR must be a non-empty path")
        self.directory = Path(os.path.expanduser(directory))
        self.last_write = self.blocked_until = 0.0
        self.blocked = False
        self.timed_out = False

    def _use_local_state(self, exc):
        print(f"pr-audit: note: write pacing is not shared ({exc})", file=sys.stderr)
        self.directory = None

    def _read_state(self):
        try:
            state = json.loads(safe_write.read_text(self.directory / "write-pace.json"))
        except (FileNotFoundError, ValueError, RecursionError):
            return
        if isinstance(state, dict):
            self.last_write = max(self.last_write, finite_number(state.get("last_write")) or 0.0)
            self.blocked_until = max(self.blocked_until, finite_number(state.get("blocked_until")) or 0.0)

    def out_of_time(self):
        """True when this run has used its run limit, or a write already stopped for it."""
        return self.timed_out or bool(
            self.run_limit and time.monotonic() - self.started >= self.run_limit)

    def _flock(self, lock):
        """Take the exclusive lock. With a run limit, poll and give up (False) once it is
        used up, so another process holding the lock cannot stall this run past the cap."""
        if not self.run_limit:
            fcntl.flock(lock, fcntl.LOCK_EX)
            return True
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except BlockingIOError:
                if self.out_of_time():
                    return False
                time.sleep(0.05)

    def _lock_state(self, files):
        """Lock and read the shared state. False when the run limit passed while waiting."""
        if self.directory is None:
            return True
        try:
            self.directory.mkdir(parents=True, exist_ok=True)
            lock_path = self.directory / "write-pace.lock"
            lock_fd = safe_write.open_regular(lock_path, os.O_WRONLY | os.O_CREAT | os.O_APPEND)
            lock = files.enter_context(os.fdopen(lock_fd, "a"))
            if not self._flock(lock):
                return False
            self._read_state()
        except OSError as exc:
            files.close()
            self._use_local_state(exc)
        return True

    def _save_state(self):
        if self.directory is not None:
            # The exclusive lock also protects the temporary file.
            tmp = self.directory / "write-pace.tmp"
            try:
                safe_write.write_text(tmp, json.dumps({"last_write": self.last_write,
                                                       "blocked_until": self.blocked_until}))
                os.replace(tmp, self.directory / "write-pace.json")
            except OSError as exc:
                self._use_local_state(exc)

    def _run_limit_reached(self, last_error):
        """Stop all later writes. When a rate-limited write was waiting to retry, GitHub's
        limit is the reason this write failed, so keep that error and not the run-limit one."""
        self.blocked = True
        self.timed_out = last_error is None

    @contextmanager
    def _write_turn(self, last_error):
        """Release the lock to sleep, then recheck the shared deadlines before yielding."""
        while not self.blocked:
            with ExitStack() as files:
                if not self._lock_state(files):
                    self._run_limit_reached(last_error)
                    break
                now = time.time()
                ready = max(self.last_write + self.gap, self.blocked_until)
                wait = max(0.0, ready - now)
                if self.run_limit and time.monotonic() - self.started + wait > self.run_limit:
                    self._run_limit_reached(last_error)
                    break
                if wait == 0.0:
                    yield
                    return
                # A shared cooldown counts against this run's budget, even on
                # its first attempt. Any additional gap time is free.
                rate_wait = max(0.0, self.blocked_until - now)
                if rate_wait > self.budget:
                    self.blocked = True
                    break
                self.budget -= rate_wait
            time.sleep(ready - now)

        if self.timed_out:
            raise GhError(RUN_LIMIT_MESSAGE, rate_limited=True)
        if last_error is not None:
            raise last_error
        raise GhError("not attempted: GitHub's secondary rate limit", rate_limited=True)

    def write(self, args, payload=None):
        backoff = min(self.base, self.cap)
        last_error = None
        while True:
            with self._write_turn(last_error):
                wait = None
                try:
                    return gh(["api", "-i", *args], payload)
                except GhError as exc:
                    if not exc.rate_limited:
                        raise
                    wait = exc.retry_after if exc.retry_after is not None else backoff
                    if self.retries == 0 or wait > self.budget:
                        self.blocked = True
                        raise
                    self.retries -= 1
                    last_error = exc
                    backoff = min(self.cap, 2 * backoff)
                finally:
                    self.last_write = time.time()
                    if wait is not None:
                        self.blocked_until = self.last_write + wait
                    self._save_state()


def cmd_post(args):
    try:
        pacer = WritePacer()
    except ValueError as exc:
        print(f"pr-audit: {exc}", file=sys.stderr)
        return 2
    rec = load_record(args.record)
    ready, reason = gh_ready()
    if not ready:
        local_fallback_or_note(rec, reason, args)
        return 1
    return post_round(rec, args, pacer)


THREADS_QUERY = """
query($owner: String!, $name: String!, $pr: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $pr) {
      reviewThreads(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { id isResolved comments(first: 1) { nodes { databaseId } } }
      }
    }
  }
}"""
RESOLVE_MUTATION = """
mutation($id: ID!) { resolveReviewThread(input: {threadId: $id}) { thread { isResolved } } }"""


def json_lines(text):
    return [json_object(line) for line in text.splitlines() if line.strip()]


def json_object(text):
    """Parse gh output that must be one JSON object. Raise ValueError otherwise."""
    obj = json.loads(text)
    if not isinstance(obj, dict):
        raise ValueError(f"expected a JSON object from gh, got {type(obj).__name__}")
    return obj


class GitHub:
    def __init__(self, repo, pr, pacer):
        self.repo, self.pr = repo, pr
        self.base = f"repos/{repo}/pulls/{pr}"
        self.pacer = pacer

    def login(self):
        return gh(["api", "user", "-q", ".login"]).strip()

    def comments(self):
        return json_lines(gh(["api", "--paginate", f"{self.base}/comments?per_page=100",
                              "--jq", ".[] | {id, body, html_url, subject_type, line, "
                                      "user: .user.login}"]))

    def reviews(self):
        return json_lines(gh(["api", "--paginate", f"{self.base}/reviews?per_page=100",
                              "--jq", ".[] | {id, body, user: .user.login}"]))

    def new_thread(self, sha, path, line, body):
        payload = {"body": body, "commit_id": sha, "path": path}
        if line is None:
            payload["subject_type"] = "file"
        else:
            payload.update(line=line, side="RIGHT")
        return json_object(self.pacer.write(["-X", "POST", f"{self.base}/comments", "--input", "-"],
                                            payload))

    def reply(self, comment_id, body):
        return json_object(self.pacer.write(["-X", "POST", f"{self.base}/comments/{comment_id}/replies",
                                             "--input", "-"], {"body": body}))

    def review(self, sha, body):
        return json_object(self.pacer.write(["-X", "POST", f"{self.base}/reviews", "--input", "-"],
                                            {"commit_id": sha, "body": body, "event": "COMMENT"}))

    def update_review(self, review_id, body):
        return json_object(self.pacer.write(["-X", "PUT", f"{self.base}/reviews/{review_id}",
                                             "--input", "-"], {"body": body}))

    def threads(self):
        """Map each thread's first comment id to (thread node id, isResolved)."""
        owner, name = self.repo.split("/", 1)
        out, after = {}, None
        while True:
            args = ["api", "graphql", "-f", f"query={THREADS_QUERY}", "-f", f"owner={owner}",
                    "-f", f"name={name}", "-F", f"pr={self.pr}"]
            if after:
                args += ["-f", f"after={after}"]
            conn = json.loads(gh(args))["data"]["repository"]["pullRequest"]["reviewThreads"]
            for node in conn["nodes"]:
                first = node["comments"]["nodes"]
                if first:
                    out[first[0]["databaseId"]] = (node["id"], node["isResolved"])
            if not conn["pageInfo"]["hasNextPage"]:
                return out
            after = conn["pageInfo"]["endCursor"]

    def resolve(self, thread_id):
        self.pacer.write(["graphql", "-f", f"query={RESOLVE_MUTATION}", "-f", f"id={thread_id}"])


def open_thread(hub, rec, f, body):
    """Open a thread: inline, else file-level on a 422, else none. Returns (comment, note)."""
    path, line = f.get("path"), f.get("line")
    if not path:
        return None, "no path"
    if line is not None:
        try:
            return hub.new_thread(rec["head_sha"], path, line, body), None
        except GhError as exc:
            if exc.status != 422:
                raise
    try:
        opener = hub.new_thread(rec["head_sha"], path, None, body)
    except GhError as exc:
        if exc.status != 422:
            raise
        return None, "GitHub rejected the inline and file comment (422)"
    return opener, anchor_note(f, opener)


def anchor_note(f, opener):
    """Say when a thread is file-level, so the summary shows the line anchor was lost.
    Worked out from the opener itself, so a rerun renders the same note. When the
    opener has no subject_type, a missing line means the thread is file-level."""
    subject = opener.get("subject_type")
    if subject is None:
        subject = "line" if opener.get("line") is not None else "file"
    if subject != "file":
        return None
    if f.get("line") is not None:
        return "inline rejected (422); file-level"
    return "file-level (no line)"


def gh_failure(exc):
    """Keep rate-limit metadata and distinguish malformed gh output from rendering errors."""
    if isinstance(exc, GhError):
        return exc
    return GhError(f"bad response from gh: {type(exc).__name__}: {exc}")


def post_trust(repo, pr):
    script = Path(__file__).resolve().with_name("pr_trust.py")
    reason = "pr_trust failed"
    try:
        proc = subprocess.run([sys.executable, "-I", str(script), "post", "--pr", str(pr), "--repo", repo],
                              capture_output=True, text=True, timeout=60)
        lines = proc.stdout.splitlines()
        if proc.returncode == 0 and "TRUST=self" in lines:
            print("pr-audit: trust=self")
            return True
        reason = next((s[7:] for s in lines if s.startswith("REASON=") and s[7:]), reason)
    except (OSError, subprocess.TimeoutExpired, UnicodeError):
        pass
    print(f"pr-audit: trust=other ({reason})")
    return False


def post_threads(hub, rec, self_authored, own_comments, counts, redacted, failures):
    posted_markers, openers = set(), {}
    for c in own_comments:
        m = ar.parse_marker(ar.trailing_line(c.get("body")))
        if m:
            posted_markers.add(m["marker"])
            if m["run"] == rec["run_id"] and m["index"] == 0:
                openers.setdefault(m["finding"], c)

    rows, no_thread, to_resolve = [], [], []
    for finding in rec["findings"]:
        fid = finding["id"]
        f = ar.postable_finding(finding, self_authored)
        if f is None:
            rows.append({"id": fid, "severity": finding["severity"], "origin": finding.get("origin"),
                         "outcome": "withheld", "new": False, "thread": None, "note": None})
            continue
        opener = openers.get(fid)
        note = None
        # "new" means the thread was opened in this round, so a rerun of the same
        # round renders the same summary and does not rewrite it.
        is_new = opener is None or (
            ar.parse_marker(ar.trailing_line(opener["body"]))["round"] == rec["round"])
        if opener is None:
            mark = ar.marker(rec["run_id"], fid, rec["round"], 0)
            body, red = ar.finalize(ar.opener_content(rec, f), mark)
            redacted += red
            try:
                opener, note = open_thread(hub, rec, f, body)
                counts["posted"] += opener is not None
            except POST_ERRORS as exc:
                failures.append((fid, "open thread", gh_failure(exc)))
                note = "posting failed"
        else:
            if is_new:
                counts["skipped"] += 1
            note = anchor_note(f, opener)

        if opener is None:
            no_thread.append(f)
        else:
            for idx, event in enumerate(f["events"], start=1):
                mark = ar.marker(rec["run_id"], fid, rec["round"], idx)
                # A posted placeholder keeps its marker, even if a later run trusts this PR.
                if mark in posted_markers:
                    counts["skipped"] += 1
                    continue
                body, red = ar.finalize(ar.event_content(rec, event), mark)
                redacted += red
                try:
                    hub.reply(opener["id"], body)
                    counts["posted"] += 1
                except POST_ERRORS as exc:
                    failures.append((fid, f"reply {rec['round']}.{idx}", gh_failure(exc)))
            if ar.should_resolve(f, rec):
                to_resolve.append((fid, opener))
        rows.append({"id": fid, "severity": f["severity"], "origin": f["origin"],
                     "outcome": ar.outcome(f), "new": is_new,
                     "thread": opener.get("html_url") if opener else None, "note": note})

    # Resolve in a second pass, after every thread this round has been opened (and
    # every reply posted), so a thread opened later in this same loop is not missed
    # by a threads() snapshot taken before it existed.
    if to_resolve and hub.pacer.out_of_time():
        # Out of time: every resolve would be refused anyway, so skip the thread lookup.
        for fid, _ in to_resolve:
            failures.append((fid, "resolve thread", GhError(RUN_LIMIT_MESSAGE, rate_limited=True)))
    elif to_resolve:
        try:
            threads = hub.threads()
        except POST_ERRORS as exc:
            for fid, _ in to_resolve:
                failures.append((fid, "resolve thread", gh_failure(exc)))
        else:
            for fid, opener in to_resolve:
                entry = threads.get(opener["id"])
                if entry is None:
                    failures.append((fid, "resolve thread", GhError("thread not found")))
                    continue
                thread_id, done = entry
                if done:
                    continue
                try:
                    hub.resolve(thread_id)
                    counts["resolved"] += 1
                except POST_ERRORS as exc:
                    failures.append((fid, "resolve thread", gh_failure(exc)))

    details, red = ar.no_thread_details(rec, no_thread)
    redacted += red
    return ar.summary_bodies(rec, rows, sum(redacted.values()), len(failures), details)


def build_round_summary(rec, self_authored, own_reviews, redacted):
    run_id = str(rec["run_id"])
    marker = re.compile(rf"<!-- audit:v1 run={re.escape(run_id)} summary round=(\d+) part=\d+ -->")
    listed_before = set()
    for review in own_reviews:
        body = review.get("body")
        match = marker.fullmatch(ar.trailing_line(body))
        if match and int(match[1]) < rec["round"]:
            listed = ar.parse_listed(body)
            if listed and listed[0] == run_id:
                listed_before.update(listed[1])

    rows, findings = [], []
    for f in rec["findings"]:
        public = ar.postable_finding(f, self_authored)
        is_new = f["id"] not in listed_before
        findings.append(public if public is not None else f)
        rows.append({"id": f["id"], "severity": f["severity"], "origin": f["origin"],
                     "outcome": "withheld" if public is None else ar.outcome(public),
                     "new": is_new, "thread": None, "note": None})
        if public is not None:
            # round_summary masks each field it renders. Count those same fields for its footer.
            texts = [public["title"], public["category"]]
            if is_new:
                texts.append(public["rationale"])
            texts.extend(event["text"] for event in public["events"])
            for text in texts:
                _, field_counts = ar.redact(text)
                redacted.update(field_counts)
    return ar.round_summary(dict(rec, findings=findings), rows, listed_before, sum(redacted.values()), 0)


def post_round(rec, args, pacer):
    try:
        repo = args.repo or gh(["repo", "view", "--json", "nameWithOwner",
                                "-q", ".nameWithOwner"]).strip()
        self_authored = post_trust(repo, args.pr)
        hub = GitHub(repo, args.pr, pacer)
        me = hub.login()
        if args.style == "threads":
            own_comments = [c for c in hub.comments() if c.get("user") == me]
        own_reviews = [r for r in hub.reviews() if r.get("user") == me]
    except POST_ERRORS as exc:
        local_fallback_or_note(rec, f"could not read PR #{args.pr}: {exc}", args)
        return 1

    counts, failures = Counter(), []
    phase, redacted = ar.redact(rec["phase"])
    rec = dict(rec, phase=phase)
    if args.style == "threads":
        bodies = post_threads(hub, rec, self_authored, own_comments, counts, redacted, failures)
    else:
        try:
            body, cuts, _ = build_round_summary(rec, self_authored, own_reviews, redacted)
        except ValueError as exc:
            failures.append(("summary", "part 1", exc))
            bodies = []
        else:
            bodies = [body]
            if cuts:
                print(f"pr-audit: cut to fit: {', '.join(sorted(cuts))}")

    # Our own earlier summary parts, by marker. A rerun rewrites a part in place
    # when its body changed (for example, a failure count that is now 0). If the
    # rerun needs fewer parts, the extra old parts are left as they are.
    own_summaries = {}
    for r in own_reviews:
        own_summaries.setdefault(ar.trailing_line(r.get("body")), r)
    for i, body in enumerate(bodies, 1):
        old = own_summaries.get(ar.summary_marker(rec["run_id"], rec["round"], i))
        try:
            if old is None:
                hub.review(rec["head_sha"], body)
                counts["posted"] += 1
            elif (old.get("body") or "").strip() == body.strip():
                counts["skipped"] += 1
            else:
                hub.update_review(old["id"], body)
                counts["updated"] += 1
        except POST_ERRORS as exc:
            failures.append(("summary", f"part {i}", gh_failure(exc)))

    style_note = ", style summary" if args.style == "summary" else ""
    print(f"pr-audit: PR #{args.pr}: posted {counts['posted']}, updated {counts['updated']}, "
          f"skipped {counts['skipped']} already on the PR, "
          f"resolved {counts['resolved']}, failed {len(failures)}, redacted {sum(redacted.values())}{style_note}")
    return report_post_failures(failures)


def report_post_failures(failures):
    rate_limited = out_of_time = 0
    for fid, what, exc in failures:
        print(f"pr-audit: FAILED {fid} {what}: {exc}", file=sys.stderr)
        if isinstance(exc, GhError) and exc.rate_limited:
            if str(exc) == RUN_LIMIT_MESSAGE:
                out_of_time += 1
            else:
                rate_limited += 1
    if rate_limited:
        print(f"pr-audit: {rate_limited} of {len(failures)} failed posts hit GitHub's rate limit; "
              "rerun the same command later and it posts only what is missing", file=sys.stderr)
    if out_of_time:
        print(f"pr-audit: {out_of_time} of {len(failures)} failed posts were not attempted because "
              "the run reached PR_AUDIT_RUN_LIMIT; rerun the same command and it posts only what is "
              "missing", file=sys.stderr)
    return 1 if failures else 0


def findings_still_open(records):
    """Yield the latest copy of each finding left open by the ordered records."""
    latest, is_open = {}, {}
    for rec in records:
        for f in rec["findings"]:
            fid = f["id"]
            latest[fid] = f
            is_open.setdefault(fid, True)
            if f["status"] == "rejected":
                is_open[fid] = False
            for event in f["events"]:
                if event["kind"] == "resolution":
                    is_open[fid] = event["resolution"] != "fixed"
                elif event["kind"] == "recheck":
                    if event["result"] != "resolved":
                        is_open[fid] = True
                    # Rejection was applied at the start of the record. Check
                    # whether this recheck can close the finding on its own.
                    elif ar.should_resolve(dict(f, status="survivor", events=[event]), rec):
                        is_open[fid] = False
    return (f for fid, f in latest.items() if is_open[fid])


def cmd_open_threads(args):
    if args.max < 0:
        print("pr-audit: --max must be a non-negative integer", file=sys.stderr)
        return 2
    records = [load_record(path) for path in args.record]
    run_id = records[0]["run_id"]
    if any(rec["run_id"] != run_id for rec in records):
        print("pr-audit: records come from different runs", file=sys.stderr)
        return 2
    rounds = {rec["round"] for rec in records}
    if len(rounds) != len(records):
        print("pr-audit: records contain duplicate rounds", file=sys.stderr)
        return 2
    records.sort(key=lambda rec: rec["round"])
    rec = records[-1]
    last_round = rec["round"]

    try:
        pacer = WritePacer()
    except ValueError as exc:
        print(f"pr-audit: {exc}", file=sys.stderr)
        return 2
    ready, reason = gh_ready()
    if not ready:
        print(f"pr-audit: {reason}", file=sys.stderr)
        return 1
    try:
        repo = args.repo or gh(["repo", "view", "--json", "nameWithOwner",
                                "-q", ".nameWithOwner"]).strip()
        self_authored = post_trust(repo, args.pr)
        hub = GitHub(repo, args.pr, pacer)
        me = hub.login()
        openers = set()
        for comment in hub.comments():
            if comment.get("user") == me:
                mark = ar.parse_marker(ar.trailing_line(comment.get("body")))
                if mark and mark["run"] == str(run_id) and mark["index"] == 0:
                    openers.add(mark["finding"])
    except POST_ERRORS as exc:
        print(f"pr-audit: could not read PR #{args.pr}: {exc}", file=sys.stderr)
        return 1

    findings = []
    for f in findings_still_open(records):
        public = ar.postable_finding(f, self_authored)
        if public is not None:
            findings.append(public)
    severity_order = {"critical": 0, "important": 1, "minor": 2}
    findings.sort(key=lambda f: (severity_order[f["severity"]], f["id"]))
    if len(findings) > args.max:
        omitted = ", ".join(f["id"] for f in findings[args.max:])
        print(f"pr-audit: not opened (over --max {args.max}): {omitted}")
    print(f"pr-audit: open findings: {len(findings)}")

    opened = skipped = 0
    failures = []
    for f in findings[:args.max]:
        fid = f["id"]
        if fid in openers:
            skipped += 1
            continue
        content = ar.opener_content(rec, f) + (
            f"\n\nState: open at the end of the run (round {last_round}, {ar.outcome(f)})")
        body, _ = ar.finalize(content, ar.marker(run_id, fid, last_round, 0))
        try:
            opener, note = open_thread(hub, rec, f, body)
        except POST_ERRORS as exc:
            failures.append((fid, "open thread", gh_failure(exc)))
        else:
            if opener is None:
                print(f"pr-audit: not opened {fid}: {note}")
            else:
                opened += 1
    print(f"pr-audit: PR #{args.pr}: opened {opened}, skipped {skipped} already on the PR, "
          f"failed {len(failures)}")
    return report_post_failures(failures)


def _as_line(value):
    if isinstance(value, int) and not isinstance(value, bool):
        return value if value >= 1 else None
    if isinstance(value, str) and value.strip().isdigit():
        return int(value) or None
    return None


def _as_text(value, default):
    """A non-empty string as is; None or blank gives default; anything else as JSON text."""
    if isinstance(value, str):
        return value if value.strip() else default
    if value is None:
        return default
    return json.dumps(value)


SEVERITY_ALIASES = {
    "critical": "critical", "important": "important", "minor": "minor",
    "high": "important", "low": "minor", "medium": "important",
}


def normalize_severity(raw, rationale):
    """Map a report's free-form severity to one of audit_record's SEVERITIES.

    Known aliases (case-insensitive) map silently. Anything else falls back to
    "important" and the raw value is noted in the rationale, so the record still
    validates instead of failing the whole round over one finding's severity spelling.
    """
    low = str(raw).strip().lower() if raw is not None else ""
    norm = SEVERITY_ALIASES.get(low)
    if norm is not None:
        return norm, rationale
    return "important", f"(severity was '{raw}') " + rationale


VERDICT_ALIASES = {"confirm": "confirm", "confirmed": "confirm",
                   "refute": "refute", "refuted": "refute"}


def cmd_record(args):
    try:
        with open(args.report_json, encoding="utf-8") as fh:
            report = json.load(fh)
    except (OSError, json.JSONDecodeError) as exc:
        print(f"pr-audit: cannot read {args.report_json}: {exc}", file=sys.stderr)
        return 2
    if not isinstance(report, dict):
        print(f"pr-audit: {args.report_json} is not a JSON object", file=sys.stderr)
        return 2
    summary = report.get("summary")
    report_adversary = summary.get("adversary") if isinstance(summary, dict) else None
    if report_adversary is not None and report_adversary != args.adversary:
        print(f"pr-audit: --adversary {args.adversary!r} does not match "
              f"{args.report_json}'s summary.adversary {report_adversary!r}", file=sys.stderr)
        return 2
    findings = []
    for f in report.get("findings", []):
        # This is synthesize's merged report. It assigns origins at the input boundary.
        origin = f.get("origin")
        if origin == "claude":
            judge = args.adversary
            verdict = f.get("adversary_verdict")
            if verdict is None:
                verdict = f.get("gemini_verdict")
        else:
            judge, verdict = "claude", f.get("claude_verdict")
        events = []
        rationale = f.get("rationale") or ""
        if args.adversary != "claude-only" and verdict not in (None, ""):
            norm = VERDICT_ALIASES.get(str(verdict).strip().lower())
            if norm:
                # Older reports stored a refutation's reason in kill_reason. On
                # a confirmation that field can still contain the finder's input.
                reason = f.get("verdict_reason")
                if not reason and norm == "refute":
                    reason = f.get("kill_reason")
                events.append({"by": judge, "kind": "verdict", "verdict": norm, "text": reason or ""})
            else:
                print(f"pr-audit: warning: {f.get('id')}: verdict '{verdict}' was not recognised; "
                      "no verdict event written", file=sys.stderr)
                rationale = f"(verdict '{verdict}' was not recognised) " + rationale
        line = _as_line(f.get("line"))
        if line is None and f.get("line") not in (None, ""):
            rationale = f"(line '{f.get('line')}' was not a line number) " + rationale
        severity, rationale = normalize_severity(f.get("severity"), rationale)
        finding = {
            "id": f.get("id"), "origin": origin, "path": f.get("path") or None,
            "line": line, "severity": severity,
            "category": f.get("category") or "other", "title": f.get("title") or "(no title)",
            "rationale": rationale, "status": f.get("status"), "events": events,
        }
        finding["claude_confirmed"] = ar.claude_confirmed(finding)
        findings.append(finding)
    rec = {"schema": ar.SCHEMA, "run_id": args.run_id, "skill": args.skill, "phase": args.phase,
           "round": args.round, "adversary": args.adversary, "head_sha": args.head_sha,
           "prev_head_sha": args.prev_head_sha, "findings": findings}
    try:
        ar.validate(rec)
    except ar.RecordError as exc:
        print(f"pr-audit: report does not make a valid record: {exc}", file=sys.stderr)
        return 2
    if not write_record(rec, args.out):
        return 2
    print(f"pr-audit: wrote {args.out} ({len(findings)} findings)")
    return 0


def earlier_rounds(run_dir, before_round):
    """Load numbered round records and return the history preceding the fix."""
    try:
        names = os.listdir(run_dir)
    except OSError as exc:
        print(f"pr-audit: cannot read --run-dir {run_dir}: {exc}", file=sys.stderr)
        sys.exit(2)
    history = {}
    for name in names:
        match = re.fullmatch(r"round-(\d+)\.json", name)
        if not match:
            continue
        path = Path(run_dir) / name
        rec = load_record(path)
        rnd = rec["round"]
        if int(match[1]) != rnd:
            print(f"pr-audit: {path}: filename does not match record round {rnd}", file=sys.stderr)
            sys.exit(2)
        if rnd >= before_round:
            continue
        if rnd in history:
            print(f"pr-audit: {path}: duplicate record for round {rnd}", file=sys.stderr)
            sys.exit(2)
        history[rnd] = rec
    return [history[rnd] for rnd in sorted(history)]


def recheck_scope(fix_rec, run_dir):
    """Partition the fix record's IDs, in order, by whether they need a re-check."""
    records = earlier_rounds(run_dir, fix_rec["round"]) if run_dir is not None else []
    last_fix = {}
    verified = set()
    for rec in [*records, fix_rec]:
        for f in rec["findings"]:
            fid = f["id"]
            for event in f["events"]:
                if event["kind"] == "resolution" and event["resolution"] == "fixed":
                    last_fix[fid] = rec["round"]
                    verified.discard(fid)
                elif event["kind"] == "recheck":
                    if event["result"] != "resolved":
                        verified.discard(fid)
                    elif ar.should_resolve(dict(f, status="survivor", events=[event]), rec):
                        verified.add(fid)

    in_scope, out_ids = [], []
    for f in fix_rec["findings"]:
        fid = f["id"]
        needs_verification = (run_dir is None or fid not in verified) and (
            f["status"] == "survivor" or fid in last_fix)
        if last_fix.get(fid) == fix_rec["round"] or needs_verification:
            in_scope.append(fid)
        else:
            out_ids.append(fid)
    return in_scope, out_ids


def cmd_scope_prior(args):
    rec = load_record(args.record)
    if rec["phase"] != "phase2-fix":
        print(f"pr-audit: {args.record}: scope-prior requires a phase2-fix record", file=sys.stderr)
        return 2
    in_scope, out_ids = recheck_scope(rec, args.run_dir)
    keep = set(in_scope)
    scoped = dict(rec, findings=[f for f in rec["findings"] if f["id"] in keep])
    try:
        ar.validate(scoped)
    except ar.RecordError as exc:
        print(f"pr-audit: invalid scoped prior: {exc}", file=sys.stderr)
        return 2
    if not write_record(scoped, args.out):
        return 2
    print(f"pr-audit: scope={len(in_scope)} ({', '.join(in_scope)}) out={len(out_ids)}", file=sys.stderr)
    return 0


RECHECK_KEEP = ("id", "origin", "path", "line", "severity", "category", "title", "rationale", "status",
                "claude_confirmed")


# Origins a Gemini re-check may close: its own and Claude's, never Codex's.
GEMINI_RECHECKS = ("gemini", "claude")


def cmd_recheck(args):
    if args.adversary == "gemini" and args.gemini_sweep:
        print("pr-audit: --gemini-sweep cannot be combined with --adversary gemini", file=sys.stderr)
        return 2
    prior = load_record(args.prior)
    if args.adversary == "codex" and prior["adversary"] != "codex":
        print(f"pr-audit: recheck rounds are Codex-only; {args.prior}'s adversary is "
              f"{prior['adversary']!r}", file=sys.stderr)
        return 2
    try:
        with open(args.rechecks, encoding="utf-8") as fh:
            out = json.load(fh)
    except (OSError, json.JSONDecodeError) as exc:
        print(f"pr-audit: cannot read {args.rechecks}: {exc}", file=sys.stderr)
        return 2
    scoped = prior["phase"] == "phase2-fix" and not args.gemini_sweep
    out_ids = []
    if scoped:
        _, out_ids = recheck_scope(prior, args.run_dir)
    out_of_scope = set(out_ids)

    def ignore_out_of_scope(fid):
        if fid not in out_of_scope:
            return False
        print(f"pr-audit: warning: {fid} is outside this fix wave's scope; its re-check is ignored",
              file=sys.stderr)
        return True

    earlier = {f["id"]: f for f in prior["findings"]}
    if args.adversary == "gemini":
        if not isinstance(out, dict) or not isinstance(out.get("prior_status"), dict):
            print(f"pr-audit: {args.rechecks} needs a prior_status object; "
                  "run gemini-review.sh --mode find with --prior", file=sys.stderr)
            return 2
        rechecks = []
        for fid, value in out["prior_status"].items():
            if fid not in earlier:
                print(f"pr-audit: warning: skipped a re-check for unknown id {fid!r}", file=sys.stderr)
                continue
            if ignore_out_of_scope(fid):
                continue
            if earlier[fid]["origin"] not in GEMINI_RECHECKS:
                print(f"pr-audit: warning: {fid} is {earlier[fid]['origin']}'s finding, which Gemini "
                      "cannot close; its thread stays open",
                      file=sys.stderr)
                continue
            # Only a re-check Gemini may act on is validated: a bad value on a skipped id
            # must not stop the whole re-check.
            status, reason = value, ""
            if isinstance(value, dict):
                status = value.get("status")
                reason = value.get("reason")
            if status not in ("resolved", "unresolved"):
                print(f"pr-audit: invalid prior_status for {fid}: {value!r}", file=sys.stderr)
                return 2
            rechecks.append({"id": fid, "result": "resolved" if status == "resolved" else "missed",
                             "reason": reason if isinstance(reason, str) else ""})
        out = dict(out, rechecks=rechecks, adversary="gemini")
    if args.gemini_sweep:
        # Codex refused the re-check (ADVERSARY_REFUSED), so --rechecks is the
        # output of gemini-review.sh --mode find on the fix range (#171). It holds
        # new findings only: nothing in it can close a Codex thread.
        if not isinstance(out, dict) or not isinstance(out.get("findings"), list) \
                or "rechecks" in out or "adversary" in out:
            print(f"pr-audit: --gemini-sweep needs {args.rechecks} to be gemini-review.sh --mode find "
                  "output: a findings list, no rechecks and no adversary key", file=sys.stderr)
            return 2
        for nf in out["findings"]:
            if not isinstance(nf, dict) or nf.get("origin") != "gemini":
                print(f"pr-audit: --gemini-sweep: every new finding needs origin 'gemini'; got "
                      f"{nf.get('origin') if isinstance(nf, dict) else nf!r}", file=sys.stderr)
                return 2
        out = dict(out, rechecks=[], adversary=prior["adversary"])
    if not isinstance(out, dict) or not isinstance(out.get("rechecks"), list):
        print(f"pr-audit: {args.rechecks} has no rechecks list; "
              "run codex-review.sh --mode find with --prior", file=sys.stderr)
        return 2
    if args.adversary == "codex" and out.get("adversary") != prior["adversary"]:
        print(f"pr-audit: {args.rechecks}'s adversary {out.get('adversary')!r} does not match "
              f"{args.prior}'s adversary {prior['adversary']!r}", file=sys.stderr)
        return 2
    if args.round <= prior["round"]:
        print(f"pr-audit: --round {args.round} must come after the prior round {prior['round']}",
              file=sys.stderr)
        return 2
    by = args.adversary
    events = {}
    no_reason = []
    for item in out["rechecks"]:
        rid = item.get("id") if isinstance(item, dict) else None
        if not isinstance(rid, str) or rid not in earlier or rid in events or rid in no_reason:
            print(f"pr-audit: warning: skipped a re-check for unknown or repeated id {rid!r}",
                  file=sys.stderr)
            continue
        if ignore_out_of_scope(rid):
            continue
        result, reason = item.get("result"), item.get("reason")
        if result == "resolved" and (not isinstance(reason, str) or not reason.strip()):
            no_reason.append(rid)
            print(f"pr-audit: warning: {rid} was marked resolved with no reason; "
                  "counted as unchecked, so its thread stays open", file=sys.stderr)
            continue
        events[rid] = [{"by": by, "kind": "recheck", "result": result,
                        "text": reason if isinstance(reason, str) else ""}]
    # Every earlier finding stays in the audit record, in its original order.
    findings, unchecked = [], []
    for fid, old in earlier.items():
        f = {k: old.get(k) for k in RECHECK_KEEP}
        # Older records can carry the only proof in this round's verdict event.
        f["claude_confirmed"] = ar.claude_confirmed(old)
        f["events"] = events.get(fid, [])
        if fid in out_of_scope:
            # Outside this fix wave: same shape as any carried finding, never unchecked.
            findings.append(f)
            continue
        if fid not in events:
            unchecked.append(fid)
            if args.gemini_sweep:
                print(f"pr-audit: warning: Codex refused the re-check; {fid} not closed "
                      "(carried over with no events, so its thread stays open)", file=sys.stderr)
            elif fid not in no_reason:
                print(f"pr-audit: warning: no re-check for {fid}; carried over with no events, "
                      "so its thread stays open", file=sys.stderr)
        findings.append(f)
    if scoped:
        print(f"pr-audit: out_of_scope={len(out_ids)} ({', '.join(out_ids)})", file=sys.stderr)
    print(f"pr-audit: unchecked={len(unchecked)}" + (f" ({', '.join(unchecked)})" if unchecked else ""),
          file=sys.stderr)
    print(f"pr-audit: no_reason={len(no_reason)}" + (f" ({', '.join(no_reason)})" if no_reason else ""),
          file=sys.stderr)
    for nf in out.get("findings") or []:
        if not isinstance(nf, dict):
            continue
        if isinstance(nf.get("id"), str) and nf["id"] in earlier:
            print(f"pr-audit: new finding id {nf.get('id')} is already used in {args.prior}; "
                  f"rerun {'gemini' if args.gemini_sweep else by}-review.sh with a higher --id-start",
                  file=sys.stderr)
            return 2
        # Gemini has no output schema, so its fields are free-form: map the
        # severity as cmd_record does, and turn a non-string text field into a
        # string, so one odd value never fails the whole round.
        rationale = _as_text(nf.get("rationale"), "")
        path = nf.get("path")
        if path not in (None, "") and not isinstance(path, str):
            rationale = f"(path {path!r} was not a string) " + rationale
        severity, rationale = normalize_severity(nf.get("severity"), rationale)
        findings.append({
            "id": nf.get("id"), "origin": "gemini" if args.gemini_sweep else by,
            "path": path if isinstance(path, str) and path else None,
            "line": _as_line(nf.get("line")), "severity": severity,
            "category": nf["category"] if isinstance(nf.get("category"), str)
            and nf["category"].strip() else "other",
            "title": _as_text(nf.get("title"), "(no title)"),
            "rationale": rationale, "status": "unconfirmed", "claude_confirmed": False, "events": [],
        })
    rec = {"schema": ar.SCHEMA, "run_id": prior["run_id"], "skill": prior["skill"],
           "phase": args.phase, "round": args.round, "adversary": by,
           "head_sha": args.head_sha, "prev_head_sha": prior["head_sha"], "findings": findings}
    try:
        ar.validate(rec)
    except ar.RecordError as exc:
        print(f"pr-audit: the re-check does not make a valid record: {exc}", file=sys.stderr)
        return 2
    if not write_record(rec, args.out):
        return 2
    print(f"pr-audit: wrote {args.out} ({len(events)} re-checked, {len(unchecked)} unchecked, "
          f"{len(findings) - len(earlier)} new)")
    return 0


def build_parser():
    p = argparse.ArgumentParser(description="Save a review round's model exchange on a PR.")
    sub = p.add_subparsers(dest="cmd", required=True)
    rec = sub.add_parser("record")
    rec.add_argument("--report-json", required=True)
    rec.add_argument("--run-id", required=True)
    rec.add_argument("--skill", required=True, choices=sorted(ar.SKILLS))
    rec.add_argument("--phase", required=True)
    rec.add_argument("--round", type=int, required=True)
    rec.add_argument("--adversary", required=True, choices=sorted(ar.ADVERSARIES))
    rec.add_argument("--head-sha", required=True)
    rec.add_argument("--prev-head-sha")
    rec.add_argument("--out", required=True)
    post = sub.add_parser("post")
    post.add_argument("--pr", type=int, required=True)
    post.add_argument("--record", required=True)
    post.add_argument("--style", choices=("summary", "threads"), default="summary",
                      help="post one review per round (default) or one thread per finding")
    post.add_argument("--repo")
    post.add_argument("--fallback-out")
    threads = sub.add_parser("open-threads", help="open threads for findings still open at the end of a run")
    threads.add_argument("--pr", type=int, required=True)
    threads.add_argument("--record", action="append", required=True)
    threads.add_argument("--repo")
    threads.add_argument("--max", type=int, default=10)
    local = sub.add_parser("local")
    local.add_argument("--record", required=True)
    local.add_argument("--out", required=True)
    scope = sub.add_parser("scope-prior", help="write the re-check prior for a fix wave")
    scope.add_argument("--record", required=True)
    scope.add_argument("--run-dir")
    scope.add_argument("--out", required=True)
    rc = sub.add_parser("recheck")
    rc.add_argument("--prior", required=True)
    rc.add_argument("--run-dir")
    rc.add_argument("--rechecks", required=True)
    rc.add_argument("--round", type=int, required=True)
    rc.add_argument("--head-sha", required=True)
    rc.add_argument("--phase", default="phase2-recheck")
    rc.add_argument("--adversary", choices=("codex", "gemini"), default="codex",
                    help="model re-checking its findings (default: codex)")
    rc.add_argument("--gemini-sweep", action="store_true",
                    help="Codex refused the re-check: --rechecks is gemini-review.sh --mode find "
                         "output; every earlier finding is carried over unchanged with no events, "
                         "so none is closed, and its findings are added with origin gemini")
    rc.add_argument("--out", required=True)
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    if args.cmd == "record":
        return cmd_record(args)
    if args.cmd == "post":
        return cmd_post(args)
    if args.cmd == "open-threads":
        return cmd_open_threads(args)
    if args.cmd == "scope-prior":
        return cmd_scope_prior(args)
    if args.cmd == "recheck":
        return cmd_recheck(args)
    return cmd_local(args)


def run(argv=None):
    """main() with a guard: an unexpected error prints one line and exits 3.
    Some posts may already be on the PR by then, so the trail may be partial."""
    try:
        return main(argv)
    except Exception as exc:  # noqa: BLE001 - the last line of defence
        print(f"pr-audit: unexpected error: {type(exc).__name__}: {exc}; "
              "the audit trail may be partial", file=sys.stderr)
        return 3


if __name__ == "__main__":
    sys.exit(run())
