# Runtime Mechanics: Claude Code

Claude Code binding for `.touchstone/methodology/TOUCHSTONE.md`. Read this module when Claude Code is the orchestrating runtime, or when invoking `external-review-codex.sh` from another runtime.

## Internal Delegation & Model Pins

- **Internal consult arm:** Spawn a fresh `Agent` (`general-purpose`, never forked from parent history) with `model: "fable"` (`claude-fable-5-2`) and `effort: "high"`. Instruct it to invoke `/skill-creator` first-hand in its own context (confirmed by the `Base directory for this skill:` loader signal in its output) and perform only the consult task without recursively starting Touchstone. Never satisfy Step 3 by loading `/skill-creator` inline in the main session.
- **Internal review arm:** Spawn a fresh `Agent` (`general-purpose`, never forked) with `model: "opus"` (`claude-opus-5-5`) and `effort: "high"`. Background delegated agents with `run_in_background`, rely on completion notifications (poll interim state via the reported output file, never reading raw JSONL transcripts into context), and close completed agents promptly.
- **Claude skill loader signal (optional):** Claude Code's skill loader emits `Base directory for this skill: <absolute-path>`. Skills needing their own absolute path may read that signal under Claude Code while keeping portable resolution on other runtimes.

## External Cross-Model Arm (Claude -> Codex)

Drive `.touchstone/methodology/scripts/external-review/external-review-codex.sh` with `.touchstone/methodology/scripts/external-review/findings.schema.json`. Precreate `.touchstone/ext-review/<topic>/` before writing prompts or invoking the wrapper.

```sh
./.touchstone/methodology/scripts/external-review/external-review-codex.sh \
  --prompt .touchstone/ext-review/<topic>/<phase>-r<N>-prompt.md \
  --schema .touchstone/methodology/scripts/external-review/findings.schema.json \
  --findings .touchstone/ext-review/<topic>/<phase>-r<N>-findings.json \
  --log .touchstone/ext-review/<topic>/<phase>-r<N>-log.json \
  --wrapper-stderr-log .touchstone/ext-review/<topic>/<phase>-r<N>-wrapper.stderr \
  --cd <repo-root> \
  --round <N> \
  --web-search off
```

- **Session-start auth check (zero spend):** Run `external-review-codex.sh --check-auth` (exits `0` AUTH OK, `3` AUTH PREFLIGHT FAILED, `2` config error). Normal review runs execute the same fail-closed ChatGPT-subscription preflight (`codex login status`) before invoking `codex exec`.
- **Model pins:**
  - **Review rounds:** omit `--model` (defaults to `gpt-6.1-sol`, `effort: high`).
  - **Consult rounds:** pass `--model gpt-6.2-astra --effort high --web-search on`.
  - Use plain published model IDs (not `-codex`-suffixed variants, which may not resolve under ChatGPT auth).
- **Diff inlining:** `codex exec` reads a single stdin channel, so append uncommitted `git diff` content directly into `--prompt` for Step-7 implementation reviews.
- **Billing, sterility & watchdog:**
  - Scrubs `OPENAI_API_KEY` and `CODEX_API_KEY` so runs stay on the included ChatGPT subscription.
  - Runs `codex [--search] exec --ephemeral --cd <repo> --sandbox read-only --skip-git-repo-check`, passing `-c web_search=disabled` when `--web-search off` and disabling non-essential user features via `-c features.<name>=false` (`plugins`, `apps`, `remote_plugin`, `plugin_sharing`, `skill_search`, `skill_mcp_dependency_install`, `browser_use`, `browser_use_external`, `computer_use`, `in_app_browser`, `image_generation`).
  - Default `--watchdog-seconds` is `1800` (pass e.g. `600` for small diffs); reaps the full process tree + process group on expiry.
- **Health & failure classification:**
  - Exit `0`: JSONL log contains `turn.completed`, zero `turn.failed` events, only `Reconnecting...` `error` notices, AND `$FINDINGS` passes `validate_external_review_output.py` against `--schema` (invoked via `python3 -I -B`).
  - Exit `2`: usage/config error (missing flag, bad dir, pre-touch path collision) — fix and rerun once.
  - Exit `3`: fail-closed subscription auth unavailable — non-retryable skip, proceed internal-only with logged notice.
  - Exit `1`: unhealthy round — classify via:
    ```sh
    python3 -I -B .touchstone/methodology/scripts/external-review/classify_external_review_failure.py
    ```
    passing `runtime: "claude-code"`, `attempted_wrapper: "external-review-codex.sh"`, `exit_code`, `read_root_flag: "--cd"`, `diff_inlined`, `wrapper_stderr` (contents of `--wrapper-stderr-log`), `log_path` (or `result_events`), and optional diagnostic `log_excerpt`.
    - `forward_non_retryable_provider_failure` / `forward_wrapper_local_init_failure` → skip external arm with logged notice.
    - `forward_transient_provider_failure` (including `WATCHDOG-TIMEOUT` on `wrapper_stderr`, never `WATCHDOG-CLEANUP`) or `forward_malformed_findings_failure` → retry 2–3 times with short backoff and fresh output paths, then skip internal-only.
    - Always obey `allow_unsandboxed_retry=false`.

## Selecting Antigravity (`agy`) as an External Arm

Claude Code sessions may alternatively select `external-review-agy.sh` (`gemini-4-neon-high`); see `references/runtime-agy.md § Using agy as an external reviewer`.

## Local Permissions (Never Committed)

For autonomous Claude Code runs, keep `Write`/`Edit` in committed `.claude/settings.json` and grant only exact wrapper paths in gitignored `.claude/settings.local.json` (never grant `codex exec:*`):

```json
{
  "permissions": {
    "allow": [
      "Bash(./.touchstone/methodology/scripts/external-review/external-review-codex.sh:*)",
      "Bash(./.touchstone/methodology/scripts/external-review/external-review-agy.sh:*)"
    ]
  }
}
```
