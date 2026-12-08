# Runtime Mechanics: Antigravity (`agy`)

Antigravity (`agy` CLI) binding for `.touchstone/methodology/TOUCHSTONE.md`. Read this module when `agy` is the orchestrating runtime, or when invoking `external-review-agy.sh` as an external reviewer from Claude Code or Codex CLI.

## Orchestrating Inside Antigravity (`agy`)

- **Model pin & internal delegation:** Run the main session on `gemini-4-neon-high` (Gemini 4 Neon, High effort). Spawn fresh internal arms-length subagents via `invoke_subagent` with `Model: "inherit"` (Antigravity's subagent enum accepts `inherit | flash_lite | flash | pro`, not full external model IDs). Use `TypeName: "research"` for read-only consults and reviews; rely on reactive completion notifications (never shell `sleep` polling) and close completed subagents promptly.
- **`research` subagent web search:** Antigravity's read-only `research` subagent has `search_web` (only its shell sandbox is offline). Include scoped web-verification instructions in internal `research` review prompts whenever external premises apply.
- **Consult skill fallback:** `agy` does not ship Anthropic's built-in `/skill-creator`. Instruct internal consult subagents to load a locally installed `skill-creator` if present, otherwise apply the built-in `agy-customizations` skill plus `.touchstone/methodology/references/review-lenses.md`.
- **Auto-loaded rule size cap:** Antigravity caps each auto-loaded rule file (`AGENTS.md`, `GEMINI.md`) at **24,000 bytes** after include expansion (20,000-token aggregate budget). Keep `AGENTS.md` a concise (<2 KB) on-demand pointer; never `@`-include `TOUCHSTONE.md` in `AGENTS.md` or `GEMINI.md`.
- **Terminal sandbox & prefix matching:** Antigravity's default terminal sandbox blocks outbound network access, `~/.gemini/antigravity-cli/`, and the macOS keychain. Invoke external-review wrappers directly as plain top-level commands with `BypassSandbox: true` (no `&&`, `$VAR`, or `$(...)`) so prefix auto-approval matches cleanly.

### Model-Family-Aware External Routing (Inside `agy`)

Because `agy` can host Gemini, Claude, or GPT sessions, route strictly by **active orchestrator model family**:

- **Gemini session:** Default `external-review-claude.sh` (Claude — see `references/runtime-codex.md § External Cross-Model Arm (Codex -> Claude)`), or user-selected `external-review-codex.sh` (Codex — see `references/runtime-claude.md § External Cross-Model Arm (Claude -> Codex)`).
- **GPT-in-`agy` session:** Default `external-review-claude.sh`, or user-selected `external-review-agy.sh --model gemini-4-neon-high` — never `external-review-codex.sh` (same family).
- **Claude-in-`agy` session:** Default `external-review-codex.sh`, or user-selected `external-review-agy.sh --model gemini-4-neon-high` — never `external-review-claude.sh` (same family).

When running `python3 -I -B .touchstone/methodology/scripts/external-review/classify_external_review_failure.py` from `agy`, always pass `runtime: "agy"` plus `session_model_family` (`"gemini"`, `"claude"`, or `"gpt"`) or `orchestrator_model` — never copy `runtime: "codex-cli"` or `"claude-code"`. If an un-bypassed wrapper call exits `3` due to sandbox keychain/network blocks, retry once with `BypassSandbox: true` before treating external auth as unavailable.

## Using `agy` as an External Reviewer

Claude Code or Codex CLI sessions may invoke `.touchstone/methodology/scripts/external-review/external-review-agy.sh` (default `gemini-4-neon-high`, `effort: high`) as an external cross-model reviewer:

```sh
./.touchstone/methodology/scripts/external-review/external-review-agy.sh \
  --prompt .touchstone/ext-review/<topic>/<phase>-r<N>-prompt.md \
  --schema .touchstone/methodology/scripts/external-review/findings.schema.json \
  --findings .touchstone/ext-review/<topic>/<phase>-r<N>-findings.json \
  --log .touchstone/ext-review/<topic>/<phase>-r<N>-log.json \
  --wrapper-stderr-log .touchstone/ext-review/<topic>/<phase>-r<N>-wrapper.stderr \
  --repo <repo-root> \
  --round <N> \
  --web-search off
```

- **Session-start auth & quota preflight (zero spend):** Run `external-review-agy.sh --check-auth` (pass `--model <id>` when targeting a 3P Claude/GPT quota pool). Backed by `agy usage --json`; fails closed (exit `3`) if unauthenticated or if the selected model's quota group (`Gemini Models`, or `Claude and GPT models` for `claude-*`/`gpt-*`) has zero remaining quota. Normal review runs execute the same preflight before invoking `agy -p`.
- **Billing fail-closed:** Scrubs `GEMINI_API_KEY`, `GOOGLE_API_KEY`, `GOOGLE_APPLICATION_CREDENTIALS`, `GOOGLE_CLOUD_PROJECT`, `GOOGLE_CLOUD_LOCATION`, `GOOGLE_GENAI_USE_VERTEXAI`, and `VERTEX_API_KEY`, and pins `"useG1Credits": false` in session-only `--settings` so mid-review quota depletion cannot silently draw AI overage credits.
- **Sterility, read-only boundary & honest caveats:**
  - Runs in a fresh throwaway scratch cwd with `--disable-slash-commands`, `--sandbox`, and NO `--add-dir` (preventing workspace `AGENTS.md`/`GEMINI.md`/`.agents/` auto-discovery).
  - Session-only `--settings` pins `agentMode: ""`, `toolPermission: "request-review"`, `allowNonWorkspaceAccess: false`, `useG1Credits: false`, `permissions.deny` blocking `write_file(*)`, `command(*)`, `mcp(*)`, `execute_url(*)`, `download_url(*)` (plus `read_url(*)` when `--web-search off`), and `permissions.allow` granting logical + physical `read_file(...)` only for declared `--repo` roots (and staged prompt dir for prompts >100 KB).
  - **Git / diff inlining required:** Because `command(*)` is denied, always inline or stage `git diff`, `git log`, or grep outputs in `--prompt` — never ask an `external-review-agy.sh` reviewer to run shell or `git` commands.
  - **Documented CLI limits:** Antigravity's permission engine has no separate `permissions.deny` rule for built-in `search_web` or subagent tools (`invoke_subagent`/`run_workflow`/`swarm`/`schedule`, though spawned children inherit `permissions.deny`), and `agy --output-format json` does not include a `model` attestation field. Out-of-root `read_file` attempts populate `denied_actions` and fail closed (exit `1`).
- **Exit codes & classifier map:** `0` healthy (`status == "SUCCESS"`, `denied_actions` empty, `structured_output` passes `validate_external_review_output.py` via `python3 -I -B`), `1` unhealthy, `2` config error, `3` auth/quota preflight failed. Pass unhealthy rounds to `classify_external_review_failure.py` (with `wrapper_stderr` from `--wrapper-stderr-log`, `result_envelope` or `log_path`, `stderr` from `<log>.stderr`, `attempted_wrapper: "external-review-agy.sh"`, `attempted_model`, `exit_code`, `read_root_flag: "--repo"`, `diff_inlined`), always obeying `allow_unsandboxed_retry=false`:
  - `wrong_wrapper_same_family` → switch to `recommended_wrapper` with its `read_root_flag`.
  - `agy_wrapper_auth_unavailable` (exit `3`) → under Codex, retry once escalated if forgotten; otherwise skip `agy` and proceed internal-only.
  - `agy_wrapper_local_config_failure` (exit `2`) → fix flags/paths and rerun once.
  - `agy_wrapper_permission_abort` (`denied_actions` non-empty) → fix `--repo` / prompt read scope and rerun once.
  - `agy_transient_provider_failure` (retryable provider error, `WATCHDOG-TIMEOUT` on `wrapper_stderr`, or malformed `structured_output`) → retry 2–3 times with fresh output paths, then skip internal-only.
  - `agy_non_retryable_provider_failure` / `agy_wrapper_local_init_failure` → skip `agy` and proceed internal-only.
