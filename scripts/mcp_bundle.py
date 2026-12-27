#!/usr/bin/env python3
"""Build Pax Connect MCPB (.mcpb) desktop extension bundle and Official MCP Registry server.json."""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_PUBLIC_REPO = 'Moore-developers/pax-connect-app'
REGISTRY_SCHEMA = 'https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json'
SERVER_NAME = 'io.github.Moore-developers/pax-connect'
SERVER_TITLE = 'Pax Connect'
SERVER_DESC = 'Native macOS proxy diagnostics, per-app route control & local AI CLI usage tracking (10 core tools).'
WEBSITE_URL = 'https://paxproxy.org/en/mcp/'
ICON_URL = 'https://paxproxy.org/assets/pax-icon.png'

CORE_TOOLS = [
    {'name': 'pax_status', 'description': 'Inspect Pax Connect daemon health, proxy state, active route, and TUN status.'},
    {'name': 'pax_diagnose', 'description': 'Run 1-click Mac vs. browser egress, DNS leak, WebRTC, and Claude 6-point diagnostics.'},
    {'name': 'pax_routes', 'description': 'List imported proxy routes, subscriptions, 2-hop chains, and latency measurements.'},
    {'name': 'pax_traffic', 'description': 'Inspect live and historical per-app/CLI connections and matched routing rules.'},
    {'name': 'pax_logs', 'description': 'Query structured Pax Connect daemon and routing diagnostic logs.'},
    {'name': 'pax_ai_usage', 'description': 'Read local token usage, cache ratios, and spend across Claude Code, Codex, DeepSeek, and Antigravity.'},
    {'name': 'pax_ai_sessions', 'description': 'Inspect individual local AI coding sessions, context growth, and compaction payback.'},
    {'name': 'pax_proxy_set', 'description': 'Enable or disable Pax Connect proxy takeover (requires control permission).'},
    {'name': 'pax_route_select', 'description': 'Switch the active outbound route or pinned chain (requires control permission).'},
    {'name': 'pax_routes_test', 'description': 'Run on-demand latency tests across imported routes (requires control permission).'},
]


def mcpb_filename(version: str) -> str:
    return f'PaxConnect-MCP-{version}-darwin-arm64.mcpb'


def build_manifest(version: str, *, include_icon: bool) -> dict:
    manifest: dict = {
        'manifest_version': '0.3',
        'name': 'pax-connect',
        'display_name': SERVER_TITLE,
        'version': version,
        'description': SERVER_DESC,
        'long_description': (
            'Local stdio MCP server for Pax Connect on Apple Silicon macOS (15.0+). '
            'Exposes 10 focused tools over a local UDS/SQLite read path for proxy diagnostics, '
            'per-app routing inspection, and 100% offline AI CLI token cost tracking. '
            'Requires PaxConnect.app installed on macOS.'
        ),
        'author': {'name': 'Moore', 'url': 'https://paxproxy.org/en/'},
        'repository': {'type': 'git', 'url': f'https://github.com/{DEFAULT_PUBLIC_REPO}'},
        'homepage': WEBSITE_URL,
        'documentation': WEBSITE_URL,
        'support': f'https://github.com/{DEFAULT_PUBLIC_REPO}/issues',
        'license': 'GPL-3.0',
        'keywords': ['macos', 'proxy', 'sing-box', 'diagnostics', 'claude-code', 'codex', 'ai-usage'],
        'compatibility': {'platforms': ['darwin']},
        'server': {
            'type': 'binary',
            'entry_point': 'bin/pax-mcp',
            'mcp_config': {
                'command': '${__dirname}/bin/pax-mcp',
                'args': ['--client-id', 'mcpb', '--allow', '${user_config.permissions}'],
            },
        },
        'tools': CORE_TOOLS,
        'user_config': {
            'permissions': {
                'type': 'string',
                'title': 'Permission Scopes',
                'description': 'Comma-separated scopes: "read" (default) or "read,control".',
                'default': 'read',
                'required': False,
            },
        },
    }
    if include_icon:
        manifest['icon'] = 'icon.png'
    return manifest


def build_mcpb(binary_path: Path, out_path: Path, *, version: str, icon_path: Path | None = None) -> tuple[int, str]:
    if not binary_path.is_file():
        raise FileNotFoundError(f'pax-mcp binary not found: {binary_path}')
    has_icon = icon_path is not None and icon_path.is_file()
    manifest_bytes = (json.dumps(build_manifest(version, include_icon=has_icon), indent=2) + '\n').encode('utf-8')
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fixed_ts = (2026, 1, 1, 0, 0, 0)
    with zipfile.ZipFile(out_path, 'w', compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        mi = zipfile.ZipInfo('manifest.json', date_time=fixed_ts)
        mi.compress_type = zipfile.ZIP_DEFLATED
        mi.external_attr = 0o100644 << 16
        zf.writestr(mi, manifest_bytes)
        bi = zipfile.ZipInfo('bin/pax-mcp', date_time=fixed_ts)
        bi.compress_type = zipfile.ZIP_DEFLATED
        bi.external_attr = 0o100755 << 16
        zf.writestr(bi, binary_path.read_bytes())
        if has_icon and icon_path is not None:
            ii = zipfile.ZipInfo('icon.png', date_time=fixed_ts)
            ii.compress_type = zipfile.ZIP_DEFLATED
            ii.external_attr = 0o100644 << 16
            zf.writestr(ii, icon_path.read_bytes())
    raw = out_path.read_bytes()
    return len(raw), hashlib.sha256(raw).hexdigest()


def render_server_json(*, version: str, public_repo: str, bundle_name: str, bundle_sha256: str) -> str:
    payload = {
        '$schema': REGISTRY_SCHEMA,
        'name': SERVER_NAME,
        'title': SERVER_TITLE,
        'description': SERVER_DESC,
        'websiteUrl': WEBSITE_URL,
        'icons': [{'src': ICON_URL, 'mimeType': 'image/png', 'sizes': ['256x256']}],
        'repository': {
            'url': f'https://github.com/{public_repo}',
            'source': 'github',
        },
        'version': version,
        'packages': [
            {
                'registryType': 'mcpb',
                'identifier': f'https://github.com/{public_repo}/releases/download/v{version}/{bundle_name}',
                'version': version,
                'fileSha256': bundle_sha256,
                'transport': {'type': 'stdio'},
            },
        ],
    }
    return json.dumps(payload, indent=2) + '\n'


def package_mcp_bundle(root: Path, out_dir: Path, version: str, public_repo: str) -> tuple[str, str]:
    name = mcpb_filename(version)
    icon = root / 'docs' / 'images' / 'icon.png'
    _, digest = build_mcpb(root / 'build' / 'pax-mcp', out_dir / name, version=version, icon_path=icon if icon.is_file() else None)
    server_text = render_server_json(version=version, public_repo=public_repo, bundle_name=name, bundle_sha256=digest)
    (out_dir / 'server.json').write_text(server_text, encoding='utf-8')
    (root / 'server.json').write_text(server_text, encoding='utf-8')
    return name, digest


def publish_mcp_registry_best_effort(server_json: Path) -> bool:
    if not shutil.which('mcp-publisher') or not server_json.is_file():
        return False
    res = subprocess.run(['mcp-publisher', 'publish', str(server_json)], capture_output=True, text=True)
    if res.returncode != 0:
        print(f'warn: mcp-publisher publish skipped/failed: {(res.stderr or res.stdout).strip()[:200]}', file=sys.stderr)
        return False
    return True


def main() -> int:
    ap = argparse.ArgumentParser(description='Package Pax Connect .mcpb bundle and Official MCP Registry server.json')
    ap.add_argument('--version', required=True)
    ap.add_argument('--binary', type=Path, default=ROOT / 'build' / 'pax-mcp')
    ap.add_argument('--icon', type=Path, default=ROOT / 'docs' / 'images' / 'icon.png')
    ap.add_argument('--out-dir', type=Path, required=True)
    ap.add_argument('--public-repo', default=DEFAULT_PUBLIC_REPO)
    ap.add_argument('--write-root-server-json', action='store_true')
    args = ap.parse_args()
    name = mcpb_filename(args.version)
    size, digest = build_mcpb(args.binary, args.out_dir / name, version=args.version, icon_path=args.icon if args.icon.is_file() else None)
    text = render_server_json(version=args.version, public_repo=args.public_repo, bundle_name=name, bundle_sha256=digest)
    (args.out_dir / 'server.json').write_text(text, encoding='utf-8')
    if args.write_root_server_json:
        (ROOT / 'server.json').write_text(text, encoding='utf-8')
    print(json.dumps({'file': str(args.out_dir / name), 'bytes': size, 'sha256': digest, 'server_json': str(args.out_dir / 'server.json')}, indent=2))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
