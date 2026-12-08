#!/usr/bin/env python3
"""Check upstream SagerNet/sing-box latest stable release before packaging.

Usage:
  scripts/check-singbox-upgrade.py [--interactive] [--dry-run-patch] [--allow-offline]
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parent.parent
PREPARE_SCRIPT = ROOT / 'scripts/prepare-box-module.py'
GO_MOD = ROOT / 'daemon/go.mod'
RELEASE_API = 'https://api.github.com/repos/SagerNet/sing-box/releases/latest'

HASH_MANIFESTS = [
    'observations-source-hashes.json',
    'routing-source-hashes.json',
    'observations-quality-source-hashes.json',
    'dns-source-hashes.json',
    'outbound-network-source-hashes.json',
]


def parse_semver(tag: str):
    m = re.match(r'^v?(\d+)\.(\d+)\.(\d+)$', tag.strip())
    if not m:
        return None
    return tuple(int(g) for g in m.groups())


def read_pinned_version() -> str:
    text = PREPARE_SCRIPT.read_text(encoding='utf-8')
    m = re.search(r"version\s*=\s*'([^']+)'", text)
    if not m:
        raise RuntimeError('cannot find pinned version in scripts/prepare-box-module.py')
    pinned = m.group(1)
    gomod = GO_MOD.read_text(encoding='utf-8')
    if f'github.com/sagernet/sing-box {pinned}' not in gomod:
        raise RuntimeError(f'daemon/go.mod sing-box version does not match {pinned}')
    return pinned


def fetch_latest_release(timeout: float = 8.0) -> dict:
    headers = {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'pax-connect-release-check',
    }
    token = os.environ.get('GITHUB_TOKEN') or os.environ.get('GH_TOKEN')
    if token:
        headers['Authorization'] = f'Bearer {token}'
    req = urllib.request.Request(RELEASE_API, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode('utf-8'))


def dry_run_patch_check(target_version: str) -> int:
    """Download target sing-box module into Go cache and report patch source drift."""
    print(f'[sing-box] 正在拉取 {target_version} 进行 8 项补丁源文件兼容预检…')
    env = {k: v for k, v in os.environ.items() if k != 'GOFLAGS'}
    try:
        raw = subprocess.check_output(
            ['go', 'mod', 'download', '-json', f'github.com/sagernet/sing-box@{target_version}'],
            cwd=ROOT / 'daemon',
            env=env,
            stderr=subprocess.STDOUT,
        )
    except subprocess.CalledProcessError as exc:
        print(f'[sing-box] 拉取 {target_version} 失败：\n{exc.output.decode("utf-8", "replace")}', file=sys.stderr)
        return 1
    source = Path(json.loads(raw)['Dir'])
    changed = []
    missing = []
    matched = 0
    patch_dir = ROOT / 'patches/sing-box'
    for name in HASH_MANIFESTS:
        manifest = json.loads((patch_dir / name).read_text(encoding='utf-8'))
        for rel, expected in manifest.items():
            f = source / rel
            if not f.is_file():
                missing.append(rel)
                continue
            actual = hashlib.sha256(f.read_bytes()).hexdigest()
            if actual != expected:
                changed.append((rel, actual[:12]))
            else:
                matched += 1
    print(f'[sing-box] 补丁源文件预检结果（目标 {target_version}）：一致 {matched} 个，上游变更 {len(changed)} 个，缺失 {len(missing)} 个')
    for rel, digest in changed:
        print(f'  - 变更: {rel} (新 sha256 前缀: {digest})')
    for rel in missing:
        print(f'  - 缺失: {rel}')
    if not changed and not missing:
        print('[sing-box] 所有已追踪补丁源文件与上游完全一致，可直接升级 go.mod 与 prepare-box-module.py 后跑回归测试。')
    else:
        print('[sing-box] 存在上游源码变更，请先复核 patches/sing-box 并更新哈希清单，跑通 make test 后再打包。')
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description='Pre-package sing-box upstream version check')
    parser.add_argument('--interactive', action='store_true', help='Prompt user if a newer stable release is found')
    parser.add_argument('--dry-run-patch', action='store_true', help='Run patch source hash dry-run against latest version')
    parser.add_argument('--allow-offline', action='store_true', help='Do not fail when GitHub API is unreachable')
    args = parser.parse_args()

    pinned = read_pinned_version()
    pinned_ver = parse_semver(pinned)
    if pinned_ver is None:
        print(f'[sing-box] 无法解析当前固定版本: {pinned}', file=sys.stderr)
        return 1

    try:
        release = fetch_latest_release()
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError) as exc:
        print(f'[sing-box] 警告：无法检查上游最新版本（当前 {pinned}）：{exc}', file=sys.stderr)
        if args.interactive and sys.stdin.isatty():
            ans = input(f'无法连接 GitHub 检查 sing-box 更新，是否继续使用当前 {pinned} 打包？[y/N] ').strip().lower()
            return 0 if ans in ('y', 'yes') else 1
        return 0 if args.allow_offline else 2

    latest = str(release.get('tag_name') or '').strip()
    latest_ver = parse_semver(latest)
    url = str(release.get('html_url') or '')
    published = str(release.get('published_at') or '')

    if latest_ver is None:
        print(f'[sing-box] 上游最新标签非标准稳定版（{latest}），继续使用当前固定版本 {pinned}。')
        return 0

    if latest_ver <= pinned_ver:
        print(f'[sing-box] 当前内置版本 {pinned} 已是最新稳定版（上游最新：{latest}）。')
        return 0

    print(f'[sing-box] 发现新稳定版：{latest}（当前内置：{pinned}，发布时间：{published}）')
    if url:
        print(f'[sing-box] 发布说明：{url}')

    if args.dry_run_patch:
        return dry_run_patch_check(latest)

    if args.interactive:
        if not sys.stdin.isatty():
            print('[sing-box] 非交互终端检测到新版本，默认中止打包；若需跳过请设置 PAX_SKIP_KERNEL_CHECK=1。', file=sys.stderr)
            return 1
        print('请选择操作：')
        print(f'  [1] 预检 {latest} 补丁兼容性并中止本次打包（推荐：升级提交并通过测试后再打包）')
        print(f'  [2] 暂不升级，继续使用当前 {pinned} 打包')
        print('  [3] 直接中止打包')
        choice = input('请输入选项 [1/2/3] (默认 1): ').strip() or '1'
        if choice == '2':
            print(f'[sing-box] 已选择继续使用当前内置版本 {pinned} 打包。')
            return 0
        if choice == '1':
            dry_run_patch_check(latest)
        return 1

    return 0


if __name__ == '__main__':
    sys.exit(main())
