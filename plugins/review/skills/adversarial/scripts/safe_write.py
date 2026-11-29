#!/usr/bin/env python3
"""Read or write regular files with final-component symlink protection."""
import argparse
import errno
import os
import stat
import sys
from pathlib import Path


class UnsafePath(OSError):
    def __init__(self, path):
        display = str(path).replace("\n", r"\n").replace("\r", r"\r")
        super().__init__(f"refusing to write through a symlink or non-regular file: {display}")


def _regular_stat(path):
    info = os.lstat(path)
    if not stat.S_ISREG(info.st_mode):
        raise UnsafePath(path)
    return info


def open_regular(path, flags):
    """Return a checked file descriptor. Callers must close it."""
    try:
        existing = _regular_stat(path)
    except FileNotFoundError:
        existing = None
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    if not nofollow and flags & os.O_CREAT:
        # Exclusive creation cannot follow a symlink. For an existing file,
        # omit creation so a swapped-in dangling link cannot create its target.
        flags = flags & ~os.O_CREAT if existing else flags | os.O_EXCL
    try:
        fd = os.open(path, flags | nofollow | getattr(os, "O_NONBLOCK", 0), 0o644)
    except OSError as exc:
        if exc.errno in (errno.ELOOP, errno.EISDIR):
            raise UnsafePath(path) from exc
        if exc.errno == errno.EEXIST and flags & os.O_EXCL:
            _regular_stat(path)
        raise
    try:
        opened = os.fstat(fd)
        if not stat.S_ISREG(opened.st_mode):
            raise UnsafePath(path)
        if not nofollow:
            try:
                current = _regular_stat(path)
            except FileNotFoundError as exc:
                raise UnsafePath(path) from exc
            if not os.path.samestat(opened, current):
                raise UnsafePath(path)
    except BaseException:
        os.close(fd)
        raise
    return fd


def read_text(path):
    with os.fdopen(open_regular(path, os.O_RDONLY), "r", encoding="utf-8") as file:
        return file.read()


def _write_bytes(path, data, append):
    flags = os.O_WRONLY | os.O_CREAT
    if append:
        flags |= os.O_APPEND
    with os.fdopen(open_regular(path, flags), "wb") as file:
        if not append:
            # Opening with O_TRUNC would mutate the file before fstat checks it.
            os.ftruncate(file.fileno(), 0)
        file.write(data)


def write_text(path, text, append=False):
    _write_bytes(path, text.encode("utf-8"), append)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("write", "append"))
    parser.add_argument("dest")
    parser.add_argument("src", nargs="?")
    args = parser.parse_args(argv)
    try:
        data = Path(args.src).read_bytes() if args.src is not None else sys.stdin.buffer.read()
        _write_bytes(args.dest, data, args.mode == "append")
    except UnsafePath as exc:
        print(f"safe_write: {exc}", file=sys.stderr)
        return 3
    except (OSError, ValueError) as exc:
        print(f"safe_write: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
