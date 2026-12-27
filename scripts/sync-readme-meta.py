#!/usr/bin/env python3
"""Synchronize release version and artifact sizes in README.md / README.zh-CN.md.

Uses explicit HTML comment anchors so release.py updates download links and
artifact sizes deterministically without brittle global regex replacements:
  <!-- pax:release-download:start -->...<!-- pax:release-download:end -->
  <!-- pax:release-size-cell:start -->...<!-- pax:release-size-cell:end -->
  <!-- pax:release-dmg-heading:start -->...<!-- pax:release-dmg-heading:end -->

Usage:
  python3 scripts/sync-readme-meta.py --version 2.3.0 --dmg-bytes 23183024 --app-bytes 79544751
  python3 scripts/sync-readme-meta.py --check
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAX_DOC_BYTES = 20_000
DEFAULT_PUBLIC_REPO = 'Moore-developers/pax-connect-app'


def fmt_mb(size_bytes: int) -> str:
    return f'{size_bytes / 1_000_000:.1f} MB'


def replace_anchor(text: str, name: str, replacement: str) -> tuple[str, bool]:
    pattern = re.compile(
        rf'(<!-- pax:{re.escape(name)}:start -->).*?(<!-- pax:{re.escape(name)}:end -->)',
        re.DOTALL,
    )
    if not pattern.search(text):
        raise ValueError(f'missing anchor <!-- pax:{name}:start/end -->')
    updated = pattern.sub(rf'\1{replacement}\2', text, count=1)
    return updated, updated != text


def render_readme(
    text: str,
    *,
    lang: str,
    version: str,
    dmg_bytes: int,
    app_bytes: int,
    public_repo: str = DEFAULT_PUBLIC_REPO,
) -> str:
    dmg_mb = fmt_mb(dmg_bytes)
    app_mb = fmt_mb(app_bytes)
    url = f'https://github.com/{public_repo}/releases/download/v{version}/PaxConnect-{version}-arm64.dmg'

    if lang == 'zh':
        download_md = f'[**直接下载 DMG（v{version} · {dmg_mb}）**]({url})'
        size_cell = f'**{dmg_mb} DMG · {app_mb} `.app`**'
        dmg_heading = f'*（{dmg_mb}）*'
    else:
        download_md = f'[**Download DMG (v{version} · {dmg_mb})**]({url})'
        size_cell = f'**{dmg_mb} DMG · {app_mb} `.app`**'
        dmg_heading = f'*({dmg_mb})*'

    out = text
    out, _ = replace_anchor(out, 'release-download', download_md)
    out, _ = replace_anchor(out, 'release-size-cell', size_cell)
    out, _ = replace_anchor(out, 'release-dmg-heading', dmg_heading)
    return out


def sync_readmes(
    *,
    version: str,
    dmg_bytes: int,
    app_bytes: int,
    public_repo: str = DEFAULT_PUBLIC_REPO,
    check_only: bool = False,
) -> list[str]:
    targets = [('en', ROOT / 'README.md'), ('zh', ROOT / 'README.zh-CN.md')]
    drifted: list[str] = []
    for lang, path in targets:
        orig = path.read_text(encoding='utf-8')
        updated = render_readme(
            orig,
            lang=lang,
            version=version,
            dmg_bytes=dmg_bytes,
            app_bytes=app_bytes,
            public_repo=public_repo,
        )
        encoded = updated.encode('utf-8')
        if len(encoded) > MAX_DOC_BYTES:
            raise ValueError(f'{path.name} exceeds {MAX_DOC_BYTES} B after sync ({len(encoded)} B)')
        if updated != orig:
            drifted.append(path.name)
            if not check_only:
                path.write_text(updated, encoding='utf-8')
    return drifted


def latest_ledger_version() -> str:
    ledger = json.loads((ROOT / 'docs/release/release-notes.json').read_text(encoding='utf-8'))
    return str(ledger['releases'][0]['version'])


def detect_visual_review_reminder(version_plan: dict | None) -> list[str]:
    """Return a non-blocking reminder when a MINOR release includes UI-layer commits."""
    import subprocess
    if not version_plan or version_plan.get('bump') != 'minor':
        return []
    base = version_plan.get('anchorCommit') or version_plan.get('baseCommit') or ''
    if not base:
        return []
    res = subprocess.run(['git', 'diff', '--name-only', f'{base}..HEAD'], cwd=ROOT, capture_output=True, text=True)
    if res.returncode != 0:
        return []
    ui_touched = [
        p for p in res.stdout.splitlines()
        if p.startswith(('macos/Packages/Features/', 'macos/Packages/PaxUI/', 'macos/PaxConnect/'))
    ]
    if not ui_touched:
        return []
    return [
        f'MINOR release touches {len(ui_touched)} UI file(s); review docs/images/{{en,zh}}/*.webp before publishing.',
        'Re-capture via PAX_MODE=demo PAX_DEMO_CAPTURE_DIR=.scratch/demo-shots if visible screens changed.',
    ]


def publish_readme_metadata(
    *,
    version: str,
    dmg_bytes: int,
    app_bytes: int,
    public_repo: str,
    public_repo_dir: pathlib.Path,
    run_fn,
) -> list[str]:
    """Update README anchors after DMG build and push both private & public main branches."""
    from concurrent.futures import ThreadPoolExecutor
    import shutil
    if app_bytes <= 0:
        return []
    changed = sync_readmes(
        version=version, dmg_bytes=dmg_bytes, app_bytes=app_bytes, public_repo=public_repo
    )
    if not changed:
        return []
    run_fn(['git', 'add', *changed], capture=True)
    run_fn(['./scripts/commit.sh', f'docs(readme): sync v{version} release metadata'], capture=True)
    for fname in changed:
        shutil.copyfile(ROOT / fname, public_repo_dir / fname)
    run_fn(['git', 'add', *changed], cwd=public_repo_dir, capture=True)
    run_fn(['git', 'commit', '-m', f'docs(readme): sync v{version} release metadata'],
           cwd=public_repo_dir, capture=True)
    with ThreadPoolExecutor(max_workers=2) as pool:
        fp1 = pool.submit(run_fn, ['git', 'push', 'origin', 'main'], capture=True)
        fp2 = pool.submit(run_fn, ['git', 'push', 'origin', 'main'], cwd=public_repo_dir, capture=True)
        fp1.result()
        fp2.result()
    return changed


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='Sync release version & artifact sizes in README files.')
    parser.add_argument('--version', default='')
    parser.add_argument('--dmg-bytes', type=int, default=0)
    parser.add_argument('--app-bytes', type=int, default=0)
    parser.add_argument('--public-repo', default=DEFAULT_PUBLIC_REPO)
    parser.add_argument('--check', action='store_true', help='Verify README download anchor matches latest ledger version')
    args = parser.parse_args(argv)

    if args.check:
        expected_ver = args.version or latest_ledger_version()
        problems: list[str] = []
        for name in ('README.md', 'README.zh-CN.md'):
            txt = (ROOT / name).read_text(encoding='utf-8')
            m = re.search(
                r'<!-- pax:release-download:start -->(.*?)<!-- pax:release-download:end -->',
                txt,
                re.DOTALL,
            )
            if not m:
                problems.append(f'{name}: missing release-download anchor')
            elif f'v{expected_ver}' not in m.group(1):
                problems.append(f'{name}: anchor does not reference v{expected_ver} ({m.group(1).strip()})')
        if problems:
            for p in problems:
                print(f'sync-readme-meta: {p}', file=sys.stderr)
            return 1
        print(f'sync-readme-meta: OK (README.md & README.zh-CN.md aligned with v{expected_ver})')
        return 0

    if not args.version or args.dmg_bytes <= 0 or args.app_bytes <= 0:
        parser.error('--version, --dmg-bytes, and --app-bytes are required unless --check is set')
    changed = sync_readmes(
        version=args.version,
        dmg_bytes=args.dmg_bytes,
        app_bytes=args.app_bytes,
        public_repo=args.public_repo,
    )
    if changed:
        print(f'sync-readme-meta: updated {", ".join(changed)} -> v{args.version} ({fmt_mb(args.dmg_bytes)} DMG / {fmt_mb(args.app_bytes)} .app)')
    else:
        print(f'sync-readme-meta: already up to date (v{args.version})')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
