#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ER_DIR="$ROOT_DIR/.touchstone/methodology/scripts/external-review"
WRAPPER="$ER_DIR/external-review-agy.sh"
REAL_SCHEMA="$ER_DIR/findings.schema.json"

fail() {
  echo "test-agy-wrapper: $*" >&2
  exit 1
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/agy" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail

python3 -I -B - "$FAKE_AGY_RECORD_DIR" "$@" <<'PY'
import json, os, sys
rec = sys.argv[1]
argv = sys.argv[2:]
if argv[:2] == ["usage", "--json"]:
    env_seen = {k: os.environ.get(k) for k in ("GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_GENAI_USE_VERTEXAI", "VERTEX_API_KEY")}
    with open(os.path.join(rec, "usage_call.json"), "w", encoding="utf-8") as fh:
        json.dump({"argv": argv, "env": env_seen}, fh)
else:
    settings_data = None
    if "--settings" in argv:
        sp = argv[argv.index("--settings") + 1]
        with open(sp, encoding="utf-8") as sf:
            settings_data = json.load(sf)
    with open(os.path.join(rec, "review_call.json"), "w", encoding="utf-8") as fh:
        json.dump({"argv": argv, "settings": settings_data, "cwd": os.getcwd()}, fh)
PY

if [ "${1:-}" = "usage" ] && [ "${2:-}" = "--json" ]; then
  printf 'fake usage stderr\n' >&2
  case "${FAKE_AGY_MODE:-success}" in
    auth_fail_exit)
      exit 1
      ;;
    auth_bad_json)
      printf 'not json\n'
      exit 0
      ;;
    auth_gemini_zero)
      printf '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.8}]}]}}}\n'
      exit 0
      ;;
    auth_3p_zero)
      printf '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.9}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0}]}]}}}\n'
      exit 0
      ;;
    *)
      printf '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.93},{"window":"5h","remaining_fraction":0.98}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.5}]}]}}}\n'
      exit 0
      ;;
  esac
fi

printf 'fake review child stderr\n' >&2
case "${FAKE_AGY_MODE:-success}" in
  denied_actions)
    printf '{"status":"SUCCESS","usage":{"input_tokens":10,"cache_read_tokens":0,"output_tokens":5,"thinking_tokens":1},"denied_actions":[{"action":"read_file(/etc/passwd)"}],"structured_output":{"verdict":"no actionable findings","findings":[]}}\n'
    ;;
  bad_schema)
    printf '{"status":"SUCCESS","usage":{"input_tokens":10,"cache_read_tokens":0,"output_tokens":5,"thinking_tokens":1},"denied_actions":[],"structured_output":{"verdict":"ok"}}\n'
    ;;
  hang)
    sleep 30
    ;;
  *)
    printf '{"status":"SUCCESS","usage":{"input_tokens":100,"cache_read_tokens":50,"output_tokens":20,"thinking_tokens":10},"denied_actions":[],"structured_output":{"verdict":"no actionable findings","findings":[]}}\n'
    ;;
esac
FAKE
chmod +x "$TMP_DIR/agy"

PROMPT="$TMP_DIR/prompt.md"
printf 'Review this change.\n' > "$PROMPT"

# 1. --check-auth Gemini OK + env scrub
REC="$TMP_DIR/rec-auth-ok"
mkdir -p "$REC"
set +e
GEMINI_API_KEY=bad GOOGLE_API_KEY=bad VERTEX_API_KEY=bad \
  FAKE_AGY_RECORD_DIR="$REC" PATH="$TMP_DIR:$PATH" \
  "$WRAPPER" --check-auth --wrapper-stderr-log "$TMP_DIR/auth-ok.werr" >/dev/null 2>"$TMP_DIR/auth-ok.err"
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "check-auth Gemini OK failed (rc=$rc)"
grep -F "external-review-agy: AUTH OK" "$TMP_DIR/auth-ok.werr" >/dev/null || fail "missing AUTH OK in wrapper-stderr-log"
python3 -I -B - "$REC/usage_call.json" <<'PY' || fail "API env vars were not scrubbed"
import json, sys
d = json.loads(open(sys.argv[1]).read())
assert all(v is None for v in d["env"].values()), d["env"]
PY

# 2. --check-auth quota pools: Gemini 0% fails for Gemini, succeeds for 3P Claude; 3P 0% fails for 3P Claude
for case_spec in \
  "auth_gemini_zero:gemini-4-neon-high:3" \
  "auth_gemini_zero:claude-opus-5-5-high:0" \
  "auth_3p_zero:claude-opus-5-5-high:3" \
  "auth_fail_exit:gemini-4-neon-high:3" \
  "auth_bad_json:gemini-4-neon-high:3"
do
  IFS=: read -r mode model want <<< "$case_spec"
  REC="$TMP_DIR/rec-${mode}-${model}"
  mkdir -p "$REC"
  set +e
  FAKE_AGY_MODE="$mode" FAKE_AGY_RECORD_DIR="$REC" PATH="$TMP_DIR:$PATH" \
    "$WRAPPER" --check-auth --model "$model" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -eq "$want" ] || fail "check-auth $mode/$model expected $want got $rc"
done

# 3. --check-auth rejects review flags (exit 2)
set +e
FAKE_AGY_RECORD_DIR="$TMP_DIR" PATH="$TMP_DIR:$PATH" "$WRAPPER" --check-auth --prompt "$PROMPT" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "check-auth with --prompt should exit 2 (got $rc)"

# 4. Healthy review: settings sterility (useG1Credits: false, download_url denied, read_url denied off / allowed on, no --add-dir), wrapper-stderr-log distinct from <log>.stderr
REC="$TMP_DIR/rec-healthy"
mkdir -p "$REC"
FAKE_AGY_RECORD_DIR="$REC" PATH="$TMP_DIR:$PATH" \
  "$WRAPPER" \
    --prompt "$PROMPT" \
    --schema "$REAL_SCHEMA" \
    --findings "$TMP_DIR/h.findings.json" \
    --log "$TMP_DIR/h.log" \
    --wrapper-stderr-log "$TMP_DIR/h.werr" \
    --repo "$ROOT_DIR" \
    --round 2 \
    --web-search off >/dev/null 2>"$TMP_DIR/h.err"

grep -F "external-review-agy: AUTH OK" "$TMP_DIR/h.werr" >/dev/null || fail "missing AUTH OK in werr"
grep -F "external-review-agy: USAGE round=2" "$TMP_DIR/h.werr" >/dev/null || fail "missing USAGE round=2 in werr"
grep -F "external-review-agy: HEALTHY" "$TMP_DIR/h.werr" >/dev/null || fail "missing HEALTHY in werr"
grep -F "fake review child stderr" "$TMP_DIR/h.log.stderr" >/dev/null || fail "missing child stderr in <log>.stderr"
if grep -F "external-review-agy: AUTH OK" "$TMP_DIR/h.log.stderr" >/dev/null; then
  fail "wrapper marker leaked into <log>.stderr"
fi

python3 -I -B - "$REC/review_call.json" "$TMP_DIR/h.findings.json" <<'PY' || fail "healthy agy settings assertion failed"
import json, sys
call = json.loads(open(sys.argv[1]).read())
assert "--add-dir" not in call["argv"], call["argv"]
s = call["settings"]
assert s["agentMode"] == "", s
assert s["toolPermission"] == "request-review", s
assert s["allowNonWorkspaceAccess"] is False, s
assert s["useG1Credits"] is False, s
deny = set(s["permissions"]["deny"])
for req in ("write_file(*)", "command(*)", "mcp(*)", "execute_url(*)", "download_url(*)", "read_url(*)"):
    assert req in deny, f"missing {req} in {deny}"
allow = s["permissions"]["allow"]
assert any(r.startswith("read_file(") for r in allow), allow
findings = json.loads(open(sys.argv[2]).read())
assert findings == {"verdict": "no actionable findings", "findings": []}
PY

# 5. --web-search on allows read_url(*) while keeping write/command/mcp/execute_url/download_url denied
REC="$TMP_DIR/rec-web"
mkdir -p "$REC"
FAKE_AGY_RECORD_DIR="$REC" PATH="$TMP_DIR:$PATH" \
  "$WRAPPER" \
    --prompt "$PROMPT" --schema "$REAL_SCHEMA" \
    --findings "$TMP_DIR/w.findings.json" --log "$TMP_DIR/w.log" \
    --repo "$ROOT_DIR" --web-search on >/dev/null 2>&1
python3 -I -B - "$REC/review_call.json" <<'PY' || fail "web-search on settings assertion failed"
import json, sys
s = json.loads(open(sys.argv[1]).read())["settings"]
assert "read_url(*)" in s["permissions"]["allow"]
assert "read_url(*)" not in s["permissions"]["deny"]
assert {"write_file(*)", "command(*)", "mcp(*)", "execute_url(*)", "download_url(*)"}.issubset(set(s["permissions"]["deny"]))
PY

# 6. Large prompt staging
REC="$TMP_DIR/rec-stage"
mkdir -p "$REC"
python3 -I -B -c 'import sys; open(sys.argv[1], "w").write("A" * 600)' "$TMP_DIR/big.md"
EXTERNAL_REVIEW_AGY_TEST_MODE=1 EXTERNAL_REVIEW_AGY_TEST_INLINE_CAP_BYTES=100 \
  FAKE_AGY_RECORD_DIR="$REC" PATH="$TMP_DIR:$PATH" \
  "$WRAPPER" \
    --prompt "$TMP_DIR/big.md" --schema "$REAL_SCHEMA" \
    --findings "$TMP_DIR/s.findings.json" --log "$TMP_DIR/s.log" >/dev/null 2>&1
python3 -I -B - "$REC/review_call.json" <<'PY' || fail "large prompt staging failed"
import json, sys
call = json.loads(open(sys.argv[1]).read())
p = call["argv"][call["argv"].index("-p") + 1]
assert "/staged/prompt.md" in p, p
assert any(r.endswith("/staged)") for r in call["settings"]["permissions"]["allow"])
PY

# 7. Unhealthy cases: denied_actions and bad_schema -> exit 1
for mode in denied_actions bad_schema; do
  REC="$TMP_DIR/rec-$mode"
  mkdir -p "$REC"
  set +e
  FAKE_AGY_MODE="$mode" FAKE_AGY_RECORD_DIR="$REC" PATH="$TMP_DIR:$PATH" \
    "$WRAPPER" \
      --prompt "$PROMPT" --schema "$REAL_SCHEMA" \
      --findings "$TMP_DIR/$mode.findings.json" --log "$TMP_DIR/$mode.log" \
      --wrapper-stderr-log "$TMP_DIR/$mode.werr" >/dev/null 2>&1
  rc=$?
  set -e
  [ "$rc" -eq 1 ] || fail "$mode expected exit 1 got $rc"
done

# 8. Pre-touch collision preserves existing files (exit 2)
printf 'keep log\n' > "$TMP_DIR/col.log"
printf 'keep findings\n' > "$TMP_DIR/col.findings"
set +e
FAKE_AGY_RECORD_DIR="$TMP_DIR" PATH="$TMP_DIR:$PATH" \
  "$WRAPPER" --prompt "$PROMPT" --schema "$REAL_SCHEMA" \
    --findings "$TMP_DIR/col.findings" --log "$TMP_DIR/col.log" \
    --wrapper-stderr-log "$TMP_DIR/col.findings" >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "collision expected exit 2 got $rc"
[ "$(cat "$TMP_DIR/col.log")" = "keep log" ] || fail "collision modified existing log"
[ "$(cat "$TMP_DIR/col.findings")" = "keep findings" ] || fail "collision modified existing findings"

# 9. Poisoned cwd json.py isolation (python3 -I -B)
POISON="$TMP_DIR/poison"
mkdir -p "$POISON" "$TMP_DIR/rec-poison"
printf 'raise RuntimeError("POISONED JSON IMPORT")\n' > "$POISON/json.py"
(
  cd "$POISON"
  FAKE_AGY_RECORD_DIR="$TMP_DIR/rec-poison" PATH="$TMP_DIR:$PATH" \
    "$WRAPPER" --prompt "$PROMPT" --schema "$REAL_SCHEMA" \
      --findings "$TMP_DIR/p.findings.json" --log "$TMP_DIR/p.log" >/dev/null 2>&1
) || fail "poisoned cwd json.py broke external-review-agy.sh"

# 10. Watchdog timeout reaps hanging process and emits WATCHDOG-TIMEOUT
REC="$TMP_DIR/rec-wd"
mkdir -p "$REC"
set +e
FAKE_AGY_MODE=hang FAKE_AGY_RECORD_DIR="$REC" PATH="$TMP_DIR:$PATH" \
  "$WRAPPER" --prompt "$PROMPT" --schema "$REAL_SCHEMA" \
    --findings "$TMP_DIR/wd.findings.json" --log "$TMP_DIR/wd.log" \
    --wrapper-stderr-log "$TMP_DIR/wd.werr" \
    --watchdog-seconds 1 >/dev/null 2>&1
rc=$?
set -e
[ "$rc" -eq 1 ] || fail "watchdog expected exit 1 got $rc"
grep -F "external-review-agy: WATCHDOG-TIMEOUT" "$TMP_DIR/wd.werr" >/dev/null || fail "missing WATCHDOG-TIMEOUT marker"

echo "test-agy-wrapper: ok"
