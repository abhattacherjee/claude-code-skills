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

The download is refused unless the URL is on one of these hosts, and so is every
redirect hop. Each hop is checked before it is followed, so a host that is not on
the list is never contacted (at most 5 redirects, https only):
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
# A redirect URL comes from the server, not the model, and only ever goes to curl as one argument
# (never into a shell string). So the path may hold any printable ASCII: a signed CDN query with
# commas or semicolons is fine. The host part is the same, and nothing but ":443", "/" or the end
# may follow it, so an "@" in the authority cannot pass.
HOP_RE='^https://([a-z0-9.-]+)(:443)?(/[!-~]*)?$'
MAX_REDIRECTS=5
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

# host_of <url> [regex]: print the host when the URL passes the regex (default URL_RE) and the
# host is allowed; else fail.
host_of() {
  local url="$1" re="${2:-$URL_RE}" host h
  local LC_ALL=C
  [[ "$url" =~ $re ]] || return 1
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
# mv would drop the file inside a directory, or write through a fifo or device.
[[ ! -e "$OUT" || -f "$OUT" ]] || die "--out exists and is not a regular file: $OUT"
OUT_DIR="$(dirname -- "$OUT")"
[[ -d "$OUT_DIR" ]] || die "the --out directory does not exist: $OUT_DIR"
command -v curl >/dev/null 2>&1 || die "curl is required"

TMP_OUT="$(mktemp "$OUT_DIR/.fetch-music.XXXXXX")"
trap 'rm -f -- "$TMP_OUT"' EXIT

# Follow redirects by hand: --max-redirs 0 makes curl stop at the first answer, and each redirect
# URL is checked here before the next request, so a host that is not allowed is never contacted.
# -q must be the first argument: curl reads ~/.curlrc unless it is, and a config line such as
# "location" would make curl follow redirects itself. --globoff sends { } [ ] in a hop URL
# literally, as one request, instead of expanding them into several.
CUR="$URL"
HOPS=0
while :; do
  : > "$TMP_OUT"
  if ! RESULT="$(curl -q -fsS --globoff --proto =https --max-redirs 0 \
      --max-filesize "$MAX_BYTES" --connect-timeout 20 --max-time 300 \
      -w '%{http_code} %{redirect_url}' -o "$TMP_OUT" "$CUR")"; then
    die "the download failed: $CUR"
  fi
  CODE="${RESULT%% *}"
  NEXT="${RESULT#"$CODE"}"
  NEXT="${NEXT# }"
  case "$CODE" in
    200) break ;;
    301|302|303|307|308)
      [[ "$HOPS" -lt "$MAX_REDIRECTS" ]] || die "refused: more than $MAX_REDIRECTS redirects: $URL"
      HOPS=$((HOPS + 1))
      if ! host_of "$NEXT" "$HOP_RE" >/dev/null; then
        die "refused: a redirect leads off the allowed hosts. Download the track yourself in a browser."
      fi
      CUR="$NEXT" ;;
    *) die "refused: the server answered ${CODE:-nothing}, not 200: $CUR" ;;
  esac
done
[[ -s "$TMP_OUT" ]] || die "the download is empty: $CUR"

mv -f -- "$TMP_OUT" "$OUT"
trap - EXIT
echo "Downloaded: $OUT"
