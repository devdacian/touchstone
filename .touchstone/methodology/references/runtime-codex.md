# Runtime Mechanics: Codex CLI

Codex CLI binding for `.touchstone/methodology/TOUCHSTONE.md`. Read this module when Codex CLI is the orchestrating runtime, or before invoking `external-review-claude.sh` from another runtime.

## Internal Delegation & Model Pins

Always spawn delegated agents with `fork_turns: "none"` so they start fresh without inheriting parent history or ignoring model pins:

- **Internal consult arm:** `spawn_agent` with `model: "gpt-6.2-astra"`, `reasoning_effort: "high"`, `fork_turns: "none"`, instructing it to apply `skill-creator` (if available) and `references/review-lenses.md` without recursively starting Touchstone.
- **Internal review arm:** `spawn_agent` with `model: "gpt-6.1-sol"`, `reasoning_effort: "high"`, `fork_turns: "none"`.

## External Cross-Model Arm (Codex -> Claude)

Drive `.touchstone/methodology/scripts/external-review/external-review-claude.sh` with `.touchstone/methodology/scripts/external-review/findings.schema.json`. Precreate `.touchstone/ext-review/<topic>/` in a separate command before writing prompts or invoking the wrapper.

### Invocation & Codex `auto_review` Safety Contract

- **Top-level command shape:** Always invoke the wrapper directly as the top-level executable with normal argv flags (including `--wrapper-stderr-log <file>`). Never wrap it in `bash -lc`, `zsh -lc`, `env ...`, `&&`, heredocs, or `2>` shell redirection; compound or shell-wrapped forms break narrow `prefix_rule` matching in `~/.codex/rules/default.rules`.
- **Sandbox escalation:** Under Codex CLI, pass `sandbox_permissions: "require_escalated"` with a one-line justification on `external-review-claude.sh` calls (`--check-auth`, consult, and review). Its auth preflight reads the first-party Claude OAuth login from the macOS keychain, which Codex's sandbox blocks (causing exit `3`).
- **Session-start auth check (zero spend):** Run `external-review-claude.sh --check-auth` before the first consult or review round (exit `0` AUTH OK, `3` AUTH PREFLIGHT FAILED, `2` config error).
- **Review & consult invocations:**
  ```sh
  /abs/path/to/repo/.touchstone/methodology/scripts/external-review/external-review-claude.sh \
    --prompt .touchstone/ext-review/<topic>/<phase>-r<N>-prompt.md \
    --schema .touchstone/methodology/scripts/external-review/findings.schema.json \
    --findings .touchstone/ext-review/<topic>/<phase>-r<N>-findings.json \
    --log .touchstone/ext-review/<topic>/<phase>-r<N>-log.json \
    --wrapper-stderr-log .touchstone/ext-review/<topic>/<phase>-r<N>-wrapper.stderr \
    --repo <repo-root> \
    --model claude-opus-5-5 \
    --effort high \
    --round <N> \
    --web-search off
  ```
  - **Review rounds:** `--model claude-opus-5-5 --effort high` (default).
  - **Consult rounds:** `--model claude-fable-5-2 --effort high --web-search on`.
  - **Tool posture:** Prompt-only (`--tools ""`) when `--repo` is omitted; passing one or more `--repo <dir>` flags grants strictly read-only `--tools "Read,Grep,Glob"` + `--add-dir <dir>` (never `Bash`, `Write`, or `Edit`). Always inline uncommitted `git diff` content into `--prompt` for Step-7 implementation reviews. Passing `--web-search on` adds `WebSearch,WebFetch` + `--permission-mode auto`, still with zero write-capable tools or `Bash`.

### Billing Fail-Closed, Sterility & Watchdog

- **Env scrub + preflight:** Unsets every Anthropic API, gateway, OAuth-token, and 3P provider (Bedrock/Vertex/Foundry) env var for both preflight and review while preserving `USER`/`HOME` for OS keychain access. Rejects known local managed-settings paths. Invokes `claude -p` ONLY when local `claude --setting-sources '' auth status --json` confirms `loggedIn==true`, `authMethod=="claude.ai"`, `apiProvider=="firstParty"`, and `subscriptionType` in `{pro,max,team}`.
- **Sterility:** Runs from a throwaway scratch cwd with `CLAUDE_CODE_DISABLE_CLAUDE_MDS=1`, `--setting-sources ''`, `--strict-mcp-config`, `--disable-slash-commands`, `--no-session-persistence`, `--no-chrome`, `--prompt-suggestions false`, and `--max-budget-usd` (default `5`). Never uses `--bare` (which disables OAuth/keychain subscription billing).
- **Watchdog & structural health:** Default `--watchdog-seconds 1800` reaps the full process tree + process group. Exit `0` iff the JSON envelope parses, `type=="result"`, `is_error==false`, `subtype=="success"`, `--model` appears in `modelUsage`, AND `structured_output` passes `validate_external_review_output.py` via `python3 -I -B`.
- **Wrapper stderr vs. child stderr:** `--log` holds the Claude JSON result envelope, `<log>.stderr` holds Claude subprocess stderr, and `--wrapper-stderr-log` is the durable per-round artifact for wrapper-owned status markers (`AUTH OK`, `USAGE`, `WATCHDOG-TIMEOUT`, `WATCHDOG-CLEANUP`, `HEALTHY`/`UNHEALTHY`).

### Classifying an Unhealthy Reverse Round

Run the deterministic classifier via `python3 -I -B`:

```sh
python3 -I -B .touchstone/methodology/scripts/external-review/classify_external_review_failure.py
```

Supply JSON on stdin carrying `runtime: "codex-cli"`, `attempted_wrapper: "external-review-claude.sh"`, `attempted_model`, `exit_code`, `argv`, `read_root_flag: "--repo"`, `diff_inlined`, `wrapper_stderr` (contents of `--wrapper-stderr-log`, never `<log>.stderr`), `result_envelope` (or `log_path`), and diagnostic `stderr`/`log_excerpt`. Always obey `allow_unsandboxed_retry=false` (never request an unsandboxed repo/diff rerun).

- `wrong_wrapper_local_init` / `wrong_wrapper_same_family` → switch to `recommended_wrapper` with its `read_root_flag`.
- `reverse_wrapper_auth_unavailable` (exit `3`) → if accidentally invoked without Codex escalation, retry once escalated; otherwise skip Claude and proceed internal-only.
- `reverse_wrapper_local_config_failure` (exit `2`) → fix flags/paths and rerun once.
- `reverse_wrapper_monthly_spend_limit` → Claude Opus hit its zero-work monthly spend limit; skip Claude for the run and proceed internal-only.
- `reverse_wrapper_post_preflight_auth_transient` (exception to non-retryable-first: wrapper emitted `AUTH OK` on `wrapper_stderr` AND envelope has strict integer `api_error_status == 401`, `modelUsage == {}`, and all four `usage` counters `== 0`) → run sterile no-repo smoke probes (`claude --setting-sources '' auth status --json`, then a tiny sterile `claude -p` prompt such as `Return exactly OK.` from a scratch cwd with the same billing scrub, sterility flags, `--tools ""`, no `--add-dir`, no web tools, same model/effort, and a small `--max-budget-usd`). If both probes succeed, retry the reverse wrapper **once** with fresh `--findings`/`--log`/`--wrapper-stderr-log` paths; if either fails, skip Claude and proceed internal-only.
- `reverse_non_retryable_provider_failure` / `reverse_wrapper_local_init_failure` → skip Claude and proceed internal-only.
- `reverse_transient_provider_failure` (retryable provider error, `WATCHDOG-TIMEOUT` on `wrapper_stderr`, or malformed/missing `structured_output`) → retry 2–3 times with short backoff and fresh output paths, then skip internal-only.

## Selecting Antigravity (`agy`) as an External Arm

Codex sessions may alternatively select `external-review-agy.sh` (`gemini-4-neon-high`); see `references/runtime-agy.md § Using agy as an external reviewer` (pass `sandbox_permissions: "require_escalated"` under Codex so `agy` can access `~/.gemini/antigravity-cli/` and the network).
