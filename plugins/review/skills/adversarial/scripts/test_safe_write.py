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
