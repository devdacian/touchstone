#!/usr/bin/env python3
"""Classify external-review wrapper failures without authorizing unsafe retries.

Reads one JSON request object from stdin and writes one JSON result object to
stdout (error objects are written to stderr with exit code 2).

Always invoke with `python3 -I -B` so Python never writes `__pycache__/*.pyc`
into the vendored `.touchstone/methodology/` directory.
"""
from __future__ import annotations

import sys

sys.dont_write_bytecode = True

import json
import math
import os
import re
import shlex
from collections.abc import Mapping
from pathlib import Path
from typing import Any


CODEX_ALIASES = {
    "agents-driven codex session",
    "codex",
    "codex cli",
    "codex-cli",
    "codex orchestrator",
    "codex-cli orchestrator",
    "gpt",
    "gpt orchestrator",
}
CLAUDE_ALIASES = {
    "claude",
    "claude code",
    "claude-code",
    "claude orchestrator",
    "claude-code orchestrator",
}
AGY_ALIASES = {
    "agy",
    "agy cli",
    "agy-cli",
    "antigravity",
    "antigravity cli",
    "antigravity-cli",
}

NO_READ_ROOT_FLAGS = {"", "none", "null", "n/a", "prompt-only"}
KNOWN_READ_ROOT_FLAGS = {"--repo", "--cd", "--add-dir"}

OPUS_REVIEW_MODEL = "claude-opus-5-5"
MONTHLY_SPEND_LIMIT_RESULT = (
    "You've hit your monthly spend limit. Switch to another model to continue."
)
USAGE_TOKEN_KEYS = (
    "input_tokens",
    "cache_creation_input_tokens",
    "cache_read_input_tokens",
    "output_tokens",
)

PROVIDER_NON_RETRYABLE = (
    r"(?i)(?<![a-z0-9])(authentication|unauthenticated|unauthorized"
    r"|permission(?:[_ .-]?denied)?|forbidden|invalid[_ .-]?(?:request|argument|api[_ .-]?key)"
    r"|not[_ .-]?found|model[_ .-]?not[_ .-]?found|context[_ .-]?length|context window)(?![a-z0-9])"
)
PROVIDER_RETRYABLE = (
    r"(?i)(?:(?<![a-z0-9])(rate[_ .-]?limit|quota|resource[_ .-]?exhausted|overload(?:ed)?|server error"
    r"|service unavailable|unavailable|timeout|timed out|connection reset"
    r"|at capacity)(?![a-z0-9])|(?<![0-9])(?:429|5\d\d)(?![0-9]))"
)

LOCAL_INIT_SIGNATURES = (
    "operation not permitted",
    "could not create path aliases",
    "failed to initialize in-process app-server client",
    "command not found",
    "no such file or directory",
    "sandbox_apply",
    "sandbox-exec",
    "read-only file system",
    "keychain",
    "sandbox",
    "permission",
)


def _basename(value: Any) -> str:
    return os.path.basename(str(value or "").strip())


def _runtime(value: Any) -> str:
    return str(value or "").strip().lower()


def _text(*values: Any) -> str:
    return "\n".join(str(v or "") for v in values).lower()


def _bool(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.strip().lower() in {"1", "true", "yes", "on"}
    return bool(value)


def _int_or_none(value: Any) -> int | None:
    if value in (None, ""):
        return None
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def _argv_tokens(value: Any) -> list[str]:
    if value is None:
        return []
    if isinstance(value, list):
        return [str(item) for item in value]
    try:
        return shlex.split(str(value))
    except ValueError:
        return str(value).split()


def _derive_read_root_flag(payload: dict[str, Any]) -> str:
    explicit = str(payload.get("read_root_flag") or "").strip()
    if explicit:
        return explicit
    for token in _argv_tokens(payload.get("argv")):
        if token in KNOWN_READ_ROOT_FLAGS:
            return token
    return ""


def _derive_prompt_exports(payload: dict[str, Any], read_root_flag: str) -> bool:
    if _bool(payload.get("diff_inlined")):
        return True
    if read_root_flag in KNOWN_READ_ROOT_FLAGS:
        return True
    if read_root_flag.lower() not in NO_READ_ROOT_FLAGS:
        return True
    return any(token in KNOWN_READ_ROOT_FLAGS for token in _argv_tokens(payload.get("argv")))


def _json_object_from_text(value: Any) -> dict[str, Any] | None:
    if isinstance(value, dict):
        return value
    if not isinstance(value, str):
        return None
    raw = value.strip()
    if not raw:
        return None
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError:
        return None
    return parsed if isinstance(parsed, dict) else None


def _load_result_envelope(payload: dict[str, Any]) -> dict[str, Any] | None:
    envelope = _json_object_from_text(payload.get("result_envelope"))
    if envelope is not None:
        return envelope
    log_path = payload.get("log_path")
    if not log_path:
        return None
    try:
        raw = Path(str(log_path)).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    return _json_object_from_text(raw)


def _load_jsonl_events(payload: dict[str, Any]) -> list[dict[str, Any]] | None:
    raw_events = payload.get("result_events")
    if isinstance(raw_events, list):
        return raw_events if all(isinstance(item, dict) for item in raw_events) else None
    raw_text: str | None = None
    if isinstance(raw_events, str) and raw_events.strip():
        raw_text = raw_events
    elif payload.get("log_path"):
        try:
            raw_text = Path(str(payload["log_path"])).read_text(encoding="utf-8", errors="replace")
        except OSError:
            return None
    if not raw_text:
        return None
    events: list[dict[str, Any]] = []
    for line in raw_text.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            item = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(item, dict):
            events.append(item)
    return events or None


def _codex_terminal_messages(events: list[dict[str, Any]] | None) -> set[str]:
    """Extract provider-owned Codex terminal messages (ignoring agent content & Reconnecting)."""
    if not isinstance(events, list):
        return set()
    messages: set[str] = set()
    for event in events:
        etype = event.get("type")
        if etype == "error":
            msg = event.get("message")
            if isinstance(msg, str) and msg.startswith("Reconnecting..."):
                continue
        elif etype == "turn.failed":
            err = event.get("error")
            msg = err.get("message") if isinstance(err, dict) else None
        else:
            continue
        if isinstance(msg, str) and msg.strip():
            messages.add(msg.strip())
    return messages


def _all_usage_tokens_zero(usage: Any) -> bool:
    if not isinstance(usage, Mapping):
        return False
    for key in USAGE_TOKEN_KEYS:
        value = usage.get(key)
        if type(value) is not int or value != 0:
            return False
    return True


def _is_exact_monthly_spend_limit_envelope(envelope: Any) -> bool:
    if not isinstance(envelope, Mapping):
        return False
    if (
        envelope.get("type") != "result"
        or envelope.get("subtype") != "success"
        or envelope.get("is_error") is not True
        or envelope.get("result") != MONTHLY_SPEND_LIMIT_RESULT
        or envelope.get("modelUsage") != {}
        or not _all_usage_tokens_zero(envelope.get("usage"))
        or envelope.get("errors") is not None
        or envelope.get("structured_output") is not None
        or envelope.get("api_error_status") is not None
    ):
        return False
    if "total_cost_usd" in envelope:
        cost = envelope["total_cost_usd"]
        if (
            isinstance(cost, bool)
            or not isinstance(cost, (int, float))
            or not math.isfinite(float(cost))
            or float(cost) != 0.0
        ):
            return False
    return True


def _has_post_preflight_zero_usage_401(payload: dict[str, Any]) -> bool:
    wrapper_stderr = str(payload.get("wrapper_stderr") or "").lower()
    if "external-review-claude: auth ok" not in wrapper_stderr:
        return False
    envelope = _load_result_envelope(payload)
    if envelope is None:
        return False
    api_error_status = envelope.get("api_error_status")
    return (
        type(api_error_status) is int
        and api_error_status == 401
        and envelope.get("modelUsage") == {}
        and _all_usage_tokens_zero(envelope.get("usage"))
    )


def _model_family(name: Any) -> str:
    low = str(name or "").strip().lower()
    if not low:
        return ""
    if low == "claude" or low.startswith("claude"):
        return "claude"
    if low in {"gpt", "openai"} or low.startswith(("gpt", "openai", "o1", "o3", "o4")):
        return "gpt"
    if low == "gemini" or low.startswith("gemini"):
        return "gemini"
    return ""


def _orchestrator_family(runtime: str, payload: dict[str, Any]) -> str:
    explicit = _model_family(payload.get("session_model_family"))
    if explicit:
        return explicit
    from_model = _model_family(payload.get("orchestrator_model"))
    if from_model:
        return from_model
    if runtime in CODEX_ALIASES:
        return "gpt"
    if runtime in CLAUDE_ALIASES:
        return "claude"
    # For agy or unknown runtimes without an explicit family/model, keep unknown ("")
    # rather than silently assuming gemini.
    return ""


def _reviewer_family(wrapper: str, payload: dict[str, Any]) -> str:
    if wrapper == "external-review-claude.sh":
        return "claude"
    if wrapper == "external-review-codex.sh":
        return "gpt"
    if wrapper == "external-review-agy.sh":
        attempted = str(payload.get("attempted_model") or "").strip()
        if not attempted:
            return "gemini"
        return _model_family(attempted)
    return ""


def _recommended_cross_family_route(orch_family: str) -> tuple[str, str]:
    if orch_family == "claude":
        return ("external-review-codex.sh", "--cd")
    return ("external-review-claude.sh", "--repo")


def classify(payload: dict[str, Any]) -> dict[str, Any]:
    runtime = _runtime(payload.get("runtime"))
    wrapper = _basename(payload.get("attempted_wrapper"))
    read_root_flag = _derive_read_root_flag(payload)
    exit_code = _int_or_none(payload.get("exit_code"))
    prompt_exports = _derive_prompt_exports(payload, read_root_flag)
    wrapper_err = _text(payload.get("wrapper_stderr"))
    combined = _text(payload.get("wrapper_stderr"), payload.get("stderr"), payload.get("log_excerpt"))

    result: dict[str, Any] = {
        "classification": "unclassified_external_review_failure",
        "recommended_wrapper": "",
        "read_root_flag": read_root_flag,
        "prompt_exports_repo_diff": prompt_exports,
        "allow_unsandboxed_retry": False,
        "reason": "external-review failures do not authorize unsandboxed repo/diff reruns",
    }

    # Uniform model-family-aware routing guard before wrapper-specific branches.
    if runtime in CODEX_ALIASES and wrapper == "external-review-codex.sh":
        result.update(
            {
                "classification": "wrong_wrapper_local_init",
                "recommended_wrapper": "external-review-claude.sh",
                "read_root_flag": "--repo",
                "prompt_exports_repo_diff": True,
                "reason": "Codex/GPT orchestrators must use the reverse Claude wrapper",
            }
        )
        return result

    orch_family = _orchestrator_family(runtime, payload)
    rev_family = _reviewer_family(wrapper, payload)
    if orch_family and rev_family and orch_family == rev_family:
        rec_wrapper, rec_flag = _recommended_cross_family_route(orch_family)
        result.update(
            {
                "classification": "wrong_wrapper_same_family",
                "recommended_wrapper": rec_wrapper,
                "read_root_flag": rec_flag,
                "prompt_exports_repo_diff": True,
                "reason": f"{orch_family}-family orchestrator cannot use same-family reviewer via {wrapper}; route to {rec_wrapper}",
            }
        )
        return result

    if wrapper == "external-review-claude.sh":
        if exit_code == 3:
            result.update(
                {
                    "classification": "reverse_wrapper_auth_unavailable",
                    "reason": "reverse wrapper reported no-spend auth/billing preflight unavailability",
                }
            )
            return result
        if exit_code == 2:
            result.update(
                {
                    "classification": "reverse_wrapper_local_config_failure",
                    "reason": "reverse wrapper failed before review with a local usage/config error",
                }
            )
            return result
        if exit_code == 1:
            envelope = _load_result_envelope(payload)
            if (
                payload.get("attempted_model") == OPUS_REVIEW_MODEL
                and _is_exact_monthly_spend_limit_envelope(envelope)
            ):
                result.update(
                    {
                        "classification": "reverse_wrapper_monthly_spend_limit",
                        "reason": "Claude Opus returned the zero-work monthly spend limit terminal; skip Claude for this run",
                    }
                )
                return result
            if _has_post_preflight_zero_usage_401(payload):
                result.update(
                    {
                        "classification": "reverse_wrapper_post_preflight_auth_transient",
                        "reason": "reverse wrapper passed auth preflight, but Claude returned a zero-usage 401; run sterile no-repo smoke probes, then retry the same reverse wrapper once with fresh findings/log/wrapper-stderr-log paths if smoke succeeds",
                    }
                )
                return result
            if isinstance(envelope, dict) and envelope.get("is_error") is True:
                err_text = str(envelope.get("result") or "").strip()
                if not err_text and isinstance(envelope.get("errors"), list):
                    err_text = " ".join(str(x) for x in envelope["errors"])
                if err_text:
                    if re.search(PROVIDER_NON_RETRYABLE, err_text):
                        result.update(
                            {
                                "classification": "reverse_non_retryable_provider_failure",
                                "reason": "Claude returned a non-retryable provider error",
                            }
                        )
                        return result
                    if re.search(PROVIDER_RETRYABLE, err_text):
                        result.update(
                            {
                                "classification": "reverse_transient_provider_failure",
                                "reason": "Claude returned a transient provider error; retry under bounded-retry rule",
                            }
                        )
                        return result
            if "external-review-claude: watchdog-timeout" in wrapper_err:
                result.update(
                    {
                        "classification": "reverse_transient_provider_failure",
                        "reason": "reverse wrapper hit per-round watchdog timeout; retry under bounded-retry rule",
                    }
                )
                return result
            if "external-review-claude: unhealthy structured_output" in wrapper_err:
                result.update(
                    {
                        "classification": "reverse_transient_provider_failure",
                        "reason": "reverse wrapper returned absent or schema-invalid structured_output; retry under bounded-retry rule",
                    }
                )
                return result
            if (
                envelope is None
                and "no parseable result envelope" in wrapper_err
                and any(sig in combined for sig in LOCAL_INIT_SIGNATURES)
            ):
                result.update(
                    {
                        "classification": "reverse_wrapper_local_init_failure",
                        "reason": "reverse wrapper produced no parseable result and stderr indicates local permission/sandbox/init failure",
                    }
                )
                return result

    if wrapper == "external-review-agy.sh":
        if exit_code == 3:
            result.update(
                {
                    "classification": "agy_wrapper_auth_unavailable",
                    "reason": "agy wrapper reported no-spend auth or quota unavailability",
                }
            )
            return result
        if exit_code == 2:
            result.update(
                {
                    "classification": "agy_wrapper_local_config_failure",
                    "reason": "agy wrapper failed before review with a local usage/config error",
                }
            )
            return result
        if exit_code == 1:
            envelope = _load_result_envelope(payload)
            if isinstance(envelope, dict):
                denied = envelope.get("denied_actions")
                if isinstance(denied, list) and denied:
                    result.update(
                        {
                            "classification": "agy_wrapper_permission_abort",
                            "reason": "agy headless run aborted due to unapproved tool permission prompt (denied_actions)",
                        }
                    )
                    return result
                err_msg = str(envelope.get("error") or "").strip()
                if err_msg:
                    if re.search(PROVIDER_NON_RETRYABLE, err_msg):
                        result.update(
                            {
                                "classification": "agy_non_retryable_provider_failure",
                                "reason": "agy returned a non-retryable provider error",
                            }
                        )
                        return result
                    if re.search(PROVIDER_RETRYABLE, err_msg):
                        result.update(
                            {
                                "classification": "agy_transient_provider_failure",
                                "reason": "agy returned a transient provider error; retry under bounded-retry rule",
                            }
                        )
                        return result
            if "external-review-agy: watchdog-timeout" in wrapper_err:
                result.update(
                    {
                        "classification": "agy_transient_provider_failure",
                        "reason": "agy wrapper hit per-round watchdog timeout; retry under bounded-retry rule",
                    }
                )
                return result
            if "external-review-agy: unhealthy structured_output" in wrapper_err:
                result.update(
                    {
                        "classification": "agy_transient_provider_failure",
                        "reason": "agy wrapper returned absent or schema-invalid structured_output; retry under bounded-retry rule",
                    }
                )
                return result
            if (
                envelope is None
                and "no parseable result envelope" in wrapper_err
                and any(sig in combined for sig in LOCAL_INIT_SIGNATURES)
            ):
                result.update(
                    {
                        "classification": "agy_wrapper_local_init_failure",
                        "reason": "agy wrapper produced no parseable result and stderr indicates local sandbox/OS init failure",
                    }
                )
                return result

    if wrapper == "external-review-codex.sh":
        if exit_code == 3:
            result.update(
                {
                    "classification": "forward_wrapper_auth_unavailable",
                    "reason": "forward Codex wrapper reported no-spend subscription auth unavailability",
                }
            )
            return result
        if exit_code == 2:
            result.update(
                {
                    "classification": "forward_wrapper_local_config_failure",
                    "reason": "forward Codex wrapper failed before review with a local usage/config error",
                }
            )
            return result
        if exit_code == 1:
            events = _load_jsonl_events(payload)
            terminals = _codex_terminal_messages(events)
            if terminals:
                if any(re.search(PROVIDER_NON_RETRYABLE, msg) for msg in terminals):
                    result.update(
                        {
                            "classification": "forward_non_retryable_provider_failure",
                            "reason": "Codex returned a non-retryable provider terminal error",
                        }
                    )
                    return result
                if any(re.search(PROVIDER_RETRYABLE, msg) for msg in terminals):
                    result.update(
                        {
                            "classification": "forward_transient_provider_failure",
                            "reason": "Codex returned a transient provider terminal error; retry under bounded-retry rule",
                        }
                    )
                    return result
            if "external-review-codex: watchdog-timeout" in wrapper_err:
                result.update(
                    {
                        "classification": "forward_transient_provider_failure",
                        "reason": "forward Codex wrapper hit per-round watchdog timeout; retry under bounded-retry rule",
                    }
                )
                return result
            if "external-review-codex: unhealthy findings" in wrapper_err:
                result.update(
                    {
                        "classification": "forward_malformed_findings_failure",
                        "reason": "Codex turn completed but findings output was empty or schema-invalid; retry under bounded-retry rule",
                    }
                )
                return result
            if not events:
                raw_log = ""
                if payload.get("log_path"):
                    try:
                        raw_log = Path(str(payload["log_path"])).read_text(
                            encoding="utf-8", errors="replace"
                        )
                    except OSError:
                        raw_log = ""
                codex_init_text = _text(combined, raw_log)
                if any(sig in codex_init_text for sig in LOCAL_INIT_SIGNATURES):
                    result.update(
                        {
                            "classification": "forward_wrapper_local_init_failure",
                            "reason": "forward Codex wrapper produced no JSONL events and stderr/log indicates local launch/sandbox failure",
                        }
                    )
                    return result

    return result


def main() -> int:
    try:
        payload = json.load(sys.stdin)
    except json.JSONDecodeError as exc:
        print(json.dumps({"error": f"invalid json: {exc}"}), file=sys.stderr)
        return 2
    if not isinstance(payload, dict):
        print(json.dumps({"error": "input must be a JSON object"}), file=sys.stderr)
        return 2
    print(json.dumps(classify(payload), sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
