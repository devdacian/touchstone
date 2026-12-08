# Touchstone

A lightweight, fast & automated multi-model process for rapid skill improvement.

Input an idea, new feature or bug report => get automated context gathering, independent
2-way consult, plan, implementation & cross-model reviews equipped with a library of
proven skill-enhancement techniques & fault-tolerant of errors, auth issues, and timeouts.

```
idea / bug report (input)
  [everything below automated]
  -> context gathering + premise verification
  -> option-free brief + 2-way independent consult (internal + cross-model)
  -> design-layer plan (a file, not a chat msg)
  -> internal plan review loop      ┐ run concurrently when second
  -> external cross-model plan loop ┘ model family is available
  -> implementation + deterministic checks
  -> internal implementation review loop             ] run concurrently when second
  -> external cross-model implementation review loop ] model family is available
  -> verified final result
```

Works across **Claude Code**, **Codex CLI**, **Antigravity (`agy`)**, and **T3 Code** (native
dual-mode overlay). Almost nothing to install: copy one directory into your repo, paste a
short pointer into your own `CLAUDE.md` / `AGENTS.md`, and start improving your skills.
Touchstone lives entirely under a single `.touchstone/` namespace — by default your repo
commits the methodology and ignores only the runtime artifacts, so a fresh checkout has
Touchstone ready while never overwriting your repo's own agent files.

## Contents

- [What's in the box](#whats-in-the-box)
- [How it works](#how-it-works)
- [How this differs from a plain cross-model reviewer](#how-this-differs-from-a-plain-cross-model-reviewer)
- [Quick start](#quick-start)
- [Upgrading Touchstone](#upgrading-touchstone)
- [Setting up cross-model review](#setting-up-cross-model-review)
- [Running unattended (automatic mode)](#running-unattended-automatic-mode)
- [Customizing](#customizing)
- [Background](#background)
- [License](#license)

## What's in the box

The installable payload is a single directory, `.touchstone/methodology/`. Its contents,
plus the two repo-root files that deliver and license it (`install.sh`, `LICENSE`):

| File | What it is |
|---|---|
| `.touchstone/methodology/TOUCHSTONE.md` | The lean runtime-neutral core (~20 KB): task tiers, 7-step process, iterative review loop, anti-sycophancy teeth, model-family route dispatch, and reference routing table. **Start here.** |
| `.touchstone/methodology/references/review-lenses.md` | The Brief Contract, Tier 1 / Tier 2 failure-mode lens catalogue (including Lens #17 premises, Lens #18 proportionality, Lens #19 worker contract fidelity), 5-component review-prompt skeleton, and search-termination contract. |
| `.touchstone/methodology/references/recovery-and-checkpoints.md` | Per-topic `.touchstone/logs/<topic>/STATE.md` checkpointing, consult-evidence gate, cold-resume discovery, timeout policy, and fail-closed artifact retention. |
| `.touchstone/methodology/references/runtime-claude.md` | Claude Code binding: fresh `Agent` delegation (`fable` consult / `opus` review), `external-review-codex.sh` contract, and `.claude/settings.local.json` setup. |
| `.touchstone/methodology/references/runtime-codex.md` | Codex CLI binding: `spawn_agent` (`fork_turns: "none"`, `gpt-6.2-astra` consult / `gpt-6.1-sol` review), `external-review-claude.sh` contract, `auto_review` safety shape, and reverse failure recovery. |
| `.touchstone/methodology/references/runtime-agy.md` | Antigravity (`agy`) binding: `gemini-4-neon-high` orchestration, model-family-aware routing (Gemini / Claude / GPT in `agy`), 24 KB rule cap, and using `external-review-agy.sh` as an external reviewer. |
| `.touchstone/methodology/references/runtime-t3.md` | T3 Code native dual-mode overlay: `orchestrator_capabilities` discovery, shared-checkout `delegate_task` rules, honest read-only trade-offs, and mandatory output validation. |
| `.touchstone/methodology/references/skill-improvement-strategies.md` | The "what to change" companion: validated strategies for fixing recurring agent-behavior failures (placement, format, structure, multi-agent framing). Loaded on demand when improving a skill. |
| `.touchstone/methodology/scripts/external-review/external-review-codex.sh` | Codex external reviewer wrapper (`codex exec`, fail-closed ChatGPT subscription preflight, `--check-auth`, read-only sandbox, feature sterility). |
| `.touchstone/methodology/scripts/external-review/external-review-claude.sh` | Claude external reviewer wrapper (`claude -p`, fail-closed first-party subscription preflight, `--check-auth`, sterile flags, read-only `Read,Grep,Glob`). |
| `.touchstone/methodology/scripts/external-review/external-review-agy.sh` | Antigravity external reviewer wrapper (`agy -p`, fail-closed `agy usage --json` quota preflight, `--check-auth`, `useG1Credits: false`, read-only `--settings`). |
| `.touchstone/methodology/scripts/external-review/validate_external_review_output.py` | Zero-dependency stdlib JSON Schema validator shared by all three shell wrappers and T3 Code native `delegate_task` reviews (always run via `python3 -I -B`). |
| `.touchstone/methodology/scripts/external-review/findings.schema.json` | The structured-output schema every external reviewer emits (severity, cited evidence, location concept, suggested fix). |
| `.touchstone/methodology/scripts/external-review/classify_external_review_failure.py` | Deterministic graceful-degradation classifier covering Codex, Claude, and `agy` failures plus model-family collision detection (`allow_unsandboxed_retry` is always `false`). |
| `install.sh` | One-shot installer/upgrader: copies `.touchstone/methodology/` into a host, writes the two-line `.gitignore` negation block (`--ignore-all` opts out), and prints (never writes) pointer stanzas and local runtime setup snippets. |
| `LICENSE` | MIT. |

> **Wrapper naming & selection rule:** `external-review-<reviewer>.sh` (`codex`, `claude`, `agy`). Route by **active orchestrator model family**, not merely CLI binary name — never review with the same model family that authored the change.

## How it works

The framework is a set of modular instructions an agent loads on demand, plus three small
shell wrappers and two stdlib Python helpers (`validate_external_review_output.py`,
`classify_external_review_failure.py`). There is no service to host and no third-party
dependency to install beyond the subscription CLIs you already use.

1. **Context, premise verification & 2-way consult.** The agent gathers context, verifies
   checkable load-bearing premises upfront, writes an option-free brief, records its own
   independent analysis *before* reading consult advice, and runs a fresh arms-length
   consult (plus a cross-model consult in parallel when available).
2. **Plan as a file.** For architectural/large changes the agent writes a design-layer plan
   to `.touchstone/plans/<topic>-plan.md` and mutates it in place across review rounds.
3. **Review loops with teeth.** Each round hands fresh reviewers targeted failure-mode lenses
   (`.touchstone/methodology/references/review-lenses.md`) rather than "any improvements?".
   Every finding is a **claim**: the orchestrator verifies cited evidence before deciding to
   accept, modify, reject, adopt-inline, or defer it, recording dispositions in
   `.touchstone/logs/<topic>/STATE.md`.
4. **Cross-model review.** Concurrently (when a second model family is available) an external
   reviewer audits the same snapshot. Different model families have different blind spots;
   all external findings receive the same mandatory evidence verification as internal ones.
5. **Degrade gracefully & stay on subscription billing.** All three wrappers run zero-spend
   fail-closed auth/quota preflights (exit `3`), scrub API keys, enforce process-tree
   watchdogs (default `1800s`), and validate findings against `findings.schema.json`. When
   an external service is unavailable, the loop logs a loud notice and proceeds internal-only.

Read `.touchstone/methodology/TOUCHSTONE.md` for the full core process and routing table.

## How this differs from a plain cross-model reviewer

1. **The plan is reviewed as a first-class artifact, before code exists.** Plan review runs
   to convergence on a diffable file, then implementation review runs as a second loop on the
   assembled diff.
2. **Specified evidence verification & two-way anti-sycophancy gates.** Every finding is
   verified before disposition; three rejection teeth guard against dismissing valid findings,
   while the settled-design floor guards against blindly reversing deliberate design choices.
3. **A reusable failure-mode lens catalogue.** Tier 1 / Tier 2 lenses (including unestablished
   premises, whole-artifact proportionality, and worker input/output contract fidelity) drive
   targeted cold-read audits.
4. **Purpose-built for agent skills and methodology.** Includes `references/skill-improvement-strategies.md`,
   option-free independent consults, and "a live case is not yet a clause" anti-bloat discipline.
5. **Multi-runtime, progressive-disclosure architecture.** Works across Claude Code, Codex CLI,
   Antigravity (`agy`), and T3 Code while keeping always-loaded entry files tiny (<2 KB) and
   the core under 24 KB.
6. **Operational hardening.** All three wrappers share `validate_external_review_output.py`,
   pre-touch path collision checks, `python3 -I -B` bytecode isolation, fail-closed subscription
   preflights, process-tree watchdogs, and a deterministic failure classifier.

## Quick start

1. **Install the framework into your repo.** The installer copies `.touchstone/methodology/`,
   writes the two-line `.gitignore` negation block (commit methodology, ignore mutable artifacts),
   and prints (never writes) the pointer stanzas and local runtime setup snippets:

   ```sh
   ./install.sh /path/to/your-repo
   ```

   Then commit the result (the installer never stages or commits):

   ```sh
   cd /path/to/your-repo
   git add .gitignore .touchstone/methodology && git commit
   ```

   (Prefer ignoring the entire `.touchstone/` directory? Pass `--ignore-all`; see
   [Customizing](#customizing).)

   **Manual fallback:**

   ```sh
   mkdir -p /path/to/your-repo/.touchstone/methodology
   cp -R .touchstone/methodology/. /path/to/your-repo/.touchstone/methodology/
   printf '/.touchstone/*\n!/.touchstone/methodology/\n' >> /path/to/your-repo/.gitignore
   ```

   Paste the printed on-demand pointer stanzas into your repo's `CLAUDE.md` and `AGENTS.md`
   (keeping `AGENTS.md` well under Antigravity's 24 KB per-rule cap).

2. **Drive it.** Launch your runtime in auto mode and point the agent at
   `.touchstone/methodology/TOUCHSTONE.md`:

   ```sh
   claude --permission-mode auto       # Claude Code
   # or
   codex                               # Codex CLI
   # or
   agy --mode auto                     # Antigravity CLI (or T3 Code)
   ```

   > Improve the `<skill-name>` skill: `<what to add/change, or the bug to fix>`.
   > Follow the Touchstone process in `.touchstone/methodology/TOUCHSTONE.md` — gather
   > context, run the expert consult, then run the review loops (plan + implementation)
   > scaled to the change's risk. Stay in auto mode and keep the plan as a file under
   > `.touchstone/plans/`, not a runtime plan mode.

## Upgrading Touchstone

```sh
./install.sh /path/to/your-repo --force
cd /path/to/your-repo
git diff .touchstone/methodology    # review what changed
git add .gitignore .touchstone/methodology && git commit
```

`--force` replaces `.touchstone/methodology/` atomically while leaving mutable artifacts
untouched, and refuses if `.touchstone/methodology/` has uncommitted local changes (pass
`--discard-local` to overwrite them). Check the printed clean-break upgrade notice if
upgrading from an earlier monolithic payload.

## Setting up cross-model review

Cross-model review uses a subscription-backed CLI from a **different model family** than your
orchestrator. All three wrappers support `--check-auth` (zero-spend preflight), `--round <id>`,
`--web-search <on|off>` (default `off`), `--watchdog-seconds <N>` (default `1800`), and
`--wrapper-stderr-log <file>`, and report structural health via exit codes (`0` healthy,
`1` unhealthy, `2` config error, `3` auth/quota unavailable).

### Claude Code orchestrates -> Codex / GPT reviews

- Install **Codex CLI** and sign in with a ChatGPT subscription (`codex login status` reports
  `Logged in using ChatGPT`).
- The wrapper (`external-review-codex.sh`) scrubs `OPENAI_API_KEY`/`CODEX_API_KEY`, pins
  `gpt-6.1-sol` for review (`gpt-6.2-astra` for consults) at `high` effort, disables
  non-essential user features, and validates `$FINDINGS` against `findings.schema.json`.
- Grant exact wrapper paths in gitignored `.claude/settings.local.json`:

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

### Codex CLI orchestrates -> Claude reviews

- Install **Claude Code** and sign in with a Claude Pro/Max/Team subscription.
- The wrapper (`external-review-claude.sh`) scrubs every API/provider/OAuth-token env route,
  rejects managed settings, verifies `claude auth status --json` (`firstParty`, `{pro,max,team}`),
  grants strictly read-only `Read,Grep,Glob` when `--repo` is passed (never `Bash`, `Write`, or
  `Edit`), and pins `claude-opus-5-5` for review (`claude-fable-5-2` for consults) at `high`
  effort.
- Troubleshooting: a one-off `AUTH OK` followed by a zero-usage 401 is not, by itself,
  evidence that Claude subscription auth is permanently broken. Run the sterile no-repo
  smoke probes described in `.touchstone/methodology/references/runtime-codex.md`; if they
  pass, retry once with fresh output paths.
- For autonomous Codex runs with `approvals_reviewer = "auto_review"`, approve only the exact
  absolute path of `.touchstone/methodology/scripts/external-review/external-review-claude.sh`
  in `~/.codex/rules/default.rules` and invoke it directly as the top-level command with
  `--wrapper-stderr-log <file>`. Do not allowlist `claude`, `bash`, `zsh`, `env`, directories,
  repo-relative paths, or wildcards.

### Antigravity (`agy`) orchestrates or reviews

- **Orchestrating from `agy`:** Run on `gemini-4-neon-high`; route external reviews strictly
  by active model family (Gemini → `external-review-claude.sh` or `external-review-codex.sh`;
  Claude-in-`agy` → `external-review-codex.sh`; GPT-in-`agy` → `external-review-claude.sh`).
  Invoke external wrappers directly as plain top-level commands with `BypassSandbox: true`.
- **Reviewing via `agy` (`external-review-agy.sh`):** Default `gemini-4-neon-high` (`high`
  effort), zero-spend `--check-auth` via `agy usage --json` (checking Gemini vs 3P quota
  pools), API/Vertex env scrub, `"useG1Credits": false`, fresh scratch cwd with no `--add-dir`,
  and read-only session `--settings` denying `write_file(*)`, `command(*)`, `mcp(*)`,
  `execute_url(*)`, and `download_url(*)`. Because `command(*)` is denied, always inline git
  diffs in `--prompt`.

### T3 Code (native dual-mode overlay)

- Read `.touchstone/methodology/references/runtime-t3.md` alongside the active provider
  module. Call `orchestrator_capabilities` once per thread, run read-only reviewers on the
  **shared parent checkout** (never `isolation: "worktree"`), and validate every delegated
  JSON findings file with `python3 -I -B .touchstone/methodology/scripts/external-review/validate_external_review_output.py`.

### Wrapper smoke checks

```sh
# Zero-spend auth preflights (exit 0 AUTH OK, 3 unavailable)
./.touchstone/methodology/scripts/external-review/external-review-codex.sh --check-auth
./.touchstone/methodology/scripts/external-review/external-review-claude.sh --check-auth
./.touchstone/methodology/scripts/external-review/external-review-agy.sh --check-auth

# Minimal Codex review smoke
printf 'Return {"verdict":"ok","findings":[]} immediately.\n' > /tmp/prompt.txt
./.touchstone/methodology/scripts/external-review/external-review-codex.sh \
  --prompt /tmp/prompt.txt \
  --schema .touchstone/methodology/scripts/external-review/findings.schema.json \
  --findings /tmp/findings.json \
  --log /tmp/review.log \
  --wrapper-stderr-log /tmp/review.wrapper-stderr \
  --cd "$(pwd)" \
  --web-search off

# Minimal agy review smoke
./.touchstone/methodology/scripts/external-review/external-review-agy.sh \
  --prompt /tmp/prompt.txt \
  --schema .touchstone/methodology/scripts/external-review/findings.schema.json \
  --findings /tmp/agy-findings.json \
  --log /tmp/agy-review.log \
  --wrapper-stderr-log /tmp/agy-review.wrapper-stderr \
  --repo "$(pwd)" \
  --web-search off
```

## Running unattended (automatic mode)

- **Claude Code:** Keep `Write`/`Edit` in committed `.claude/settings.json`, wrapper grants in
  gitignored `.claude/settings.local.json`, and launch `claude --permission-mode auto` (never
  `plan` mode; reserve `bypassPermissions` for isolated sandboxes).
- **Codex CLI:** Configure `~/.codex/config.toml` with `model = "gpt-6.1-sol"`,
  `model_reasoning_effort = "high"`, `approval_policy = "on-request"`,
  `approvals_reviewer = "auto_review"`, `sandbox_mode = "workspace-write"`, and add a narrow
  `prefix_rule` in `~/.codex/rules/default.rules` for the exact absolute path of
  `external-review-claude.sh` (validated via `codex execpolicy check`).
- **Antigravity (`agy`):** Launch `agy --mode auto` (keep `AGENTS.md` under 20 KB so it
  auto-loads below Antigravity's 24 KB cap).
- **T3 Code:** Work on the harness-assigned worktree branch and run Command Palette →
  **Restart agent session** after modifying local skills or methodology files.

## Customizing

- **Lenses:** Add domain-specific lenses in a host-owned overlay file (e.g. `touchstone-local.md`)
  pointed to from your `CLAUDE.md`/`AGENTS.md` so `install.sh --force` upgrades stay merge-free.
- **Opting out of vendoring (`--ignore-all`):** Run `./install.sh /path/to/your-repo --ignore-all`
  to write a blanket `/.touchstone/` ignore rule instead of the two-line negation block.
- **Findings schema:** Keep `.touchstone/methodology/scripts/external-review/findings.schema.json`
  within `validate_external_review_output.py`'s supported JSON Schema vocabulary (`$schema`,
  `title`, `description`, `type`, `enum`, `properties`, `required`, `additionalProperties`,
  `items`).
- **Reviewer models:** Override defaults via `--model` / `--effort` (`gpt-6.1-sol` /
  `gpt-6.2-astra`, `claude-opus-5-5` / `claude-fable-5-2`, `gemini-4-neon-high`, all `high`).

## Background

Touchstone synthesizes staged plan-and-implementation review, cross-model independence,
evidence-verified dispositions, and operational wrapper hardening into a small vendored
constitution you can drop into any skill repository.

## License

MIT — see `LICENSE`.
