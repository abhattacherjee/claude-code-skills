#!/usr/bin/env bash
set -eu

# Context Shield — Manifest Manager
# Tracks content sources, batching, and progress across iterations.
# State persists on disk so ralph-loop iterations can resume.

SCRIPT_NAME="$(basename "$0")"

usage() {
  cat <<EOF
Usage: $SCRIPT_NAME <command> [options]

Commands:
  create   --task "description" [--output-dir DIR] [--batch-size N] [sources...]
           Create a new manifest from a list of content sources.
           By default, create a private directory for this run.
           Sources format: "type:location" where type is figma|url|file|wiki|codebase
           Examples:
             $SCRIPT_NAME create --task "Analyze designs" \\
               "figma:fileKey=abc,nodeId=1:2,label=Homepage" \\
               "url:https://example.com/docs,label=API Docs" \\
               "file:/path/to/large-file.md,label=Spec"

  status   --manifest /path/to/manifest.json
           Show progress: total, done, pending, current batch.

  next-batch --manifest /path/to/manifest.json [--batch-size N]
           Output the next batch of pending items as JSON array. Each item
           carries the manifest's "task".
           Default batch size: 4.

  mark-done --manifest /path/to/manifest.json --index N --summary "text" | --summary-file PATH
           Mark item at index N as done and store its distilled summary.
           Also clears an earlier failure, so it is the retry path.

  mark-failed --manifest /path/to/manifest.json --index N --reason "text" | --reason-file PATH
           Mark item at index N as failed (404, login wall, empty page) and store why.
           Failed items are not returned by next-batch; status reports BLOCKED
           once only failed items remain. Retry one with mark-done.

  Use the file form for agent output.

  reset    --manifest /path/to/manifest.json
           Reset all items to pending (clear summaries). Useful for re-processing.

  summaries --manifest /path/to/manifest.json
           Output all completed summaries as a combined report.

Options:
  -h, --help    Show this help message

Examples:
  # Create manifest for Figma + web research task
  $SCRIPT_NAME create --task "Analyze competitor UIs" \\
    "url:https://dribbble.com/shots/travel-app,label=Dribbble Travel" \\
    "url:https://behance.net/gallery/booking-ui,label=Behance Booking" \\
    "figma:fileKey=xYz123,nodeId=5:42,label=Current Homepage" \\
    "file:specs/stories/story-10.1.md,label=Story Spec"

  # Reuse the directory from the "Output:" line for <OUTPUT_DIR> below.
  $SCRIPT_NAME status --manifest "<OUTPUT_DIR>/manifest.json"

  # Get next batch for parallel agents
  $SCRIPT_NAME next-batch --manifest "<OUTPUT_DIR>/manifest.json" --batch-size 3

  # Mark item done after agent returns
  $SCRIPT_NAME mark-done --manifest "<OUTPUT_DIR>/manifest.json" --index 0 \\
    --summary-file "<OUTPUT_DIR>/reply-0.md"

  # Record a source the agent could not read
  $SCRIPT_NAME mark-failed --manifest "<OUTPUT_DIR>/manifest.json" --index 1 \\
    --reason "404 not found"

  # Collect all summaries for synthesis
  $SCRIPT_NAME summaries --manifest "<OUTPUT_DIR>/manifest.json"
EOF
  exit 0
}

# --- Helpers ---

die() { printf 'ERROR: %s\n' "$1" >&2; exit 1; }

require_jq() {
  command -v jq >/dev/null 2>&1 || die "jq is required but not installed"
}

require_uint() {
  local name="$1" value="$2" min="$3"
  if [[ "$value" =~ ^(0|[1-9][0-9]{0,8})$ ]] && [[ $((10#$value)) -ge "$min" ]]; then
    return 0
  fi
  die "$name must be an integer >= $min, got '$value'"
}

read_manifest_uint() {
  local name="$1" min="$2" value
  # A delimiter preserves trailing newlines through command substitution.
  # Render NUL as its JSON escape because Bash variables cannot hold it.
  value=$(jq -r --arg name "$name" \
    '.[$name] | tostring | gsub("\u0000"; "\\u0000") + "."' "$MANIFEST") || return 1
  value=${value%.}
  require_uint "$name" "$value" "$min"
  printf '%s\n' "$value"
}

# require_index <value>: an integer from 0 to (number of sources - 1). jq 1.7 reads -1 as
# "the last item" and any larger index pads the array with nulls, so check it here.
require_index() {
  local value="$1" total
  total=$(jq '.sources | length' "$MANIFEST")
  # No leading zeros: bash reads 08 as bad octal and 010 as 8, while jq reads 10.
  if ! [[ "$value" =~ ^(0|[1-9][0-9]{0,8})$ ]] || [[ $((10#$value)) -ge "$total" ]]; then
    die "Index must be an integer from 0 to $((total - 1)), got '$value'"
  fi
}

require_manifest() {
  [[ -n "${MANIFEST:-}" ]] || die "--manifest is required"
  [[ ! -L "$MANIFEST" ]] || die "Manifest is a symlink: $MANIFEST"
  [[ -f "$MANIFEST" ]] || die "Manifest not found: $MANIFEST"
}

require_reply_file() {
  local file="$1"
  [[ ! -L "$file" ]] || die "Reply file is a symlink: $file"
  [[ -f "$file" ]] || die "Reply file not found: $file"
  LC_ALL=C grep -q '[^[:space:]]' -- "$file" || die "Reply file is empty: $file"
}

write_manifest() (
  local MANIFEST="$1" tmp_file dir
  shift
  # No command substitution here: it would strip a newline from the end of the directory name.
  case "$MANIFEST" in
    */*) dir="${MANIFEST%/*}" ;;
    *) dir=. ;;
  esac
  [[ -n "$dir" ]] || dir=/
  tmp_file=$(mktemp "$dir/.manifest.XXXXXX")
  trap 'rm -f -- "$tmp_file"' EXIT
  jq "$@" > "$tmp_file"
  mv -f -- "$tmp_file" "$MANIFEST"
)

parse_source() {
  local raw="$1"
  local src_type="${raw%%:*}"
  local rest="${raw#*:}"

  # Validate type
  case "$src_type" in
    figma|url|file|wiki|codebase) ;;
    *) die "Unknown source type '$src_type'. Valid: figma, url, file, wiki, codebase" ;;
  esac

  # Parse key=value pairs from rest (comma-separated)
  local location="" label="" extra_json="{}"

  # Extract label if present
  if echo "$rest" | grep -q "label="; then
    label=$(echo "$rest" | sed 's/.*label=\([^,]*\).*/\1/')
    rest=$(echo "$rest" | sed 's/,*label=[^,]*//' | sed 's/^,//' | sed 's/,$//')
  fi

  case "$src_type" in
    figma)
      local file_key="" node_id=""
      if echo "$rest" | grep -q "fileKey="; then
        file_key=$(echo "$rest" | sed 's/.*fileKey=\([^,]*\).*/\1/')
      fi
      if echo "$rest" | grep -q "nodeId="; then
        node_id=$(echo "$rest" | sed 's/.*nodeId=\([^,]*\).*/\1/')
      fi
      location="figma://$file_key/$node_id"
      extra_json=$(jq -n --arg fk "$file_key" --arg ni "$node_id" \
        '{fileKey: $fk, nodeId: $ni}')
      ;;
    url|wiki)
      # Rest is the URL (after removing label)
      location="$rest"
      ;;
    file|codebase)
      location="$rest"
      ;;
  esac

  [[ -z "$label" ]] && label="$location"

  jq -n \
    --arg type "$src_type" \
    --arg location "$location" \
    --arg lbl "$label" \
    --arg status "pending" \
    --argjson extra "$extra_json" \
    '{type: $type, location: $location, "label": $lbl, status: $status, summary: null} + {extra: $extra}'
}

# --- Commands ---

cmd_create() {
  local task="" output_dir="" batch_size=4
  local sources=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --task) task="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      --output-dir)
        output_dir="${2:-}"
        [[ -n "$output_dir" ]] || die "--output-dir requires a directory"
        shift $(($# > 1 ? 2 : 1)) ;;
      --batch-size)
        batch_size="${2:-}"
        require_uint --batch-size "$batch_size" 1
        shift $(($# > 1 ? 2 : 1)) ;;
      -*) die "Unknown option: $1" ;;
      *) sources+=("$1"); shift ;;
    esac
  done

  [[ -n "$task" ]] || die "--task is required"
  [[ ${#sources[@]} -gt 0 ]] || die "At least one source is required"

  # Build sources JSON array
  local items_json="[]"
  local idx=0
  for src in "${sources[@]}"; do
    local item_json
    item_json=$(parse_source "$src")
    items_json=$(echo "$items_json" | jq --argjson item "$item_json" --argjson idx "$idx" \
      '. + [$item + {index: $idx}]')
    idx=$((idx + 1))
  done

  if [[ -z "$output_dir" ]]; then
    local tmp_root="${TMPDIR:-/tmp}"
    output_dir=$(mktemp -d "${tmp_root%/}/cs-XXXXXXXX")
  else
    # Check the final directory entry even when the caller includes a trailing / or /.
    while [[ "$output_dir" != / ]]; do
      case "$output_dir" in
        */) output_dir=${output_dir%/} ;;
        */.) output_dir=${output_dir%.} ;;
        *) break ;;
      esac
    done
    [[ ! -L "$output_dir" ]] || die "Output directory is a symlink: $output_dir"
    if [[ ! -e "$output_dir" ]]; then
      (umask 077 && mkdir -p -- "$output_dir")
    fi
    # Check again: the path may have changed between the first check and mkdir.
    [[ ! -L "$output_dir" ]] || die "Output directory is a symlink: $output_dir"
    [[ -d "$output_dir" ]] || die "Output path is not a directory: $output_dir"
    [[ -O "$output_dir" ]] || die "Output directory is not owned by the current user: $output_dir"
    # find reads a leading "-" or "!" as an option or expression, so give it a ./ path.
    local hits
    local probe="$output_dir"
    [[ "$probe" == /* ]] || probe="./$probe"
    if ! hits=$(find "$probe" -prune \( -perm -020 -o -perm -002 \) -print); then
      die "Cannot check the permissions of the output directory: $output_dir"
    fi
    [[ -z "$hits" ]] || die "Output directory is writable by other users: $output_dir"
  fi
  local manifest_path="$output_dir/manifest.json"
  [[ ! -L "$manifest_path" ]] || die "Manifest is a symlink: $manifest_path"
  [[ ! -d "$manifest_path" ]] || die "Manifest is a directory: $manifest_path"

  # Create manifest
  write_manifest "$manifest_path" -n \
    --arg task "$task" \
    --arg outputDir "$output_dir" \
    --argjson batchSize "$batch_size" \
    --argjson sources "$items_json" \
    --arg createdAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{
      task: $task,
      outputDir: $outputDir,
      batchSize: $batchSize,
      currentBatch: 0,
      iteration: 1,
      createdAt: $createdAt,
      sources: $sources
    }'

  echo "Manifest created: $manifest_path"
  echo "  Task:    $task"
  echo "  Sources: ${#sources[@]}"
  echo "  Batches: $(( (${#sources[@]} + batch_size - 1) / batch_size )) (batch size: $batch_size)"
  echo "  Output:  $output_dir"
}

cmd_status() {
  require_manifest

  local total pending done failed
  total=$(jq '.sources | length' "$MANIFEST")
  done=$(jq '[.sources[] | select(.status == "done")] | length' "$MANIFEST")
  pending=$(jq '[.sources[] | select(.status == "pending")] | length' "$MANIFEST")
  failed=$(jq '[.sources[] | select(.status == "failed")] | length' "$MANIFEST")
  local batch_size current_batch iteration task
  batch_size=$(read_manifest_uint batchSize 1)
  current_batch=$(read_manifest_uint currentBatch 0)
  iteration=$(read_manifest_uint iteration 1)
  task=$(jq -r '.task' "$MANIFEST")
  local total_batches=$(( (total + batch_size - 1) / batch_size ))

  echo "Task:       $task"
  echo "Progress:   $done/$total done ($pending pending, $failed failed)"
  echo "Batch:      $((current_batch + 1))/$total_batches (size: $batch_size)"
  echo "Iteration:  $iteration"
  echo ""

  if [[ "$pending" -eq 0 && "$failed" -eq 0 ]]; then
    echo "STATUS: COMPLETE — all sources processed"
  elif [[ "$pending" -eq 0 && "$failed" -gt 0 ]]; then
    echo "STATUS: BLOCKED — $failed failed items need retry"
  else
    echo "STATUS: IN PROGRESS — $pending items remaining"
  fi
}

cmd_next_batch() {
  require_manifest

  local batch_size
  batch_size=$(read_manifest_uint batchSize 1)

  # Override from CLI if provided
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --batch-size) batch_size="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      *) shift ;;
    esac
  done

  require_uint --batch-size "$batch_size" 1

  # Get next N pending items, each with the manifest's task (the distiller reads it)
  jq --argjson n "$batch_size" \
    '.task as $t | [.sources[] | select(.status == "pending")] | .[:$n] | map(. + {task: $t})' "$MANIFEST"
}

cmd_mark_done() {
  require_manifest

  local index="" summary="" summary_file="" has_summary=0 has_summary_file=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --index) index="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      --summary) has_summary=1; summary="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      --summary-file) has_summary_file=1; summary_file="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      *) shift ;;
    esac
  done

  [[ -n "$index" ]] || die "--index is required"
  [[ "$has_summary" == 0 || "$has_summary_file" == 0 ]] || die "Use --summary or --summary-file, not both"
  [[ -n "$summary" || -n "$summary_file" ]] || die "--summary is required"
  require_index "$index"

  local summary_args
  if [[ -n "$summary_file" ]]; then
    require_reply_file "$summary_file"
    summary_args=(--rawfile summary "$summary_file")
  else
    summary_args=(--arg summary "$summary")
  fi

  # A completed source also clears an earlier failure.
  write_manifest "$MANIFEST" --argjson idx "$index" "${summary_args[@]}" \
    '.sources[$idx].status = "done" | .sources[$idx].summary = $summary | del(.sources[$idx].reason)' \
    "$MANIFEST"

  local label
  label=$(jq -r --argjson idx "$index" '.sources[$idx].label' "$MANIFEST")
  echo "Marked done: [$index] $label"
}

cmd_mark_failed() {
  require_manifest

  local index="" reason="" reason_file="" has_reason=0 has_reason_file=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --index) index="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      --reason) has_reason=1; reason="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      --reason-file) has_reason_file=1; reason_file="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
      *) shift ;;
    esac
  done

  [[ -n "$index" ]] || die "--index is required"
  [[ "$has_reason" == 0 || "$has_reason_file" == 0 ]] || die "Use --reason or --reason-file, not both"
  [[ -n "$reason" || -n "$reason_file" ]] || die "--reason is required"
  require_index "$index"

  local reason_args
  if [[ -n "$reason_file" ]]; then
    require_reply_file "$reason_file"
    reason_args=(--rawfile reason "$reason_file")
  else
    reason_args=(--arg reason "$reason")
  fi

  write_manifest "$MANIFEST" --argjson idx "$index" "${reason_args[@]}" \
    '.sources[$idx].status = "failed" | .sources[$idx].summary = null | .sources[$idx].reason = $reason' \
    "$MANIFEST"

  local label
  label=$(jq -r --argjson idx "$index" '.sources[$idx].label' "$MANIFEST")
  echo "Marked failed: [$index] $label"
}

cmd_reset() {
  require_manifest

  write_manifest "$MANIFEST" '.sources[].status = "pending" | .sources[].summary = null | del(.sources[].reason) | .currentBatch = 0 | .iteration = 1' \
    "$MANIFEST"
  echo "Reset all items to pending"
}

cmd_summaries() {
  require_manifest

  local task
  task=$(jq -r '.task' "$MANIFEST")
  echo "# Distilled Summaries: $task"
  echo ""

  jq -r '.sources[] | select(.status == "done") |
    "## [\(.index)] \(.label) (\(.type))\n\(.summary)\n"' "$MANIFEST"

  local failed
  failed=$(jq '[.sources[] | select(.status == "failed")] | length' "$MANIFEST")
  if [[ "$failed" -gt 0 ]]; then
    echo "---"
    echo "*$failed sources failed and have no summary:*"
    jq -r '.sources[] | select(.status == "failed") |
      "- [\(.index)] \(.label) (\(.type)): \(.reason // "no reason given")"' "$MANIFEST"
    echo ""
  fi

  local pending
  pending=$(jq '[.sources[] | select(.status == "pending")] | length' "$MANIFEST")
  if [[ "$pending" -gt 0 ]]; then
    echo "---"
    echo "*$pending items still pending*"
  fi
}

# --- Main ---

[[ $# -eq 0 ]] && usage

COMMAND="$1"; shift

case "$COMMAND" in
  -h|--help) usage ;;
  create)
    require_jq
    cmd_create "$@"
    ;;
  status)
    require_jq
    MANIFEST=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --manifest) MANIFEST="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
        *) shift ;;
      esac
    done
    require_manifest
    cmd_status
    ;;
  next-batch)
    require_jq
    MANIFEST=""
    local_args=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --manifest) MANIFEST="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
        *) local_args+=("$1"); shift ;;
      esac
    done
    require_manifest
    cmd_next_batch ${local_args[@]+"${local_args[@]}"}
    ;;
  mark-done)
    require_jq
    MANIFEST=""
    local_args=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --manifest) MANIFEST="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
        *) local_args+=("$1"); shift ;;
      esac
    done
    require_manifest
    cmd_mark_done ${local_args[@]+"${local_args[@]}"}
    ;;
  mark-failed)
    require_jq
    MANIFEST=""
    local_args=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --manifest) MANIFEST="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
        *) local_args+=("$1"); shift ;;
      esac
    done
    require_manifest
    cmd_mark_failed ${local_args[@]+"${local_args[@]}"}
    ;;
  reset)
    require_jq
    MANIFEST=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --manifest) MANIFEST="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
        *) shift ;;
      esac
    done
    require_manifest
    cmd_reset
    ;;
  summaries)
    require_jq
    MANIFEST=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --manifest) MANIFEST="${2:-}"; shift $(($# > 1 ? 2 : 1)) ;;
        *) shift ;;
      esac
    done
    require_manifest
    cmd_summaries
    ;;
  *)
    die "Unknown command: $COMMAND. Run '$SCRIPT_NAME --help' for usage."
    ;;
esac
