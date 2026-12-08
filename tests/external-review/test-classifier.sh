#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ER_DIR="$ROOT_DIR/.touchstone/methodology/scripts/external-review"
CLASSIFIER="$ER_DIR/classify_external_review_failure.py"

fail() {
  echo "test-classifier: $*" >&2
  exit 1
}

run_case() {
  python3 -I -B "$CLASSIFIER"
}

assert_json_field() {
  json="$1"
  expr="$2"
  python3 -I -B - "$expr" "$json" <<'PY'
import json
import sys

expr = sys.argv[1]
data = json.loads(sys.argv[2])
if not eval(expr, {"__builtins__": {}}, {"data": data}):
    raise SystemExit(1)
PY
}

base_envelope='{
  "type": "result",
  "subtype": "success",
  "is_error": true,
  "api_error_status": 401,
  "result": "Failed to authenticate. API Error: 401 Invalid authentication credentials",
  "total_cost_usd": 0,
  "usage": {
    "input_tokens": 0,
    "cache_creation_input_tokens": 0,
    "cache_read_input_tokens": 0,
    "output_tokens": 0
  },
  "modelUsage": {}
}'

# --- Reverse Claude: post-preflight zero-usage 401 (positive + negative guards) ---
positive="$(
  python3 -I -B -c 'import json,sys; print(json.dumps({
    "runtime":"codex-cli",
    "attempted_wrapper":"external-review-claude.sh",
    "argv":["external-review-claude.sh","--repo","."],
    "read_root_flag":"--repo",
    "diff_inlined":True,
    "exit_code":1,
    "wrapper_stderr":"external-review-claude: AUTH OK (OK subscription=max) -- first-party subscription, proceeding",
    "result_envelope":json.loads(sys.stdin.read()),
  }))' <<<"$base_envelope" | run_case
)"
assert_json_field "$positive" 'data["classification"] == "reverse_wrapper_post_preflight_auth_transient"' || fail "positive 401 did not classify"
assert_json_field "$positive" 'data["prompt_exports_repo_diff"] is True' || fail "positive case did not mark repo/diff export"
assert_json_field "$positive" 'data["allow_unsandboxed_retry"] is False' || fail "positive case allowed unsandboxed retry"

for bad_stream in missing_auth ambiguous_stderr auth_in_reviewer_stderr truncated_excerpt; do
  case "$bad_stream" in
    missing_auth)
      out="$(python3 -I -B -c 'import json,sys; print(json.dumps({"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: UNHEALTHY","result_envelope":json.loads(sys.stdin.read())}))' <<<"$base_envelope" | run_case)"
      ;;
    ambiguous_stderr)
      out="$(python3 -I -B -c 'import json,sys; print(json.dumps({"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"stderr":"external-review-claude: AUTH OK (OK subscription=max)","result_envelope":json.loads(sys.stdin.read())}))' <<<"$base_envelope" | run_case)"
      ;;
    auth_in_reviewer_stderr)
      out="$(python3 -I -B -c 'import json,sys; print(json.dumps({"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"","reviewer_stderr":"external-review-claude: AUTH OK (OK subscription=max)","result_envelope":json.loads(sys.stdin.read())}))' <<<"$base_envelope" | run_case)"
      ;;
    truncated_excerpt)
      out="$(python3 -I -B -c 'import json; print(json.dumps({"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: AUTH OK (OK subscription=max)","log_excerpt":"{\"api_error_status\": 401"}))' | run_case)"
      ;;
  esac
  assert_json_field "$out" 'data["classification"] != "reverse_wrapper_post_preflight_auth_transient"' || fail "$bad_stream misclassified as 401 transient"
done

for mutation in input_tokens output_tokens cache_read_input_tokens cache_creation_input_tokens; do
  nonzero="$(
    python3 -I -B -c 'import json,sys; key=sys.argv[1]; d=json.loads(sys.stdin.read()); d["usage"][key]=1; print(json.dumps({
      "runtime":"codex-cli",
      "attempted_wrapper":"external-review-claude.sh",
      "exit_code":1,
      "wrapper_stderr":"external-review-claude: AUTH OK (OK subscription=max)",
      "result_envelope":d,
    }))' "$mutation" <<<"$base_envelope" | run_case
  )"
  assert_json_field "$nonzero" 'data["classification"] != "reverse_wrapper_post_preflight_auth_transient"' || fail "nonzero $mutation classified"
done

status_float_negative="$(
  python3 -I -B -c 'import json,sys; d=json.loads(sys.stdin.read()); d["api_error_status"]=401.0; assert type(d["api_error_status"]) is float; print(json.dumps({
    "runtime":"codex-cli",
    "attempted_wrapper":"external-review-claude.sh",
    "exit_code":1,
    "wrapper_stderr":"external-review-claude: AUTH OK (OK subscription=max)",
    "result_envelope":d,
  }))' <<<"$base_envelope" | run_case
)"
assert_json_field "$status_float_negative" 'data["classification"] != "reverse_wrapper_post_preflight_auth_transient"' || fail "float 401.0 classified"

# --- Reverse Claude: log_path file-read fallback ---
TMP_T="$(mktemp -d)"
trap 'rm -rf "$TMP_T"' EXIT

printf '%s' "$base_envelope" > "$TMP_T/envelope.json"
log_path_positive="$(
  python3 -I -B -c 'import json,sys; print(json.dumps({
    "runtime":"codex-cli",
    "attempted_wrapper":"external-review-claude.sh",
    "exit_code":1,
    "wrapper_stderr":"external-review-claude: AUTH OK (OK subscription=max)",
    "log_path":sys.argv[1],
  }))' "$TMP_T/envelope.json" | run_case
)"
assert_json_field "$log_path_positive" 'data["classification"] == "reverse_wrapper_post_preflight_auth_transient"' || fail "log_path envelope did not classify"

# --- Reverse Claude: Opus zero-work monthly spend limit, exit 2/3, non-retryable, transient, watchdog, local init ---
monthly_out="$(
  python3 -I -B -c 'import json; print(json.dumps({
    "runtime":"codex-cli",
    "attempted_wrapper":"external-review-claude.sh",
    "attempted_model":"claude-opus-5-5",
    "exit_code":1,
    "result_envelope":{
      "type":"result","subtype":"success","is_error":True,
      "result":"You\x27ve hit your monthly spend limit. Switch to another model to continue.",
      "total_cost_usd":0,"modelUsage":{},
      "usage":{"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}
    }
  }))' | run_case
)"
assert_json_field "$monthly_out" 'data["classification"] == "reverse_wrapper_monthly_spend_limit"' || fail "Opus monthly spend limit not classified"

exit3="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":3}' | run_case)"
assert_json_field "$exit3" 'data["classification"] == "reverse_wrapper_auth_unavailable"' || fail "claude exit 3 failed"
exit2="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":2}' | run_case)"
assert_json_field "$exit2" 'data["classification"] == "reverse_wrapper_local_config_failure"' || fail "claude exit 2 failed"

claude_nr="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"result_envelope":{"type":"result","is_error":true,"result":"invalid_request: context window exceeded"}}' | run_case)"
assert_json_field "$claude_nr" 'data["classification"] == "reverse_non_retryable_provider_failure"' || fail "claude non-retryable failed"

# Underscore-delimited provider error codes must match (not blocked by \b vs _)
for nr_msg in \
  'API Error: 400 {"error":{"type":"invalid_request_error","message":"prompt too long"}}' \
  'API Error: 401 {"error":{"type":"authentication_error"}}' \
  'API Error: 403 {"error":{"type":"permission_error"}}' \
  'API Error: 404 {"error":{"type":"not_found_error"}}' \
  'context_length_exceeded'
do
  out="$(python3 -I -B -c 'import json,sys; print(json.dumps({"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"result_envelope":{"type":"result","is_error":True,"result":sys.argv[1]}}))' "$nr_msg" | run_case)"
  assert_json_field "$out" 'data["classification"] == "reverse_non_retryable_provider_failure"' || fail "underscore non-retryable missed: $nr_msg"
done

for tr_msg in 'rate_limit_error' 'overloaded_error' 'resource_exhausted_error'; do
  out="$(python3 -I -B -c 'import json,sys; print(json.dumps({"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"result_envelope":{"type":"result","is_error":True,"result":sys.argv[1]}}))' "$tr_msg" | run_case)"
  assert_json_field "$out" 'data["classification"] == "reverse_transient_provider_failure"' || fail "underscore transient missed: $tr_msg"
done

# Unhealthy Claude summary with structured_output=absent (e.g. error_max_budget_usd or credit error) must NOT classify as transient
claude_budget="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: UNHEALTHY (type=result is_error=False subtype=error_max_budget_usd structured_output=absent)","result_envelope":{"type":"result","is_error":false,"subtype":"error_max_budget_usd"}}' | run_case)"
assert_json_field "$claude_budget" 'data["classification"] == "unclassified_external_review_failure"' || fail "error_max_budget_usd misclassified as transient"

claude_credit="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: UNHEALTHY (type=result is_error=True subtype=success structured_output=absent)","result_envelope":{"type":"result","is_error":true,"result":"Credit balance is too low"}}' | run_case)"
assert_json_field "$claude_credit" 'data["classification"] == "unclassified_external_review_failure"' || fail "credit balance error misclassified as transient"

claude_absent_ok="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: UNHEALTHY structured_output absent"}' | run_case)"
assert_json_field "$claude_absent_ok" 'data["classification"] == "reverse_transient_provider_failure"' || fail "explicit UNHEALTHY structured_output absent did not classify"

claude_tr="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"result_envelope":{"type":"result","is_error":true,"result":"503 service unavailable"}}' | run_case)"
assert_json_field "$claude_tr" 'data["classification"] == "reverse_transient_provider_failure"' || fail "claude transient failed"

claude_wd="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: WATCHDOG-TIMEOUT round=1 seconds=1800"}' | run_case)"
assert_json_field "$claude_wd" 'data["classification"] == "reverse_transient_provider_failure"' || fail "claude watchdog timeout failed"

claude_wd_cleanup="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: WATCHDOG-CLEANUP round=1"}' | run_case)"
assert_json_field "$claude_wd_cleanup" 'data["classification"] == "unclassified_external_review_failure"' || fail "claude WATCHDOG-CLEANUP misclassified as timeout"

claude_wd_in_child="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"stderr":"external-review-claude: WATCHDOG-TIMEOUT"}' | run_case)"
assert_json_field "$claude_wd_in_child" 'data["classification"] == "unclassified_external_review_failure"' || fail "WATCHDOG-TIMEOUT in child stderr should not classify"

claude_init="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: UNHEALTHY (no parseable result envelope)","stderr":"operation not permitted"}' | run_case)"
assert_json_field "$claude_init" 'data["classification"] == "reverse_wrapper_local_init_failure"' || fail "claude local init failed"

# Single-prong negative tests for Claude local_init:
# (a) parseable envelope present even though wrapper_stderr carries the marker
claude_not_init_env="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"result_envelope":{"type":"result","is_error":false,"subtype":"error_max_budget_usd"},"wrapper_stderr":"external-review-claude: UNHEALTHY (no parseable result envelope)","stderr":"operation not permitted"}' | run_case)"
assert_json_field "$claude_not_init_env" 'data["classification"] == "unclassified_external_review_failure"' || fail "parseable Claude envelope misclassified as local_init"
# (b) no envelope, but marker appears only in child stderr (not wrapper_stderr)
claude_not_init_stream="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: UNHEALTHY","stderr":"no parseable result envelope permission"}' | run_case)"
assert_json_field "$claude_not_init_stream" 'data["classification"] == "unclassified_external_review_failure"' || fail "Claude child-stderr marker misclassified as local_init"
# (c) realistic wrapper_stderr trailer containing "sandbox"/"permission" in path must NOT satisfy LOCAL_INIT_SIGNATURES
claude_not_init_path="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","exit_code":1,"wrapper_stderr":"external-review-claude: UNHEALTHY (no parseable result envelope)\nexternal-review-claude: UNHEALTHY -- inspect /code/sandbox-permissions/r1-log.json, /code/sandbox-permissions/r1-log.json.stderr, and /code/sandbox-permissions/r1-wrapper.stderr to classify retry-vs-skip","stderr":"transient network reset"}' | run_case)"
assert_json_field "$claude_not_init_path" 'data["classification"] == "unclassified_external_review_failure"' || fail "path token in Claude wrapper_stderr falsely triggered local_init"

# --- Uniform model-family-aware routing guard across codex, claude, and agy ---
wrong_codex="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-codex.sh","exit_code":1}' | run_case)"
assert_json_field "$wrong_codex" 'data["classification"] == "wrong_wrapper_local_init"' || fail "codex+codex wrong wrapper failed"
assert_json_field "$wrong_codex" 'data["recommended_wrapper"] == "external-review-claude.sh" and data["read_root_flag"] == "--repo"' || fail "codex+codex rec/flag failed"

wrong_claude="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-claude.sh","read_root_flag":"--repo","exit_code":1}' | run_case)"
assert_json_field "$wrong_claude" 'data["classification"] == "wrong_wrapper_same_family"' || fail "claude+claude same family failed"
assert_json_field "$wrong_claude" 'data["recommended_wrapper"] == "external-review-codex.sh" and data["read_root_flag"] == "--cd"' || fail "claude+claude rec/flag failed"

wrong_claude_3p="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","attempted_model":"claude-opus-5-5-high","read_root_flag":"--repo","exit_code":1}' | run_case)"
assert_json_field "$wrong_claude_3p" 'data["classification"] == "wrong_wrapper_same_family" and data["recommended_wrapper"] == "external-review-codex.sh" and data["read_root_flag"] == "--cd"' || fail "claude+agy(claude) failed"

wrong_codex_3p="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-agy.sh","attempted_model":"gpt-6.1-sol","read_root_flag":"--repo","exit_code":1}' | run_case)"
assert_json_field "$wrong_codex_3p" 'data["classification"] == "wrong_wrapper_same_family" and data["recommended_wrapper"] == "external-review-claude.sh" and data["read_root_flag"] == "--repo"' || fail "codex+agy(gpt) failed"

wrong_agy_claude="$(printf '%s\n' '{"runtime":"agy","session_model_family":"claude","attempted_wrapper":"external-review-claude.sh","read_root_flag":"--repo","exit_code":1}' | run_case)"
assert_json_field "$wrong_agy_claude" 'data["classification"] == "wrong_wrapper_same_family" and data["recommended_wrapper"] == "external-review-codex.sh" and data["read_root_flag"] == "--cd"' || fail "claude-in-agy+claude failed"

wrong_agy_gpt="$(printf '%s\n' '{"runtime":"agy","orchestrator_model":"gpt-6.1-sol","attempted_wrapper":"external-review-codex.sh","read_root_flag":"--cd","exit_code":1}' | run_case)"
assert_json_field "$wrong_agy_gpt" 'data["classification"] == "wrong_wrapper_same_family" and data["recommended_wrapper"] == "external-review-claude.sh" and data["read_root_flag"] == "--repo"' || fail "gpt-in-agy+codex failed"

wrong_agy_gem="$(printf '%s\n' '{"runtime":"agy","orchestrator_model":"gemini-4-neon-high","attempted_wrapper":"external-review-agy.sh","read_root_flag":"--repo","exit_code":1}' | run_case)"
assert_json_field "$wrong_agy_gem" 'data["classification"] == "wrong_wrapper_same_family" and data["recommended_wrapper"] == "external-review-claude.sh" and data["read_root_flag"] == "--repo"' || fail "gemini-in-agy+agy failed"

# Unknown agy family stays unknown (does NOT silently default to gemini and misfire on external-review-agy.sh)
unknown_agy="$(printf '%s\n' '{"runtime":"agy","attempted_wrapper":"external-review-agy.sh","exit_code":3}' | run_case)"
assert_json_field "$unknown_agy" 'data["classification"] == "agy_wrapper_auth_unavailable"' || fail "unknown agy family should not falsely trigger wrong_wrapper_same_family"

# --- Antigravity (external-review-agy.sh) failure taxonomy ---
agy3="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":3}' | run_case)"
assert_json_field "$agy3" 'data["classification"] == "agy_wrapper_auth_unavailable"' || fail "agy exit 3 failed"

agy2="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":2}' | run_case)"
assert_json_field "$agy2" 'data["classification"] == "agy_wrapper_local_config_failure"' || fail "agy exit 2 failed"

agy_perm="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"result_envelope":{"status":"SUCCESS","denied_actions":[{"action":"read_file(/etc/passwd)"}]}}' | run_case)"
assert_json_field "$agy_perm" 'data["classification"] == "agy_wrapper_permission_abort"' || fail "agy permission abort failed"

# Non-retryable outranks retryable
agy_nr="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"result_envelope":{"status":"ERROR","error":"PERMISSION_DENIED after timeout"}}' | run_case)"
assert_json_field "$agy_nr" 'data["classification"] == "agy_non_retryable_provider_failure"' || fail "agy non-retryable precedence failed"

agy_tr="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"result_envelope":{"status":"ERROR","error":"RESOURCE_EXHAUSTED 429"}}' | run_case)"
assert_json_field "$agy_tr" 'data["classification"] == "agy_transient_provider_failure"' || fail "agy transient error failed"

agy_wd="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"wrapper_stderr":"external-review-agy: WATCHDOG-TIMEOUT round=2 seconds=1800"}' | run_case)"
assert_json_field "$agy_wd" 'data["classification"] == "agy_transient_provider_failure"' || fail "agy watchdog timeout failed"

agy_init="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"wrapper_stderr":"external-review-agy: UNHEALTHY (no parseable result envelope)","stderr":"open ~/.gemini/antigravity-cli/installation_id: operation not permitted"}' | run_case)"
assert_json_field "$agy_init" 'data["classification"] == "agy_wrapper_local_init_failure"' || fail "agy local init failed"

# Single-prong negative tests for agy local_init:
agy_not_init_env="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"result_envelope":{"status":"ERROR","error":"unknown"},"wrapper_stderr":"external-review-agy: UNHEALTHY (no parseable result envelope)","stderr":"operation not permitted"}' | run_case)"
assert_json_field "$agy_not_init_env" 'data["classification"] == "unclassified_external_review_failure"' || fail "parseable agy envelope misclassified as local_init"
agy_not_init_stream="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"wrapper_stderr":"external-review-agy: UNHEALTHY","stderr":"no parseable result envelope operation not permitted"}' | run_case)"
assert_json_field "$agy_not_init_stream" 'data["classification"] == "unclassified_external_review_failure"' || fail "agy child-stderr marker misclassified as local_init"
agy_not_init_path="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-agy.sh","exit_code":1,"wrapper_stderr":"external-review-agy: UNHEALTHY (no parseable result envelope)\nexternal-review-agy: UNHEALTHY -- inspect /code/sandbox-topic/r1-log.json to classify retry-vs-skip","stderr":"connection dropped"}' | run_case)"
assert_json_field "$agy_not_init_path" 'data["classification"] == "unclassified_external_review_failure"' || fail "path token in agy wrapper_stderr falsely triggered local_init"

# --- Forward Codex (external-review-codex.sh) generic failure taxonomy (NO Daybreak) ---
codex3="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":3}' | run_case)"
assert_json_field "$codex3" 'data["classification"] == "forward_wrapper_auth_unavailable"' || fail "codex exit 3 failed"

codex2="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":2}' | run_case)"
assert_json_field "$codex2" 'data["classification"] == "forward_wrapper_local_config_failure"' || fail "codex exit 2 failed"

codex_nr="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":1,"result_events":[{"type":"error","message":"model_not_found after 503"}]}' | run_case)"
assert_json_field "$codex_nr" 'data["classification"] == "forward_non_retryable_provider_failure"' || fail "codex non-retryable precedence failed"

codex_tr="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":1,"result_events":[{"type":"error","message":"Reconnecting... 1/5"},{"type":"turn.failed","error":{"message":"503 Service Unavailable"}}]}' | run_case)"
assert_json_field "$codex_tr" 'data["classification"] == "forward_transient_provider_failure"' || fail "codex transient failed"

codex_wd="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":1,"wrapper_stderr":"external-review-codex: WATCHDOG-TIMEOUT round=1 seconds=1800"}' | run_case)"
assert_json_field "$codex_wd" 'data["classification"] == "forward_transient_provider_failure"' || fail "codex watchdog failed"

codex_malformed="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":1,"wrapper_stderr":"external-review-codex: UNHEALTHY findings validation failed: empty findings file"}' | run_case)"
assert_json_field "$codex_malformed" 'data["classification"] == "forward_malformed_findings_failure"' || fail "codex malformed findings failed"

codex_init="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":1,"stderr":"codex: command not found"}' | run_case)"
assert_json_field "$codex_init" 'data["classification"] == "forward_wrapper_local_init_failure"' || fail "codex local init failed"

# log_path-backed Codex local init (child stderr lives in --log, no JSONL events)
printf 'codex: operation not permitted\n' > "$TMP_T/codex-init.log"
codex_init_log="$(
  python3 -I -B -c 'import json,sys; print(json.dumps({
    "runtime":"claude-code",
    "attempted_wrapper":"external-review-codex.sh",
    "exit_code":1,
    "wrapper_stderr":"external-review-codex: UNHEALTHY",
    "log_path":sys.argv[1],
  }))' "$TMP_T/codex-init.log" | run_case
)"
assert_json_field "$codex_init_log" 'data["classification"] == "forward_wrapper_local_init_failure"' || fail "log_path-backed codex local init failed"

# Negative: when JSONL events exist, words like "sandbox" in agent prose must NOT trigger local_init_failure
codex_not_init="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":1,"result_events":[{"type":"item.completed","item":{"text":"checked sandbox permission"}}],"log_excerpt":"sandbox permission"}' | run_case)"
assert_json_field "$codex_not_init" 'data["classification"] == "unclassified_external_review_failure"' || fail "JSONL events with sandbox prose misclassified as local_init"
# Negative: path token in Codex wrapper_stderr trailer must NOT trigger local_init_failure
codex_not_init_path="$(printf '%s\n' '{"runtime":"claude-code","attempted_wrapper":"external-review-codex.sh","exit_code":1,"wrapper_stderr":"external-review-codex: UNHEALTHY -- inspect /code/sandbox-topic/r1-log.json to classify retry-vs-skip","stderr":"stream dropped"}' | run_case)"
assert_json_field "$codex_not_init_path" 'data["classification"] == "unclassified_external_review_failure"' || fail "path token in Codex wrapper_stderr falsely triggered local_init"

# --- General safety invariants & malformed stdin ---
unclassified="$(printf '%s\n' '{}' | run_case)"
assert_json_field "$unclassified" 'data["classification"] == "unclassified_external_review_failure" and data["allow_unsandboxed_retry"] is False' || fail "empty payload failed"

argv_string="$(printf '%s\n' '{"runtime":"codex-cli","attempted_wrapper":"external-review-claude.sh","argv":"external-review-claude.sh --repo .","diff_inlined":false}' | run_case)"
assert_json_field "$argv_string" 'data["prompt_exports_repo_diff"] is True and data["allow_unsandboxed_retry"] is False' || fail "string argv failed"

for bad_in in '[]' '"a string"' 'not json'; do
  rc=0; printf '%s' "$bad_in" | python3 -I -B "$CLASSIFIER" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 2 ] || fail "malformed stdin ($bad_in) expected exit 2 got $rc"
done

# --- Executable wrapper-to-doc seam sanity ---
grep -F "references/runtime-codex.md" "$ROOT_DIR/.touchstone/methodology/TOUCHSTONE.md" >/dev/null || fail "TOUCHSTONE.md missing route to references/runtime-codex.md"
grep -F "reverse_wrapper_post_preflight_auth_transient" "$ROOT_DIR/.touchstone/methodology/TOUCHSTONE.md" >/dev/null || fail "TOUCHSTONE.md missing post-preflight 401 exception"
grep -F "external-review-claude: AUTH OK" "$ER_DIR/external-review-claude.sh" >/dev/null || fail "reverse wrapper missing AUTH OK marker"

for marker in "AUTH OK" "zero-usage 401" "smoke probes" "fresh output paths"; do
  grep -F -- "$marker" "$ROOT_DIR/README.md" >/dev/null || fail "README.md missing troubleshooting marker: $marker"
done

for doc in TOUCHSTONE.md references/runtime-codex.md; do
  if grep -F -- 'external-review-claude.sh ... 2> "$WRAPPER_STDERR"' "$ROOT_DIR/.touchstone/methodology/$doc" >/dev/null; then
    fail "$doc documents shell redirection as the reverse wrapper stderr source"
  fi
done

echo "test-classifier: ok"
