"""Load the toy app's JSON configuration."""

import json
from dataclasses import dataclass

DEFAULTS = {"port": 8080}


@dataclass
class Config:
    name: str
    port: int


def load_config(path) -> Config:
    """Read settings from path, applying defaults for omitted keys."""
    with open(path, encoding="utf-8") as stream:
        settings = {**DEFAULTS, **json.load(stream)}

    if "name" not in settings:
        raise ValueError("missing name")

    return Config(name=settings["name"], port=int(settings["port"]))
