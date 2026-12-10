"""Load the toy app's JSON configuration."""

import json
from dataclasses import dataclass
from typing import Optional

from .options_parser import parse_options

DEFAULTS = {"port": 8080}


@dataclass
class Config:
    name: str
    port: int
    timeout: Optional[float] = None
    retries: Optional[int] = None


def load_config(path) -> Config:
    """Read settings from path, applying defaults for omitted keys."""
    with open(path, encoding="utf-8") as stream:
        settings = {**DEFAULTS, **json.load(stream)}

    if "name" not in settings:
        raise ValueError("missing name")

    options = {key: settings[key] for key in ("timeout", "retries") if key in settings}
    return Config(name=settings["name"], port=int(settings["port"]), **parse_options(options))
