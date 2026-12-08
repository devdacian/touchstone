#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ER_DIR="$ROOT_DIR/.touchstone/methodology/scripts/external-review"

echo "==> bash -n syntax checks"
bash -n "$ROOT_DIR/install.sh"
bash -n "$ER_DIR/external-review-codex.sh"
bash -n "$ER_DIR/external-review-claude.sh"
bash -n "$ER_DIR/external-review-agy.sh"

echo "==> test-validator.sh"
bash "$SCRIPT_DIR/external-review/test-validator.sh"

echo "==> test-classifier.sh"
bash "$SCRIPT_DIR/external-review/test-classifier.sh"

echo "==> test-forward-wrapper-argv.sh"
bash "$SCRIPT_DIR/external-review/test-forward-wrapper-argv.sh"

echo "==> test-reverse-wrapper-argv.sh"
bash "$SCRIPT_DIR/external-review/test-reverse-wrapper-argv.sh"

echo "==> test-agy-wrapper.sh"
bash "$SCRIPT_DIR/external-review/test-agy-wrapper.sh"

echo "==> test-install-output.sh"
bash "$SCRIPT_DIR/test-install-output.sh"

# Run test-doc-links.sh LAST so its zero-__pycache__ check also catches any
# bytecode written by the entire test suite above.
echo "==> test-doc-links.sh"
bash "$SCRIPT_DIR/test-doc-links.sh"

echo "run-all: all tests passed"
