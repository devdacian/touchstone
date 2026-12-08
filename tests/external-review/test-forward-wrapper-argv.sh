#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ER_DIR="$ROOT_DIR/.touchstone/methodology/scripts/external-review"
WRAPPER="$ER_DIR/external-review-codex.sh"
REAL_SCHEMA="$ER_DIR/findings.schema.json"

fail() {
  echo "test-forward-wrapper-argv: $*" >&2
  exit 1
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/codex" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "login" ] && [ "${2:-}" = "status" ]; then
  if [ -n "${CODEX_AUTH_ENV_CAPTURE:-}" ]; then
    printf 'OPENAI_API_KEY=%s\nCODEX_API_KEY=%s\n' "${OPENAI_API_KEY:-}" "${CODEX_API_KEY:-}" > "$CODEX_AUTH_ENV_CAPTURE"
  fi
  case "${FAKE_CODEX_AUTH:-chatgpt}" in
    api_key)
      printf 'Logged in using an API key\n'
      exit 0
      ;;
    logged_out)
      printf 'Not logged in\n' >&2
      exit 1
      ;;
    *)
      printf 'Logged in using ChatGPT\n'
      exit 0
      ;;
  esac
fi

printf '%s\n' "$@" > "$CODEX_ARGV_CAPTURE"

out=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "-o" ]; then
    out="$arg"
    break
  fi
  prev="$arg"
done

if [ -n "$out" ]; then
  case "${FAKE_CODEX_FINDINGS_MODE:-valid}" in
    empty)
      : > "$out"
      ;;
    invalid_json)
      printf 'not json {\n' > "$out"
      ;;
    schema_invalid)
      printf '{"verdict":"missing findings array"}\n' > "$out"
      ;;
    *)
      printf '{"verdict":"no actionable findings","findings":[]}\n' > "$out"
      ;;
  esac
fi

if [ -n "${CODEX_EVENTS_FILE:-}" ]; then
  cat "$CODEX_EVENTS_FILE"
else
  printf '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":5,"output_tokens":3,"reasoning_output_tokens":1}}\n'
fi
FAKE
chmod +x "$TMP_DIR/codex"

PROMPT="$TMP_DIR/prompt.md"
SCHEMA="$REAL_SCHEMA"
printf 'review prompt\n' > "$PROMPT"

run_success() {
  label="$1"
  shift
  local capture="$TMP_DIR/$label.argv"
  local findings="$TMP_DIR/$label.findings.json"
  local log="$TMP_DIR/$label.log"
  local werr="$TMP_DIR/$label.werr"
  CODEX_ARGV_CAPTURE="$capture" PATH="$TMP_DIR:$PATH" "$WRAPPER" \
    --prompt "$PROMPT" \
    --schema "$SCHEMA" \
    --findings "$findings" \
    --log "$log" \
    --wrapper-stderr-log "$werr" \
    --cd "$ROOT_DIR" \
    "$@" >/dev/null 2>&1
  [ -s "$capture" ] || fail "$label: fake codex was not invoked"
}

assert_no_capture_match() {
  label="$1"
  needle="$2"
  capture="$TMP_DIR/$label.argv"
  if grep -F -- "$needle" "$capture" >/dev/null; then
    fail "$label: unexpected argv token containing $needle"
  fi
}

assert_capture_match() {
  label="$1"
  needle="$2"
  capture="$TMP_DIR/$label.argv"
  if ! grep -F -- "$needle" "$capture" >/dev/null; then
    fail "$label: expected argv token containing $needle"
  fi
}

assert_search_before_exec() {
  label="$1"
  capture="$TMP_DIR/$label.argv"
  search_line="$(grep -n -F -- "--search" "$capture" | head -n 1 | cut -d: -f1 || true)"
  exec_line="$(grep -n -F -- "exec" "$capture" | head -n 1 | cut -d: -f1 || true)"
  [ -n "$search_line" ] || fail "$label: missing top-level --search"
  [ -n "$exec_line" ] || fail "$label: missing exec subcommand"
  [ "$search_line" -lt "$exec_line" ] || fail "$label: --search must appear before exec"
}

expect_config_error_without_invocation() {
  label="$1"
  shift
  local capture="$TMP_DIR/$label.argv"
  local findings="$TMP_DIR/$label.findings.json"
  local log="$TMP_DIR/$label.log"
  set +e
  CODEX_ARGV_CAPTURE="$capture" PATH="$TMP_DIR:$PATH" "$WRAPPER" \
    --prompt "$PROMPT" \
    --schema "$SCHEMA" \
    --findings "$findings" \
    --log "$log" \
    --cd "$ROOT_DIR" \
    "$@" >/dev/null 2>&1
  status=$?
  set -e
  [ "$status" -eq 2 ] || fail "$label: expected exit 2, got $status"
  [ ! -e "$capture" ] || fail "$label: fake codex should not be invoked"
}

# 1. --check-auth: ChatGPT OK (scrubs OPENAI_API_KEY + CODEX_API_KEY), api_key / logged_out exit 3, review flags exit 2
OPENAI_API_KEY=bad CODEX_API_KEY=bad CODEX_AUTH_ENV_CAPTURE="$TMP_DIR/auth.env" \
  PATH="$TMP_DIR:$PATH" "$WRAPPER" --check-auth --wrapper-stderr-log "$TMP_DIR/check-auth.werr" >/dev/null 2>&1
grep -F "external-review-codex: AUTH OK" "$TMP_DIR/check-auth.werr" >/dev/null || fail "check-auth missing AUTH OK"
grep -Fx "OPENAI_API_KEY=" "$TMP_DIR/auth.env" >/dev/null || fail "OPENAI_API_KEY not scrubbed"
grep -Fx "CODEX_API_KEY=" "$TMP_DIR/auth.env" >/dev/null || fail "CODEX_API_KEY not scrubbed"

for bad_auth in api_key logged_out; do
  set +e
  FAKE_CODEX_AUTH="$bad_auth" PATH="$TMP_DIR:$PATH" "$WRAPPER" --check-auth >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "check-auth $bad_auth expected exit 3 got $rc"

  # Normal review run also fails closed (exit 3) without invoking codex exec
  cap="$TMP_DIR/auth-block-$bad_auth.argv"
  set +e
  FAKE_CODEX_AUTH="$bad_auth" CODEX_ARGV_CAPTURE="$cap" PATH="$TMP_DIR:$PATH" "$WRAPPER" \
    --prompt "$PROMPT" --schema "$SCHEMA" \
    --findings "$TMP_DIR/ab-$bad_auth.findings" --log "$TMP_DIR/ab-$bad_auth.log" \
    --cd "$ROOT_DIR" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail "normal review $bad_auth expected exit 3 got $rc"
  [ ! -e "$cap" ] || fail "normal review $bad_auth should not invoke codex exec"
done

set +e
PATH="$TMP_DIR:$PATH" "$WRAPPER" --check-auth --cd "$ROOT_DIR" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "check-auth with --cd should exit 2 got $rc"

# 2. Default, web-search off/on, 11 disabled features, --round, --wrapper-stderr-log
stale_key="tools.web""_search"
stale_exact="--strict-config -c ${stale_key}=true"
web_disabled="web_search=disabled"

run_success default --round 3
assert_no_capture_match default "--search"
assert_no_capture_match default "--strict-config"
assert_no_capture_match default "$stale_key"
assert_capture_match default "$web_disabled"
for feat in plugins apps remote_plugin plugin_sharing skill_search \
  skill_mcp_dependency_install browser_use browser_use_external computer_use \
  in_app_browser image_generation; do
  assert_capture_match default "features.${feat}=false"
done
grep -F "external-review-codex: USAGE round=3" "$TMP_DIR/default.werr" >/dev/null || fail "missing USAGE round=3 in werr"
grep -F "external-review-codex: HEALTHY" "$TMP_DIR/default.werr" >/dev/null || fail "missing HEALTHY in werr"

run_success off --web-search off
assert_no_capture_match off "--search"
assert_capture_match off "$web_disabled"

run_success on --web-search on
assert_search_before_exec on
assert_no_capture_match on "$web_disabled"

expect_config_error_without_invocation invalid --web-search maybe
expect_config_error_without_invocation missing --web-search

# 3. Pre-touch collision checks preserve existing files (LOG==FINDINGS and WRAPPER_STDERR_LOG==FINDINGS)
printf 'orig log\n' > "$TMP_DIR/col.log"
printf 'orig find\n' > "$TMP_DIR/col.find"
set +e
CODEX_ARGV_CAPTURE="$TMP_DIR/col1.argv" PATH="$TMP_DIR:$PATH" "$WRAPPER" \
  --prompt "$PROMPT" --schema "$SCHEMA" \
  --findings "$TMP_DIR/col.log" --log "$TMP_DIR/col.log" \
  --cd "$ROOT_DIR" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "LOG==FINDINGS collision expected exit 2 got $rc"
[ "$(cat "$TMP_DIR/col.log")" = "orig log" ] || fail "LOG==FINDINGS collision truncated existing file"

set +e
CODEX_ARGV_CAPTURE="$TMP_DIR/col2.argv" PATH="$TMP_DIR:$PATH" "$WRAPPER" \
  --prompt "$PROMPT" --schema "$SCHEMA" \
  --findings "$TMP_DIR/col.find" --log "$TMP_DIR/col.log" \
  --wrapper-stderr-log "$TMP_DIR/col.find" \
  --cd "$ROOT_DIR" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "WRAPPER_STDERR_LOG==FINDINGS expected exit 2 got $rc"
[ "$(cat "$TMP_DIR/col.log")" = "orig log" ] || fail "wrapper-stderr collision modified existing log"
[ "$(cat "$TMP_DIR/col.find")" = "orig find" ] || fail "wrapper-stderr collision modified existing findings"

# 4. Structural JSONL health + findings validation gating
COMPLETED='{"type":"turn.completed","usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0}}'
RECONNECT='{"type":"error","message":"Reconnecting... 2/5 (unexpected status 503 Service Unavailable: upstream connect error)"}'

expect_health() {
  label="$1"
  want="$2"
  fmode="${3:-valid}"
  events="$TMP_DIR/$label.events"
  cat > "$events"
  set +e
  FAKE_CODEX_FINDINGS_MODE="$fmode" CODEX_EVENTS_FILE="$events" CODEX_ARGV_CAPTURE="$TMP_DIR/$label.argv" PATH="$TMP_DIR:$PATH" "$WRAPPER" \
    --prompt "$PROMPT" \
    --schema "$SCHEMA" \
    --findings "$TMP_DIR/$label.findings.json" \
    --log "$TMP_DIR/$label.log" \
    --wrapper-stderr-log "$TMP_DIR/$label.werr" \
    --cd "$ROOT_DIR" >/dev/null 2>&1
  status=$?
  set -e
  [ "$status" -eq "$want" ] || fail "$label: expected exit $want, got $status"
}

{
  for n in 2 3 4 5; do
    printf '{"type":"error","message":"Reconnecting... %s/5 (stream disconnected before completion)"}\n' "$n"
  done
  printf '%s\n' "$COMPLETED"
} | expect_health reconnects-then-completed 0

printf '%s\n' "$RECONNECT" | expect_health reconnect-without-completion 1 empty
if grep -F "UNHEALTHY findings validation failed" "$TMP_DIR/reconnect-without-completion.werr" >/dev/null; then
  fail "JSONL failure should NOT emit findings validation failed"
fi

printf '%s\n%s\n%s\n' "$RECONNECT" '{"type":"turn.failed","error":{"message":"boom"}}' "$COMPLETED" \
  | expect_health reconnect-plus-turn-failed 1 empty
if grep -F "UNHEALTHY findings validation failed" "$TMP_DIR/reconnect-plus-turn-failed.werr" >/dev/null; then
  fail "turn.failed should NOT emit findings validation failed"
fi

printf '%s\n%s\n' '{"type":"error","message":"model not found"}' "$COMPLETED" \
  | expect_health other-error-plus-completed 1

printf '%s\n%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"{\"type\":\"error\",\"message\":\"boom\"} turn.failed"}}' "$COMPLETED" \
  | expect_health error-text-inside-content 0

# Healthy JSONL + empty / invalid_json / schema_invalid findings MUST fail exit 1 with findings validation marker
for fmode in empty invalid_json schema_invalid; do
  printf '%s\n' "$COMPLETED" | expect_health "findings-$fmode" 1 "$fmode"
  grep -F "external-review-codex: UNHEALTHY findings validation failed:" "$TMP_DIR/findings-$fmode.werr" >/dev/null \
    || fail "findings-$fmode missing UNHEALTHY findings validation failed marker"
done

# 5. Poisoned cwd json.py isolation (python3 -I -B)
POISON="$TMP_DIR/poison"
mkdir -p "$POISON"
printf 'raise RuntimeError("POISONED JSON IMPORT")\n' > "$POISON/json.py"
(
  cd "$POISON"
  CODEX_ARGV_CAPTURE="$TMP_DIR/poison.argv" PATH="$TMP_DIR:$PATH" "$WRAPPER" \
    --prompt "$PROMPT" --schema "$SCHEMA" \
    --findings "$TMP_DIR/poison.findings" --log "$TMP_DIR/poison.log" \
    --cd "$ROOT_DIR" >/dev/null 2>&1
) || fail "poisoned cwd json.py broke external-review-codex.sh"

if grep -R -n -F -- "$stale_exact" "$ROOT_DIR/.touchstone/methodology"; then
  fail "methodology contains stale exact forward web-search config"
fi
if grep -R -n -F -- "$stale_key" "$ROOT_DIR/.touchstone/methodology"; then
  fail "methodology contains stale forward web-search config key"
fi

echo "test-forward-wrapper-argv: ok"
