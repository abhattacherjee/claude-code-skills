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
Only the missing ones are named in the pip call. Anything already installed is left alone:
it is not named, and it is not pinned in the constraints file. pip may still upgrade an
installed package if a missing one needs a newer version; it tells you when it does. At the end
it checks every import again and exits 1 if one still fails. macOS only.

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
# Only the missing packages are installed, each at its exact pin from PIP_PINS.
MISSING_PINS=""
MISSING_NAMES=""
for check in "pyobjc-framework-Quartz|from Quartz import CGEventCreate" "opencv-python|import cv2" "numpy|import numpy"; do
    name="${check%%|*}"
    if module_ok "${check#*|}"; then
        printf '  %-26s installed\n' "$name:"
    else
        printf '  %-26s missing\n' "$name:"
        NEED_PIP=true
        MISSING_NAMES="$MISSING_NAMES $name "
        for pin in $PIP_PINS; do
            [[ "${pin%%==*}" == "$name" ]] && MISSING_PINS="${MISSING_PINS:+$MISSING_PINS }$pin"
        done
    fi
done

if ! $NEED_FFMPEG && ! $NEED_PIP; then
    echo ""
    echo "All dependencies installed."
    exit 0
fi

if ! $INSTALL; then
    echo ""
    echo "Would install:"
    $NEED_FFMPEG && echo "  brew install ffmpeg"
    $NEED_PIP && echo "  python3 -m pip install --only-binary :all: $MISSING_PINS"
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

# One pip call for the missing packages: pip resolves their dependencies once, against constraints
# for the missing packages only (plus the pyobjc packages Quartz needs). So a dependency pip has to
# install is pinned too, and a package that is already installed is not pinned by us: pip leaves
# it alone unless a missing package needs a different version, and then it says so.
# A Python managed by Homebrew or the OS refuses (PEP 668, "externally-managed-environment");
# say how to get past that instead of showing pip's long error alone.
if $NEED_PIP; then
    echo "  python packages:           installing $MISSING_PINS ..."
    CONSTRAINTS_FILE="$(mktemp "${TMPDIR:-/tmp}/demo-video-constraints.XXXXXX")"
    trap 'rm -f -- "$CONSTRAINTS_FILE"' EXIT
    : > "$CONSTRAINTS_FILE"
    while IFS= read -r line; do
        cname="${line%%==*}"
        case "$cname" in
            pyobjc-core|pyobjc-framework-Cocoa) want=false; [[ "$MISSING_NAMES" == *" pyobjc-framework-Quartz "* ]] && want=true ;;
            *) want=false; [[ "$MISSING_NAMES" == *" $cname "* ]] && want=true ;;
        esac
        if $want; then printf '%s\n' "$line" >> "$CONSTRAINTS_FILE"; fi
    done <<< "$PIP_CONSTRAINTS"
    # shellcheck disable=SC2086  # MISSING_PINS is a list of fixed words taken from PIP_PINS
    if out=$(python3 -m pip install --only-binary :all: -c "$CONSTRAINTS_FILE" $MISSING_PINS 2>&1); then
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
