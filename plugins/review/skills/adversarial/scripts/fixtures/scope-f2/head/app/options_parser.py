"""Parse the optional timeout and retry settings."""

from typing import Optional

_DEFAULTS = {"timeout": None, "retries": None}


def _coerce_float(value) -> Optional[float]:
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, (float, int, str)):
        raise ValueError("timeout must be a number")
    return float(value)


def _coerce_int(value) -> Optional[int]:
    if value is None:
        return None
    if isinstance(value, bool) or not isinstance(value, (int, str)):
        raise ValueError("retries must be an integer")
    return int(value)


def _validate_keys(raw: dict) -> None:
    unknown = raw.keys() - _DEFAULTS.keys()
    if unknown:
        raise ValueError("unknown options: " + ", ".join(sorted(unknown)))


def parse_options(raw: dict) -> dict:
    """Apply option defaults and convert supplied values."""
    _validate_keys(raw)
    options = {**_DEFAULTS, **raw}
    return {
        "timeout": _coerce_float(options["timeout"]),
        "retries": _coerce_int(options["retries"]),
    }
