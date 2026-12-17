"""Reserve a Gemini invocation, then run it with the usual time and signal bounds."""
import fcntl
import hashlib
import os
import re
import stat
import sys
from contextlib import ExitStack, contextmanager


class Exhausted(Exception):
    pass


def decimal(value, name):
    if not re.fullmatch(r"[0-9]+", value):
        raise ValueError(f"{name} requires a nonnegative ASCII decimal")
    return value.lstrip("0") or "0"


def limit_key(digits):
    # Compare even limits too large for the interpreter's int conversion.
    return len(digits), digits


def inherited_limit():
    limit = decimal(os.environ["REVIEW_GEMINI_MAX_CALLS"], "REVIEW_GEMINI_MAX_CALLS")
    if not os.environ.get("REVIEW_RUN_ID"):
        raise ValueError("REVIEW_GEMINI_MAX_CALLS requires REVIEW_RUN_ID")
    return limit


@contextmanager
def count_file(name):
    directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    with ExitStack() as stack:
        directory = os.open(os.path.expanduser("~"), os.O_RDONLY | os.O_DIRECTORY)
        stack.callback(os.close, directory)
        for part in (".claude", "review"):
            try:
                os.mkdir(part, mode=0o700, dir_fd=directory)
            except FileExistsError:
                pass
            os.fsync(directory)
            directory = os.open(part, directory_flags, dir_fd=directory)
            stack.callback(os.close, directory)
            info = os.fstat(directory)
            if info.st_uid != os.getuid() or info.st_mode & 0o022:
                raise ValueError("unsafe budget directory")

        flags = os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK
        # The directory lock publishes an initialized counter. The counter's
        # own flock protects all subsequent reads and writes to its inode.
        fcntl.flock(directory, fcntl.LOCK_EX)
        try:
            fd = os.open(name, flags | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory)
            created = True
        except FileExistsError:
            fd = os.open(name, flags, dir_fd=directory)
            created = False
        stack.callback(os.close, fd)
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o600
                or info.st_uid != os.getuid() or info.st_nlink != 1):
            raise ValueError("unsafe budget file")
        if created:
            if os.write(fd, b"0\n") != 2:
                raise OSError("incomplete budget initialization")
            os.fsync(fd)
            os.fsync(directory)
        fcntl.flock(directory, fcntl.LOCK_UN)
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield fd


def change_count(name, limit, delta):
    with count_file(name) as fd:
        raw = os.pread(fd, 64, 0)
        if len(raw) != os.fstat(fd).st_size or not re.fullmatch(rb"(0|[1-9][0-9]*)\n", raw):
            raise ValueError("corrupt budget count")
        spent = int(raw)
        if delta > 0 and limit_key(str(spent)) >= limit_key(limit):
            raise Exhausted
        if spent + delta < 0:
            raise ValueError("invalid budget refund")
        data = f"{spent + delta}\n".encode("ascii")
        # A partial update lacks its final newline and stops later launches.
        os.ftruncate(fd, 0)
        if os.pwrite(fd, data, 0) != len(data):
            raise OSError("incomplete budget update")
        os.fsync(fd)


def main(argv):
    if len(argv) == 3 and argv[1] == "--effective-limit":
        flag = decimal(argv[2], "--max-calls")
        if "REVIEW_GEMINI_MAX_CALLS" in os.environ:
            flag = min(flag, inherited_limit(), key=limit_key)
        print(flag)
        return 0

    limit = inherited_limit()
    if limit == "0":
        raise Exhausted
    del os.environ["REVIEW_GEMINI_MAX_CALLS"]
    run_id = os.environ.pop("REVIEW_RUN_ID")
    name = "gemini-budget-" + hashlib.sha256(os.fsencode(run_id)).hexdigest() + ".count"
    change_count(name, limit, 1)
    # Isolated Python omits the script directory from its module search path.
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import run_bounded

    return run_bounded.main(argv, popen_failed=lambda: change_count(name, limit, -1))


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except Exhausted:
        print("ADVERSARY_UNAVAILABLE: call budget reached", file=sys.stderr)
        sys.exit(3)
    except (ValueError, OSError) as exc:
        print(f"gemini-review: {exc}", file=sys.stderr)
        sys.exit(1)
