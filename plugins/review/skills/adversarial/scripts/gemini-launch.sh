#!/usr/bin/env bash
# gemini-launch.sh — the only place that starts the gemini binary for a review.
# Usage: gemini-launch.sh TIMEOUT INPUT_FILE RAW_OUT STDERR_OUT MARKER_FILE MODEL PROMPT
#        gemini-launch.sh --check-lockdown
#
# First checks the bundled review policy and settings by SHA-256 (exit 1 and no
# gemini on any mismatch). Then runs gemini through run_bounded.py from an empty
# directory outside the checkout, with a minimal environment (every exported variable
# off the allowlist is unset, and one that cannot be unset stops the launch with exit 1;
# no value goes through argv), the user's Gemini hooks
# off, and the deny-all admin policy.
# run_bounded.py's exit code (124 with a marker, 125 usage error, gemini's own
# code) and the marker file pass through unchanged. TERM, INT or HUP stops the
# runner and gemini's process group. The empty directory is removed on every exit.

set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REVIEW_POLICY="$SCRIPT_DIR/gemini-review-policy.toml"
REVIEW_SETTINGS="$SCRIPT_DIR/gemini-review-settings.json"
# SHA-256 of the bundled files. Change them here when either file changes.
POLICY_SHA256="ce9cde1b3732783c6449385c1c55c1a2cbd8008ac04eb630026c5ab256ddb788"
SETTINGS_SHA256="40c7b2d9fe24e25199369ec61d6fba239c1d881a5959d85bc078e9245461116c"
# Variables gemini gets from the caller; everything else is dropped.
ENV_ALLOWLIST="HOME PATH USER LOGNAME LANG LC_ALL TMPDIR TERM GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_GENAI_USE_VERTEXAI GOOGLE_CLOUD_PROJECT GOOGLE_CLOUD_LOCATION GOOGLE_APPLICATION_CREDENTIALS HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy SSL_CERT_FILE NODE_EXTRA_CA_CERTS"

# 0 when FILE (arg 1) hashes to the pinned value (arg 2). Reads with python3 -I.
file_matches() {
  local got
  got="$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1" 2>/dev/null)" || return 1
  [[ "$got" == "$2" ]]
}

check_lockdown() {
  local SYSTEM_POLICIES
  # Gemini splits --admin-policy paths at commas and ignores missing policies.
  if [[ ! -f "$REVIEW_POLICY" || ! -r "$REVIEW_POLICY" || ! -s "$REVIEW_POLICY" || "$REVIEW_POLICY" == *,* ]]; then
    echo "gemini-review: cannot load the review policy at $REVIEW_POLICY" >&2
    return 1
  fi
  if [[ ! -f "$REVIEW_SETTINGS" || ! -r "$REVIEW_SETTINGS" || ! -s "$REVIEW_SETTINGS" || "$REVIEW_SETTINGS" == *,* ]]; then
    echo "gemini-review: cannot load the review settings at $REVIEW_SETTINGS" >&2
    return 1
  fi
  if ! file_matches "$REVIEW_POLICY" "$POLICY_SHA256"; then
    echo "gemini-review: invalid review policy at $REVIEW_POLICY (its bytes differ from the pinned copy)" >&2
    return 1
  fi
  if ! file_matches "$REVIEW_SETTINGS" "$SETTINGS_SHA256"; then
    echo "gemini-review: invalid review settings at $REVIEW_SETTINGS (its bytes differ from the pinned copy)" >&2
    return 1
  fi
  # Gemini reads system-defaults.json from the settings file's directory.
  if [[ -e "$(dirname "$REVIEW_SETTINGS")/system-defaults.json" || -L "$(dirname "$REVIEW_SETTINGS")/system-defaults.json" ]]; then
    echo "gemini-review: $(dirname "$REVIEW_SETTINGS")/system-defaults.json would add Gemini settings to the review; remove it" >&2
    return 1
  fi
  # Gemini ignores --admin-policy when the system policy directory contains TOML.
  case "$(uname -s)" in
    Darwin) SYSTEM_POLICIES="/Library/Application Support/GeminiCli/policies" ;;
    MINGW*|MSYS*|CYGWIN*) SYSTEM_POLICIES="C:/ProgramData/gemini-cli/policies" ;;
    *) SYSTEM_POLICIES="/etc/gemini-cli/policies" ;;
  esac
  if (shopt -s nullglob dotglob; policies=("$SYSTEM_POLICIES"/*.toml); (( ${#policies[@]} > 0 ))); then
    echo "gemini-review: Gemini's system policies in $SYSTEM_POLICIES prevent loading $REVIEW_POLICY" >&2
    return 1
  fi
}

if [[ "${1:-}" == "--check-lockdown" ]]; then
  check_lockdown || exit 1
  exit 0
fi

if [[ $# -ne 7 ]]; then
  echo "Usage: gemini-launch.sh TIMEOUT INPUT_FILE RAW_OUT STDERR_OUT MARKER_FILE MODEL PROMPT" >&2
  exit 2
fi
TIMEOUT="$1" INPUT_FILE="$2" RAW_OUT="$3" STDERR_OUT="$4" MARKER_FILE="$5" MODEL="$6" PROMPT="$7"

check_lockdown || exit 1

EMPTY_DIR=""
RUNNER_PID=""
USAGE_MARKER=""
finish_usage() {
  local code="$1" usage_started
  if [[ -n "$USAGE_MARKER" && -s "$USAGE_MARKER" ]] && usage_started="$(cat "$USAGE_MARKER" 2>/dev/null)"; then
    rm -f "$USAGE_MARKER" 2>/dev/null || true
    USAGE_MARKER=""
    "$PY" -I "$SCRIPT_DIR/gemini_usage.py" "$RAW_OUT" "$MODEL" "${repo_top##*/}" \
      "$code" "$usage_started" >/dev/null 2>&1 || true
  fi
}
cleanup() {
  [[ -n "$USAGE_MARKER" ]] && rm -f "$USAGE_MARKER" 2>/dev/null
  [[ -n "$EMPTY_DIR" ]] && rm -rf "$EMPTY_DIR"
  return 0
}
trap cleanup EXIT

# A signal to this script must not leave the runner and gemini running until the
# time limit: forward SIGTERM to the runner (it kills gemini's group), wait, exit.
on_signal() {
  local code="$1" pid="$RUNNER_PID"
  trap '' TERM INT HUP
  # A signal between the fork and RUNNER_PID=$! still finds the runner in $!.
  [[ -n "$pid" ]] || pid="${!:-}"
  if [[ -n "$pid" ]]; then
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  finish_usage "$code"
  exit "$code"
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
trap 'on_signal 129' HUP

# Start outside the checkout so Gemini cannot load its project settings. The empty
# directory sits under $HOME: from a directory outside it (such as /tmp), Gemini
# does not load ~/.gemini/.env and fails with no API key (measured on 0.46.0).
mkdir -p "$HOME/.cache" || exit 1
EMPTY_DIR="$(mktemp -d "$HOME/.cache/adversarial-gemini-cwd.XXXXXX")" || exit 1
empty_path="$(cd "$EMPTY_DIR" && pwd -P)" || exit 1
EMPTY_DIR="$empty_path"
if repo_top="$(git rev-parse --show-toplevel 2>/dev/null)"; then
  repo_top="$(cd "$repo_top" && pwd -P)" || exit 1
  if [[ "$EMPTY_DIR/" == "${repo_top%/}/"* ]]; then
    echo "gemini-review: working directory $EMPTY_DIR is inside the checkout at $repo_top" >&2
    exit 1
  fi
fi

PY="$(command -v python3)" || { echo "gemini-review: python3 not found" >&2; exit 1; }
# The runner fills this only after Gemini starts. Keep it outside the empty cwd.
USAGE_MARKER="$(mktemp /tmp/adversarial-gemini-usage.XXXXXX 2>/dev/null)" || USAGE_MARKER=""
if [[ -n "${REVIEW_GEMINI_MAX_CALLS+x}" && -z "$USAGE_MARKER" ]]; then
  echo "gemini-review: cannot record Gemini startup" >&2
  exit 1
fi
# Drop every exported variable and function that is not on the allowlist, inside the
# subshell, then exec the runner. No value is passed as an argument, so an API key
# never shows in a process listing (argv); an `env -i NAME=value` call would.
(
  cd "$EMPTY_DIR" || exit 1
  # Keep the budget in shell positional parameters across the scrub, including
  # the distinction between an unset cap and an invalid empty one.
  set -- "${REVIEW_GEMINI_MAX_CALLS+x}" "${REVIEW_GEMINI_MAX_CALLS-}" "${REVIEW_RUN_ID-}"
  for name in $(compgen -e); do
    case " $ENV_ALLOWLIST " in
      *" $name "*) ;;
      *) unset "$name" 2>/dev/null || true ;;
    esac
  done
  for fn in $(compgen -A function); do unset -f "$fn" 2>/dev/null || true; done
  # A read-only variable cannot be unset and would reach gemini. Fail closed: list
  # the exports again and refuse to start if any is left off the allowlist. Print the
  # name only, never the value.
  for name in $(compgen -e); do
    case " $ENV_ALLOWLIST " in
      *" $name "*) ;;
      *)
        echo "gemini-review: cannot remove the exported variable $name (read-only?); not starting gemini" >&2
        exit 1
        ;;
    esac
  done
  for name in $ENV_ALLOWLIST; do
    if [[ -n "${!name+x}" ]]; then export "$name"; fi
  done
  export GEMINI_CLI_SYSTEM_SETTINGS_PATH="$REVIEW_SETTINGS"
  if [[ -n "$1" ]]; then
    export REVIEW_GEMINI_MAX_CALLS="$2" REVIEW_RUN_ID="$3"
    set -- -I "$SCRIPT_DIR/gemini_budget.py"
  else
    set -- "$SCRIPT_DIR/run_bounded.py"
  fi
  REVIEW_GEMINI_STARTED_FILE="$USAGE_MARKER" exec "$PY" "$@" "$TIMEOUT" \
    "$INPUT_FILE" "$RAW_OUT" "$STDERR_OUT" "$MARKER_FILE" \
    gemini --approval-mode plan --admin-policy "$REVIEW_POLICY" \
      --allowed-mcp-server-names "review-no-mcp-${EMPTY_DIR##*.}" \
      -m "$MODEL" -o json -p "$PROMPT"
) &
RUNNER_PID=$!
rc=0
wait "$RUNNER_PID" || rc=$?
RUNNER_PID=""
# The logger runs in the caller's environment, after the bounded call. A
# missing helper or an unwritable log must leave the review output alone.
finish_usage "$rc"
exit "$rc"
