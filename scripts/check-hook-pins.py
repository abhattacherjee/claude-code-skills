#!/usr/bin/env python3
# Verify vendored hooks with check-hook-pins.py [options]. Exit 0 for a match, 1 for pin problems, 2 for errors.
import argparse
from contextlib import contextmanager, ExitStack
from dataclasses import dataclass
import errno
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile
import unicodedata


PINS = "scripts/hook-pins.json"
DEFAULT_CACHE = "~/.claude/plugins/cache/harden-repo/repo-hardener"
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")
REGULAR = {"100644", "100755"}


def key(path):
    return unicodedata.normalize("NFC", path).casefold()


def safe(path):
    def escape(match):
        code = ord(match[0])
        if code >= 0xdc80:  # Recover the original byte from surrogateescape.
            code -= 0xdc00
        return f"\\x{code:02x}"

    text = re.sub(r"[\\\x00-\x1f\x7f\x85\udc80-\udcff]", escape, path)
    text = text.replace("\u2028", r"\u2028").replace("\u2029", r"\u2029")
    # The Actions runner also recognizes legacy commands in the middle of a line.
    return text.replace("##[", r"#\x23[")


class Parser(argparse.ArgumentParser):
    def error(self, message):
        super().error(safe(message))


def arguments():
    parser = Parser(prog="check-hook-pins.py", allow_abbrev=False,
                    description="Verify the repository's vendored hook files.")
    parser.add_argument("--root", type=Path, metavar="DIR", help="repository root")
    pins = parser.add_mutually_exclusive_group()
    pins.add_argument("--pins", type=Path, metavar="FILE", help="read pins from this file")
    pins.add_argument("--pins-rev", metavar="REV", help="read pins from this commit")
    parser.add_argument("--rev", help="check this commit's files")
    parser.add_argument("--changed-from", metavar="REV", help="list paths changed since this commit")
    parser.add_argument("--upstream", nargs="?", const=DEFAULT_CACHE, metavar="DIR",
                        help="compare templates (defaults to the repo-hardener cache)")
    parser.add_argument("--update", action="store_true", help="refresh pins from the working tree")
    args = parser.parse_args()
    if args.update and (args.rev is not None or args.pins_rev is not None):
        parser.error("--update requires working-tree files and pins")
    return args


def git(root, *args):
    proc = subprocess.run(["git", "-C", root, *args], capture_output=True,
                          env=dict(os.environ, GIT_LITERAL_PATHSPECS="1", GIT_NO_REPLACE_OBJECTS="1"))
    if proc.returncode:
        raise ValueError(f"git {args[0]} failed ({proc.returncode}): {os.fsdecode(proc.stderr).rstrip()}")
    return proc.stdout


def resolve(root, rev):
    if rev is None:
        return None
    if not rev:
        raise ValueError("empty revision")
    result = git(root, "rev-parse", "--verify", "--end-of-options", rev + "^{commit}")
    if not re.fullmatch(b"[0-9a-f]{40}\n", result):
        raise ValueError("git did not return a full commit SHA")
    oid = result[:-1].decode("ascii")
    # In REV:path syntax Git can take the peel suffix as part of the path.
    if git(root, "cat-file", "-t", oid) != b"commit\n":
        raise ValueError(f"revision does not resolve to a commit: {rev}")
    return oid


def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError(f"duplicate JSON key: {key}")
        obj[key] = value
    return obj


def require_keys(obj, keys):
    if not isinstance(obj, dict) or obj.keys() != set(keys):
        raise ValueError(f"expected an object with keys {', '.join(keys)}")


def valid_path(path):
    return (isinstance(path, str) and not re.search(r"[\\\x00-\x1f\x7f]", path)
            and all(part not in ("", ".", "..") for part in path.split("/")))


def parse_pins(data):
    doc = json.loads(data, object_pairs_hook=unique_object)
    require_keys(doc, ("version", "watch", "files"))
    if type(doc["version"]) is not int or doc["version"] != 1:
        raise ValueError("unsupported pins version")
    watch = doc["watch"]
    if not isinstance(watch, list) or not watch or not all(
        isinstance(w, str) and valid_path(w.removesuffix("/")) for w in watch
    ):
        raise ValueError("invalid watch list")
    if not isinstance(doc["files"], list) or not doc["files"]:
        raise ValueError("expected a non-empty files list")
    seen = set()
    for pin in doc["files"]:
        keys = ("path", "sha256", "source")
        if isinstance(pin, dict) and pin.get("source") == "repo-hardener":
            require_keys(pin, keys + ("version", "template"))
            if not isinstance(pin["version"], str) or not VERSION.fullmatch(pin["version"]):
                raise ValueError("invalid repo-hardener version")
            if not valid_path(pin["template"]) or not pin["template"].startswith("templates/"):
                raise ValueError("invalid repo-hardener template")
        else:
            require_keys(pin, keys)
            if pin["source"] != "local":
                raise ValueError("unknown pin source")
        path = pin["path"]
        if not valid_path(path) or key(path) in seen:
            raise ValueError(f"invalid or duplicate pin path: {path}")
        if not isinstance(pin["sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", pin["sha256"]):
            raise ValueError(f"invalid sha256 for {path}")
        seen.add(key(path))
    return doc


def git_entries(root, rev):
    if rev is None:
        data = git(root, "ls-files", "-z", "-s")
    else:
        # Include tree modes to diagnose a directory replacing a pin.
        data = git(root, "ls-tree", "-r", "-z", "--full-tree", "-t", rev)
    records = data.split(b"\0")
    if records.pop():
        raise ValueError("incomplete Git path listing")
    for record in records:
        header, raw = record.split(b"\t", 1)
        mode, middle, last = header.decode("ascii").split()
        if rev is None:
            yield os.fsdecode(raw), mode, middle, last
        else:
            yield os.fsdecode(raw), mode, last, "0"


@contextmanager
def parent_directory(root, path):
    # Open each parent without following a link out of the checked tree.
    flags = os.O_RDONLY | os.O_DIRECTORY
    with ExitStack() as stack:
        fd = os.open(root, flags)
        stack.callback(os.close, fd)
        parts = path.split("/")
        for part in parts[:-1]:
            fd = os.open(part, flags | os.O_NOFOLLOW, dir_fd=fd)
            stack.callback(os.close, fd)
        yield fd, parts[-1]


@contextmanager
def regular_file(path, dir_fd=None, follow=False):
    flags = os.O_RDONLY | os.O_NONBLOCK
    if not follow:
        flags |= os.O_NOFOLLOW
    with os.fdopen(os.open(path, flags, dir_fd=dir_fd), "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise ValueError(f"expected a regular file: {path}")
        yield stream


def digest(stream):
    h = hashlib.sha256()
    for chunk in iter(lambda: stream.read(128 * 1024), b""):
        h.update(chunk)
    return h.hexdigest()


@dataclass(frozen=True)
class FileState:
    kind: str
    digest: str = ""


MISSING = FileState("missing")
NONREGULAR = FileState("not a regular file")


def disk_state(root, path, entry):
    try:
        with parent_directory(root, path) as (fd, name):
            mode = os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode
            if stat.S_ISREG(mode):
                with regular_file(name, fd) as stream:
                    return FileState("file", digest(stream))
            if stat.S_ISLNK(mode):
                target = os.fsencode(os.readlink(name, dir_fd=fd))
                return FileState("symlink", hashlib.sha256(target).hexdigest())
            if stat.S_ISDIR(mode) and entry and entry[0] == "160000":
                return FileState("gitlink", entry[1])
            return NONREGULAR
    except FileNotFoundError:
        return MISSING
    except OSError as exc:
        if exc.errno in (errno.ENOTDIR, errno.ELOOP):
            return NONREGULAR
        raise


class Snapshot:
    def __init__(self, root, rev, pins, watch, include_manifest=False):
        self.root = root
        self.rev = rev
        self.entries = {}
        self.watched = set()
        self.pins_by_key = {key(p): p for p in pins}
        exact = {key(w) for w in watch if not w.endswith("/")}
        dirs = tuple(key(w) for w in watch if w.endswith("/"))
        for path, mode, oid, stage in git_entries(root, rev):
            name = key(path)
            pinned = name in self.pins_by_key
            watched = name in exact or name.startswith(dirs)
            if not (pinned or watched or (include_manifest and path == PINS)):
                continue
            if stage != "0":
                raise ValueError(f"unmerged index entry: {path}")
            self.entries[path] = (mode, oid)
            if pinned or (watched and mode != "040000"):
                self.watched.add(path)

    def state(self, path):
        entry = self.entries.get(path)
        if self.rev is None:
            return disk_state(self.root, path, entry)
        if entry is None:
            return MISSING
        mode, oid = entry
        if mode in REGULAR or mode == "120000":
            data = git(self.root, "cat-file", "blob", oid)
            kind = "file" if mode in REGULAR else "symlink"
            return FileState(kind, hashlib.sha256(data).hexdigest())
        if mode == "160000":
            return FileState("gitlink", oid)
        return NONREGULAR


def read_pins(root, pins_path, pins_rev):
    if pins_rev:
        entry = Snapshot(root, pins_rev, [PINS], []).entries.get(PINS)
        if entry is None or entry[0] not in REGULAR:
            raise ValueError(f"{PINS} missing or not a regular file in {pins_rev}")
        return git(root, "cat-file", "blob", entry[1])
    if pins_path is not None:
        with regular_file(pins_path) as stream:
            return stream.read()
    with parent_directory(root, PINS) as (fd, name), regular_file(name, fd) as stream:
        return stream.read()


def report_changes(root, base_rev, target, pins, states, watch):
    always = set(pins) | {PINS}
    base = Snapshot(root, base_rev, pins, watch, include_manifest=True)
    for path in sorted(always | base.watched | target.watched):
        if path in states:
            current = states[path]
        elif path in always or path in target.watched:
            current = target.state(path)
        else:
            current = MISSING
        previous = base.state(path)
        # Compare blob bytes across mode changes, including symlink target bytes.
        if (current.digest or current.kind) != (previous.digest or previous.kind):
            print(f"changed: {safe(path)}")


def releases(cache):
    try:
        with os.scandir(cache) as items:
            names = [item.name for item in items if VERSION.fullmatch(item.name) and item.is_dir()]
    except FileNotFoundError:
        return None
    return sorted(names, key=lambda v: (tuple(map(int, v.split("."))), v), reverse=True)


def template_digest(cache, version, template):
    try:
        with regular_file(cache / version / template, follow=True) as stream:
            return digest(stream)
    except FileNotFoundError:
        return None


def check_upstream(pin, cache, versions, update):
    version = pin["version"]
    path = safe(pin["path"])
    if update and versions is not None:
        for candidate in versions:
            if template_digest(cache, candidate, pin["template"]) == pin["sha256"]:
                pin["version"] = candidate
                return True
        print(f'FAIL {path}: matches no cached repo-hardener release; set "source": "local" by hand')
        return False
    if not update:
        upstream = template_digest(cache, version, pin["template"])
        if upstream == pin["sha256"]:
            return True
        if upstream is not None:
            print(f"FAIL {path}: differs from repo-hardener {version} template")
            return False
    print(f"not verified: {path} (repo-hardener {version} not cached)")
    return True


def write_pins(path, doc):
    mode = stat.S_IMODE(path.stat().st_mode)
    tmp = tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False)
    try:
        with tmp:
            tmp.write(json.dumps(doc, indent=2) + "\n")
            os.fchmod(tmp.fileno(), mode)
        os.replace(tmp.name, path)
    finally:
        Path(tmp.name).unlink(missing_ok=True)


def main():
    args = arguments()
    root = args.root
    if root is None:
        top = git(Path.cwd(), "rev-parse", "--show-toplevel").removesuffix(b"\n")
        root = Path(os.fsdecode(top))
    elif git(root, "rev-parse", "--show-prefix") != b"\n":
        raise ValueError("--root must name the repository root")
    rev, pins_rev, base = (resolve(root, r) for r in (args.rev, args.pins_rev, args.changed_from))
    doc = parse_pins(read_pins(root, args.pins, pins_rev))
    pins = {pin["path"]: pin for pin in doc["files"]}
    target = Snapshot(root, rev, pins, doc["watch"], include_manifest=bool(base))
    cache = None
    versions = None
    if args.upstream is not None or args.update:
        cache = Path(args.upstream if args.upstream is not None else DEFAULT_CACHE).expanduser()
        if args.update and any(pin["source"] == "repo-hardener" for pin in pins.values()):
            versions = releases(cache)
    states = {path: target.state(path) for path in pins}
    failed = False
    for path, pin in pins.items():
        state = states[path]
        if state.kind != "file":
            reason = "missing" if state == MISSING else "not a regular file"
            print(f"FAIL {safe(path)}: {reason}")
            failed = True
            if args.update:
                continue
        elif args.update:
            pin["sha256"] = state.digest
        elif state.digest != pin["sha256"]:
            print(f"FAIL {safe(path)}: sha256 {state.digest[:12]} != pin {pin['sha256'][:12]}")
            failed = True
        if cache is not None and pin["source"] == "repo-hardener":
            if not check_upstream(pin, cache, versions, args.update):
                failed = True

    for path in sorted(target.watched - pins.keys()):
        original = target.pins_by_key.get(key(path))
        reason = f"case or Unicode variant of pinned {safe(original)}" if original else "unpinned"
        print(f"FAIL {safe(path)}: {reason}")
        failed = True
    if base:
        report_changes(root, base, target, pins, states, doc["watch"])
    if failed:
        return 1
    if args.update:
        destination = args.pins or root / PINS
        if destination.resolve() in {(root / path).resolve() for path in pins}:
            raise ValueError("cannot update a manifest that pins its own contents")
        write_pins(destination, doc)
    print(f"hook-pins: {len(pins)} files match")
    return 0


if __name__ == "__main__":
    try:
        status = main()
        sys.stdout.flush()
    except Exception as exc:
        status = 2
        try:
            print(f"hook-pins: {safe(str(exc))}", file=sys.stderr, flush=True)
            sys.stdout.flush()
        except OSError:
            # A second failed flush during interpreter shutdown would change the exit code.
            os._exit(2)
    sys.exit(status)
