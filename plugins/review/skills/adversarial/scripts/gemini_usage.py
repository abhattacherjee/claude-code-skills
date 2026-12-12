"""Append metadata from Gemini CLI's JSON envelope to a private usage log."""

import json
import math
import os
import re
import stat
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

TOKEN_FIELDS = ("prompt", "candidates", "thoughts", "cached", "input", "tool")
API_FIELDS = ("totalRequests", "totalErrors", "totalLatencyMs")
IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.:/-]{0,127}")
SCP_REMOTE = re.compile(r"(?:[^/@:\s]+@)?(?:[A-Za-z0-9_.-]+|\[[0-9a-fA-F:]+\]):([^:]+)")
REPO_PART = re.compile(r"[A-Za-z0-9_.-]+")


def counters(value, fields):
    if not isinstance(value, dict):
        return None
    return {
        key: number
        for key in fields
        if type(number := value.get(key)) in (int, float)
        and (type(number) is int or math.isfinite(number))
    }


def roles_summary(roles):
    if not isinstance(roles, dict):
        return None
    return {
        role: {**counters(metrics, API_FIELDS),
               "tokens": counters(metrics.get("tokens"), TOKEN_FIELDS + ("total",))}
        for role, metrics in roles.items()
        if IDENTIFIER.fullmatch(role) and isinstance(metrics, dict)
    }


def envelope_metadata(path):
    try:
        envelope = json.loads(Path(path).read_bytes())
    except (OSError, ValueError, RecursionError):
        return None, None
    if not isinstance(envelope, dict):
        return None, None
    session_id = envelope.get("session_id")
    if not isinstance(session_id, str) or not IDENTIFIER.fullmatch(session_id):
        session_id = None
    stats = envelope.get("stats")
    models = stats.get("models") if isinstance(stats, dict) else None
    if not isinstance(models, dict):
        return session_id, None

    summary = {}
    for name, metrics in models.items():
        if not IDENTIFIER.fullmatch(name) or not isinstance(metrics, dict):
            return session_id, None
        tokens = counters(metrics.get("tokens"), TOKEN_FIELDS)
        if tokens is None:
            return session_id, None
        summary[name] = {"tokens": tokens, "api": counters(metrics.get("api"), API_FIELDS),
                         "roles": roles_summary(metrics.get("roles"))}
    return session_id, summary


def utc_stamp(epoch_ns):
    return datetime.fromtimestamp(epoch_ns / 1_000_000_000, timezone.utc).isoformat().replace("+00:00", "Z")


def repository_name(toplevel_name):
    if not toplevel_name:
        return None
    git_options = dict(stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=2,
                       encoding="utf-8", errors="replace")
    try:
        origin = subprocess.run(["git", "remote", "get-url", "origin"], **git_options)
        if origin.returncode == 2:
            remotes = subprocess.run(["git", "remote"], **git_options)
            return toplevel_name if remotes.returncode == 0 and not remotes.stdout.strip() else None
    except (OSError, subprocess.TimeoutExpired):
        return None
    if origin.returncode:
        return None

    remote = origin.stdout.strip()
    if "://" in remote:
        try:
            url = urlsplit(remote)
        except ValueError:
            return None
        if url.scheme not in ("http", "https", "ssh", "git") or not url.hostname:
            return None
        path = url.path
    else:
        match = SCP_REMOTE.fullmatch(remote)
        if not match:
            return None
        path = match[1]
    parts = path.strip("/").removesuffix(".git").rsplit("/", 2)[-2:]
    if len(parts) == 2 and all(REPO_PART.fullmatch(part) and part not in (".", "..") for part in parts):
        return "/".join(parts)
    return None


def append_line(record):
    directory = Path.home() / ".claude" / "review"
    os.umask(0o077)
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    data = (json.dumps(record, separators=(",", ":"), allow_nan=False) + "\n").encode()
    directory_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fd = os.open("gemini-usage.jsonl",
                     os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK,
                     0o600, dir_fd=directory_fd)
        try:
            info = os.fstat(fd)
            if (stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                    and info.st_nlink == 1 and stat.S_IMODE(info.st_mode) == 0o600):
                os.write(fd, data)
        finally:
            os.close(fd)
    finally:
        os.close(directory_fd)


def main(argv):
    raw_path, requested_model, toplevel_name, exit_code, usage_started = argv
    finished_wall, finished_monotonic = time.time_ns(), time.monotonic_ns()
    started_wall, started_monotonic = map(int, usage_started.split())
    session_id, models = envelope_metadata(raw_path)
    pr = os.environ.get("REVIEW_GEMINI_PR", "")
    try:
        pr_number = int(pr) if pr.isascii() and pr.isdecimal() else 0
    except ValueError:
        pr_number = 0
    append_line({
        "ts": utc_stamp(finished_wall),
        "started_at": utc_stamp(started_wall),
        "duration_ms": (finished_monotonic - started_monotonic) // 1_000_000,
        "repo": repository_name(toplevel_name),
        "pr": pr_number or None,
        "run_id": os.environ.get("REVIEW_RUN_ID") or None,
        "requested_model": requested_model,
        "models": models,
        "attempt": int(os.environ.get("REVIEW_GEMINI_ATTEMPT", "1")),
        "exit_code": int(exit_code),
        "cli_session_id": session_id,
        "mode": os.environ.get("REVIEW_GEMINI_MODE", "judge"),
        "lane": os.environ.get("REVIEW_GEMINI_LANE", "full"),
        "thinking_budget": None,
    })


if __name__ == "__main__":
    main(sys.argv[1:])
