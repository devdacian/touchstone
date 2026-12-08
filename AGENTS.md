# Agent entry (Touchstone source repo — Codex / Antigravity `agy` / T3 Code / OpenCode)

This repo develops Touchstone and dogfoods it on itself; the methodology lives
under `.touchstone/methodology/`. Keep this file under 20 KB so every runtime
auto-loads it in full (Antigravity caps per-rule auto-load at 24 KB); never
`@`-include `TOUCHSTONE.md` directly.

Before any skill / methodology / Touchstone / consult / review-loop /
external-review work, FIRST read `.touchstone/methodology/TOUCHSTONE.md` and
the active runtime module under `.touchstone/methodology/references/`:
- Codex CLI (or invoking `external-review-claude.sh`) → `references/runtime-codex.md`
- Antigravity (`agy`) or invoking `external-review-agy.sh` → `references/runtime-agy.md`
- Claude Code (or invoking `external-review-codex.sh`) → `references/runtime-claude.md`
- T3 Code (native dual-mode overlay) → `references/runtime-t3.md` + active provider module

Read `references/review-lenses.md` before assembling any review prompt and
`references/recovery-and-checkpoints.md` before long/backgrounded runs, resume,
or artifact cleanup.

This repo's own dogfood tests live in `tests/` (outside `.touchstone/methodology/`,
so they are never vendored into hosts). Run and keep the full suite green
whenever you change `.touchstone/methodology/` or `install.sh`:

```sh
bash tests/run-all.sh
```

Individual test scripts:
- `tests/external-review/test-validator.sh`
- `tests/external-review/test-classifier.sh`
- `tests/external-review/test-forward-wrapper-argv.sh`
- `tests/external-review/test-reverse-wrapper-argv.sh`
- `tests/external-review/test-agy-wrapper.sh`
- `tests/test-install-output.sh`
- `tests/test-doc-links.sh`
