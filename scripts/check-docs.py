#!/usr/bin/env python3
"""Documentation hygiene gate for Pax Connect.

Checks:
  1. Zero broken relative Markdown links across living docs.
  2. Zero public-to-private link leaks inside scripts/public-allowlist.txt docs.
  3. Zero deprecated architecture/process terms in living docs (excluding historical changelog).
  4. Every Markdown file strictly <= 20,000 bytes.
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAX_DOC_BYTES = 20_000
SKIP_DIRS = {'.git', 'node_modules', 'build', '.build', '.tools', '.agents', '.scratch'}
LINK_RE = re.compile(r'\[([^\]]+)\]\(([^)]+)\)')

DEPRECATED_TERMS = ('pax-connectd', 'pax-core', 'build_and_run.sh', 'PolyForm')
HISTORY_EXEMPT_FILES = {'docs/release/RELEASE-NOTES.zh-CN.md'}
HISTORY_LINE_MARKERS = ('Stage 1–4 合流', 'inprocCoreSession', 'archive/docs-')


def load_allowlist() -> list[str]:
    path = ROOT / 'scripts/public-allowlist.txt'
    return [
        line.strip()
        for line in path.read_text(encoding='utf-8').splitlines()
        if line.strip() and not line.strip().startswith('#')
    ]


def is_public(rel: str, allowlist: list[str]) -> bool:
    for pat in allowlist:
        if pat.endswith('/'):
            if rel.startswith(pat) or rel == pat.rstrip('/'):
                return True
        elif rel == pat:
            return True
    return False


def iter_markdown_files() -> list[pathlib.Path]:
    return sorted(
        p for p in ROOT.rglob('*.md')
        if not any(part in SKIP_DIRS for part in p.relative_to(ROOT).parts)
    )


def main() -> int:
    allowlist = load_allowlist()
    files = iter_markdown_files()
    errors: list[str] = []

    for p in files:
        rel = p.relative_to(ROOT).as_posix()
        pub = is_public(rel, allowlist)
        size = p.stat().st_size
        if size > MAX_DOC_BYTES:
            errors.append(f'[size] {rel}: {size} B > {MAX_DOC_BYTES} B')

        text = p.read_text(encoding='utf-8', errors='replace')
        for lineno, line in enumerate(text.splitlines(), 1):
            for match in LINK_RE.finditer(line):
                target = match.group(2).strip()
                if not target or target.startswith(('http://', 'https://', 'mailto:', '#')):
                    continue
                target_path = target.split('#', 1)[0]
                if not target_path:
                    continue
                resolved = (p.parent / target_path).resolve()
                if not resolved.exists():
                    errors.append(f'[dead-link] {rel}:{lineno} -> {target}')
                    continue
                if pub:
                    try:
                        trel = resolved.relative_to(ROOT).as_posix()
                    except ValueError:
                        errors.append(f'[public-leak] {rel}:{lineno} -> {target} (outside repo)')
                        continue
                    if not is_public(trel, allowlist):
                        errors.append(f'[public-leak] {rel}:{lineno} -> {target} (not in public-allowlist.txt)')

            if rel not in HISTORY_EXEMPT_FILES and not any(m in line for m in HISTORY_LINE_MARKERS):
                for term in DEPRECATED_TERMS:
                    if term in line:
                        errors.append(f'[deprecated-term] {rel}:{lineno} contains "{term}"')

    if errors:
        print(f'check-docs: FAILED ({len(errors)} issue(s) across {len(files)} markdown files):', file=sys.stderr)
        for err in errors:
            print(f'  {err}', file=sys.stderr)
        return 1

    print(f'check-docs: OK ({len(files)} markdown files: 0 dead links, 0 public leaks, 0 deprecated terms, all <= {MAX_DOC_BYTES} B)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
