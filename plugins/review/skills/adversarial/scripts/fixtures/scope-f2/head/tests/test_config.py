import json
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

from app.config import load_config


class ConfigTests(unittest.TestCase):
    def load_settings(self, settings):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "config.json"
            path.write_text(json.dumps(settings), encoding="utf-8")
            return load_config(path)

    def test_reads_name_and_port(self):
        config = self.load_settings({"name": "demo", "port": 9000})
        self.assertEqual(config.name, "demo")
        self.assertEqual(config.port, 9000)

    def test_default_port(self):
        config = self.load_settings({"name": "demo"})
        self.assertEqual(config.port, 8080)
