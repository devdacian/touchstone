#!/usr/bin/env python3
"""Validate external cross-model review JSON output against a JSON schema.

Used by Touchstone's external-review wrappers (`external-review-codex.sh`,
`external-review-claude.sh`, `external-review-agy.sh`) and T3 Code native
`delegate_task` reviews to enforce a single structural contract before
disposition.

Always invoke with `python3 -I -B` so Python never writes `__pycache__/*.pyc`
into the vendored `.touchstone/methodology/` directory.

Exit codes:
  0 — VALID: findings file contains one JSON object matching --schema.
  1 — INVALID: missing/empty/non-UTF-8/unparseable findings file, extra prose
      outside a single code fence (when --normalize-in-place is set), or schema
      validation mismatch.
  2 — CONFIG ERROR: missing/unreadable/invalid/unsupported --schema, directory
      --findings path, or unwritable normalized output.
"""
from __future__ import annotations

import sys

sys.dont_write_bytecode = True

import argparse
import json
import re
from pathlib import Path
from typing import Any

_SINGLE_FENCE_RE = re.compile(
    r"^\s*```(?:json)?[ \t]*\r?\n(.*?)\r?\n```[ \t]*\s*$",
    re.DOTALL | re.IGNORECASE,
)

_ANNOTATION_KEYWORDS = frozenset({"$schema", "title", "description"})
_VALIDATION_KEYWORDS = frozenset(
    {"type", "enum", "properties", "required", "additionalProperties", "items"}
)
_SUPPORTED_KEYWORDS = _ANNOTATION_KEYWORDS | _VALIDATION_KEYWORDS
_SUPPORTED_TYPES = frozenset(
    {"object", "array", "string", "integer", "number", "boolean", "null"}
)


def validate_schema_definition(schema: Any, path: str = "$") -> list[str]:
    """Fail closed on unsupported JSON Schema keywords or value shapes."""
    errors: list[str] = []
    if not isinstance(schema, dict):
        return [f"{path}: schema node must be a JSON object"]

    for key in schema:
        if key not in _SUPPORTED_KEYWORDS:
            errors.append(f"{path}: unsupported schema keyword {key!r}")

    if "type" in schema:
        want_type = schema["type"]
        if not isinstance(want_type, str) or want_type not in _SUPPORTED_TYPES:
            errors.append(f"{path}.type: unsupported type value {want_type!r}")

    if "enum" in schema and not isinstance(schema["enum"], list):
        errors.append(f"{path}.enum: must be a list")

    if "required" in schema:
        req = schema["required"]
        if not isinstance(req, list) or not all(isinstance(item, str) for item in req):
            errors.append(f"{path}.required: must be a list of strings")

    if "additionalProperties" in schema and not isinstance(
        schema["additionalProperties"], bool
    ):
        errors.append(f"{path}.additionalProperties: only boolean values are supported")

    if "properties" in schema:
        props = schema["properties"]
        if not isinstance(props, dict):
            errors.append(f"{path}.properties: must be an object")
        else:
            for prop_name, child_schema in props.items():
                errors.extend(
                    validate_schema_definition(child_schema, f"{path}.properties.{prop_name}")
                )

    if "items" in schema:
        item_schema = schema["items"]
        if not isinstance(item_schema, dict):
            errors.append(f"{path}.items: must be a schema object")
        else:
            errors.extend(validate_schema_definition(item_schema, f"{path}.items"))

    return errors


def _matches_type(value: Any, want: str) -> bool:
    if want == "object":
        return isinstance(value, dict)
    if want == "array":
        return isinstance(value, list)
    if want == "string":
        return isinstance(value, str)
    if want == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if want == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    if want == "boolean":
        return isinstance(value, bool)
    if want == "null":
        return value is None
    return False


def _json_equal(a: Any, b: Any) -> bool:
    if isinstance(a, bool) != isinstance(b, bool):
        return False
    if isinstance(a, dict) and isinstance(b, dict):
        if a.keys() != b.keys():
            return False
        return all(_json_equal(a[k], b[k]) for k in a)
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(_json_equal(x, y) for x, y in zip(a, b))
    return type(a) is type(b) and a == b if isinstance(a, (dict, list)) or isinstance(b, (dict, list)) else a == b


def _enum_contains(enum_values: list[Any], value: Any) -> bool:
    return any(_json_equal(value, cand) for cand in enum_values)


def validate_schema(value: Any, schema: Any, path: str = "$") -> list[str]:
    """Validate a parsed JSON value against a supported schema definition."""
    errors: list[str] = []
    if not isinstance(schema, dict):
        return [f"{path}: schema node is not an object"]

    if "enum" in schema and not _enum_contains(schema["enum"], value):
        errors.append(f"{path}: value {value!r} not in enum {schema['enum']!r}")

    want_type = schema.get("type")
    if isinstance(want_type, str) and not _matches_type(value, want_type):
        errors.append(f"{path}: expected {want_type}, got {type(value).__name__}")
        return errors

    if isinstance(value, dict):
        props = schema.get("properties", {})
        required = schema.get("required", [])
        if isinstance(required, list):
            for key in required:
                if key not in value:
                    errors.append(f"{path}: missing required property {key!r}")
        if schema.get("additionalProperties") is False and isinstance(props, dict):
            for key in value:
                if key not in props:
                    errors.append(f"{path}: unexpected property {key!r}")
        if isinstance(props, dict):
            for key, child_schema in props.items():
                if key in value:
                    errors.extend(validate_schema(value[key], child_schema, f"{path}.{key}"))

    if isinstance(value, list):
        item_schema = schema.get("items")
        if isinstance(item_schema, dict):
            for idx, item in enumerate(value):
                errors.extend(validate_schema(item, item_schema, f"{path}[{idx}]"))

    return errors


def _extract_json_text(raw: str, allow_fence: bool) -> tuple[str, bool]:
    stripped = raw.strip()
    if not stripped:
        return "", False
    if allow_fence:
        match = _SINGLE_FENCE_RE.match(raw)
        if match:
            return match.group(1).strip(), True
    return stripped, False


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate an external-review findings JSON file against its JSON schema."
    )
    parser.add_argument("--schema", required=True, type=Path, help="Path to JSON schema file")
    parser.add_argument("--findings", required=True, type=Path, help="Path to findings JSON file")
    parser.add_argument(
        "--normalize-in-place",
        action="store_true",
        help="Allow a single surrounding markdown ```json fence and rewrite canonical JSON in place if valid",
    )
    args = parser.parse_args(argv)

    try:
        schema_raw = args.schema.read_text(encoding="utf-8")
        schema = json.loads(schema_raw)
    except (OSError, json.JSONDecodeError, ValueError) as exc:
        print(
            f"validate-external-review-output: CONFIG ERROR reading schema {args.schema}: {exc}",
            file=sys.stderr,
        )
        return 2
    schema_def_errors = validate_schema_definition(schema)
    if schema_def_errors:
        preview = "; ".join(schema_def_errors[:5])
        print(
            f"validate-external-review-output: CONFIG ERROR unsupported/invalid schema {args.schema}: {preview}",
            file=sys.stderr,
        )
        return 2

    if args.findings.is_dir():
        print(
            f"validate-external-review-output: CONFIG ERROR findings path is a directory: {args.findings}",
            file=sys.stderr,
        )
        return 2
    if not args.findings.is_file():
        print(
            f"validate-external-review-output: INVALID findings file not found: {args.findings}",
            file=sys.stderr,
        )
        return 1
    try:
        raw = args.findings.read_text(encoding="utf-8")
    except UnicodeDecodeError as exc:
        print(
            f"validate-external-review-output: INVALID non-UTF-8 findings file {args.findings}: {exc}",
            file=sys.stderr,
        )
        return 1
    except OSError as exc:
        print(
            f"validate-external-review-output: CONFIG ERROR reading findings {args.findings}: {exc}",
            file=sys.stderr,
        )
        return 2

    json_text, was_fenced = _extract_json_text(raw, allow_fence=args.normalize_in_place)
    if not json_text:
        print(
            f"validate-external-review-output: INVALID empty findings file: {args.findings}",
            file=sys.stderr,
        )
        return 1

    try:
        parsed = json.loads(json_text)
    except json.JSONDecodeError as exc:
        print(
            f"validate-external-review-output: INVALID JSON in {args.findings}: {exc}",
            file=sys.stderr,
        )
        return 1

    errors = validate_schema(parsed, schema)
    if errors:
        preview = "; ".join(errors[:5])
        print(
            f"validate-external-review-output: INVALID schema ({len(errors)} error(s)): {preview}",
            file=sys.stderr,
        )
        return 1

    if args.normalize_in_place and was_fenced:
        try:
            args.findings.write_text(
                json.dumps(parsed, ensure_ascii=False, indent=2) + "\n",
                encoding="utf-8",
            )
        except OSError as exc:
            print(
                f"validate-external-review-output: CONFIG ERROR writing normalized findings: {exc}",
                file=sys.stderr,
            )
            return 2

    findings_count = (
        len(parsed.get("findings", []))
        if isinstance(parsed, dict) and isinstance(parsed.get("findings"), list)
        else 0
    )
    print(
        f"validate-external-review-output: VALID findings={findings_count} "
        f"normalized={str(was_fenced).lower()} path={args.findings}",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
