#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

python3 -I -B - "$ROOT_DIR" <<'PY'
"""Source-only doc link, section-anchor, stale-filename, size, and bytecode check."""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1]).resolve()
METHODOLOGY = ROOT / ".touchstone" / "methodology"

DOC_FILES = sorted(
    [
        ROOT / "README.md",
        ROOT / "CLAUDE.md",
        ROOT / "AGENTS.md",
        *METHODOLOGY.rglob("*.md"),
    ]
)

ALL_BAN_TARGETS = sorted(
    [
        ROOT / "README.md",
        ROOT / "CLAUDE.md",
        ROOT / "AGENTS.md",
        *(p for p in METHODOLOGY.rglob("*") if p.is_file()),
    ]
)

REMOVED_NAMES = (
    "TOUCHSTONE-claude.md",
    "external-review-reverse.md",
    "session-retention.md",
)

EXT_RE = re.compile(r"\.(md|sh|py|json|toml)$")
BACKTICK_RE = re.compile(r"`([^`\n]+)`")
MD_LINK_RE = re.compile(r"\[[^\]]+\]\(([^)#\s]+)?(#[^)\s]+)?\)")
SECTION_CITE_RE = re.compile(r"`?([A-Za-z0-9_./-]+\.md)`?\s*§\s*([^`\n);,]+)")
HEADING_RE = re.compile(r"^#+\s+(.+?)\s*$")
BOLD_LEADER_RE = re.compile(r"^\s*(?:[-*]\s+)?\*\*([^*\n]+?)(?::\*\*|\*\*:|\*\*)")

EXEMPT_PATH_PREFIXES = (
    "path/to/",
    "/path/to/",
    "/abs/path/",
    "/tmp/",
    "~/.codex/",
    "~/.claude/",
    "~/.gemini/",
    ".claude/",
    ".touchstone/plans/",
    ".touchstone/logs/",
    ".touchstone/ext-review/",
    ".touchstone/.session-state.md",
    ".touchstone/.open-dilemmas.md",
    ".touchstone/.consult-evidence.md",
    "plans/",
    "logs/",
    "ext-review/",
    "touchstone-local.md",
    "SKILL.md",
    "STATE.md",
    "review-state.md",
    ".session-state.md",
    ".open-dilemmas.md",
    ".consult-evidence.md",
    "settings.local.json",
    "settings.json",
    "config.toml",
    "default.rules",
    "GEMINI.md",
)

errors: list[str] = []


def strip_fences(lines: list[str]) -> list[tuple[int, str]]:
    out: list[tuple[int, str]] = []
    in_fence = False
    for idx, line in enumerate(lines, start=1):
        stripped = line.lstrip()
        if stripped.startswith("```"):
            in_fence = not in_fence
            continue
        if not in_fence:
            out.append((idx, line))
    return out


def slugify(heading: str) -> str:
    text = re.sub(r"[`*_]", "", heading).strip().lower()
    text = re.sub(r"[^\w\s-]", "", text)
    text = re.sub(r"\s+", "-", text)
    return text


def normalize_anchor(text: str) -> str:
    text = re.sub(r"[`*_\"']", "", text).strip().lower()
    text = re.sub(r"\s+", " ", text)
    return text


def resolve_path(token: str, src_file: Path) -> Path | None:
    clean = token.strip()
    while clean.startswith("./"):
        clean = clean[2:]
    if not clean or "<" in clean or ">" in clean or "*" in clean or " " in clean:
        return None
    candidates = [
        ROOT / clean,
        src_file.parent / clean,
        METHODOLOGY / clean,
        METHODOLOGY / "scripts" / "external-review" / clean,
    ]
    for cand in candidates:
        if cand.exists():
            return cand
    return None


def is_exempt_token(token: str) -> bool:
    t = token.strip()
    if not t or " " in t or "<" in t or ">" in t or "*" in t or "://" in t:
        return True
    if t.startswith(("-", "@", "$", "!")):
        return True
    for pref in EXEMPT_PATH_PREFIXES:
        if t == pref or t.startswith(pref):
            return True
    return False


# Collect headings & bold-leaders per markdown file for anchor resolution.
file_anchors: dict[Path, tuple[set[str], set[str]]] = {}
for md_file in DOC_FILES:
    if not md_file.exists():
        errors.append(f"missing expected doc file: {md_file}")
        continue
    raw_lines = md_file.read_text(encoding="utf-8").splitlines()
    slugs: set[str] = set()
    titles: set[str] = set()
    for _, line in strip_fences(raw_lines):
        hm = HEADING_RE.match(line)
        if hm:
            title = hm.group(1)
            slugs.add(slugify(title))
            norm = normalize_anchor(title)
            titles.add(norm)
            for sep in (" — ", " (", " - "):
                if sep in title:
                    titles.add(normalize_anchor(title.split(sep, 1)[0]))
        bm = BOLD_LEADER_RE.match(line)
        if bm:
            titles.add(normalize_anchor(bm.group(1)))
    file_anchors[md_file.resolve()] = (slugs, titles)

# 1. Link, backticked-path, and section-anchor scan (fence-aware)
for md_file in DOC_FILES:
    if not md_file.exists():
        continue
    rel = md_file.relative_to(ROOT)
    lines = md_file.read_text(encoding="utf-8").splitlines()
    for lineno, line in strip_fences(lines):
        # Markdown links [label](target#fragment)
        for target, frag in MD_LINK_RE.findall(line):
            if target and ("://" in target or target.startswith("mailto:")):
                continue
            target_path = md_file.resolve() if not target else resolve_path(target, md_file)
            if target and target_path is None:
                errors.append(f"{rel}:{lineno}: broken markdown link target {target!r}")
                continue
            if frag and target_path is not None and target_path.resolve() in file_anchors:
                want_slug = frag.lstrip("#").lower()
                slugs, _ = file_anchors[target_path.resolve()]
                if want_slug not in slugs:
                    errors.append(
                        f"{rel}:{lineno}: broken markdown anchor {frag!r} in {target_path.relative_to(ROOT)}"
                    )

        # Backticked relative paths with extensions
        for tok in BACKTICK_RE.findall(line):
            if not EXT_RE.search(tok):
                continue
            if is_exempt_token(tok):
                continue
            if resolve_path(tok, md_file) is None:
                errors.append(f"{rel}:{lineno}: unresolved path citation `{tok}`")

        # `file.md § Heading` section citations
        for cited_file, anchor in SECTION_CITE_RE.findall(line):
            if is_exempt_token(cited_file):
                continue
            target_path = resolve_path(cited_file, md_file)
            if target_path is None:
                errors.append(f"{rel}:{lineno}: unresolved section-cite target {cited_file!r}")
                continue
            key = target_path.resolve()
            if key not in file_anchors:
                continue
            _, titles = file_anchors[key]
            want = normalize_anchor(anchor.rstrip("."))
            if not any(want == t or want.startswith(t + " ") or t.startswith(want) for t in titles):
                errors.append(
                    f"{rel}:{lineno}: unresolved section anchor {anchor!r} in {target_path.relative_to(ROOT)}"
                )

# 2. Removed-filename ban across README, CLAUDE, AGENTS, and ALL methodology files
for target_file in ALL_BAN_TARGETS:
    if not target_file.exists():
        continue
    rel = target_file.relative_to(ROOT)
    text = target_file.read_text(encoding="utf-8", errors="replace")
    for banned in REMOVED_NAMES:
        if banned in text:
            errors.append(f"{rel}: contains removed legacy filename {banned!r}")

# 3. Size caps (protect Antigravity 24 KB per-rule cap and lean entry files)
size_caps = {
    ROOT / "AGENTS.md": 20_000,
    ROOT / "CLAUDE.md": 20_000,
    METHODOLOGY / "TOUCHSTONE.md": 24_000,
}
for path, cap in size_caps.items():
    actual = path.stat().st_size
    if actual >= cap:
        errors.append(f"{path.relative_to(ROOT)}: size {actual}B exceeds cap {cap}B")

# 4. Zero __pycache__ or *.pyc under .touchstone/methodology/
for bad in list(METHODOLOGY.rglob("__pycache__")) + list(METHODOLOGY.rglob("*.pyc")):
    errors.append(f"bytecode artifact inside vendored methodology: {bad.relative_to(ROOT)}")

if errors:
    for err in errors:
        print(f"test-doc-links: {err}", file=sys.stderr)
    sys.exit(1)

print("test-doc-links: ok")
PY
