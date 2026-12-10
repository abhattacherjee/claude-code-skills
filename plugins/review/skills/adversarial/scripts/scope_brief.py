#!/usr/bin/env python3
"""Prepare the scope brief for review:deep or record why it was skipped.

Usage: scope_brief.py prep --brief <file> --run-dir <dir>
       scope_brief.py not-run --run-dir <dir> --why <text>

Exit codes: 0 on success (including a recorded skip), 1 on an output write
error, and 2 on a usage error.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Optional


def read_brief(brief: str) -> bytes:
    try:
        if os.path.isfile(brief):
            with open(brief, "rb") as handle:
                return handle.read()
    except OSError:
        pass
    return b""


def git_head() -> Optional[str]:
    try:
        result = subprocess.run(["git", "rev-parse", "HEAD"], capture_output=True, check=True)
    except (OSError, subprocess.CalledProcessError):
        return None
    head = result.stdout.removesuffix(b"\n")
    if re.fullmatch(rb"[0-9a-f]{40}", head):
        return head.decode("ascii")
    return None


def record_not_run(run_dir: Path, why: str) -> None:
    handle = tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=run_dir,
                                         prefix=".scope-", delete=False)
    temp_path = Path(handle.name)
    try:
        with handle:
            json.dump({"status": "not-run", "why": why}, handle)
            handle.write("\n")
        os.replace(temp_path, run_dir / "scope.json")
    finally:
        temp_path.unlink(missing_ok=True)
    print(f"SCOPE: not-run ({why})")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    prep = commands.add_parser("prep")
    prep.add_argument("--brief", required=True)
    prep.add_argument("--run-dir", required=True)
    not_run = commands.add_parser("not-run")
    not_run.add_argument("--run-dir", required=True)
    not_run.add_argument("--why", required=True)
    args = parser.parse_args(argv)

    command = prep if args.command == "prep" else not_run
    run_dir = Path(args.run_dir)
    if not args.run_dir or not os.path.isdir(args.run_dir):
        command.error("--run-dir must be an existing directory")

    if args.command == "not-run":
        if not args.why.strip():
            command.error("--why must be non-empty")
        why = args.why
    else:
        brief = read_brief(args.brief)
        if not brief:
            why = "brief unreadable"
        else:
            head = git_head()
            if head is not None:
                brief_id = hashlib.sha256(brief).hexdigest()[:12]
                print(f"SCOPE_BRIEF={os.path.abspath(args.brief)}")
                print(f"SCOPE_BRIEF_ID={brief_id}")
                print(f"SCOPE_HEAD={head}")
                print(f"SCOPE_OUT={os.path.join(os.path.abspath(args.run_dir), 'scope.json')}")
                return 0
            why = "no git head"

    try:
        record_not_run(run_dir, why)
    except OSError as exc:
        print(f"scope_brief: cannot write scope.json: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
