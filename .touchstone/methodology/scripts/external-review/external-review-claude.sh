#!/usr/bin/env bash
# external-review-claude.sh — deterministic wrapper for the Claude external
# cross-model reviewer (Codex / GPT or Gemini-agy orchestrator -> headless
# `claude -p` / Claude reviewer).
#
# Sibling to external-review-codex.sh (Codex) and external-review-agy.sh
# (Antigravity). Owns ONLY deterministic invocation: billing-route env scrub,
# fail-closed first-party subscription preflight (`claude auth status --json`),
# sterility flags (never `--bare`), repeatable read-only `--repo` roots
# (`Read,Grep,Glob` only — never `Bash`, `Write`, or `Edit`), model/effort/
# budget pins, pre-touch collision checks, process-tree watchdog, capture
# wiring, and structural envelope + schema validation via
# validate_external_review_output.py. See TOUCHSTONE.md and
# references/runtime-codex.md.
#
# Exit codes:
#   0 — HEALTHY round: envelope parses, type=="result", is_error==false,
#       subtype=="success", structured_output validates against --schema, and
#       modelUsage includes --model.
#   1 — UNHEALTHY round: missing/garbled envelope, error/non-success subtype,
#       watchdog timeout, or absent/schema-invalid/model-mismatched output.
#   2 — usage / config error (missing arg, unreadable/unsupported schema, bad
#       dir, path collision, unwritable output).
#   3 — AUTH/BILLING preflight FAILED (fail-closed, no inference spend).

set -uo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: external-review-claude.sh --prompt <file> --schema <file> \
                                 --findings <file> --log <file> \
                                 [--wrapper-stderr-log <file>] \
                                 [--repo <dir>]... [--model <model>] \
                                 [--effort <level>] [--max-budget-usd <amount>] \
                                 [--round <id>] \
                                 [--web-search <on|off>] \
                                 [--watchdog-seconds <N>]
       external-review-claude.sh --check-auth [--wrapper-stderr-log <file>]

  --check-auth      No-spend first-party subscription preflight. Exits 0 (AUTH OK),
                    3 (AUTH PREFLIGHT FAILED), or 2 (config error).
  --prompt          Assembled reviewer prompt-file (piped on stdin).
  --schema          JSON-schema file passed to claude --json-schema.
  --findings        Output path for the extracted .structured_output (HEALTHY).
  --log             Output path for the full JSON result envelope (stdout).
                    Claude subprocess stderr is captured at "<log>.stderr".
  --wrapper-stderr-log
                    OPTIONAL durable copy of wrapper-owned stderr markers.
  --repo            OPTIONAL, repeatable: repo dir granted strictly read-only
                    tools (Read,Grep,Glob + --add-dir <dir>; never Bash/Write/Edit).
                    When omitted, reviewer is prompt-only (--tools "").
  --model           Reviewer model pin (default: claude-opus-5-5).
  --effort          Effort level: low|medium|high|xhigh|max (default: high).
  --max-budget-usd  Hard subscription-spend cap for the call (default: 5).
  --round           OPTIONAL round id for USAGE / watchdog markers (default: unknown).
  --web-search      Enable Claude WebSearch/WebFetch: on|off (default: off).
                    When on, passes --permission-mode auto (still no Bash/Write/Edit).
  --watchdog-seconds  Per-round wall-clock cap (default: 1800). Must be a positive integer.
EOF
}

SCRUB_VARS=(
  ANTHROPIC_API_KEY
  ANTHROPIC_AUTH_TOKEN
  ANTHROPIC_AWS_API_KEY
  ANTHROPIC_AWS_BASE_URL
  ANTHROPIC_AWS_WORKSPACE_ID
  ANTHROPIC_BASE_URL
  ANTHROPIC_BEDROCK_BASE_URL
  ANTHROPIC_BEDROCK_MANTLE_BASE_URL
  ANTHROPIC_BEDROCK_SERVICE_TIER
  ANTHROPIC_FOUNDRY_API_KEY
  ANTHROPIC_FOUNDRY_BASE_URL
  ANTHROPIC_FOUNDRY_RESOURCE
  ANTHROPIC_VERTEX_BASE_URL
  ANTHROPIC_WORKSPACE_ID
  ANTHROPIC_CUSTOM_HEADERS
  AWS_BEARER_TOKEN_BEDROCK
  CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD
  CLAUDE_CODE_OAUTH_REFRESH_TOKEN
  CLAUDE_CODE_OAUTH_SCOPES
  CLAUDE_CODE_OAUTH_TOKEN
  CLAUDE_CODE_USE_ANTHROPIC_AWS
  CLAUDE_CODE_USE_BEDROCK
  CLAUDE_CODE_USE_MANTLE
  CLAUDE_CODE_USE_VERTEX
  CLAUDE_CODE_USE_FOUNDRY
  CLAUDE_CODE_SKIP_BEDROCK_AUTH
  CLAUDE_CODE_SKIP_FOUNDRY_AUTH
  CLAUDE_CODE_SKIP_MANTLE_AUTH
  CLAUDE_CODE_SKIP_VERTEX_AUTH
  ANTHROPIC_VERTEX_PROJECT_ID
  CLOUD_ML_REGION
)
SCRUB=(env)
for _v in "${SCRUB_VARS[@]}"; do SCRUB+=(-u "$_v"); done
SCRUB+=(CLAUDE_CODE_DISABLE_CLAUDE_MDS=1)

: "${USER:=$(id -un 2>/dev/null)}"
export USER
if [ -z "${HOME:-}" ]; then
  echo "error: HOME is unset; cannot locate the subscription keychain/credentials" >&2
  exit 2
fi

MODEL="claude-opus-5-5"
EFFORT="high"
MAX_BUDGET_USD="5"
PROMPT=""
SCHEMA=""
FINDINGS=""
LOG=""
WRAPPER_STDERR_LOG=""
REPOS=()
ROUND="unknown"
WATCHDOG_SECONDS="1800"
WEB_SEARCH="off"
CHECK_AUTH=0

require_val() {
  if [ "$2" -lt 2 ]; then
    echo "error: $1 requires a value" >&2
    exit 2
  fi
}

WRAPPER_LOG_READY=0
wrapper_log() {
  printf '%s\n' "$*" >&2
  if [ "${WRAPPER_LOG_READY:-0}" = "1" ] && [ -n "${WRAPPER_STDERR_LOG:-}" ]; then
    printf '%s\n' "$*" >> "$WRAPPER_STDERR_LOG"
  fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    --prompt)             require_val "$1" "$#"; PROMPT="$2";             shift 2 ;;
    --schema)             require_val "$1" "$#"; SCHEMA="$2";             shift 2 ;;
    --findings)           require_val "$1" "$#"; FINDINGS="$2";           shift 2 ;;
    --log)                require_val "$1" "$#"; LOG="$2";                shift 2 ;;
    --wrapper-stderr-log) require_val "$1" "$#"; WRAPPER_STDERR_LOG="$2"; shift 2 ;;
    --repo)               require_val "$1" "$#"; REPOS+=("$2");           shift 2 ;;
    --model)              require_val "$1" "$#"; MODEL="$2";              shift 2 ;;
    --effort)             require_val "$1" "$#"; EFFORT="$2";             shift 2 ;;
    --max-budget-usd)     require_val "$1" "$#"; MAX_BUDGET_USD="$2";     shift 2 ;;
    --round)              require_val "$1" "$#"; ROUND="$2";              shift 2 ;;
    --web-search)         require_val "$1" "$#"; WEB_SEARCH="$2";         shift 2 ;;
    --watchdog-seconds)   require_val "$1" "$#"; WATCHDOG_SECONDS="$2";   shift 2 ;;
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
  for req in "prompt:$PROMPT" "schema:$SCHEMA" "findings:$FINDINGS" "log:$LOG"; do
    if [ -n "${req#*:}" ]; then
      echo "error: --check-auth takes no review paths (got --${req%%:*})" >&2
      exit 2
    fi
  done
  if [ "${#REPOS[@]}" -gt 0 ]; then
    echo "error: --check-auth takes no review paths (got --repo)" >&2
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
if validate_schema_definition(schema):
    sys.exit(1)
PY

  if [ "${#REPOS[@]}" -gt 0 ]; then
    for i in "${!REPOS[@]}"; do
      [ -d "${REPOS[$i]}" ] || { echo "error: --repo directory not found: ${REPOS[$i]}" >&2; exit 2; }
      REPOS[$i]="$(cd "${REPOS[$i]}" && pwd)"
    done
  fi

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

  OUTPUT_PATHS=("$LOG" "$FINDINGS" "$STDERR_LOG")
  OUTPUT_LABELS=("--log" "--findings" "<log>.stderr")
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    OUTPUT_PATHS+=("$WRAPPER_STDERR_LOG")
    OUTPUT_LABELS+=("--wrapper-stderr-log")
  fi

  for in_path in "$PROMPT" "$SCHEMA"; do
    for idx in "${!OUTPUT_PATHS[@]}"; do
      out_path="${OUTPUT_PATHS[$idx]}"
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

  : >> "$LOG"        || { echo "error: cannot create/write --log file: $LOG" >&2; exit 2; }
  : >> "$FINDINGS"   || { echo "error: cannot create/write --findings file: $FINDINGS" >&2; exit 2; }
  : >> "$STDERR_LOG" || { echo "error: cannot create/write stderr log file: $STDERR_LOG" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    : >> "$WRAPPER_STDERR_LOG" || { echo "error: cannot create/write --wrapper-stderr-log file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
  fi

  : > "$LOG"        || { echo "error: cannot truncate --log file: $LOG" >&2; exit 2; }
  : > "$FINDINGS"   || { echo "error: cannot truncate --findings file: $FINDINGS" >&2; exit 2; }
  : > "$STDERR_LOG" || { echo "error: cannot truncate stderr log file: $STDERR_LOG" >&2; exit 2; }
  if [ -n "$WRAPPER_STDERR_LOG" ]; then
    : > "$WRAPPER_STDERR_LOG" || { echo "error: cannot truncate --wrapper-stderr-log file: $WRAPPER_STDERR_LOG" >&2; exit 2; }
  fi
  WRAPPER_LOG_READY=1
fi

MANAGED_SETTINGS_PATHS=(
  "/Library/Application Support/ClaudeCode/managed-settings.json"
  "/Library/Application Support/ClaudeCode/managed-settings.d"
  "/etc/claude-code/managed-settings.json"
  "/etc/claude-code/managed-settings.d"
)
for managed_path in "${MANAGED_SETTINGS_PATHS[@]}"; do
  if [ -e "$managed_path" ]; then
    wrapper_log "external-review-claude: AUTH PREFLIGHT FAILED (managed Claude Code settings present: $managed_path)"
    wrapper_log "external-review-claude: not invoking review (no spend); managed settings may reintroduce env/apiKeyHelper routes"
    exit 3
  fi
done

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

cleanup() {
  kill_review_group
  rm -rf "$WORK"
}
trap cleanup EXIT

if [ "$CHECK_AUTH" -eq 1 ]; then
  STDERR_LOG="$WORK/auth-status.stderr"
fi

# ---- AUTH/BILLING fail-closed preflight (LOCAL keychain read, NO spend) ------
if ! command -v claude >/dev/null 2>&1; then
  wrapper_log "external-review-claude: AUTH PREFLIGHT FAILED (claude binary not found in PATH)"
  exit 3
fi

AUTH_JSON="$(
  cd "$WORK" && "${SCRUB[@]}" claude --setting-sources '' auth status --json 2>>"$STDERR_LOG"
)"
AUTH_STATUS=$?
if [ "$AUTH_STATUS" -ne 0 ]; then
  wrapper_log "external-review-claude: AUTH PREFLIGHT FAILED (auth-status-exit=$AUTH_STATUS)"
  wrapper_log "external-review-claude: not invoking review (no spend); orchestrator should skip external phase (exit 3)"
  exit 3
fi

AUTH_VERDICT="$(python3 -I -B - "$AUTH_JSON" <<'PY'
import json, sys
try:
    d = json.loads(sys.argv[1])
except (json.JSONDecodeError, ValueError, IndexError):
    print("FAIL unparseable-auth-status")
    sys.exit(0)
if not isinstance(d, dict):
    print("FAIL non-object-auth-status"); sys.exit(0)
logged_in = d.get("loggedIn") is True
method = d.get("authMethod")
provider = d.get("apiProvider")
sub = d.get("subscriptionType")
approved_subscriptions = {"pro", "max", "team"}
sub_ok = isinstance(sub, str) and sub.lower() in approved_subscriptions
if logged_in and method == "claude.ai" and provider == "firstParty" and sub_ok:
    print(f"OK subscription={sub}")
else:
    print(
        "FAIL "
        f"loggedIn={d.get('loggedIn')} authMethod={method} "
        f"apiProvider={provider} subscriptionType={sub}"
    )
PY
)"
case "$AUTH_VERDICT" in
  OK*)
    wrapper_log "external-review-claude: AUTH OK ($AUTH_VERDICT) -- first-party subscription, proceeding"
    ;;
  *)
    wrapper_log "external-review-claude: AUTH PREFLIGHT FAILED ($AUTH_VERDICT)"
    wrapper_log "external-review-claude: not invoking review (no spend); orchestrator should skip external phase (exit 3)"
    exit 3
    ;;
esac

if [ "$CHECK_AUTH" -eq 1 ]; then
  exit 0
fi

# ---- sterile, billing-safe review invocation --------------------------------
TOOL_ARGS=(--tools "")
REPO_ARGS=()
PERMISSION_ARGS=()
if [ "${#REPOS[@]}" -gt 0 ]; then
  TOOL_ARGS=(--tools "Read,Grep,Glob")
  for _repo in "${REPOS[@]}"; do
    REPO_ARGS+=(--add-dir "$_repo")
  done
fi
if [ "$WEB_SEARCH" = "on" ]; then
  PERMISSION_ARGS=(--permission-mode auto)
  if [ "${#REPOS[@]}" -gt 0 ]; then
    TOOL_ARGS=(--tools "Read,Grep,Glob,WebSearch,WebFetch")
  else
    TOOL_ARGS=(--tools "WebSearch,WebFetch")
  fi
fi

SCHEMA_CONTENT="$(cat "$SCHEMA")"

set -m
(
  cd "$WORK" || exit 2
  exec "${SCRUB[@]}" claude -p \
    --setting-sources '' \
    --strict-mcp-config \
    --disable-slash-commands \
    --no-session-persistence \
    --no-chrome \
    --prompt-suggestions false \
    ${PERMISSION_ARGS[@]+"${PERMISSION_ARGS[@]}"} \
    "${TOOL_ARGS[@]}" \
    ${REPO_ARGS[@]+"${REPO_ARGS[@]}"} \
    --model "$MODEL" \
    --effort "$EFFORT" \
    --max-budget-usd "$MAX_BUDGET_USD" \
    --output-format json \
    --json-schema "$SCHEMA_CONTENT" \
    < "$PROMPT" > "$LOG" 2>>"$STDERR_LOG"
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

# ---- structural health check via validate_external_review_output.py ---------
HEALTH_STDERR="$WORK/health-check.stderr"
python3 -I -B - "$LOG" "$FINDINGS" "$MODEL" "$SCHEMA" "$ROUND" "$SCRIPT_DIR" <<'PY' 2>"$HEALTH_STDERR"
import json, sys

log_path, findings_path, want_model, schema_path, round_id, script_dir = sys.argv[1:7]
sys.path.insert(0, script_dir)
from validate_external_review_output import validate_schema as _validate_schema

try:
    with open(log_path, "r", encoding="utf-8", errors="replace") as fh:
        raw = fh.read().strip()
    env = json.loads(raw) if raw else None
except (OSError, json.JSONDecodeError, ValueError):
    env = None

if not isinstance(env, dict):
    sys.stderr.write("external-review-claude: UNHEALTHY (no parseable result envelope)\n")
    sys.exit(1)

try:
    with open(schema_path, "r", encoding="utf-8") as sf:
        output_schema = json.load(sf)
except (OSError, json.JSONDecodeError, ValueError):
    sys.stderr.write("external-review-claude: UNHEALTHY (schema unreadable during health check)\n")
    sys.exit(1)

is_result = env.get("type") == "result"
is_error_false = env.get("is_error") is False
subtype = env.get("subtype")
structured = env.get("structured_output")

cost = env.get("total_cost_usd")
usage = env.get("usage") if isinstance(env.get("usage"), dict) else {}
def _g(k):
    v = usage.get(k)
    return v if isinstance(v, int) and not isinstance(v, bool) else 0
sys.stderr.write(
    f"external-review-claude: USAGE round={round_id} cost_usd={cost} "
    f"input={_g('input_tokens')} cache_read={_g('cache_read_input_tokens')} "
    f"output={_g('output_tokens')}\n"
)

model_usage = env.get("modelUsage")
model_match = isinstance(model_usage, dict) and want_model in model_usage
if not isinstance(model_usage, dict):
    sys.stderr.write("external-review-claude: UNHEALTHY modelUsage missing or non-object\n")
elif want_model not in model_usage:
    sys.stderr.write(
        f"external-review-claude: UNHEALTHY requested model {want_model} not in "
        f"modelUsage keys {sorted(model_usage)}\n"
    )

schema_errors = []
if structured is not None:
    schema_errors = _validate_schema(structured, output_schema)
    if schema_errors:
        preview = "; ".join(schema_errors[:5])
        sys.stderr.write(
            f"external-review-claude: UNHEALTHY structured_output schema-invalid: {preview}\n"
        )
elif is_result and is_error_false and subtype == "success" and model_match:
    sys.stderr.write("external-review-claude: UNHEALTHY structured_output absent\n")

healthy = (
    is_result
    and is_error_false
    and subtype == "success"
    and structured is not None
    and not schema_errors
    and model_match
)
if not healthy:
    sys.stderr.write(
        f"external-review-claude: UNHEALTHY (type={env.get('type')} "
        f"is_error={env.get('is_error')} subtype={subtype} "
        f"structured_output={'present' if structured is not None else 'absent'})\n"
    )
    sys.exit(1)

try:
    with open(findings_path, "w", encoding="utf-8") as ff:
        json.dump(structured, ff, ensure_ascii=False, indent=2)
        ff.write("\n")
except OSError:
    sys.stderr.write("external-review-claude: UNHEALTHY (could not write findings file)\n")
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

# Emit watchdog markers AFTER health check so a post-flush healthy cleanup
# never emits a retryable timeout token.
if [ "$TIMED_OUT" -eq 1 ]; then
  if [ "$health" -eq 0 ]; then
    wrapper_log "external-review-claude: WATCHDOG-CLEANUP round=$ROUND seconds=$WATCHDOG_SECONDS -- output flushed before reap"
  else
    wrapper_log "external-review-claude: WATCHDOG-TIMEOUT round=$ROUND seconds=$WATCHDOG_SECONDS -- reviewer process group killed; review timed out after ${WATCHDOG_SECONDS}s"
  fi
fi

if [ "$health" -eq 0 ]; then
  wrapper_log "external-review-claude: HEALTHY (result/success, structured_output extracted) -- findings=$FINDINGS log=$LOG"
  exit 0
fi

if [ -n "$WRAPPER_STDERR_LOG" ]; then
  wrapper_log "external-review-claude: UNHEALTHY -- inspect $LOG, $STDERR_LOG, and $WRAPPER_STDERR_LOG to classify retry-vs-skip"
else
  wrapper_log "external-review-claude: UNHEALTHY -- inspect $LOG and $STDERR_LOG to classify retry-vs-skip"
fi
exit 1
