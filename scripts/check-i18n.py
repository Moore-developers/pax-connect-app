#!/usr/bin/env python3
"""Audit Pax Connect localization packs and Swift hardcoded CJK strings.

Usage:
  scripts/check-i18n.py [--packs-only] [--changed] [--strict-files FILE...]
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
PACKS_ROOT = ROOT / 'macos/Packages/PaxCore/Sources/PaxCore/Resources/LanguagePacks'
SWIFT_ROOTS = [
    ROOT / 'macos/PaxConnect',
    ROOT / 'macos/Packages/Features/Sources',
    ROOT / 'macos/Packages/PaxCore/Sources',
    ROOT / 'macos/Packages/PaxUI/Sources',
    ROOT / 'macos/Packages/PaxClient/Sources',
]
CJK_RE = re.compile(r'[\u4e00-\u9fff]')
STR_LIT_RE = re.compile(r'"([^"\\]*(?:\\.[^"\\]*)*)"')
PLACEHOLDER_RE = re.compile(r'\{([a-zA-Z0-9_]+)\}')
DEMO_SKIP_TOKENS = ('Demo', 'Fixture', 'Preview', 'ComponentGallery')


def flatten_values(val):
    if isinstance(val, str):
        return [val]
    if isinstance(val, dict):
        return [str(v) for v in val.values()]
    return [str(val)]


def check_packs() -> list[str]:
    errors = []
    zh_dir = PACKS_ROOT / 'zh-Hans'
    en_dir = PACKS_ROOT / 'en'
    zh_keys, en_keys = {}, {}
    for p in sorted(zh_dir.glob('*.paxlang')):
        data = json.loads(p.read_text(encoding='utf-8'))
        for k, v in data.get('messages', {}).items():
            zh_keys[k] = (p.name, v)
    for p in sorted(en_dir.glob('*.paxlang')):
        data = json.loads(p.read_text(encoding='utf-8'))
        for k, v in data.get('messages', {}).items():
            en_keys[k] = (p.name, v)
            for s in flatten_values(v):
                if CJK_RE.search(s):
                    errors.append(f'en/{p.name} key "{k}" contains CJK: {s}')
    for k in sorted(set(zh_keys) - set(en_keys)):
        errors.append(f'missing in en pack: "{k}" (present in zh-Hans/{zh_keys[k][0]})')
    for k in sorted(set(en_keys) - set(zh_keys)):
        errors.append(f'missing in zh-Hans pack: "{k}" (present in en/{en_keys[k][0]})')
    for k in sorted(set(zh_keys) & set(en_keys)):
        zv = zh_keys[k][1]
        ev = en_keys[k][1]
        if isinstance(zv, str) and isinstance(ev, str):
            zp = set(PLACEHOLDER_RE.findall(zv))
            ep = set(PLACEHOLDER_RE.findall(ev))
            if zp != ep:
                errors.append(f'placeholder mismatch for "{k}": zh={sorted(zp)} en={sorted(ep)}')
    return errors


def scan_swift_file(path: Path) -> list[tuple[int, str]]:
    hits = []
    in_block = False
    for idx, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
        st = line.strip()
        if in_block:
            if '*/' in st:
                in_block = False
            continue
        if st.startswith('/*'):
            if '*/' not in st:
                in_block = True
            continue
        if st.startswith('//'):
            continue
        code = re.sub(r'//.*$', '', line)
        if any(x in code for x in ('fatalError(', 'preconditionFailure(', 'assertionFailure(', 'Logger(', 'NSLog(')):
            continue
        for m in STR_LIT_RE.finditer(code):
            val = m.group(1)
            if CJK_RE.search(val):
                hits.append((idx, val))
    return hits


def changed_swift_files() -> list[Path]:
    out = subprocess.check_output(['git', 'status', '--porcelain'], cwd=ROOT, text=True)
    files = []
    for line in out.splitlines():
        if not line.strip():
            continue
        rel = line[3:].strip().split(' -> ')[-1]
        p = (ROOT / rel).resolve()
        if p.suffix == '.swift' and p.is_file() and any(p.is_relative_to(r) for r in SWIFT_ROOTS):
            if not any(tok in p.name for tok in DEMO_SKIP_TOKENS):
                files.append(p)
    return files


def main() -> int:
    parser = argparse.ArgumentParser(description='Pax Connect i18n audit & gate')
    parser.add_argument('--packs-only', action='store_true', help='Only validate .paxlang packs')
    parser.add_argument('--changed', action='store_true', help='Scan git-modified Swift files for hardcoded CJK')
    parser.add_argument('--strict-files', nargs='*', default=[], help='Fail if these Swift files contain hardcoded CJK')
    parser.add_argument('--summary', action='store_true', help='Print full production Swift hardcoded CJK summary')
    args = parser.parse_args()

    pack_errors = check_packs()
    if pack_errors:
        print(f'check-i18n: {len(pack_errors)} language pack issue(s):', file=sys.stderr)
        for e in pack_errors[:40]:
            print(f'  - {e}', file=sys.stderr)
        return 1

    if args.packs_only:
        print('check-i18n: language packs OK')
        return 0

    strict_targets = [Path(f).resolve() for f in args.strict_files]
    if args.changed:
        strict_targets.extend(changed_swift_files())

    if strict_targets:
        bad = []
        for p in sorted(set(strict_targets)):
            hits = scan_swift_file(p)
            if hits:
                bad.append((p, hits))
        if bad:
            print(f'check-i18n: {len(bad)} strict Swift file(s) contain hardcoded CJK:', file=sys.stderr)
            for p, hits in bad:
                rel = p.relative_to(ROOT)
                sample = ', '.join(f'L{i}:"{v[:24]}"' for i, v in hits[:5])
                print(f'  - {rel} ({len(hits)}): {sample}', file=sys.stderr)
            return 1
        print(f'check-i18n: OK (packs + {len(set(strict_targets))} strict Swift file(s))')
        return 0

    if args.summary:
        total_files = 0
        total_hits = 0
        for root in SWIFT_ROOTS:
            for p in sorted(root.rglob('*.swift')):
                if any(tok in p.name for tok in DEMO_SKIP_TOKENS):
                    continue
                hits = scan_swift_file(p)
                if hits:
                    total_files += 1
                    total_hits += len(hits)
        print(f'check-i18n: packs OK; production Swift files with CJK literals: {total_files} ({total_hits} strings)')
        return 0

    print('check-i18n: language packs OK')
    return 0


if __name__ == '__main__':
    sys.exit(main())
