#!/usr/bin/env python3
"""Validate the re-check cap and report re-check decisions."""

import argparse
import re
import sys


SIGNOFF_PREFIX = "Not signed off:"
REASON_PREFIXES = (
    ("re-check cap reached", "cap"),
    ("no cross-model pass", "claude-only"),
    ("redesign needed", "stopped"),
    ("Codex unavailable during the re-check", "stopped"),
    ("Codex refused the re-check", "stopped"),
    ("re-check stopped", "stopped"),
)


class CommandParser(argparse.ArgumentParser):
    def error(self, message):
        print(f"recheck_cap: {message}", file=sys.stderr)
        self.print_usage(sys.stderr)
        self.exit(2)


def validate_cap(value):
    if re.fullmatch(r"[1-6]", value):
        return True
    print(
        f"recheck_cap: --recheck-cap must be a whole number from 1 to 6 (got {value!r})",
        file=sys.stderr,
    )
    return False


def print_reason():
    sys.stdin.reconfigure(newline="\n")
    line = sys.stdin.readline().removesuffix("\n").removesuffix("\r")
    if not line.startswith(SIGNOFF_PREFIX):
        return 3

    reason = line[len(SIGNOFF_PREFIX):].lstrip(" ")
    for prefix, token in REASON_PREFIXES:
        if reason.startswith(prefix):
            print(f"Unsigned reason: {token}")
            return 0
    print("Unsigned reason: other")
    return 0


def main():
    parser = argparse.ArgumentParser(prog="recheck_cap", allow_abbrev=False)
    commands = parser.add_subparsers(dest="command", required=True, parser_class=CommandParser)
    parse_parser = commands.add_parser("parse")
    parse_parser.add_argument("value", nargs="?", default="3")
    next_parser = commands.add_parser("next", allow_abbrev=False)
    next_parser.add_argument("--round", required=True)
    next_parser.add_argument("--cap", required=True)
    next_parser.add_argument("--redesign-tripped", action="store_true")
    commands.add_parser("reason")

    argv = sys.argv[1:]
    if len(argv) == 2 and argv[0] == "parse" and argv[1] not in ("-h", "--help"):
        # Treat a single supplied value as data even if it looks like an option.
        argv.insert(1, "--")
    args = parser.parse_args(argv)

    if args.command == "parse":
        if not validate_cap(args.value):
            return 2
        print(f"RECHECK_CAP={args.value}")
    elif args.command == "next":
        if not re.fullmatch(r"[1-9][0-9]*", args.round):
            print(
                f"recheck_cap: --round must be a whole number >= 1 (got {args.round!r})",
                file=sys.stderr,
            )
            return 2
        if not validate_cap(args.cap):
            return 2
        # Every multi-digit round exceeds the single-digit cap.
        if args.redesign_tripped:
            print("stop redesign")
        elif len(args.round) > 1 or args.round >= args.cap:
            print("stop cap")
        else:
            print("continue")
    else:
        return print_reason()
    return 0


if __name__ == "__main__":
    sys.exit(main())
