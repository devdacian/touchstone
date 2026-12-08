# Recovery, Checkpoints & Session Cleanup

Read this reference before the first durable/backgrounded dispatch, after any interruption or context compaction, and before retiring working artifacts.

## Per-Topic State Record (`.touchstone/logs/<topic>/STATE.md`)

Every non-trivial Touchstone run keeps one append-friendly durable state record at `.touchstone/logs/<topic>/STATE.md`.

- **Topic binding:** Planned runs use the canonical kebab-case `<topic>` from `.touchstone/plans/<topic>-plan.md`. Planning-skipped runs mint a canonical kebab-case `<topic>` slug before Step 3 so `STATE.md` is discoverable from the start.
- **File-first output:** Send bulky or long-running command output to `.touchstone/logs/<topic>/`, preserve real exit statuses, never persist raw secrets, and summarize from saved files rather than scrolled transcripts.

Keep these structured sections in `STATE.md`:

| Section | Contract |
|---|---|
| **Phase / Close-out** | Record current step/phase (e.g., `step-3-consult`, `step-5-plan-review`, `step-6-implement`, `step-7-impl-review`) and active branch/worktree. Append `CLOSE-OUT: completed` **only** after Step 7 converges cleanly with zero open dilemmas; plan deletion then waits for **Session-Artifact Retention** below (after the deliverable commit). |
| **Consult evidence** | For planned changes, record `## Consult evidence` in `.touchstone/plans/<topic>-plan.md`; for planning-skipped skill/methodology changes, record it here. Carry three fields: `internal:` (agent id + transcript/output pointer or explicit `output-unavailable: <reason>`), `external:` (findings path or `SKIPPED: <reason + log path>`), and `step-4 disposition:` (pointer to verified evaluation). |
| **Commands** | Use a durable run id + unique command key (scan existing keys before appending). Append `dispatched <key>` (start time, command, log path) **before** launching long, backgrounded, or non-idempotent work. Append exactly one terminal marker: `completed <key> exit=<N>` or `reconciled <key> reason=<effects-landed\|confirmed-not-landed\|superseded-by-rerun=<new-key>>`. If effects are unconfirmable on resume, append non-terminal `reconcile-pending <key>` and open a matching dilemma; never force an unconfirmable command terminal. When superseding with a rerun, write the replacement's `dispatched <new-key>` *before* retiring the original. |
| **Open dilemmas** | Append `OPEN <key>: <summary, consult/evidence, options>` with a key unique across all `OPEN` and `RESOLVED` lines in the file. Clear only by appending `RESOLVED <key>: <disposition>` matching `<key>` verbatim. The open set (`OPEN` keys minus `RESOLVED` keys) must be empty before any review loop may terminate. |
| **Review rounds** | Append a round header (`ROUND <loop>/<round-key>`, artifact snapshot, expected arms) before dispatch. Record normalized arm results (or `unavailable-skipped`), verified dispositions (including `Producing arm:` and `Location concept:`), post-disposition locality/sweep outcome, per-arm state (`active` / `converged` / `unavailable-skipped`), and `END ROUND <loop>/<round-key> outcome=completed` only once complete. An incomplete round never proves convergence. Cross-loop contested-rejection lookup scans every prior external rejection across both plan and implementation rounds in this topic. |
| **Class sweeps** | Record each sweep's characterized invariant, search command + positive-control hit, hits fixed, and verification result. |
| **Preimages** | Before the first scoped mutation of an ignored or untracked topic file, record a concise bounded before-copy (or `NOT PRESENT` sentinel) so Step 7's whole-diff relational read has a before/after pair. |

*(Machinery-free Small-tier single-arm tweaks may hold these facts in context without minting `STATE.md`.)*

## Consult-Evidence Gate

Before Round 1 of the first review loop a change reaches (Step 5 for planned changes; Step 7 for planning-skipped changes):
1. Check **scope first**: does this change modify a skill or methodology contract? If no (mechanical/typo fix), the gate does not apply.
2. If yes, verify the 3-field `Consult evidence` record exists and is parseable (plan file for planned changes; `STATE.md` for planning-skipped changes). On absence or ambiguity, fail closed — return to Step 3 before starting the loop. The check is side-effect-free and safely re-readable on resume.

## Cold-Resume & Upgrade Transition

After compaction, transport drop, or restart:
1. Re-read `.touchstone/methodology/TOUCHSTONE.md`, the active `references/runtime-*.md` module, and this file.
2. **Topic discovery:** Scan `.touchstone/logs/*/STATE.md` and `.touchstone/plans/*-plan.md`. Treat any `STATE.md` lacking `CLOSE-OUT: completed` (or carrying open commands, open dilemmas, or incomplete rounds) plus any live plan file as an active topic.
   - One active topic → adopt it.
   - Multiple active topics → STOP and surface the multi-topic conflict to the user before taking action.
3. **Reconcile before re-running:** Check every `dispatched` command lacking a terminal marker and confirm no live background process remains. Verify effects from disk/logs and record `completed`, `reconciled`, or `reconcile-pending` (+ open dilemma) — never blindly rerun non-idempotent work.
4. **Verify gates & continue automatically:** Confirm the consult-evidence gate if entering or resuming review, then resume from the recorded `Phase` without pausing to ask "what's the status?".

**Upgrade transition from older Touchstone layouts:** Finish and reconcile any active runs tracked under legacy root markers (`.session-state.md`, `.open-dilemmas.md`, `.consult-evidence.md`) or `review-state.md` before upgrading Touchstone, or transfer their live obligations and prior external rejections into `.touchstone/logs/<topic>/STATE.md` before resuming.

## Delegated Reviewer Timeouts

Wait up to ~30 minutes for a delegated internal reviewer (or the external wrapper's watchdog, default `1800s`). A timeout is invalid/incomplete output, never a clean verdict. Close the stalled agent and spawn a fresh replacement, carrying a non-finding `DELEGATION / TIMEOUT EVENTS` note (stalled id, replacement id, purpose, consecutive count) into the replacement's prompt. Narrow scope to modified files and essential seams after 2 consecutive timeouts; stop and surface to the user after 3.

## Session-Artifact Retention (Fail-Closed)

Only exact per-topic artifact paths are ever deletable — never `.touchstone/methodology/` and never wildcard prefix globs that could match sibling topic slugs:

- **Same-session self-clean** (after the deliverable is committed): delete `.touchstone/plans/<topic>-plan.md`, `.touchstone/logs/<topic>/`, and `.touchstone/ext-review/<topic>/` when **all** hold:
  1. The deliverable commit exists in git history (and is pushed if an upstream is configured).
  2. `Open dilemmas` in `STATE.md` is empty.
  3. In-flight commands in `STATE.md` is empty.
  4. `CLOSE-OUT: completed` is recorded in `STATE.md` with no newer incomplete round.
- **Cross-session backlog sweep:** For prior topics with an identifiable committed deliverable, **propose** the exact delete paths to the user for explicit approval — never auto-delete another session's gitignored artifacts. Fail closed (retain) on any ambiguity.
