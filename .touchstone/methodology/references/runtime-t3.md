# Runtime Mechanics: T3 Code (Native Dual-Mode Overlay)

T3 Code overlay for `.touchstone/methodology/TOUCHSTONE.md`. Read this module **alongside** the module for the underlying provider T3 Code is currently driving (`runtime-claude.md`, `runtime-codex.md`, or `runtime-agy.md`).

## 1. Capability Discovery (Once per Thread)

At session start (or before the first consult or review dispatch), inspect whether T3's orchestration capability tool (`orchestrator_capabilities`) is exposed and call it once:

- Inspect the returned tool schemas, available providers/models, and `target` options rather than assuming frozen parameter shapes.
- Verify the target cross-family provider/model is explicitly admitted and distinct from the orchestrator's active model family (e.g., Claude → GPT; GPT → Claude; Gemini → Claude or GPT).
- **No unasked transport fallback:** Follow T3 Code's orchestration instructions — do not silently switch or fall back from an unavailable requested T3 delegation target to CLI wrappers unasked. Treat an unavailable requested T3 target as an explicit unavailable route (surface it / proceed internal-only, or switch to CLI wrappers only when explicitly authorized by the user or running outside T3).

## 2. Worktree & Snapshot Visibility Rules

- **Parent thread worktree:** T3 Code often launches sessions inside a T3-managed git worktree on its own branch. Work on that assigned branch and remember gitignored `.touchstone/` artifacts live inside that worktree checkout.
- **Child thread isolation (`isolation: "worktree"`):**
  - **Never** use worktree isolation for **read-only reviewers**, **Step-7 uncommitted-diff reviews**, or **plans/artifacts under `.touchstone/`**. A fresh worktree checks out HEAD and hides uncommitted edits and gitignored `.touchstone/plans/` files.
  - Run read-only reviewers on the **shared parent checkout** while freezing all orchestrator edits until every active review arm returns.
  - Reserve worktree isolation strictly for independent parallel mutating workers.

## 3. Native Delegation (`delegate_task`) & Mandatory Output Validation

- **Fresh task per independent round:** Launch a new `delegate_task` for every independent consult or review round (never reuse a prior child conversation as a fresh reviewer). Follow any `next` instructions returned by T3 orchestration, cancel replaced or stalled tasks via `task_cancel`, and record task identity and completed results in `.touchstone/logs/<topic>/STATE.md` before disposition.
- **Honest read-only boundary:** T3 Code child tasks inherit parent permissions and are not OS-sandboxed by Touchstone, so read-only review discipline is **prompt-enforced**. Instruct the child explicitly not to modify, create, or delete repository files and not to recursively start Touchstone. Do not claim that `git status` enforces read-only access or automatically revert unexpected edits; operators requiring OS-sandboxed read-only enforcement on untrusted targets should select CLI wrapper mode (`external-review-*.sh`).
- **Structured JSON persistence & validation:** Prefer having the cross-model child return raw JSON matching `.touchstone/methodology/scripts/external-review/findings.schema.json` for the parent to persist to `.touchstone/ext-review/<topic>/<phase>-r<N>-findings.json` (avoiding a blanket repository-write exception), or constrain writes strictly to that single designated findings path.
- Because `delegate_task` does not enforce CLI `--json-schema`, **always validate before disposition** using `python3 -I -B`:

  ```sh
  python3 -I -B .touchstone/methodology/scripts/external-review/validate_external_review_output.py \
    --schema .touchstone/methodology/scripts/external-review/findings.schema.json \
    --findings .touchstone/ext-review/<topic>/<phase>-r<N>-findings.json \
    --normalize-in-place
  ```

  - Exit `0`: valid — proceed to evidence verification and disposition.
  - Exit `1`: missing file, invalid JSON, extra prose, or schema mismatch — allow **1** repair turn/retry naming the exact validator error; if still invalid, treat the external arm as unhealthy/unavailable for that attempt.
  - Exit `2`: invocation/schema config error — fix the call and re-run once.

## 4. Operational Notes

- **Mid-thread provider switching:** If the user switches the active provider mid-thread in T3 Code, follow the new provider's cross-family routing on the next dispatch (verifying the external reviewer remains a different model family from the current orchestrator).
- **Reloading edited skills:** After editing local `SKILL.md` or methodology files, run Command Palette (`Cmd/Ctrl+K`) → **Restart agent session** in T3 Code so providers pick up the changes.
