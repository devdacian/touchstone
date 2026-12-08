#!/usr/bin/env bash
# external-review-codex.sh — deterministic wrapper for the Codex / GPT external
# cross-model reviewer (Claude Code / Gemini-or-Claude agy orchestrator ->
# `codex exec` / GPT reviewer).
#
# Sibling to external-review-claude.sh (Claude) and external-review-agy.sh
# (Antigravity). Owns ONLY deterministic invocation: billing-route env scrub,
# fail-closed ChatGPT-subscription preflight (`codex login status`), sterility
# feature disables, model/effort pins, pre-touch collision checks, process-tree
# watchdog, capture wiring, and structural JSONL + schema validation on
# --findings. See TOUCHSTONE.md and references/runtime-claude.md.
#
# Exit codes:
#   0 — HEALTHY round: turn.completed present, no turn.failed or non-reconnect
#       error event, AND --findings validates against --schema.
#   1 — UNHEALTHY round: missing turn.completed, provider failure event,
#       watchdog timeout, or empty/invalid findings.
#   2 — usage / config error (missing arg, unreadable/unsupported schema, bad
#       --cd, path collision, unwritable output).
#   3 — AUTH/BILLING preflight FAILED (fail-closed, no inference spend): codex
#       binary unavailable or not logged in using a ChatGPT subscription.

set -uo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: external-review-codex.sh --prompt <file> --schema <file> --findings <file> --log <file>
                                --cd <repo>
                                [--model <model>] [--effort <effort>]
                                [--round <id>]
                                [--web-search <on|off>]
                                [--watchdog-seconds <N>]
                                [--wrapper-stderr-log <file>]
       external-review-codex.sh --check-auth [--wrapper-stderr-log <file>]

  --check-auth    No-spend subscription auth check via `codex login status`.
                  Exits 0 (AUTH OK), 3 (AUTH PREFLIGHT FAILED), or 2 (config).
  --prompt        Assembled reviewer prompt-file (piped on bare stdin).
  --schema        JSON-schema file passed to codex --output-schema.
  --findings      Output path for the structured final message (codex -o).
  --log           Output path for the JSONL event stream (redirected stdout).
  --cd            REQUIRED. Repo directory the reviewer starts in.
  --model         Reviewer model pin (default: gpt-6.1-sol).
  --effort        Reasoning effort (default: high).
  --round         OPTIONAL round id for USAGE / watchdog markers (default: unknown).
  --web-search    Enable Codex hosted web_search: on|off (default: off).
  --watchdog-seconds  Per-round wall-clock cap (default: 1800). Must be a positive integer.
  --wrapper-stderr-log OPTIONAL durable copy of wrapper-owned stderr markers.
EOF
}

SCRUB=(env -u OPENAI_API_KEY -u CODEX_API_KEY)

CD_DIR=""
MODEL="gpt-6.1-sol"
EFFORT="high"
PROMPT=""
SCHEMA=""
FINDINGS=""
LOG=""
ROUND="unknown"
WATCHDOG_SECONDS="1800"
WEB_SEARCH="off"
WRAPPER_STDERR_LOG=""
CHECK_AUTH=0
WRAPPER_LOG_READY=0

wrapper_log() {
  printf '%s\n' "$*" >&2
  if [ "${WRAPPER_LOG_READY:-0}" = "1" ] && [ -n "${WRAPPER_STDERR_LOG:-}" ]; then
    { printf '%s\n' "$*" >> "$WRAPPER_STDERR_LOG"; } 2>/dev/null || true
  fi
}

require_val() {
  if [ "$2" -lt 2 ]; then
    echo "error: $1 requires a value" >&2
    exit 2
  fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    --prompt)             require_val "$1" "$#"; PROMPT="$2";             shift 2 ;;
    --schema)             require_val "$1" "$#"; SCHEMA="$2";             shift 2 ;;
    --findings)           require_val "$1" "$#"; FINDINGS="$2";           shift 2 ;;
    --log)                require_val "$1" "$#"; LOG="$2";                shift 2 ;;
    --cd)                 require_val "$1" "$#"; CD_DIR="$2";             shift 2 ;;
    --model)              require_val "$1" "$#"; MODEL="$2";              shift 2 ;;
    --effort)             require_val "$1" "$#"; EFFORT="$2";             shift 2 ;;
    --round)              require_val "$1" "$#"; ROUND="$2";              shift 2 ;;
    --web-search)         require_val "$1" "$#"; WEB_SEARCH="$2";         shift 2 ;;
    --watchdog-seconds)   require_val "$1" "$#"; WATCHDOG_SECONDS="$2";   shift 2 ;;
    --wrapper-stderr-log) require_val "$1" "$#"; WRAPPER_STDERR_LOG="$2"; shift 2 ;;
    --check-auth)         CHECK_AUTH=1;                                   shift ;;
    -h|--help)            usage; exit 2 ;;
    *)                    echo "error: unknown argument: $1" >&2; usage; exit 2 ;;
  esac
done

case "$WATCHDOG_SECONDS" in
  ''|*[!0-9]*|0|0*)
    echo "error: --watchdog-seconds must be a positive integer: $WATCHDOG_SECONDS" >&2
    exit 2
    ;;
esac

case "$WEB_SEARCH" in
  on|off) ;;
  *) echo "error: --web-search must be 'on' or 'off': $WEB_SEARCH" >&2; exit 2 ;;
esac

abspath() {
  local d b
  d="$(dirname "$1")"
  b="$(basename "$1")"
  d="$(cd "$d" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s\n' "$d" "$b"
}

same_path() {
  local a b ak bk
  a="$1"
  b="$2"
  ak="$(python3 -I -B -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$a")" || return 1
  bk="$(python3 -I -B -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$b")" || return 1
  [ "$ak" = "$bk" ] && return 0
  { [ -e "$a" ] && [ -e "$b" ] && [ "$a" -ef "$b" ]; } && return 0
  return 1
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

if [ "$CHECK_AUTH" -eq 1 ]; then
  for req in "prompt:$PROMPT" "schema:$SCHEMA" "findings:$FINDINGS" "log:$LOG" "cd:$CD_DIR"; do
    if [ -n "${req#*:}" ]; then
      echo "error: --check-auth takes no review paths (got --${req%%:*})" >&2
      exit 2
    fi
  done
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    WRAPPER_STDERR_LOG="$(abspath "$WRAPPER_STDERR_LOG")" || { echo "error: cannot resolve --wrapper-stderr-log parent dir" >&2; exit 2; }
    WRAPPER_STDERR_DIR="$(dirname "$WRAPPER_STDERR_LOG")"
    { [ -d "$WRAPPER_STDERR_DIR" ] && [ -w "$WRAPPER_STDERR_DIR" ]; } || { echo "error: --wrapper-stderr-log parent directory missing or not writable: $WRAPPER_STDERR_DIR" >&2; exit 2; }
    [ ! -d "$WRAPPER_STDERR_LOG" ] || { echo "error: --wrapper-stderr-log points to a directory, not a file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
    : > "$WRAPPER_STDERR_LOG" || { echo "error: cannot create/truncate --wrapper-stderr-log file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
    WRAPPER_LOG_READY=1
  fi
else
  for req in "prompt:$PROMPT" "schema:$SCHEMA" "findings:$FINDINGS" "log:$LOG" "cd:$CD_DIR"; do
    name="${req%%:*}"
    val="${req#*:}"
    if [ -z "$val" ]; then
      echo "error: missing required --$name" >&2
      usage
      exit 2
    fi
  done

  { [ -f "$PROMPT" ] && [ -r "$PROMPT" ]; } || { echo "error: prompt file not found or not readable: $PROMPT" >&2; exit 2; }
  { [ -f "$SCHEMA" ] && [ -r "$SCHEMA" ]; } || { echo "error: schema file not found or not readable: $SCHEMA" >&2; exit 2; }
  [ -d "$CD_DIR" ] || { echo "error: --cd directory not found: $CD_DIR" >&2; exit 2; }

  if [ ! -f "$SCRIPT_DIR/validate_external_review_output.py" ]; then
    echo "error: sibling validator missing: $SCRIPT_DIR/validate_external_review_output.py" >&2
    exit 2
  fi

  python3 -I -B - "$SCHEMA" "$SCRIPT_DIR" <<'PY' || { echo "error: schema file is invalid or uses unsupported keywords: $SCHEMA" >&2; exit 2; }
import json, sys
sys.path.insert(0, sys.argv[2])
from validate_external_review_output import validate_schema_definition
try:
    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        schema = json.load(fh)
except (OSError, json.JSONDecodeError, ValueError):
    sys.exit(1)
if validate_schema_definition(schema):
    sys.exit(1)
PY

  PROMPT="$(abspath "$PROMPT")"     || { echo "error: cannot resolve --prompt path" >&2; exit 2; }
  SCHEMA="$(abspath "$SCHEMA")"     || { echo "error: cannot resolve --schema path" >&2; exit 2; }
  FINDINGS="$(abspath "$FINDINGS")" || { echo "error: cannot resolve --findings parent dir" >&2; exit 2; }
  LOG="$(abspath "$LOG")"           || { echo "error: cannot resolve --log parent dir" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    WRAPPER_STDERR_LOG="$(abspath "$WRAPPER_STDERR_LOG")" || { echo "error: cannot resolve --wrapper-stderr-log parent dir" >&2; exit 2; }
  fi

  LOG_DIR="$(dirname "$LOG")"
  { [ -d "$LOG_DIR" ] && [ -w "$LOG_DIR" ]; } || { echo "error: --log parent directory missing or not writable: $LOG_DIR" >&2; exit 2; }
  [ ! -d "$LOG" ] || { echo "error: --log points to a directory, not a file: $LOG" >&2; exit 2; }
  FINDINGS_DIR="$(dirname "$FINDINGS")"
  { [ -d "$FINDINGS_DIR" ] && [ -w "$FINDINGS_DIR" ]; } || { echo "error: --findings parent directory missing or not writable: $FINDINGS_DIR" >&2; exit 2; }
  [ ! -d "$FINDINGS" ] || { echo "error: --findings points to a directory, not a file: $FINDINGS" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    WRAPPER_STDERR_DIR="$(dirname "$WRAPPER_STDERR_LOG")"
    { [ -d "$WRAPPER_STDERR_DIR" ] && [ -w "$WRAPPER_STDERR_DIR" ]; } || { echo "error: --wrapper-stderr-log parent directory missing or not writable: $WRAPPER_STDERR_DIR" >&2; exit 2; }
    [ ! -d "$WRAPPER_STDERR_LOG" ] || { echo "error: --wrapper-stderr-log points to a directory, not a file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
  fi

  # Pre-touch collision checks across ALL input/output and output/output pairs
  # BEFORE creating or truncating any file.
  OUTPUT_PATHS=("$LOG" "$FINDINGS")
  OUTPUT_LABELS=("--log" "--findings")
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    OUTPUT_PATHS+=("$WRAPPER_STDERR_LOG")
    OUTPUT_LABELS+=("--wrapper-stderr-log")
  fi

  for in_path in "$PROMPT" "$SCHEMA"; do
    for out_path in "${OUTPUT_PATHS[@]}"; do
      if same_path "$in_path" "$out_path"; then
        echo "error: input and output paths must be distinct (collision: $in_path == $out_path)" >&2
        exit 2
      fi
    done
  done

  for i in "${!OUTPUT_PATHS[@]}"; do
    j=$((i + 1))
    while [ "$j" -lt "${#OUTPUT_PATHS[@]}" ]; do
      if same_path "${OUTPUT_PATHS[$i]}" "${OUTPUT_PATHS[$j]}"; then
        echo "error: ${OUTPUT_LABELS[$i]} and ${OUTPUT_LABELS[$j]} must be distinct files (collision: ${OUTPUT_PATHS[$i]} == ${OUTPUT_PATHS[$j]})" >&2
        exit 2
      fi
      j=$((j + 1))
    done
  done

  : > "$LOG"      || { echo "error: cannot create/write --log file: $LOG" >&2; exit 2; }
  : > "$FINDINGS" || { echo "error: cannot create/write --findings file: $FINDINGS" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    : > "$WRAPPER_STDERR_LOG" || { echo "error: cannot create/write --wrapper-stderr-log file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
    WRAPPER_LOG_READY=1
  fi
fi

# ---- AUTH/BILLING fail-closed preflight (zero inference spend) --------------
if ! command -v codex >/dev/null 2>&1; then
  wrapper_log "external-review-codex: AUTH PREFLIGHT FAILED (codex binary not found in PATH)"
  exit 3
fi

AUTH_OUT="$("${SCRUB[@]}" codex login status 2>&1)"
AUTH_STATUS=$?
if [ "$AUTH_STATUS" -ne 0 ]; then
  wrapper_log "external-review-codex: AUTH PREFLIGHT FAILED (login-status-exit=$AUTH_STATUS)"
  exit 3
fi
case "$AUTH_OUT" in
  *"Logged in using ChatGPT"*)
    wrapper_log "external-review-codex: AUTH OK (ChatGPT subscription) -- proceeding"
    ;;
  *)
    wrapper_log "external-review-codex: AUTH PREFLIGHT FAILED (non-subscription auth: $(printf '%s' "$AUTH_OUT" | tr '\n' ' '))"
    exit 3
    ;;
esac

if [ "$CHECK_AUTH" -eq 1 ]; then
  exit 0
fi

_descendant_pids() {
  _dp_ps=$(ps -eo pid=,ppid= 2>/dev/null)
  _dp_frontier="$1"
  while [ -n "$_dp_frontier" ]; do
    _dp_next=""
    for _dp_p in $_dp_frontier; do
      _dp_kids=$(printf '%s\n' "$_dp_ps" | awk -v P="$_dp_p" '$2==P{print $1}')
      if [ -n "$_dp_kids" ]; then
        printf '%s\n' $_dp_kids
        _dp_next="$_dp_next $_dp_kids"
      fi
    done
    _dp_frontier="$_dp_next"
  done
}

kill_review_group() {
  [ -n "${REVIEW_PID:-}" ] || return 0
  if ! kill -0 "$REVIEW_PID" 2>/dev/null && ! kill -0 -- "-$REVIEW_PID" 2>/dev/null; then
    return 0
  fi
  _targets="$REVIEW_PID $(_descendant_pids "$REVIEW_PID")"
  kill -TERM $_targets 2>/dev/null
  kill -TERM -- "-$REVIEW_PID" 2>/dev/null
  _waited=0
  while [ "$_waited" -lt 10 ]; do
    kill -0 "$REVIEW_PID" 2>/dev/null || break
    sleep 1
    _waited=$((_waited + 1))
  done
  kill -KILL $_targets 2>/dev/null
  kill -KILL -- "-$REVIEW_PID" 2>/dev/null
  return 0
}

WEB_SEARCH_ARGS=()
WEB_SEARCH_CFG=()
if [ "$WEB_SEARCH" = "on" ]; then
  WEB_SEARCH_ARGS=(--search)
else
  WEB_SEARCH_CFG=(-c web_search=disabled)
fi

FEATURE_ARGS=()
for feature in plugins apps remote_plugin plugin_sharing skill_search \
  skill_mcp_dependency_install browser_use browser_use_external computer_use \
  in_app_browser image_generation; do
  FEATURE_ARGS+=(-c "features.${feature}=false")
done

set -m
"${SCRUB[@]}" codex \
  ${WEB_SEARCH_ARGS[@]+"${WEB_SEARCH_ARGS[@]}"} \
  exec \
  --ephemeral \
  --cd "$CD_DIR" \
  --sandbox read-only \
  --skip-git-repo-check \
  -m "$MODEL" \
  -c model_reasoning_effort="$EFFORT" \
  ${WEB_SEARCH_CFG[@]+"${WEB_SEARCH_CFG[@]}"} \
  "${FEATURE_ARGS[@]}" \
  --output-schema "$SCHEMA" \
  --json \
  -o "$FINDINGS" \
  < "$PROMPT" > "$LOG" 2>&1 &
REVIEW_PID=$!
trap kill_review_group EXIT
set +m

TIMED_OUT=0
ELAPSED=0
while kill -0 "$REVIEW_PID" 2>/dev/null; do
  if [ "$ELAPSED" -ge "$WATCHDOG_SECONDS" ]; then
    TIMED_OUT=1
    kill_review_group
    break
  fi
  sleep 1
  ELAPSED=$((ELAPSED + 1))
done
wait "$REVIEW_PID" 2>/dev/null

# Structural health check via python3 -I -B:
# 1) Validate JSONL event stream FIRST (turn.completed, no turn.failed, only Reconnecting... error events).
# 2) ONLY when JSONL is healthy, validate $FINDINGS against --schema via validate_external_review_output.py.
HEALTH_OUT="$(python3 -I -B - "$LOG" "$FINDINGS" "$SCHEMA" "$ROUND" "$SCRIPT_DIR" <<'PY' 2>&1
import json
import sys

log_path, findings_path, schema_path, round_id, script_dir = sys.argv[1:6]
sys.path.insert(0, script_dir)
from validate_external_review_output import validate_schema

completed = False
failed = False
usage = None
try:
    with open(log_path, "r", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                evt = json.loads(line)
            except (json.JSONDecodeError, ValueError):
                continue
            if not isinstance(evt, dict):
                continue
            etype = evt.get("type")
            if etype == "turn.completed":
                completed = True
                u = evt.get("usage")
                if isinstance(u, dict):
                    usage = u
            elif etype == "turn.failed":
                failed = True
            elif etype == "error":
                msg = evt.get("message")
                if not (isinstance(msg, str) and msg.startswith("Reconnecting...")):
                    failed = True
except OSError:
    sys.exit(1)

if usage is not None:
    def _g(k):
        v = usage.get(k)
        return v if isinstance(v, int) and not isinstance(v, bool) else 0
    sys.stderr.write(
        f"external-review-codex: USAGE round={round_id} input={_g('input_tokens')} "
        f"cached_input={_g('cached_input_tokens')} output={_g('output_tokens')} "
        f"reasoning={_g('reasoning_output_tokens')}\n"
    )

if not (completed and not failed):
    sys.exit(1)

try:
    with open(schema_path, "r", encoding="utf-8") as sf:
        schema = json.load(sf)
except (OSError, json.JSONDecodeError, ValueError) as exc:
    sys.stderr.write(f"external-review-codex: UNHEALTHY findings validation failed: unreadable schema: {exc}\n")
    sys.exit(1)

try:
    with open(findings_path, "r", encoding="utf-8") as ff:
        raw_findings = ff.read().strip()
except (OSError, UnicodeDecodeError) as exc:
    sys.stderr.write(f"external-review-codex: UNHEALTHY findings validation failed: {exc}\n")
    sys.exit(1)

if not raw_findings:
    sys.stderr.write("external-review-codex: UNHEALTHY findings validation failed: empty findings file\n")
    sys.exit(1)

try:
    parsed_findings = json.loads(raw_findings)
except json.JSONDecodeError as exc:
    sys.stderr.write(f"external-review-codex: UNHEALTHY findings validation failed: invalid JSON: {exc}\n")
    sys.exit(1)

errs = validate_schema(parsed_findings, schema)
if errs:
    sys.stderr.write(f"external-review-codex: UNHEALTHY findings validation failed: {'; '.join(errs[:5])}\n")
    sys.exit(1)

sys.exit(0)
PY
)"
health=$?
if [ -n "$HEALTH_OUT" ]; then
  while IFS= read -r _line; do
    wrapper_log "$_line"
  done <<< "$HEALTH_OUT"
fi

if [ "$TIMED_OUT" -eq 1 ]; then
  if [ "$health" -eq 0 ]; then
    wrapper_log "external-review-codex: WATCHDOG-CLEANUP round=$ROUND seconds=$WATCHDOG_SECONDS -- lingering reviewer process group killed after turn.completed"
  else
    wrapper_log "external-review-codex: WATCHDOG-TIMEOUT round=$ROUND seconds=$WATCHDOG_SECONDS -- reviewer process group killed; review timed out after ${WATCHDOG_SECONDS}s"
  fi
fi

if [ "$health" -eq 0 ]; then
  wrapper_log "external-review-codex: HEALTHY (turn.completed present, findings schema-valid) -- findings=$FINDINGS log=$LOG"
  exit 0
fi

if [ -n "$WRAPPER_STDERR_LOG" ]; then
  wrapper_log "external-review-codex: UNHEALTHY -- inspect $LOG and $WRAPPER_STDERR_LOG to classify retry-vs-skip"
else
  wrapper_log "external-review-codex: UNHEALTHY -- inspect $LOG to classify retry-vs-skip"
fi
exit 1
