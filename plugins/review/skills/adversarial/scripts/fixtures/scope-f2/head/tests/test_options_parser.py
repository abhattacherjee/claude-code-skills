import unittest

from app.options_parser import _coerce_float, _coerce_int, _validate_keys


class OptionsParserTests(unittest.TestCase):
    def test_coerce_float(self):
        self.assertEqual(_coerce_float("1.5"), 1.5)

    def test_coerce_int(self):
        self.assertEqual(_coerce_int("3"), 3)

    def test_validate_keys_rejects_unknown_key(self):
        with self.assertRaises(ValueError):
            _validate_keys({"unknown": 0})
