# Claude Code entry (Touchstone source repo)

This repo develops Touchstone and dogfoods it on itself; the methodology lives
under `.touchstone/methodology/`.

Before any skill / methodology / Touchstone / consult / review-loop /
external-review work, read `.touchstone/methodology/TOUCHSTONE.md` (the lean
runtime-neutral core) and `.touchstone/methodology/references/runtime-claude.md`
(plus `references/runtime-t3.md` when running inside T3 Code, and
`references/review-lenses.md` before assembling any review prompt). Keep this
entry file as an on-demand pointer rather than eager-importing the full
methodology.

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
