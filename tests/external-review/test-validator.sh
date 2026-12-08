#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ER_DIR="$ROOT_DIR/.touchstone/methodology/scripts/external-review"
VALIDATOR="$ER_DIR/validate_external_review_output.py"
SCHEMA="$ER_DIR/findings.schema.json"

fail() {
  echo "test-validator: $*" >&2
  exit 1
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

run_val() {
  set +e
  out="$(python3 -I -B "$VALIDATOR" "$@" 2>&1)"
  rc=$?
  set -e
}

# 1. Valid findings (empty array and populated finding)
cat > "$TMP_DIR/valid-empty.json" <<'JSON'
{"verdict": "no actionable findings", "findings": []}
JSON
run_val --schema "$SCHEMA" --findings "$TMP_DIR/valid-empty.json"
[ "$rc" -eq 0 ] || fail "valid empty findings failed (rc=$rc): $out"

cat > "$TMP_DIR/valid-one.json" <<'JSON'
{
  "verdict": "findings present",
  "findings": [
    {
      "severity": "HIGH",
      "file": "install.sh",
      "line": "10",
      "location_concept": "installer",
      "lens": "stale references",
      "claim": "sample claim",
      "cited_evidence": "install.sh:10",
      "evidence_quote": "sample quote",
      "suggested_fix": "fix it"
    }
  ]
}
JSON
run_val --schema "$SCHEMA" --findings "$TMP_DIR/valid-one.json"
[ "$rc" -eq 0 ] || fail "valid populated findings failed (rc=$rc): $out"

# 2. Single markdown fence: rejected without --normalize-in-place, accepted + rewritten with it
cat > "$TMP_DIR/fenced.json" <<'EOF'
```json
{"verdict": "no actionable findings", "findings": []}
```
EOF
run_val --schema "$SCHEMA" --findings "$TMP_DIR/fenced.json"
[ "$rc" -eq 1 ] || fail "fenced JSON without --normalize-in-place should exit 1 (got $rc)"

run_val --schema "$SCHEMA" --findings "$TMP_DIR/fenced.json" --normalize-in-place
[ "$rc" -eq 0 ] || fail "fenced JSON with --normalize-in-place should exit 0 (got $rc): $out"
python3 -I -B - "$TMP_DIR/fenced.json" <<'PY' || fail "normalized file is not raw valid JSON"
import json, sys
data = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert data == {"verdict": "no actionable findings", "findings": []}
PY

# 3. Extra prose outside fence rejected (exit 1)
cat > "$TMP_DIR/prose.json" <<'EOF'
Here is the JSON:
```json
{"verdict": "no actionable findings", "findings": []}
```
EOF
run_val --schema "$SCHEMA" --findings "$TMP_DIR/prose.json" --normalize-in-place
[ "$rc" -eq 1 ] || fail "extra prose should exit 1 (got $rc)"

# 4. Missing, empty, non-UTF-8, schema mismatch -> exit 1
run_val --schema "$SCHEMA" --findings "$TMP_DIR/missing.json"
[ "$rc" -eq 1 ] || fail "missing findings should exit 1 (got $rc)"

: > "$TMP_DIR/empty.json"
run_val --schema "$SCHEMA" --findings "$TMP_DIR/empty.json"
[ "$rc" -eq 1 ] || fail "empty findings should exit 1 (got $rc)"

python3 -I -B -c 'open(sys.argv[1], "wb").write(b"\xff\xfe\xfd")' "$TMP_DIR/bad-utf8.json" 2>/dev/null || \
  python3 -I -B - "$TMP_DIR/bad-utf8.json" <<'PY'
import sys
open(sys.argv[1], "wb").write(b"\xff\xfe\xfd")
PY
run_val --schema "$SCHEMA" --findings "$TMP_DIR/bad-utf8.json"
[ "$rc" -eq 1 ] || fail "non-UTF-8 findings should exit 1 (got $rc)"

cat > "$TMP_DIR/bad-enum.json" <<'JSON'
{
  "verdict": "findings present",
  "findings": [
    {
      "severity": "CRITICAL",
      "file": "a", "line": "1", "location_concept": "b", "lens": "c",
      "claim": "d", "cited_evidence": "e", "evidence_quote": "f", "suggested_fix": "g"
    }
  ]
}
JSON
run_val --schema "$SCHEMA" --findings "$TMP_DIR/bad-enum.json"
[ "$rc" -eq 1 ] || fail "invalid enum should exit 1 (got $rc)"

cat > "$TMP_DIR/extra-prop.json" <<'JSON'
{"verdict": "ok", "findings": [], "extra": true}
JSON
run_val --schema "$SCHEMA" --findings "$TMP_DIR/extra-prop.json"
[ "$rc" -eq 1 ] || fail "additionalProperties violation should exit 1 (got $rc)"

# 5. Config errors -> exit 2: missing schema, directory findings, unsupported schema keywords/shapes
run_val --schema "$TMP_DIR/no-such-schema.json" --findings "$TMP_DIR/valid-empty.json"
[ "$rc" -eq 2 ] || fail "missing schema should exit 2 (got $rc)"

mkdir -p "$TMP_DIR/a-dir"
run_val --schema "$SCHEMA" --findings "$TMP_DIR/a-dir"
[ "$rc" -eq 2 ] || fail "directory findings should exit 2 (got $rc)"

printf '{"type":"object","pattern":"^a$"}\n' > "$TMP_DIR/unsupported-kw.json"
run_val --schema "$TMP_DIR/unsupported-kw.json" --findings "$TMP_DIR/valid-empty.json"
[ "$rc" -eq 2 ] || fail "unsupported keyword 'pattern' should exit 2 (got $rc)"

printf '{"type":["object","null"]}\n' > "$TMP_DIR/unsupported-type.json"
run_val --schema "$TMP_DIR/unsupported-type.json" --findings "$TMP_DIR/valid-empty.json"
[ "$rc" -eq 2 ] || fail "list-valued 'type' should exit 2 (got $rc)"

printf '{"type":"object","additionalProperties":{"type":"string"}}\n' > "$TMP_DIR/unsupported-ap.json"
run_val --schema "$TMP_DIR/unsupported-ap.json" --findings "$TMP_DIR/valid-empty.json"
[ "$rc" -eq 2 ] || fail "schema-valued 'additionalProperties' should exit 2 (got $rc)"

# 6. Typeless object/array schemas and strict bool-vs-int enum equality
printf '{"required":["verdict"],"properties":{"verdict":{"type":"string"}},"additionalProperties":false}\n' > "$TMP_DIR/typeless-obj.json"
printf '{}\n' > "$TMP_DIR/empty-obj.json"
run_val --schema "$TMP_DIR/typeless-obj.json" --findings "$TMP_DIR/empty-obj.json"
[ "$rc" -eq 1 ] || fail "typeless object required constraint should exit 1 (got $rc)"

printf '{"verdict":7}\n' > "$TMP_DIR/bad-prop-obj.json"
run_val --schema "$TMP_DIR/typeless-obj.json" --findings "$TMP_DIR/bad-prop-obj.json"
[ "$rc" -eq 1 ] || fail "typeless object property type constraint should exit 1 (got $rc)"

printf '{"items":{"type":"string"}}\n' > "$TMP_DIR/typeless-arr.json"
printf '[7]\n' > "$TMP_DIR/bad-arr.json"
run_val --schema "$TMP_DIR/typeless-arr.json" --findings "$TMP_DIR/bad-arr.json"
[ "$rc" -eq 1 ] || fail "typeless array items constraint should exit 1 (got $rc)"

printf '{"enum":[1,2]}\n' > "$TMP_DIR/int-enum.json"
printf 'true\n' > "$TMP_DIR/bool-true.json"
run_val --schema "$TMP_DIR/int-enum.json" --findings "$TMP_DIR/bool-true.json"
[ "$rc" -eq 1 ] || fail "bool true must not match int enum [1, 2] (got $rc)"

printf '1.0\n' > "$TMP_DIR/float-one.json"
run_val --schema "$TMP_DIR/int-enum.json" --findings "$TMP_DIR/float-one.json"
[ "$rc" -eq 0 ] || fail "numeric 1.0 should match enum [1, 2] (got $rc)"

printf '{"enum":[{"flag":1}]}\n' > "$TMP_DIR/nested-obj-enum.json"
printf '{"flag":true}\n' > "$TMP_DIR/nested-obj-bool.json"
run_val --schema "$TMP_DIR/nested-obj-enum.json" --findings "$TMP_DIR/nested-obj-bool.json"
[ "$rc" -eq 1 ] || fail "nested bool in object enum must not match int 1 (got $rc)"

printf '{"enum":[[1,2]]}\n' > "$TMP_DIR/nested-arr-enum.json"
printf '[true,2]\n' > "$TMP_DIR/nested-arr-bool.json"
run_val --schema "$TMP_DIR/nested-arr-enum.json" --findings "$TMP_DIR/nested-arr-bool.json"
[ "$rc" -eq 1 ] || fail "nested bool in array enum must not match int 1 (got $rc)"

# 7. Zero __pycache__ created in ER_DIR
if [ -d "$ER_DIR/__pycache__" ]; then
  fail "__pycache__ created inside $ER_DIR"
fi

echo "test-validator: ok"
