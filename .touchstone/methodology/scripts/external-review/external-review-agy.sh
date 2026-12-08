#!/usr/bin/env bash
# external-review-agy.sh — deterministic wrapper for the Antigravity (`agy`)
# external cross-model reviewer (Claude Code / Codex CLI / cross-family agy
# orchestrator -> headless `agy -p` / Gemini 4 Neon reviewer).
#
# Sibling to external-review-codex.sh (Codex) and external-review-claude.sh
# (Claude). Owns ONLY deterministic invocation: billing-route env scrub,
# fail-closed auth/quota preflight (`agy usage --json`), read-only sterility
# settings (`useG1Credits: false`), model/effort pin, process-tree watchdog,
# capture wiring, and structural health + schema verification on
# `.structured_output`. See TOUCHSTONE.md and references/runtime-agy.md.
#
# Exit codes:
#   0 — HEALTHY: JSON envelope parses, status=="SUCCESS", denied_actions is
#       empty, structured_output is present and validates against --schema.
#   1 — UNHEALTHY: missing/garbled envelope, non-SUCCESS status, non-empty
#       denied_actions, missing/schema-invalid structured_output, or watchdog
#       timeout.
#   2 — usage / config error (missing arg, unreadable/unsupported schema, bad
#       dir, path collision, unwritable output).
#   3 — AUTH / QUOTA preflight FAILED (fail-closed, no inference spend).

set -uo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: external-review-agy.sh --prompt <file> --schema <file> \
                              --findings <file> --log <file> \
                              [--repo <dir>]... [--cd <dir>] \
                              [--model <model>] [--effort <level>] \
                              [--round <id>] \
                              [--web-search <on|off>] \
                              [--watchdog-seconds <N>] \
                              [--wrapper-stderr-log <file>]
       external-review-agy.sh --check-auth [--model <model>] [--wrapper-stderr-log <file>]

  --check-auth      No-spend auth and quota check via `agy usage --json`.
                    Exits 0 (AUTH OK), 3 (AUTH PREFLIGHT FAILED), or 2 (config).
  --prompt          Assembled reviewer prompt-file.
  --schema          JSON-schema file passed to `agy --json-schema`.
  --findings        Output path for extracted, schema-validated structured_output.
  --log             Output path for full `agy --output-format json` envelope.
                    Reviewer stderr is captured at "<log>.stderr".
  --repo            OPTIONAL, repeatable: directory root granted read_file access
                    via session `--settings` `read_file(...)` allow-rules (no
                    `--add-dir`).
  --cd              OPTIONAL compatibility root (treated as an additional read
                    root if non-empty; execution always starts in a fresh empty
                    scratch cwd for sterility).
  --model           Reviewer model pin (default: gemini-4-neon-high).
  --effort          Reasoning effort: low|medium|high|xhigh|max (default: high).
  --round           OPTIONAL round id for USAGE / watchdog markers (default: unknown).
  --web-search      Closed enum on|off (default: off). Denies read_url(*) when off;
                    built-in search_web has no separate permissions.deny rule.
  --watchdog-seconds Per-round wall-clock cap (default: 1800).
  --wrapper-stderr-log OPTIONAL durable copy of wrapper-owned stderr markers.
EOF
}

SCRUB_VARS=(
  GEMINI_API_KEY
  GOOGLE_API_KEY
  GOOGLE_APPLICATION_CREDENTIALS
  GOOGLE_CLOUD_PROJECT
  GOOGLE_CLOUD_LOCATION
  GOOGLE_GENAI_USE_VERTEXAI
  VERTEX_API_KEY
  EXTERNAL_REVIEW_AGY_TEST_MODE
  EXTERNAL_REVIEW_AGY_TEST_INLINE_CAP_BYTES
)
SCRUB=(env)
for _v in "${SCRUB_VARS[@]}"; do SCRUB+=(-u "$_v"); done

: "${USER:=$(id -un 2>/dev/null)}"
export USER

MODEL="gemini-4-neon-high"
EFFORT="high"
PROMPT=""
SCHEMA=""
FINDINGS=""
LOG=""
REPOS=()
CD_DIR=""
ROUND="unknown"
WEB_SEARCH="off"
WATCHDOG_SECONDS="1800"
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
    --repo)               require_val "$1" "$#"; REPOS+=("$2");           shift 2 ;;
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

case "$EFFORT" in
  low|medium|high|xhigh|max) ;;
  *)
    echo "error: --effort must be low|medium|high|xhigh|max: $EFFORT" >&2
    exit 2
    ;;
esac

case "$WEB_SEARCH" in
  on|off) ;;
  *)
    echo "error: --web-search must be on or off: $WEB_SEARCH" >&2
    exit 2
    ;;
esac

test_harness_enabled() {
  [ "${EXTERNAL_REVIEW_AGY_TEST_MODE:-}" = "1" ] && [ -n "${FAKE_AGY_RECORD_DIR:-}" ]
}

case "$WATCHDOG_SECONDS" in
  ''|*[!0-9]*|0|0*)
    echo "error: --watchdog-seconds must be a positive integer: $WATCHDOG_SECONDS" >&2
    exit 2
    ;;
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
  if [ "${#REPOS[@]}" -gt 0 ]; then
    echo "error: --check-auth takes no review paths (got --repo)" >&2
    exit 2
  fi
  if [ -z "${HOME:-}" ]; then
    echo "error: HOME is unset; cannot locate agy credentials" >&2
    exit 2
  fi
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    WRAPPER_STDERR_LOG="$(abspath "$WRAPPER_STDERR_LOG")" || { echo "error: cannot resolve --wrapper-stderr-log parent dir" >&2; exit 2; }
    WRAPPER_STDERR_DIR="$(dirname "$WRAPPER_STDERR_LOG")"
    { [ -d "$WRAPPER_STDERR_DIR" ] && [ -w "$WRAPPER_STDERR_DIR" ]; } || { echo "error: --wrapper-stderr-log parent directory missing or not writable: $WRAPPER_STDERR_DIR" >&2; exit 2; }
    [ ! -d "$WRAPPER_STDERR_LOG" ] || { echo "error: --wrapper-stderr-log points to a directory, not a file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
    : > "$WRAPPER_STDERR_LOG" || { echo "error: cannot create/truncate --wrapper-stderr-log file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
    WRAPPER_LOG_READY=1
  fi
else
  for req in "prompt:$PROMPT" "schema:$SCHEMA" "findings:$FINDINGS" "log:$LOG"; do
    name="${req%%:*}"
    val="${req#*:}"
    if [ -z "$val" ]; then
      echo "error: missing required --$name" >&2
      usage
      exit 2
    fi
  done

  if [ -z "${HOME:-}" ]; then
    echo "error: HOME is unset; cannot locate agy credentials" >&2
    exit 2
  fi

  { [ -f "$PROMPT" ] && [ -r "$PROMPT" ]; } || { echo "error: prompt file not found or not readable: $PROMPT" >&2; exit 2; }
  { [ -f "$SCHEMA" ] && [ -r "$SCHEMA" ]; } || { echo "error: schema file not found or not readable: $SCHEMA" >&2; exit 2; }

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
errs = validate_schema_definition(schema)
if errs:
    sys.exit(1)
PY

  PROMPT="$(abspath "$PROMPT")"     || { echo "error: cannot resolve --prompt path" >&2; exit 2; }
  SCHEMA="$(abspath "$SCHEMA")"     || { echo "error: cannot resolve --schema path" >&2; exit 2; }
  FINDINGS="$(abspath "$FINDINGS")" || { echo "error: cannot resolve --findings parent dir" >&2; exit 2; }
  LOG="$(abspath "$LOG")"           || { echo "error: cannot resolve --log parent dir" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    WRAPPER_STDERR_LOG="$(abspath "$WRAPPER_STDERR_LOG")" || { echo "error: cannot resolve --wrapper-stderr-log parent dir" >&2; exit 2; }
  fi
  STDERR_LOG="${LOG}.stderr"

  LOG_DIR="$(dirname "$LOG")"
  { [ -d "$LOG_DIR" ] && [ -w "$LOG_DIR" ]; } || { echo "error: --log parent directory missing or not writable: $LOG_DIR" >&2; exit 2; }
  [ ! -d "$LOG" ] || { echo "error: --log points to a directory, not a file: $LOG" >&2; exit 2; }
  [ ! -d "$STDERR_LOG" ] || { echo "error: stderr log path points to a directory, not a file: $STDERR_LOG" >&2; exit 2; }
  FINDINGS_DIR="$(dirname "$FINDINGS")"
  { [ -d "$FINDINGS_DIR" ] && [ -w "$FINDINGS_DIR" ]; } || { echo "error: --findings parent directory missing or not writable: $FINDINGS_DIR" >&2; exit 2; }
  [ ! -d "$FINDINGS" ] || { echo "error: --findings points to a directory, not a file: $FINDINGS" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    WRAPPER_STDERR_DIR="$(dirname "$WRAPPER_STDERR_LOG")"
    { [ -d "$WRAPPER_STDERR_DIR" ] && [ -w "$WRAPPER_STDERR_DIR" ]; } || { echo "error: --wrapper-stderr-log parent directory missing or not writable: $WRAPPER_STDERR_DIR" >&2; exit 2; }
    [ ! -d "$WRAPPER_STDERR_LOG" ] || { echo "error: --wrapper-stderr-log points to a directory, not a file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
  fi

  if [ -n "$CD_DIR" ]; then
    cd_abs="$(cd "$CD_DIR" 2>/dev/null && pwd)" || { echo "error: --cd directory not found: $CD_DIR" >&2; exit 2; }
    if [ -n "$(ls -A "$cd_abs" 2>/dev/null)" ]; then
      REPOS+=("$cd_abs")
    fi
  fi
  if [ "${#REPOS[@]}" -gt 0 ]; then
    for i in "${!REPOS[@]}"; do
      repo_abs="$(cd "${REPOS[$i]}" 2>/dev/null && pwd)" || { echo "error: --repo directory not found: ${REPOS[$i]}" >&2; exit 2; }
      REPOS[$i]="$repo_abs"
    done
  fi

  OUTPUT_PATHS=("$LOG" "$FINDINGS" "$STDERR_LOG")
  OUTPUT_LABELS=("--log" "--findings" "<log>.stderr")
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

  : > "$LOG"        || { echo "error: cannot create/truncate --log file: $LOG" >&2; exit 2; }
  : > "$FINDINGS"   || { echo "error: cannot create/truncate --findings file: $FINDINGS" >&2; exit 2; }
  : > "$STDERR_LOG" || { echo "error: cannot create/truncate stderr log file: $STDERR_LOG" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    : > "$WRAPPER_STDERR_LOG" || { echo "error: cannot create/truncate --wrapper-stderr-log file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
    WRAPPER_LOG_READY=1
  fi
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

WORK="$(mktemp -d)" || { echo "error: cannot create scratch working dir" >&2; exit 2; }
WORK="$(cd "$WORK" 2>/dev/null && pwd -P)" || { echo "error: cannot resolve scratch dir" >&2; exit 2; }
mkdir -p "$WORK/cwd" || { echo "error: cannot create scratch cwd" >&2; exit 2; }

cleanup() {
  kill_review_group
  rm -rf "$WORK"
}
trap cleanup EXIT

if [ "$CHECK_AUTH" -eq 1 ]; then
  STDERR_LOG="$WORK/auth-usage.stderr"
fi

emit_check_auth_stderr() {
  [ "$CHECK_AUTH" -eq 1 ] && [ -s "$STDERR_LOG" ] || return 0
  local line
  while IFS= read -r line; do
    wrapper_log "external-review-agy: usage stderr: $line"
  done < <(head -n 5 "$STDERR_LOG")
}

# ---- AUTH & QUOTA fail-closed preflight (zero inference spend) --------------
if ! command -v agy >/dev/null 2>&1; then
  wrapper_log "external-review-agy: AUTH PREFLIGHT FAILED (agy binary not found in PATH)"
  exit 3
fi

USAGE_JSON="$(
  cd "$WORK/cwd" && "${SCRUB[@]}" agy usage --json 2>>"$STDERR_LOG"
)"
USAGE_STATUS=$?
if [ "$USAGE_STATUS" -ne 0 ]; then
  wrapper_log "external-review-agy: AUTH PREFLIGHT FAILED (agy-usage-exit=$USAGE_STATUS)"
  emit_check_auth_stderr
  exit 3
fi

AUTH_VERDICT="$(python3 -I -B - "$USAGE_JSON" "$MODEL" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except (json.JSONDecodeError, ValueError, IndexError):
    print("FAIL unparseable-usage-json")
    sys.exit(0)
want_model = (sys.argv[2] if len(sys.argv) > 2 else "").lower()
if not isinstance(d, dict) or d.get("status") != "SUCCESS":
    print(f"FAIL status={d.get('status') if isinstance(d, dict) else 'non-dict'}")
    sys.exit(0)
groups = ((d.get("command") or {}).get("data") or {}).get("groups")
if not isinstance(groups, list):
    print("FAIL missing-quota-groups")
    sys.exit(0)
want_3p = want_model.startswith(("claude-", "gpt-"))
if want_3p:
    target_group = next(
        (g for g in groups if isinstance(g, dict) and ("claude" in str(g.get("name", "")).lower() or "gpt" in str(g.get("name", "")).lower())),
        None,
    )
    group_label = "3p"
else:
    target_group = next(
        (g for g in groups if isinstance(g, dict) and "gemini" in str(g.get("name", "")).lower()),
        None,
    )
    group_label = "gemini"
if not isinstance(target_group, dict):
    print(f"FAIL missing-{group_label}-quota-group")
    sys.exit(0)
buckets = target_group.get("buckets")
if not isinstance(buckets, list) or not buckets:
    print(f"FAIL missing-{group_label}-quota-buckets")
    sys.exit(0)
summary = []
for b in buckets:
    if not isinstance(b, dict):
        continue
    win = b.get("window") or b.get("id") or "bucket"
    rem = b.get("remaining_fraction")
    if isinstance(rem, bool) or not isinstance(rem, (int, float)):
        print(f"FAIL non-numeric-remaining-fraction window={win}")
        sys.exit(0)
    if rem <= 0:
        print(f"FAIL quota-exhausted group={group_label} window={win} remaining={rem}")
        sys.exit(0)
    summary.append(f"{win}={round(float(rem) * 100)}%")
if not summary:
    print("FAIL no-valid-quota-buckets")
    sys.exit(0)
print(f"OK group={group_label} " + " ".join(summary))
PY
)"
case "$AUTH_VERDICT" in
  OK*)
    wrapper_log "external-review-agy: AUTH OK ($AUTH_VERDICT) -- proceeding"
    ;;
  *)
    wrapper_log "external-review-agy: AUTH PREFLIGHT FAILED ($AUTH_VERDICT)"
    emit_check_auth_stderr
    exit 3
    ;;
esac

if [ "$CHECK_AUTH" -eq 1 ]; then
  exit 0
fi

# ---- Prompt delivery & read-only sterility settings -------------------------
INLINE_CAP_BYTES=100000
if test_harness_enabled && [ -n "${EXTERNAL_REVIEW_AGY_TEST_INLINE_CAP_BYTES:-}" ]; then
  INLINE_CAP_BYTES="$EXTERNAL_REVIEW_AGY_TEST_INLINE_CAP_BYTES"
fi
PROMPT_BYTES="$(wc -c < "$PROMPT" | tr -d '[:space:]')"
STAGED_DIR=""
TOOL_BOUNDARY_NOTE="[Wrapper tool boundary: read-only read_file is restricted strictly to declared --repo roots; shell/command, write, and MCP tools are denied. Do not run shell/git commands or read files outside declared roots.]"
if [ "$PROMPT_BYTES" -le "$INLINE_CAP_BYTES" ]; then
  PROMPT_ARG="${TOOL_BOUNDARY_NOTE}

$(cat "$PROMPT")"
else
  STAGED_DIR="$WORK/staged"
  mkdir -p "$STAGED_DIR" || { echo "error: cannot create staged prompt dir" >&2; exit 2; }
  cp "$PROMPT" "$STAGED_DIR/prompt.md" || { echo "error: cannot stage prompt file" >&2; exit 2; }
  PROMPT_ARG="${TOOL_BOUNDARY_NOTE} Read $STAGED_DIR/prompt.md in full (in bounded chunks using StartLine/EndLine or ByteOffset if truncated) and follow every instruction in it."
fi

SETTINGS_FILE="$WORK/readonly-settings.json"
python3 -I -B - "$SETTINGS_FILE" "$WEB_SEARCH" "$STAGED_DIR" ${REPOS[@]+"${REPOS[@]}"} <<'PY' || { echo "error: could not build agy readonly settings" >&2; exit 2; }
import json, os, sys

out_path = sys.argv[1]
web_search = sys.argv[2]
staged_dir = sys.argv[3]
roots = [r for r in sys.argv[4:] if r]
if staged_dir:
    roots.append(staged_dir)

allow = []
seen = set()
for root in roots:
    for variant in (root, os.path.realpath(root)):
        if not variant or variant in seen:
            continue
        seen.add(variant)
        allow.append(f"read_file({variant})")

deny = [
    "write_file(*)",
    "command(*)",
    "mcp(*)",
    "execute_url(*)",
    "download_url(*)",
]
if web_search == "on":
    allow.append("read_url(*)")
else:
    deny.append("read_url(*)")

settings = {
    "agentMode": "",
    "toolPermission": "request-review",
    "allowNonWorkspaceAccess": False,
    "useG1Credits": False,
    "permissions": {
        "allow": allow,
        "deny": deny,
    },
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(settings, fh, indent=2)
    fh.write("\n")
PY

set -m
(
  cd "$WORK/cwd" || exit 2
  REVIEW_CMD=(
    "${SCRUB[@]}"
    agy
    --model "$MODEL"
    --effort "$EFFORT"
    --output-format json
    --json-schema "$SCHEMA"
    --disable-slash-commands
    --sandbox
    --settings "$SETTINGS_FILE"
    -p "$PROMPT_ARG"
  )
  exec "${REVIEW_CMD[@]}" < /dev/null > "$LOG" 2>>"$STDERR_LOG"
) &
REVIEW_PID=$!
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
REVIEW_STATUS=$?
: "$REVIEW_STATUS"

# ---- structural health check on the JSON envelope ---------------------------
HEALTH_STDERR="$WORK/health-check.stderr"
python3 -I -B - "$LOG" "$FINDINGS" "$SCHEMA" "$ROUND" "$SCRIPT_DIR" <<'PY' 2>"$HEALTH_STDERR"
import json, sys

log_path, findings_path, schema_path, round_id, script_dir = sys.argv[1:6]
sys.path.insert(0, script_dir)
from validate_external_review_output import validate_schema as _validate_schema

try:
    with open(log_path, "r", encoding="utf-8", errors="replace") as fh:
        raw = fh.read().strip()
    env = json.loads(raw) if raw else None
except (OSError, json.JSONDecodeError, ValueError):
    env = None

if not isinstance(env, dict):
    sys.stderr.write("external-review-agy: UNHEALTHY (no parseable result envelope)\n")
    sys.exit(1)

try:
    with open(schema_path, "r", encoding="utf-8") as sf:
        output_schema = json.load(sf)
except (OSError, json.JSONDecodeError, ValueError):
    sys.stderr.write("external-review-agy: UNHEALTHY (schema unreadable during health check)\n")
    sys.exit(1)

usage = env.get("usage") if isinstance(env.get("usage"), dict) else {}
def _g(k):
    v = usage.get(k)
    return v if isinstance(v, int) and not isinstance(v, bool) else 0
sys.stderr.write(
    f"external-review-agy: USAGE round={round_id} input={_g('input_tokens')} "
    f"cache_read={_g('cache_read_tokens')} output={_g('output_tokens')} "
    f"thinking={_g('thinking_tokens')}\n"
)

status = env.get("status")
structured = env.get("structured_output")
denied = env.get("denied_actions")
has_denied = isinstance(denied, list) and len(denied) > 0

if has_denied:
    actions = [str(d.get("action", d)) if isinstance(d, dict) else str(d) for d in denied]
    sys.stderr.write(f"external-review-agy: UNHEALTHY denied_actions={actions}\n")

schema_errors = []
if structured is not None:
    schema_errors = _validate_schema(structured, output_schema)
    if schema_errors:
        sys.stderr.write(
            f"external-review-agy: UNHEALTHY structured_output schema-invalid: {'; '.join(schema_errors[:5])}\n"
        )
elif status == "SUCCESS" and not has_denied:
    sys.stderr.write("external-review-agy: UNHEALTHY structured_output absent\n")

healthy = (
    status == "SUCCESS"
    and structured is not None
    and not schema_errors
    and not has_denied
)
if not healthy:
    sys.stderr.write(
        f"external-review-agy: UNHEALTHY (status={status!r} "
        f"structured_output={'present' if structured is not None else 'absent'} "
        f"error={env.get('error')!r})\n"
    )
    sys.exit(1)

try:
    with open(findings_path, "w", encoding="utf-8") as ff:
        json.dump(structured, ff, ensure_ascii=False, indent=2)
        ff.write("\n")
except OSError:
    sys.stderr.write("external-review-agy: UNHEALTHY (could not write findings file)\n")
    sys.exit(1)

sys.exit(0)
PY
health=$?
if [ -s "$HEALTH_STDERR" ]; then
  cat "$HEALTH_STDERR" >&2
  if [ "$WRAPPER_LOG_READY" -eq 1 ] && [ -n "$WRAPPER_STDERR_LOG" ]; then
    cat "$HEALTH_STDERR" >> "$WRAPPER_STDERR_LOG"
  fi
fi

if [ "$health" -eq 0 ]; then
  if [ "$TIMED_OUT" -eq 1 ]; then
    wrapper_log "external-review-agy: WATCHDOG-CLEANUP round=$ROUND seconds=$WATCHDOG_SECONDS -- output flushed before reap"
  fi
  wrapper_log "external-review-agy: HEALTHY (SUCCESS, structured_output extracted) -- findings=$FINDINGS log=$LOG"
  exit 0
fi

if [ "$TIMED_OUT" -eq 1 ]; then
  wrapper_log "external-review-agy: WATCHDOG-TIMEOUT round=$ROUND seconds=$WATCHDOG_SECONDS -- reviewer process group killed; review timed out after ${WATCHDOG_SECONDS}s"
fi
if [ -n "$WRAPPER_STDERR_LOG" ]; then
  wrapper_log "external-review-agy: UNHEALTHY -- inspect $LOG, $STDERR_LOG, and $WRAPPER_STDERR_LOG to classify retry-vs-skip"
else
  wrapper_log "external-review-agy: UNHEALTHY -- inspect $LOG and $STDERR_LOG to classify retry-vs-skip"
fi
exit 1
