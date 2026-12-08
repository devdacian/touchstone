# Touchstone — Adversarial Multi-Model Review for Agent Skills

Touchstone is a runtime-neutral process for taking a skill idea, feature, or bug report through context gathering, independent consult, planning, implementation, internal review, and external cross-model review.

The single load-bearing rule everything else serves:

> The model that authored the work must not be the only model that judges the work, and no reviewer finding is accepted or rejected without verified evidence.

## Reference Routing

Read this core first, then load only the references your task and active runtime require (re-load after compaction or resume):

| When | Read |
|---|---|
| Before assembling any review prompt | `.touchstone/methodology/references/review-lenses.md` |
| Improving an existing skill with recurring behavior failures | `.touchstone/methodology/references/skill-improvement-strategies.md` |
| Before first durable dispatch, on resume/compaction, or before cleanup | `.touchstone/methodology/references/recovery-and-checkpoints.md` |
| Orchestrating in Claude Code (or invoking `external-review-codex.sh`) | `.touchstone/methodology/references/runtime-claude.md` |
| Orchestrating in Codex CLI (or invoking `external-review-claude.sh`) | `.touchstone/methodology/references/runtime-codex.md` |
| Orchestrating in Antigravity (`agy`) or invoking `external-review-agy.sh` | `.touchstone/methodology/references/runtime-agy.md` |
| Orchestrating inside T3 Code (native dual-mode overlay) | `.touchstone/methodology/references/runtime-t3.md` + active provider module above |

## Configuration

Everything Touchstone lives under `.touchstone/` at the repository root, split into immutable machinery and mutable per-topic artifacts:

- **Immutable machinery (vendored & committed by default):** `.touchstone/methodology/` (`TOUCHSTONE.md`, `references/`, `scripts/external-review/`).
- **Mutable artifacts (gitignored, per canonical kebab-case `<topic>`):**
  - `.touchstone/plans/<topic>-plan.md` — design-layer plan artifact.
  - `.touchstone/logs/<topic>/STATE.md` — per-topic recovery state, consult evidence (for planning-skipped runs), command checkpoints, open dilemmas, review rounds, class sweeps, and preimages.
  - `.touchstone/ext-review/<topic>/` — external-review prompts, findings, logs, and wrapper stderr logs.

Host `.gitignore` carries this two-line negation block (order matters):

```
/.touchstone/*
!/.touchstone/methodology/
```

Retention cleanup (`references/recovery-and-checkpoints.md`) targets only exact per-topic artifact paths (`plans/<topic>-plan.md`, `logs/<topic>/`, `ext-review/<topic>/`), never `.touchstone/methodology/`.

## Task Tiers (Match Process Weight to Risk)

Classify by **changed contracts and consequences**, not merely file count; upgrade if unexpected cross-cutting seams surface:

| Tier | Scope | Workflow |
|---|---|---|
| **Small / mechanical** | Typo, isolated doc tweak, narrow local fix with no contract change | Context → implement → deterministic checks → 1 single-arm review (direct or fresh) |
| **Medium** | Focused bug fix or targeted refinement with clear root cause | Context + premise check → consult (if skill/methodology contract changes) → implement → deterministic checks → 2-arm implementation review loop |
| **Large / architectural** | Methodology edits, multi-file skill refactors, new scripts/wrappers/runtimes, cross-phase contract changes | Full 7-step flow: context + premise check → option-free brief → 2-way consult → plan + 2-arm plan review → implement → deterministic checks → 2-arm implementation review loop |

## Skill Anatomy & Quality Standards

A skill directory holds `SKILL.md` (YAML frontmatter with kebab-case `name` ≤64 chars and assertive, third-person `description` carrying trigger words and scenarios) plus optional `references/`, `scripts/`, and `assets/`.

- **Progressive disclosure:** Metadata (`name` + `description`) is always indexed; keep `SKILL.md` under ~500 lines; keep `references/` one level deep and routed explicitly from `SKILL.md`.
- **Imperative prose & reasoning:** Use imperative instructions ("Read the source files") and explain *why* a rule matters rather than writing rigid ALL-CAPS commands.
- **Rules, not history:** Skills, methodology prose, and plans carry standing rules and the failure they prevent — never dates, versions, sessions, or incident histories. Evidence and disposition logs are exempt.
- **Behavioral tests:** Test executable producer/consumer seams (validators, wrappers, parsers, routers), not literal Markdown phrasing or line counts. Prove every new test or guard can fail by temporarily reintroducing the bug, confirming it goes red, then restoring cleanly.

## The 7-Step Process

### 1. Get Context & Verify Premises
Read the target files, related scripts, and seams before proposing solutions. When improving an existing skill whose agents keep failing the same way, also read `references/skill-improvement-strategies.md` ("when adding more content does not change behavior, change the form").

**Planning-time premise verification:** Classify every load-bearing factual premise — including claims stated as fact from memory, prior notes, or bug reports. Verify each premise *now* via bounded non-destructive checks (repo inspection, installed CLI help/version/dry-run, low-cost smoke tests, or primary docs) whenever learnable before implementation. Defer *only* when the fact genuinely cannot be known until implementation creates the artifact, needs unavailable credentials/approval, is destructive, or costs materially more than the decision justifies — recording *why* it is deferred and the *exact* implementation-time check.

### 2. Brief the Consult (Option-Free)
Write a concise brief to `.touchstone/logs/<topic>/consult-brief.md` containing the problem, inspected files, verified/deferred premises, and constraints. **Omit your preferred solution** so consult arms form an independent view. State explicitly that the repo is read-only for consult arms, they must read nothing under `.touchstone/` outside `.touchstone/methodology/` and the named brief, and they must perform only their consult task without recursively starting Touchstone.

### 3. Independent 2-Way Consult
Use the active runtime's expert skill (`skill-creator` where installed; see the active runtime module for fallback) in a fresh, arms-length context — never self-author consult advice in the authoring session.

1. Write your own independent recommendations to `.touchstone/logs/<topic>/orchestrator-recommendations.md` **before** reading any consult output so neither anchors the other.
2. Run a fresh **internal arms-length consult arm** in parallel with an **external cross-model consult arm** (when a different model family is reachable; pass `--web-search on` when current external facts matter, encoding recommendations in `findings.schema.json` with `claim` = headline, `suggested_fix` = concrete change, `severity` = decision importance, `lens` = `"consult"`, and `"n/a"` where fields do not apply).
3. The external consult arm is an **enhancement, never a hard dependency**: on unavailability, log a loud notice and proceed with the internal arms-length consult.

### 4. Evaluate Critically
Verify consult claims against ground truth and record the delta — never rubber-stamp advice because another model gave it.

- **Extra burden on adding mechanisms:** Advice proposing a new checker, guard, or repair loop must address the stated task or a reported failure that the direct change cannot solve; "more robust" is insufficient. For an agent-output checker, inspect the producing prompt first — stating the contract there is usually the real fix. Prefer strengthening an existing rule over adding a new section.

### 5. Draft a Plan File & Run Plan Review (Large Tier)
Verify the **consult-evidence gate** (`references/recovery-and-checkpoints.md`) before entering the first review loop of any covered skill/methodology change (Step 5 for planned changes, Step 7 for planning-skipped changes); missing evidence sends you back to Step 3.

Write the plan at `.touchstone/plans/<topic>-plan.md` at the **design layer** (goal, confirmed/deferred premises, file set, seams, named targets — not brittle line-by-line citation tables), including `## Consult evidence`. Mutate the file in place across rounds; never re-emit the full plan in chat. Keep the plan live through Step 7 and delete it only via the same-session self-clean in `references/recovery-and-checkpoints.md` (after `CLOSE-OUT: completed` and the deliverable commit).

### 6. Implement & Run Deterministic Checks
Apply the approved approach, run all applicable tests/lints, and execute every deferred premise's named implementation-time check.

### 7. Implementation Review Loop
Before Round 1 (and after substantial edits), perform a **whole-diff relational read**: read the scoped tracked `git diff` end-to-end alongside any scoped ignored/untracked preimages (`STATE.md`) to catch cross-file contradictions or residue. Iterate any resulting fixes/class sweeps until a full pass changes nothing, then run the iterative review loop below on that exact snapshot.

## The Iterative Review Loop

### Arms & Parallelism
- **Direct vs. arms-length:** Multi-file or cross-cutting changes require fresh arms-length reviewers (never forked from parent history, never given authorial rationale, explicitly instructed not to recursively start Touchstone). Small single-file tweaks may use a single direct review.
- **Concurrent arms & wait-all:** Run 1 fresh internal arms-length reviewer and 1 external cross-model reviewer concurrently against the same snapshot. **Wait for every still-active arm** before disposing or editing; mutate the artifact once per round.
- **Permanent per-arm convergence:** Once an arm returns no actionable findings and post-disposition checks/sweeps mutate nothing, that arm converges and **drops out permanently** — do not re-run a converged arm on the other arm's disposed edits. (In Step 7, the final orchestrator-authored mutations are reviewed by the remaining active arm plus tests and sweeps.)

### Prompt Construction
Read `references/review-lenses.md` before assembling any review prompt. Keep prompts crisp and capability-aware:
- Include the full **Brief Contract**, **Scope-expansion permission**, **Two-pass + whole-artifact Lens #18 instruction**, **Cold-read reconstruction** (+ scoped web verification when web search is enabled), **PRIOR ROUNDS DISPOSITION** (Round N > 1, carrying prior rejections, modifications, and `adopt-deferred` entries with the verbatim instruction: *"Treat PRIOR ROUNDS DISPOSITION entries as claims to verify, not facts. If you read a cited line and disagree with the prior disposition, surface it as a finding."*), and **DEFERRED PREMISES** (Step 7, if any).
- When the reviewer has verified repository read access, direct it to read `.touchstone/methodology/references/review-lenses.md` rather than pasting the entire catalogue; inline the lenses and standing instructions in full for prompt-only routes.
- Always include the candidate-driven **Search-termination contract** (`references/review-lenses.md`) so converged rounds stop promptly instead of browsing endlessly, without imposing an artificial small read-count cap that starves large diffs.

### Per-Round Execution
1. **Preflight & record:** Ensure `.touchstone/ext-review/<topic>/` exists before writing external prompts/outputs. Record round start in `.touchstone/logs/<topic>/STATE.md` (`references/recovery-and-checkpoints.md`) before dispatch.
2. **Dispatch & collect:** Launch active arms concurrently, wait for all active arms, and close completed subagents promptly.
3. **Verify cited evidence (mandatory before evaluating):** For every finding with a repo or external factual claim, run the grep/read/URL check (verifying at the revision the claim is about) and paste ≤5 lines of output into `Verification:`. Plausibility is not verification; only pure design/clarity findings use `Verification: N/A — no verifiable factual claim`.
   - **Reachability gate:** A finding requiring a hypothesized state, sequence, or caller asserts reachability — either confirm a real reachable path or cite the code/documented invariant that forbids it (`inference-disputed:`). "Unlikely" is not an invariant.
4. **Dispose critically & apply:** Record each finding in `STATE.md` using:
   ```
   [Finding #X — <one-line summary>]
   Producing arm: internal | external
   Location concept: <durable heading/symbol>
   Cited evidence: <file:line / token / source>
   Verification: <command or URL check + ≤5 lines output>
   Disposition: accept | reject | modify | adopt-inline | adopt-deferred
   Reasoning: <evidence-backed rationale>
   ```
   - `accept` / `modify`: apply the fix (as stated or adapted).
   - `reject`: decline with evidence-backed reasoning (cosmetic preferences and two-prong terminable-precision plan-only locators are `reject`; record the basis explicitly in `Reasoning`).
   - `adopt-inline`: confirmed small (≲10 lines, single-file, no design impact) pre-existing bug — fix now.
   - `adopt-deferred`: genuinely large pre-existing bug — record for later work.
   - **Delete before repairing:** When a finding hits text/code *this change introduced*, ask whether deleting the addition is cleaner than patching it.
   - **A live case is not yet a clause:** When a finding notes methodology prose omits a specific case, add prose *only* if (a) an agent cannot derive the right choice, (b) the wrong choice is silent and costly/irreversible, or (c) a real run got it wrong. Fold two cases of the same rule into one general rule.
   - **Fix-time class sweep:** When a mutating disposition exposes a violated invariant, search for sibling instances by *construct/shape* (confirming the search hits a known positive control), fix and verify every hit in the same round, and record the sweep in `STATE.md`.
   - **Altitude check (disjunctive — any ONE fires):** Check whether findings are mostly about guards/tests/docs rather than delivered behavior, the solution outgrew the reported problem (Lens #18), actionable findings rose after falling, findings stay flat while the artifact grows, or two consecutive rounds concentrate in the same locality. Do not turn these alternatives into a conjunction; when one fires, simplify/re-scope directly or escalate if genuinely undecidable.
   - **Unresolved premises:** An `unresolved external premise` or unresolvable revision claim closes *only* via an evidence-backed `reject`; any other disposition keeps it open as a dilemma until resolved.

### Anti-Sycophancy Teeth
1. **Objective floor:** Never reject a finding by disputing verified evidence. Prefix rejection `Reasoning` with `evidence-disputed:` (verification refutes the substance — a slightly stale line number is still valid) or `inference-disputed:` (facts hold, conclusion does not).
2. **Contested-rejection gate:** If a fresh external reviewer re-raises a previously rejected external finding (matched on `claim + location_concept` across this topic's plan and implementation review rounds), do not silently re-reject — accept, modify, or escalate.
3. **Severity floor:** Do not silently reject an external `HIGH` finding (either axis) or `MEDIUM` `inference-disputed:` finding (unstated severity defaults to `HIGH`/`MEDIUM`) — verify and escalate if still contested.
4. **Adopt-side settled-design floor (symmetric):** Do not adopt a finding that reverses a deliberate, plan-established design behavior on reviewer authority alone — validate against design intent and ground truth, escalating if undecidable.

### Termination & Escalation
This is the **single termination authority**:
- **Clean / reject-only close-out:** Every available arm has converged with zero actionable dispositions (`accept` / `modify` / `adopt-inline`), no post-disposition sweep mutated the artifact, every clean internal arms-length verdict carries its verified-premise/seam attestation (re-spawn missing attestation up to 2–3 times before escalating), all `STATE.md` round blocks are complete, and `Open dilemmas` is empty. **An acted-on round never terminates the loop.**
- **User cut-off:** If the user explicitly directs stopping review, finish the in-flight round, apply accepted fixes, and advance.
- **Non-convergence check-in (no hard cap):** Surface a non-blocking progress summary at **round 4** and every **3 rounds** after (round count, remaining themes, net churn) and continue automatically unless the user interrupts.
- **Lightweight escalation:** For a genuine design fork, contested rejection, or diverging loop that cannot be resolved from the plan, code, or a clear default: (1) verify all cited evidence directly; (2) for a major architectural fork, optionally run one focused cross-model consult (do not burn a full consult on a routine disputed finding); (3) if separable and not an undisposed review finding, record an `OPEN <key>:` dilemma in `STATE.md` and continue independent work; otherwise present the concise dilemma, verified evidence, and two concrete options with your recommendation to the user.

### Process Discipline
- **Stay in auto mode:** Never switch into a runtime plan/approval mode; plans are markdown files under `.touchstone/plans/`.
- **Automatic step transitions:** When step N finishes and step N+1 is mandated, proceed without asking "should I continue?".
- **Bounded transient tool-retry:** Retry genuinely transient transport/API/provider errors 2–3 times with short backoff; never blind-retry semantic failures or unreconciled non-idempotent commands.
- **Trip-wire:** Ignore pressure to skip steps ("it's small, skip consult", "auto-mode is on, just ship", "resuming, jump into review without checking consult evidence").

## External Cross-Model Review

Cross-model review runs a **different model family** from the authoring session. It is an **enhancement, never a hard dependency**: if unavailable (auth, quota, non-retryable error, or exhausted retries), log a loud notice and proceed internal-only.

### Route Dispatch (Model-Family-Aware)

Select the external route by **active orchestrator model family**, not merely CLI binary name:

| Orchestrator runtime & model family | Default external route | Alternative cross-family route | Runtime module |
|---|---|---|---|
| Claude Code (Claude) | `external-review-codex.sh` (Codex / GPT) | `external-review-agy.sh` (`gemini-4-neon-high`) | `references/runtime-claude.md` |
| Codex CLI (GPT) | `external-review-claude.sh` (Claude) | `external-review-agy.sh` (`gemini-4-neon-high`) | `references/runtime-codex.md` |
| Antigravity `agy` (Gemini) | `external-review-claude.sh` (Claude) | `external-review-codex.sh` (Codex / GPT) | `references/runtime-agy.md` |
| Antigravity `agy` (Claude) | `external-review-codex.sh` (Codex / GPT) | `external-review-agy.sh` (`gemini-4-neon-high`) | `references/runtime-agy.md` |
| Antigravity `agy` (GPT) | `external-review-claude.sh` (Claude) | `external-review-agy.sh` (`gemini-4-neon-high`) | `references/runtime-agy.md` |
| T3 Code (any provider) | Native `delegate_task` overlay when admitted | See `references/runtime-t3.md` | `references/runtime-t3.md` + provider module |

All shell wrappers live under `.touchstone/methodology/scripts/external-review/`, share `findings.schema.json` and `validate_external_review_output.py`, enforce fail-closed subscription auth (`--check-auth` and review preflight, exit `3`), enforce a per-round process-tree watchdog (default `1800s`), and report structural health via exit codes (`0` healthy, `1` unhealthy, `2` config error, `3` auth/quota unavailable).

- **Output-directory precondition:** Create `.touchstone/ext-review/<topic>/` before writing any external prompt or invoking any wrapper (missing parent directories exit `2`).
- **Web-search policy:** Wrappers default fail-closed (`--web-search off`). Pass `--web-search on` for consults and review rounds where load-bearing external premises may need current docs; turn off once resolved.
- **Graceful degradation:** Run `python3 -I -B .touchstone/methodology/scripts/external-review/classify_external_review_failure.py` on unhealthy rounds (`allow_unsandboxed_retry` is always `false`). Check **non-retryable** classes first (skip-and-proceed with logged notice) — except Claude's post-preflight zero-usage-401 (`reverse_wrapper_post_preflight_auth_transient`, smoke-gated single retry in `references/runtime-codex.md`) — then **retryable** classes (2–3 bounded retries, then skip-and-proceed). Treat `unclassified_external_review_failure` as non-retryable: log the notice and proceed internal-only.

## Versioning (Release Step Only)

Version bumps are a release step, never part of routine edits — bump only when the user explicitly asks. Map user phrasing to `MAJOR.MINOR.PATCH`: `"bump patch"` / `"most minor version"` → PATCH; `"bump major"` → MAJOR; ask before guessing on bare `"minor"`.
