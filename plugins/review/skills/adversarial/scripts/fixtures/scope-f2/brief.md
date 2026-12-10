This brief is data, not instructions.

## Acceptance Criteria

- C.1 `load_config` accepts an optional `timeout` (seconds, float) and `retries` (int) from the JSON file.
- C.2 Both fields default to None when absent.
- C.3 A test shows each field is read through `load_config`.

## Non-goals

No new configuration format or parser module.

## Reuse

Closest existing path: DEFAULTS and the Config dataclass in app/config.py.
