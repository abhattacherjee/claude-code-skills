#!/usr/bin/env bash
set -eu

usage() {
  local rc="${1:-0}"
  cat <<EOF
Usage: $(basename "$0") --url-file <file> --out <path>

Download one background-music track that the music curator found.

The URL comes from a file, not the command line, so the shell never reads it:
write the curator's downloadUrl into the file with the Write tool. The file must
hold one https URL and nothing else (one trailing newline is fine).

The download is refused unless the URL, and the URL it ends at after
redirects, is on one of these hosts:
  assets.mixkit.co  cdn.pixabay.com  freemusicarchive.org  files.freemusicarchive.org
Any other host: download the track yourself in a browser. Never widen the list
to get past a refusal.

Exit codes: 0 downloaded, 1 refused or failed (nothing written), 2 usage.

Example:
  $(basename "$0") --url-file music-url.txt --out public/audio/bg-music-raw.mp3
EOF
  exit "$rc"
}

ALLOWED_HOSTS="assets.mixkit.co cdn.pixabay.com freemusicarchive.org files.freemusicarchive.org"
# The whole URL must match this, on the raw bytes. It has no @, quote, $, backtick, space or
# control character, so the host is exactly the text between "https://" and the next "/" or ":".
URL_RE='^https://([a-z0-9.-]+)(:443)?(/[A-Za-z0-9._~/%+=&?-]*)?$'
MAX_BYTES=52428800  # 50 MB

die() { printf 'Error: %s\n' "$1" >&2; exit 1; }

URL_FILE=""
OUT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --url-file|--out)
      [[ $# -ge 2 ]] || { echo "Option $1 needs a value" >&2; exit 2; } ;;
  esac
  case "$1" in
    --url-file) URL_FILE="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    -h|--help) usage 0 ;;
    *) echo "Unknown option: $1" >&2; usage 2 >&2 ;;
  esac
done
[[ -n "$URL_FILE" && -n "$OUT" ]] || usage 2 >&2

# host_of <url>: print the host when the URL passes URL_RE and the host is allowed; else fail.
host_of() {
  local url="$1" host h
  local LC_ALL=C
  [[ "$url" =~ $URL_RE ]] || return 1
  host="${BASH_REMATCH[1]}"
  for h in $ALLOWED_HOSTS; do
    if [[ "$host" == "$h" ]]; then
      printf '%s' "$host"
      return 0
    fi
  done
  return 1
}

[[ ! -L "$URL_FILE" ]] || die "the URL file is a symlink: $URL_FILE"
[[ -f "$URL_FILE" ]] || die "URL file not found: $URL_FILE"
# Read every byte (the x keeps a trailing newline), then allow at most one final LF.
RAW="$(cat -- "$URL_FILE"; printf x)"
RAW="${RAW%x}"
URL="${RAW%$'\n'}"
case "$URL" in
  *$'\n'*|*$'\r'*) die "the URL file must hold one URL on one line" ;;
esac
[[ -n "$URL" ]] || die "the URL file is empty"
# Bash drops NUL bytes when it reads a file, so compare the byte count with what was read.
SIZE="$(wc -c < "$URL_FILE" | tr -d ' ')"
[[ "$SIZE" == "$(LC_ALL=C; printf '%s' "${#RAW}")" ]] || die "the URL file holds bytes that are not part of a URL"
if ! host_of "$URL" >/dev/null; then
  die "refused: the URL is not a plain https URL on an allowed host ($ALLOWED_HOSTS). Download the track yourself in a browser."
fi

[[ ! -L "$OUT" ]] || die "--out is a symlink: $OUT"
OUT_DIR="$(dirname -- "$OUT")"
[[ -d "$OUT_DIR" ]] || die "the --out directory does not exist: $OUT_DIR"
command -v curl >/dev/null 2>&1 || die "curl is required"

TMP_OUT="$(mktemp "$OUT_DIR/.fetch-music.XXXXXX")"
trap 'rm -f -- "$TMP_OUT"' EXIT

# -L follows redirects; --proto-redir keeps every hop on https. The final URL is checked below.
if ! RESULT="$(curl -fsS -L --proto =https --proto-redir =https --max-redirs 5 \
    --max-filesize "$MAX_BYTES" --connect-timeout 20 --max-time 300 \
    -w '%{http_code} %{url_effective}' -o "$TMP_OUT" "$URL")"; then
  die "the download failed: $URL"
fi
CODE="${RESULT%% *}"
FINAL="${RESULT#* }"
[[ "$CODE" == 200 ]] || die "the server answered $CODE, not 200: $URL"
if ! host_of "$FINAL" >/dev/null; then
  die "refused: the download was redirected off the allowed hosts. Download the track yourself in a browser."
fi
[[ -s "$TMP_OUT" ]] || die "the download is empty: $URL"

mv -f -- "$TMP_OUT" "$OUT"
trap - EXIT
echo "Downloaded: $OUT"
