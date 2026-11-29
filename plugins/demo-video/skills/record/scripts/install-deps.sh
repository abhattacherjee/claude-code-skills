#!/usr/bin/env bash
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Exact versions, installed together in one pip call with numpy and the pyobjc
# dependencies pinned too, so nothing in the set floats. They need Python 3.12+.
PIP_PINS="pyobjc-framework-Quartz==13.0 opencv-python==4.14.0.94 numpy==2.5.4"
PIP_CONSTRAINTS="pyobjc-core==13.0
pyobjc-framework-Cocoa==13.0
pyobjc-framework-Quartz==13.0
opencv-python==4.14.0.94
numpy==2.5.4"
MIN_PYTHON="3.12"

usage() {
    cat <<HELP
Check, and with --install install, the dependencies for demo-video:record:
ffmpeg, python3 $MIN_PYTHON+ (checked), pyobjc-framework-Quartz, opencv-python and numpy.

USAGE:
    install-deps.sh [--install] [-h|--help]

Without --install it only checks. When something is missing it prints what it
would install and exits 3, and installs nothing: show that list to the user, ask,
then run again with --install.

With --install it installs ffmpeg with Homebrew and the Python packages at these
exact versions with \`python3 -m pip install --only-binary :all:\` (wheels only, so
no package build script runs), into the same python3 that runs the scripts:
    $PIP_PINS
Every package in this set is installed at its exact pin. A different installed version is
replaced, and the list above shows each change before you are asked. At the end it checks every
import again and exits 1 if one still fails. macOS only.

Exit codes: 0 everything is installed, 1 an error, 2 usage, 3 something is
missing and --install was not given.
HELP
}

INSTALL=false
case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --install) INSTALL=true ;;
    "") ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then
    echo "Unknown option: $2" >&2; usage >&2; exit 2
fi

echo "=== Demo Video (record) — Dependency Check ==="
echo ""

# Python 3, at least MIN_PYTHON. A python3 that cannot report its version counts as too old.
if ! command -v python3 &>/dev/null; then
    echo "  Error: Python 3 not found. Install Python $MIN_PYTHON or newer (for example: brew install python@3.13)." >&2
    exit 1
fi
PY_VERSION="$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)"
if ! [[ "$PY_VERSION" =~ ^3\.([0-9]+)$ ]] || [[ "${BASH_REMATCH[1]}" -lt 12 ]]; then
    echo "  Error: python3 ($(command -v python3)) is version ${PY_VERSION:-unknown}; the pinned packages need Python $MIN_PYTHON or newer." >&2
    echo "  Use a newer python3 first on PATH, for example a virtual environment:" >&2
    echo "      /opt/homebrew/bin/python3.13 -m venv ~/.venvs/demo-video && source ~/.venvs/demo-video/bin/activate" >&2
    exit 1
fi
echo "  python3:                   $PY_VERSION ($(command -v python3))"

# module_ok <import statement>
module_ok() { python3 -c "$1" 2>/dev/null; }

NEED_FFMPEG=false
NEED_PIP=false
if command -v ffmpeg &>/dev/null; then
    echo "  ffmpeg:                    installed ($(ffmpeg -version 2>&1 | head -1 | cut -d' ' -f3))"
else
    echo "  ffmpeg:                    missing"
    NEED_FFMPEG=true
fi
for check in "pyobjc-framework-Quartz|from Quartz import CGEventCreate" "opencv-python|import cv2" "numpy|import numpy"; do
    name="${check%%|*}"
    if module_ok "${check#*|}"; then
        printf '  %-26s installed\n' "$name:"
    else
        printf '  %-26s missing\n' "$name:"
        NEED_PIP=true
    fi
done

# When anything Python is missing, the whole pinned set is installed, so every package ends at its
# exact pin and nothing floats. print_version_changes shows which installed versions will change.
# installed_version prints the installed version, or nothing when the package is absent.
installed_version() {
    python3 -c 'import importlib.metadata as m, sys; print(m.version(sys.argv[1]))' "$1" 2>/dev/null || true
}
print_version_changes() {
    echo "Versions that would change:"
    local line name pin have changed=false
    while IFS= read -r line; do
        name="${line%%==*}"
        pin="${line#*==}"
        have="$(installed_version "$name")"
        if [[ "$have" != "$pin" ]]; then
            printf '  %s: %s -> %s\n' "$name" "${have:-not installed}" "$pin"
            changed=true
        fi
    done <<< "$PIP_CONSTRAINTS"
    $changed || echo "  (none)"
}

if ! $NEED_FFMPEG && ! $NEED_PIP; then
    echo ""
    echo "All dependencies installed."
    exit 0
fi

if ! $INSTALL; then
    echo ""
    echo "Would install:"
    $NEED_FFMPEG && echo "  brew install ffmpeg"
    $NEED_PIP && echo "  python3 -m pip install --only-binary :all: $PIP_PINS"
    $NEED_PIP && print_version_changes
    echo "Ask the user, then run again with --install."
    exit 3
fi

if $NEED_FFMPEG; then
    echo "  ffmpeg:                    installing via Homebrew..."
    if command -v brew &>/dev/null; then
        brew install ffmpeg
    else
        echo "  Error: Homebrew not found. Install ffmpeg manually: https://ffmpeg.org" >&2
        exit 1
    fi
fi

# One pip call for the whole pinned set, with the full constraints file, so every package in the
# set ends at its exact pin and pip pins the dependencies it has to install too.
# A Python managed by Homebrew or the OS refuses (PEP 668, "externally-managed-environment");
# say how to get past that instead of showing pip's long error alone.
if $NEED_PIP; then
    print_version_changes
    echo "  python packages:           installing $PIP_PINS ..."
    CONSTRAINTS_FILE="$(mktemp "${TMPDIR:-/tmp}/demo-video-constraints.XXXXXX")"
    trap 'rm -f -- "$CONSTRAINTS_FILE"' EXIT
    printf '%s\n' "$PIP_CONSTRAINTS" > "$CONSTRAINTS_FILE"
    # shellcheck disable=SC2086  # PIP_PINS is a list of fixed words
    if out=$(python3 -m pip install --only-binary :all: -c "$CONSTRAINTS_FILE" $PIP_PINS 2>&1); then
        printf '%s\n' "$out" | tail -n 1
    else
        printf '%s\n' "$out" | tail -n 5 >&2
        if printf '%s' "$out" | grep -q "externally-managed-environment"; then
            cat >&2 <<MSG

  Error: this python3 ($(command -v python3)) is managed by Homebrew or the OS,
  so pip will not install into it (PEP 668). Use a virtual environment, then run
  this script again from it:
      python3 -m venv ~/.venvs/demo-video
      source ~/.venvs/demo-video/bin/activate
MSG
        else
            echo "  Error: python3 -m pip install failed (see above)." >&2
        fi
        exit 1
    fi
fi

# Check again: an install can "succeed" into another Python than the python3 on PATH.
FAILED=""
command -v ffmpeg &>/dev/null || FAILED="$FAILED ffmpeg"
module_ok "from Quartz import CGEventCreate" || FAILED="$FAILED pyobjc-framework-Quartz"
module_ok "import cv2" || FAILED="$FAILED opencv-python"
module_ok "import numpy" || FAILED="$FAILED numpy"
if [[ -n "$FAILED" ]]; then
    echo "" >&2
    echo "  Error: still missing after the install:$FAILED" >&2
    echo "  python3 here is $(command -v python3). Check that pip installed into it." >&2
    exit 1
fi

echo ""
echo "All dependencies installed."
echo ""
echo "Usage:"
echo "  $SCRIPT_DIR/record.sh"
echo "  $SCRIPT_DIR/record.sh --help"
echo ""
echo "Note: macOS will prompt for Screen Recording permission on first use."
echo "Grant it in: System Settings > Privacy & Security > Screen & System Audio Recording"
