#!/usr/bin/env python3
"""Stateless helpers and external adapters for scripts/release.py."""
from __future__ import annotations

import base64
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import tarfile
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class ReleaseError(RuntimeError):
    """Fail-closed release error."""


def run(cmd: list[str], *, cwd: Path = ROOT, env: dict[str, str] | None = None,
        capture: bool = False) -> str:
    merged_env = {**os.environ, **(env or {})}
    if capture:
        res = subprocess.run(cmd, cwd=cwd, env=merged_env, text=True,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if res.returncode != 0:
            raise ReleaseError(f'command failed ({res.returncode}): {" ".join(cmd)}\n{res.stderr.strip()}')
        return res.stdout.strip()
    res = subprocess.run(cmd, cwd=cwd, env=merged_env)
    if res.returncode != 0:
        raise ReleaseError(f'command failed ({res.returncode}): {" ".join(cmd)}')
    return ''


def parse_allowlist(path: Path = ROOT / 'scripts' / 'public-allowlist.txt') -> list[str]:
    paths: list[str] = []
    for raw in path.read_text(encoding='utf-8').splitlines():
        line = raw.strip()
        if line and not line.startswith('#'):
            paths.append(line)
    if not paths:
        raise ReleaseError(f'empty allowlist: {path}')
    return paths


def tar_tree_manifest(tar_bytes: bytes) -> dict[str, str]:
    """Return {normalized_path: sha256_hex} for every regular file/symlink in a tar archive."""
    manifest: dict[str, str] = {}
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode='r:*') as tf:
        for member in tf.getmembers():
            name = member.name.lstrip('./')
            if not name or member.isdir() or name == 'pax_global_header':
                continue
            if member.issym():
                manifest[name] = 'symlink:' + member.linkname
            elif member.isfile():
                extracted = tf.extractfile(member)
                if extracted is None:
                    raise ReleaseError(f'unable to read tar member: {name}')
                manifest[name] = hashlib.sha256(extracted.read()).hexdigest()
    return manifest


def combined_tree_hash(manifest: dict[str, str]) -> str:
    h = hashlib.sha256()
    for path in sorted(manifest):
        h.update(f'{path}\0{manifest[path]}\n'.encode('utf-8'))
    return h.hexdigest()


def git_archive_bytes(repo: Path, ref: str, paths: list[str] | None = None) -> bytes:
    cmd = ['git', 'archive', '--format=tar', ref]
    if paths:
        cmd.extend(['--', *paths])
    res = subprocess.run(cmd, cwd=repo, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if res.returncode != 0:
        raise ReleaseError(f'git archive failed in {repo}: {res.stderr.decode("utf-8", "replace").strip()}')
    return res.stdout


def load_release_ledger(path: Path = ROOT / 'docs/release/release-notes.json') -> list[dict]:
    if not path.is_file():
        return []
    data = json.loads(path.read_text(encoding='utf-8'))
    return list(data.get('releases') or [])


def render_bilingual_github_notes(entry: dict, *, public_repo: str, kernel_version: str = 'v1.14.8') -> str:
    """Render formal + plain-language bilingual (English + 简体中文) GitHub Release notes."""
    version = entry['version']
    en = entry.get('en') or {}
    zh = entry.get('zh') or {}
    lines = [f"## What's New in Pax Connect v{version}", '']
    if en.get('headline'):
        lines.extend([f"> {en['headline']}", ''])
    for item in en.get('highlights') or []:
        lines.append(f"- **{item['title']}**: {item['detail']}")
    lines.extend([
        '',
        '---',
        '',
        '## 本次更新（简体中文）',
        '',
    ])
    if zh.get('headline'):
        lines.extend([f"> {zh['headline']}", ''])
    for item in zh.get('highlights') or []:
        lines.append(f"- **{item['title']}**：{item['detail']}")
    lines.extend([
        '',
        '---',
        '',
        f'macOS 15.0+ · Apple Silicon · Built-in sing-box {kernel_version} · '
        f'[Source Code](https://github.com/{public_repo}/tree/v{version}) · '
        f'[Report Issue](https://github.com/{public_repo}/issues)',
        '',
        'Upgrade via in-app auto-update, `brew upgrade --cask moore-developers/tap/pax-connect`, '
        'or drag the new app into `/Applications`. Existing routes, rules, and local data are preserved.',
        '',
    ])
    return '\n'.join(lines)


def render_web_release_history_ts(releases: list[dict]) -> str:
    """Generate ../web/pax-connect/src/lib/release-history.ts from release-notes.json."""
    payload = json.dumps(releases, ensure_ascii=False, indent=2)
    return (
        '/** Auto-synced from pax-connect/docs/release/release-notes.json during release. */\n'
        'export interface ReleaseHighlight {\n'
        '  readonly title: string;\n'
        '  readonly detail: string;\n'
        '}\n\n'
        'export interface ReleaseLocaleNotes {\n'
        '  readonly headline: string;\n'
        '  readonly highlights: readonly ReleaseHighlight[];\n'
        '}\n\n'
        'export interface ReleaseHistoryEntry {\n'
        '  readonly version: string;\n'
        '  readonly date: string;\n'
        '  readonly zh: ReleaseLocaleNotes;\n'
        '  readonly en: ReleaseLocaleNotes;\n'
        '}\n\n'
        f'export const releaseHistory: readonly ReleaseHistoryEntry[] = {payload} as const;\n'
    )


def render_release_ts(content: str, *, version: str, build: int, size_bytes: int, sha256: str) -> str:
    """Update publishedRelease fields in ../web/pax-connect/src/lib/release.ts."""
    replacements = [
        (r"(version:\s*')[^']+(')", rf'\g<1>{version}\g<2>'),
        (r'(build:\s*)\d+', rf'\g<1>{build}'),
        (r'(bytes:\s*)[\d_]+', rf'\g<1>{size_bytes:_}'),
        (r"(sha256:\s*')[0-9a-fA-F]{64}(')", rf'\g<1>{sha256}\g<2>'),
    ]
    updated = content
    for pattern, repl in replacements:
        updated, count = re.subn(pattern, repl, updated, count=1)
        if count != 1:
            raise ReleaseError(f'failed to update release.ts pattern: {pattern}')
    return updated


def render_homebrew_cask(content: str, *, version: str, sha256: str) -> str:
    """Update version and sha256 in Casks/pax-connect.rb without altering other fields."""
    updated, c1 = re.subn(r'(version\s+")[^"]+(")', rf'\g<1>{version}\g<2>', content, count=1)
    updated, c2 = re.subn(r'(sha256\s+")[0-9a-fA-F]{64}(")', rf'\g<1>{sha256}\g<2>', updated, count=1)
    if c1 != 1 or c2 != 1:
        raise ReleaseError('failed to update version/sha256 in Homebrew Cask')
    return updated


def stream_verify_url(url: str, expected_bytes: int, expected_sha256: str,
                      *, retries: int = 3, timeout: float = 60.0) -> tuple[int, str]:
    """Stream-download a public URL directly into SHA-256 (zero disk writes) and assert exact match."""
    last_err: Exception | None = None
    for attempt in range(1, retries + 1):
        try:
            proc = subprocess.Popen(
                ['curl', '-fsSL', '--max-time', str(int(timeout)), url],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            hasher = hashlib.sha256()
            total = 0
            assert proc.stdout is not None
            for chunk in iter(lambda: proc.stdout.read(256 * 1024), b''):
                total += len(chunk)
                hasher.update(chunk)
            _, err = proc.communicate()
            if proc.returncode != 0:
                raise ReleaseError(f'curl failed ({proc.returncode}): {err.decode("utf-8", "replace").strip()}')
            digest = hasher.hexdigest()
            if total != expected_bytes or digest != expected_sha256:
                raise ReleaseError(
                    f'public DMG mismatch: got {total} bytes / {digest}, '
                    f'expected {expected_bytes} bytes / {expected_sha256}'
                )
            return total, digest
        except Exception as exc:  # noqa: BLE001
            last_err = exc
            if attempt < retries:
                time.sleep(attempt)
    raise ReleaseError(f'public URL verification failed after {retries} attempts: {last_err}')


def sync_public_snapshot(public_dir: Path, public_remote: str, version: str,
                         allowlist: list[str]) -> tuple[str, str]:
    """Sync allowlisted private HEAD into public repo cache, commit P, and prove Tree-Hash equality."""
    private_tar = git_archive_bytes(ROOT, 'HEAD', allowlist)
    private_manifest = tar_tree_manifest(private_tar)
    private_tree_hash = combined_tree_hash(private_manifest)

    if not (public_dir / '.git').is_dir():
        public_dir.parent.mkdir(parents=True, exist_ok=True)
        run(['git', 'clone', '--depth=1', public_remote, str(public_dir)], capture=True)
    else:
        run(['git', 'fetch', '--depth=1', 'origin', 'main'], cwd=public_dir, capture=True)
        run(['git', 'reset', '--hard', 'origin/main'], cwd=public_dir, capture=True)
        run(['git', 'clean', '-fdx'], cwd=public_dir, capture=True)

    for child in list(public_dir.iterdir()):
        if child.name == '.git':
            continue
        if child.is_dir() and not child.is_symlink():
            shutil.rmtree(child)
        else:
            child.unlink()
    with tarfile.open(fileobj=io.BytesIO(private_tar), mode='r:*') as tf:
        tf.extractall(public_dir, filter='data')

    run(['git', 'add', '-A'], cwd=public_dir, capture=True)
    if run(['git', 'status', '--porcelain'], cwd=public_dir, capture=True):
        run(['git', 'commit', '-m', f'chore(release): sync public source for v{version}'],
            cwd=public_dir, capture=True)

    public_commit = run(['git', 'rev-parse', 'HEAD'], cwd=public_dir, capture=True)
    public_manifest = tar_tree_manifest(git_archive_bytes(public_dir, public_commit))
    public_tree_hash = combined_tree_hash(public_manifest)

    if private_manifest != public_manifest or private_tree_hash != public_tree_hash:
        only_priv = sorted(set(private_manifest) - set(public_manifest))[:5]
        only_pub = sorted(set(public_manifest) - set(private_manifest))[:5]
        raise ReleaseError(
            f'Tree-Hash mismatch between private HEAD and public {public_commit}! '
            f'only_private={only_priv} only_public={only_pub}'
        )
    return public_commit, public_tree_hash


def parse_current_release_version(notes_path: Path = ROOT / 'docs/release/RELEASE-NOTES.zh-CN.md') -> str:
    """Extract current X.Y.Z version from the heading of RELEASE-NOTES.zh-CN.md."""
    text = notes_path.read_text(encoding='utf-8')
    m = re.search(r'^#\s+Pax Connect\s+(\d+\.\d+\.\d+)\b', text, re.MULTILINE)
    if not m:
        raise ReleaseError(f'cannot parse current version from {notes_path}')
    return m.group(1)


def compute_next_version(current_version: str, commits: list[tuple[str, str, str]]) -> dict:
    """Determine next SemVer 2.0 version from Conventional Commits since last release.

    commits: list of (short_sha, subject, body).
    """
    m = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)', current_version)
    if not m:
        raise ReleaseError(f'invalid current version: {current_version}')
    major, minor, patch = (int(x) for x in m.groups())

    breaking_reasons: list[str] = []
    minor_reasons: list[str] = []
    patch_reasons: list[str] = []

    for sha, subject, body in commits:
        subj = subject.strip()
        if re.match(r'^[a-z]+(\([^)]+\))?!:', subj) or 'BREAKING CHANGE:' in (body or ''):
            breaking_reasons.append(f'{sha} {subj}')
        elif re.match(r'^feat(\([^)]+\))?:', subj):
            minor_reasons.append(f'{sha} {subj}')
        elif subj:
            patch_reasons.append(f'{sha} {subj}')

    if breaking_reasons:
        return {
            'currentVersion': current_version,
            'nextVersion': f'{major + 1}.0.0',
            'bump': 'major',
            'requiresConfirmation': True,
            'commitCount': len(commits),
            'reasons': breaking_reasons,
        }
    if minor_reasons:
        return {
            'currentVersion': current_version,
            'nextVersion': f'{major}.{minor + 1}.0',
            'bump': 'minor',
            'requiresConfirmation': False,
            'commitCount': len(commits),
            'reasons': minor_reasons,
        }
    return {
        'currentVersion': current_version,
        'nextVersion': f'{major}.{minor}.{patch + 1}',
        'bump': 'patch',
        'requiresConfirmation': False,
        'commitCount': len(commits),
        'reasons': patch_reasons[:8],
    }


def detect_auto_version(repo: Path = ROOT) -> dict:
    """Inspect git history since the last RELEASE-NOTES.zh-CN.md update to compute next SemVer."""
    notes_rel = 'docs/release/RELEASE-NOTES.zh-CN.md'
    current = parse_current_release_version(repo / notes_rel)
    anchor = run(['git', 'log', '-n', '1', '--format=%H', '--', notes_rel], cwd=repo, capture=True)
    rev_range = f'{anchor}..HEAD' if anchor else 'HEAD'
    raw = run(['git', 'log', rev_range, '--format=%h%x1f%s%x1f%b%x1e'], cwd=repo, capture=True)
    commits: list[tuple[str, str, str]] = []
    for entry in raw.split('\x1e'):
        entry = entry.strip()
        if not entry:
            continue
        parts = entry.split('\x1f')
        sha = parts[0] if len(parts) > 0 else ''
        subj = parts[1] if len(parts) > 1 else ''
        body = parts[2] if len(parts) > 2 else ''
        commits.append((sha, subj, body))
    result = compute_next_version(current, commits)
    result['anchorCommit'] = anchor[:12] if anchor else ''
    return result


def update_homebrew_tap_api(tap_repo: str, version: str, sha256: str) -> str:
    """Atomically update Casks/pax-connect.rb via GitHub Contents API (zero local clone)."""
    endpoint = f'repos/{tap_repo}/contents/Casks/pax-connect.rb'
    meta = json.loads(run(['gh', 'api', endpoint], capture=True))
    current_text = base64.b64decode(meta['content']).decode('utf-8')
    updated_text = render_homebrew_cask(current_text, version=version, sha256=sha256)
    if updated_text == current_text:
        return meta['sha']
    encoded = base64.b64encode(updated_text.encode('utf-8')).decode('ascii')
    resp = json.loads(run([
        'gh', 'api', '-X', 'PUT', endpoint,
        '-f', f'message=chore(cask): bump pax-connect to {version}',
        '-f', f'content={encoded}',
        '-f', f'sha={meta["sha"]}',
    ], capture=True))
    return resp['commit']['sha']


def populate_stage_docs(stage: Path, out_dir: Path) -> None:
    """Copy install guide, single-source release notes, licenses, and manifest into DMG stage."""
    docs_dir = stage / '说明与许可'
    docs_dir.mkdir()
    shutil.copyfile(ROOT / 'docs/release/INSTALL.zh-CN.html', stage / '安装与首次打开.html')
    shutil.copyfile(ROOT / 'docs/release/RELEASE-NOTES.zh-CN.md', docs_dir / '版本说明.md')
    run(['cp', '-cR', str(out_dir / 'licenses'), str(docs_dir / '第三方许可')])
    shutil.copyfile(out_dir / 'manifest.json', docs_dir / 'manifest.json')
    pax_lic = docs_dir / 'Pax 许可'
    pax_lic.mkdir()
    shutil.copyfile(ROOT / 'LICENSE', pax_lic / 'GPL-3.0.txt')
    shutil.copyfile(ROOT / 'api/LICENSE', pax_lic / 'API-MIT.txt')
    shutil.copyfile(ROOT / 'TRADEMARKS.md', pax_lic / 'TRADEMARKS.md')


def write_checksums(out_dir: Path, names: list[str]) -> None:
    """Write SHA256SUMS.txt covering the sorted release artifact list."""
    sums = [f'{hashlib.sha256((out_dir / name).read_bytes()).hexdigest()}  {name}' for name in names]
    (out_dir / 'SHA256SUMS.txt').write_text('\n'.join(sums) + '\n', encoding='utf-8')
