import builtins
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import safe_write


class SafeWriteTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_symlink_refused(self):
        target = self.root / "target"
        target.write_bytes(b"sentinel")
        link = self.root / "link"
        link.symlink_to(target)
        for append in (False, True):
            with self.subTest(append=append), self.assertRaises(safe_write.UnsafePath):
                safe_write.write_text(link, "write", append=append)
        self.assertTrue(link.is_symlink())
        self.assertEqual(target.read_bytes(), b"sentinel")

    def test_fifo_and_directory_refused(self):
        fifo = self.root / "fifo"
        os.mkfifo(fifo)
        for path in (fifo, self.root):
            with self.subTest(path=path), self.assertRaises(safe_write.UnsafePath):
                safe_write.write_text(path, "write")

    def test_append_keeps_content_and_write_replaces_it(self):
        out = self.root / "regular"
        safe_write.write_text(out, "first\n")
        safe_write.write_text(out, "second\n", append=True)
        self.assertEqual(out.read_bytes(), b"first\nsecond\n")
        safe_write.write_text(out, "new\n")
        self.assertEqual(out.read_bytes(), b"new\n")

    def test_symlink_refused_via_lstat_without_o_nofollow(self):
        target = self.root / "absent"
        link = self.root / "dangling"
        link.symlink_to(target)
        real_open = os.open
        with mock.patch.object(safe_write, "getattr", self.without_nofollow, create=True), \
                mock.patch.object(safe_write.os, "open", wraps=real_open) as open_file:
            with self.assertRaises(safe_write.UnsafePath):
                safe_write.write_text(link, "write")
            open_file.assert_not_called()
        self.assertFalse(target.exists())

    @staticmethod
    def without_nofollow(obj, name, default):
        return default if name == "O_NOFOLLOW" else builtins.getattr(obj, name, default)

    def test_swap_during_open_without_o_nofollow_cannot_truncate_target(self):
        out = self.root / "out"
        out.write_bytes(b"original")
        target = self.root / "target"
        target.write_bytes(b"sentinel")
        real_open = os.open

        def swap_then_open(path, flags, mode):
            out.unlink()
            out.symlink_to(target)
            return real_open(path, flags, mode)

        with mock.patch.object(safe_write, "getattr", self.without_nofollow, create=True), \
                mock.patch.object(safe_write.os, "open", side_effect=swap_then_open):
            with self.assertRaises(safe_write.UnsafePath):
                safe_write.write_text(out, "write")
        self.assertEqual(target.read_bytes(), b"sentinel")

    def swap_after_lstat(self, out, swap, *, drop_nofollow=False, after_open=False):
        """Run swap() between the up-front lstat and the real os.open (or just after
        the open with after_open) to race safe_write. Returns the exception
        safe_write.write_text raised, or None."""
        real_open = os.open

        def racing_open(path, flags, mode=0o777):
            if after_open:
                fd = real_open(path, flags, mode)
                swap()
                return fd
            swap()
            return real_open(path, flags, mode)

        patches = [mock.patch.object(safe_write.os, "open", side_effect=racing_open)]
        if drop_nofollow:
            patches.append(mock.patch.object(safe_write, "getattr", self.without_nofollow, create=True))
        with patches[0], (patches[1] if drop_nofollow else mock.MagicMock()):
            try:
                safe_write.write_text(out, "write")
            except OSError as exc:
                return exc
        return None

    def test_swap_to_a_symlink_with_o_nofollow_cannot_write_the_target(self):
        # X-004: the real O_NOFOLLOW flag, not a mocked-away one, stops the write.
        out, target = self.root / "out", self.root / "target"
        out.write_bytes(b"original")
        target.write_bytes(b"sentinel")

        def swap():
            out.unlink()
            out.symlink_to(target)

        exc = self.swap_after_lstat(out, swap)
        self.assertIsInstance(exc, safe_write.UnsafePath)
        self.assertEqual(target.read_bytes(), b"sentinel")

    def test_swap_to_a_directory_is_refused_by_the_open_error_handler(self):
        out = self.root / "out"
        out.write_bytes(b"original")

        def swap():
            out.unlink()
            out.mkdir()

        exc = self.swap_after_lstat(out, swap)
        self.assertIsInstance(exc, safe_write.UnsafePath)

    def test_swap_to_a_fifo_is_refused_by_the_post_open_fstat(self):
        out = self.root / "out"
        out.write_bytes(b"original")
        readers = []
        real_open = os.open

        def swap():
            out.unlink()
            os.mkfifo(out)
            # A reader lets the non-blocking write open succeed, so only fstat can refuse it.
            readers.append(real_open(out, os.O_RDONLY | os.O_NONBLOCK))

        self.addCleanup(lambda: [os.close(fd) for fd in readers])
        exc = self.swap_after_lstat(out, swap)
        self.assertIsInstance(exc, safe_write.UnsafePath)
        self.assertEqual(os.read(readers[0], 10), b"")

    def test_a_file_swapped_in_after_the_open_without_o_nofollow_is_caught_by_samestat(self):
        out, other = self.root / "out", self.root / "other"
        out.write_bytes(b"original")
        other.write_bytes(b"other-content")

        def swap():
            os.replace(other, out)

        exc = self.swap_after_lstat(out, swap, drop_nofollow=True, after_open=True)
        self.assertIsInstance(exc, safe_write.UnsafePath)
        self.assertEqual(out.read_bytes(), b"other-content")

    def test_a_new_file_without_o_nofollow_is_created_exclusively(self):
        out = self.root / "new"
        real_open = os.open
        seen = []

        def spy(path, flags, mode=0o777):
            seen.append(flags)
            return real_open(path, flags, mode)

        with mock.patch.object(safe_write, "getattr", self.without_nofollow, create=True), \
                mock.patch.object(safe_write.os, "open", side_effect=spy):
            safe_write.write_text(out, "hello")
        self.assertEqual(out.read_bytes(), b"hello")
        self.assertEqual(len(seen), 1)
        self.assertTrue(seen[0] & os.O_EXCL)
        self.assertFalse(seen[0] & os.O_TRUNC)

    def test_a_symlink_created_in_the_race_window_without_o_nofollow_is_refused(self):
        # The file is missing at lstat, so the open uses O_EXCL. A symlink that appears
        # before the open gives EEXIST, and the re-check refuses it.
        out, target = self.root / "new", self.root / "target"
        target.write_bytes(b"sentinel")
        exc = self.swap_after_lstat(out, lambda: out.symlink_to(target), drop_nofollow=True)
        self.assertIsInstance(exc, safe_write.UnsafePath)
        self.assertEqual(target.read_bytes(), b"sentinel")

    def test_cli_exit_codes_and_byte_preserving_copy(self):
        script = Path(safe_write.__file__)
        src, out = self.root / "src", self.root / "out"
        src.write_bytes(b"first\r\n\xff")
        copy = subprocess.run([sys.executable, script, "write", out, src], capture_output=True)
        self.assertEqual(copy.returncode, 0, copy.stderr)
        append = subprocess.run([sys.executable, script, "append", out],
                                input=b"second\n", capture_output=True)
        self.assertEqual(append.returncode, 0, append.stderr)
        self.assertEqual(out.read_bytes(), b"first\r\n\xffsecond\n")
        link = self.root / "link"
        link.symlink_to(out)
        refused = subprocess.run([sys.executable, script, "write", link], input=b"",
                                 capture_output=True)
        self.assertEqual(refused.returncode, 3)
        self.assertEqual(refused.stderr.decode(), "safe_write: refusing to write through a "
                         f"symlink or non-regular file: {link}\n")
        error = subprocess.run([sys.executable, script, "write", out, self.root / "missing"],
                               capture_output=True)
        self.assertEqual(error.returncode, 2)
