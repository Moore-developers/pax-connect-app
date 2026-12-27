#!/usr/bin/env python3
"""Parallel DAG release orchestrator for Pax Connect.
Usage: python3 scripts/release.py [auto|X.Y.Z] [--dry-run] [--local-only] [--skip-web] [--skip-tap]
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import importlib.util
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from release_lib import (  # noqa: E402
    ROOT, ReleaseError, detect_auto_version, load_release_ledger, parse_allowlist,
    populate_stage_docs, render_bilingual_github_notes, render_release_ts,
    render_web_release_history_ts, run, stream_verify_url, sync_public_snapshot,
    update_homebrew_tap_api, write_checksums,
)
from release_metrics import (  # noqa: E402
    StepRecorder, finalize_release_metrics, load_previous_metrics, run_daemon_with_metrics,
)


def _sync_readme_mod():
    spec = importlib.util.spec_from_file_location('pax_sync_readme_meta', Path(__file__).resolve().parent / 'sync-readme-meta.py')
    mod = importlib.util.module_from_spec(spec)  # type: ignore[arg-type]
    spec.loader.exec_module(mod)  # type: ignore[union-attr]
    return mod
from mcp_bundle import package_mcp_bundle, publish_mcp_registry_best_effort  # noqa: E402

DEFAULT_PUBLIC_REPO = 'Moore-developers/pax-connect-app'
DEFAULT_TAP_REPO = 'Moore-developers/homebrew-tap'
DEFAULT_WEB_DIR = ROOT.parent / 'web' / 'pax-connect'
DEFAULT_PUBLIC_CACHE = ROOT / '.tools' / 'public-repo-cache'
PACKAGE_RESOLVED = 'macos/PaxConnect.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'


def resolve_notes_file() -> Path:
    notes = ROOT / 'docs/release/RELEASE-NOTES.zh-CN.md'
    if not notes.is_file():
        raise ReleaseError(f'missing release notes: {notes}')
    return notes


def resolve_signing_key() -> Path:
    env_key = os.environ.get('PAX_UPDATE_SIGNING_KEY', '').strip()
    key = Path(env_key) if env_key else Path.home() / '.pax/update-ed25519.pem'
    if not key.is_file():
        raise ReleaseError(f'signing key not found: {key}')
    return key


def preflight(args: argparse.Namespace) -> dict[str, str]:
    if not re.fullmatch(r'\d+\.\d+\.\d+', args.version):
        raise ReleaseError(f'version must be major.minor.patch, got: {args.version}')
    if os.uname().machine != 'arm64':
        raise ReleaseError('arm64 macOS host required')
    if Path('/Volumes/Pax Connect 安装').exists():
        raise ReleaseError('请先在 Finder 推出已挂载的「Pax Connect 安装」卷后再发版')

    notes = resolve_notes_file()
    key = resolve_signing_key()
    allowlist = parse_allowlist()

    def check_tag() -> None:
        res = subprocess.run(
            ['gh', 'api', f'repos/{args.public_repo}/git/ref/tags/v{args.version}'],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        if res.returncode == 0:
            raise ReleaseError(f'tag v{args.version} already exists in {args.public_repo}')

    def check_web() -> None:
        if not args.web_dir.is_dir():
            raise ReleaseError(f'website directory not found: {args.web_dir}')
        web_dirty = run(['git', 'status', '--porcelain'], cwd=args.web_dir, capture=True)
        if web_dirty and not (args.dry_run and args.allow_dirty):
            raise ReleaseError(f'website working tree is not clean: {args.web_dir}')

    with ThreadPoolExecutor(max_workers=6) as pool:
        f_dirty = pool.submit(run, ['git', 'status', '--porcelain'], capture=True)
        f_head = pool.submit(run, ['git', 'rev-parse', 'HEAD'], capture=True)
        f_docs = pool.submit(run, ['python3', '-B', 'scripts/check-docs.py'], capture=True)
        f_auth = None if args.local_only else pool.submit(run, ['gh', 'auth', 'status'], capture=True)
        f_tag = None if args.local_only else pool.submit(check_tag)
        f_web = None if (args.local_only or args.skip_web) else pool.submit(check_web)

        if f_dirty.result() and not (args.dry_run and args.allow_dirty):
            raise ReleaseError('private working tree is not clean; commit or stash changes before release')
        f_docs.result()
        private_commit = f_head.result()
        for fut in (f_auth, f_tag, f_web):
            if fut is not None:
                fut.result()

    return {
        'private_commit': private_commit,
        'notes_file': str(notes),
        'signing_key': str(key),
        'allowlist_count': str(len(allowlist)),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='Parallel DAG release orchestrator.')
    parser.add_argument('version', nargs='?', default='auto', help='SemVer or "auto"')
    parser.add_argument('--confirm-major', action='store_true', help='Confirm MAJOR bump')
    parser.add_argument('--dry-run', action='store_true', help='Preflight and print plan only')
    parser.add_argument('--allow-dirty', action='store_true', help='Allow dirty tree with --dry-run')
    parser.add_argument('--local-only', action='store_true', help='Build and verify locally only')
    parser.add_argument('--skip-web', action='store_true', help='Skip website deploy')
    parser.add_argument('--skip-tap', action='store_true', help='Skip Homebrew Tap update')
    parser.add_argument('--public-repo', default=os.environ.get('PAX_RELEASE_REPO', DEFAULT_PUBLIC_REPO))
    parser.add_argument('--public-remote', default='')
    parser.add_argument('--public-repo-dir', type=Path, default=DEFAULT_PUBLIC_CACHE)
    parser.add_argument('--tap-repo', default=DEFAULT_TAP_REPO)
    parser.add_argument('--web-dir', type=Path, default=DEFAULT_WEB_DIR)
    parser.add_argument('--clean', choices=('smart', 'all', 'none'), default='smart')
    args = parser.parse_args(argv)

    version_plan: dict | None = None
    if args.version == 'auto':
        version_plan = detect_auto_version(ROOT)
        args.version = version_plan['nextVersion']
        if version_plan['requiresConfirmation'] and not args.confirm_major and not args.dry_run:
            raise ReleaseError(
                f'MAJOR bump ({version_plan["currentVersion"]}->{args.version}); pass --confirm-major. {version_plan["reasons"]}'
            )

    public_remote = args.public_remote or f'ssh://git@ssh.github.com:443/{args.public_repo}.git'
    recorder = StepRecorder()
    timings: dict[str, float] = {}

    # Stage 0: Parallel Preflight
    t0 = time.monotonic()
    with recorder.step('preflight.all', 'stage0'):
        info = preflight(args)
    prev_metrics = load_previous_metrics(ROOT / 'build' / 'releases', exclude_version=args.version)
    timings['stage0_preflight'] = time.monotonic() - t0
    if args.dry_run:
        visual_reminders = _sync_readme_mod().detect_visual_review_reminder(version_plan)
        print(json.dumps({
            'mode': 'dry-run',
            'version': args.version,
            'versionPlan': version_plan,
            'preflight': info,
            'previousRelease': prev_metrics.get('version') if prev_metrics else None,
            'visualAssetsReminder': visual_reminders,
            'public_repo': args.public_repo,
            'tap_repo': None if (args.local_only or args.skip_tap) else args.tap_repo,
            'web_dir': None if (args.local_only or args.skip_web) else str(args.web_dir),
            'clean_mode': args.clean,
            'stage0_seconds': round(timings['stage0_preflight'], 3),
        }, ensure_ascii=False, indent=2))
        return 0

    allowlist = parse_allowlist()

    # Stage 1: Parallel Go 3-way build + public snapshot Tree-Hash sync -> Full LTO Release App build
    t1 = time.monotonic()

    def sync_public_recorded() -> tuple[str, str]:
        with recorder.step('build.public_sync', 'stage1'):
            return sync_public_snapshot(args.public_repo_dir, public_remote, args.version, allowlist)

    with ThreadPoolExecutor(max_workers=2) as pool:
        daemon_fut = pool.submit(run_daemon_with_metrics, recorder, run, args.version)
        public_fut = pool.submit(sync_public_recorded)
        daemon_fut.result()
        public_commit, tree_hash = public_fut.result()

    build_env = {'PAX_BUILD_CONFIGURATION': 'Release', 'PAX_RELEASE_VERSION': args.version}
    build_env.pop('PAX_BUILD_BUNDLE_ID', None)
    with recorder.step('build.xcode_release', 'stage1'):
        run(['./scripts/build-app.sh'], env=build_env)
    if run(['git', 'status', '--porcelain', '--', PACKAGE_RESOLVED], capture=True):
        raise ReleaseError('Xcode modified Package.resolved during Release build; aborting')
    timings['stage1_build_and_sync'] = time.monotonic() - t1

    # Stage 2: Materials verification -> Parallel DMG (ULMO + Finder) & Git pushes
    t2 = time.monotonic()
    app_path = ROOT / 'build/DerivedData/Build/Products/Release/PaxConnect.app'
    app_info = plistlib.loads((app_path / 'Contents/Info.plist').read_bytes())
    build_num = int(app_info['CFBundleVersion'])
    out_dir = ROOT / 'build' / 'releases' / f'PaxConnect-{args.version}-{build_num}-arm64'
    out_dir.mkdir(parents=True, exist_ok=False)
    dmg_path = out_dir / f'PaxConnect-{args.version}-arm64.dmg'

    with tempfile.TemporaryDirectory(prefix='release-stage.', dir=ROOT / 'build') as stage_tmp:
        stage = Path(stage_tmp)
        run(['cp', '-cR', str(app_path), str(stage / 'PaxConnect.app')])
        os.symlink('/Applications', stage / '应用程序')

        with recorder.step('verify.materials_and_smoke', 'stage2'):
            run(['python3', 'scripts/release-materials.py', str(stage / 'PaxConnect.app'), str(out_dir)],
                env={'PAX_SOURCE_COMMIT': public_commit})
        populate_stage_docs(stage, out_dir)

        def push_repos() -> None:
            with recorder.step('push.repos', 'stage2'):
                run(['git', 'tag', '-a', f'v{args.version}', '-m', f'Pax Connect v{args.version}', public_commit],
                    cwd=args.public_repo_dir, capture=True)
                with ThreadPoolExecutor(max_workers=2) as push_pool:
                    f_priv = push_pool.submit(run, ['git', 'push', 'origin', 'main'], capture=True)
                    f_pub = push_pool.submit(
                        run, ['git', 'push', 'origin', 'main', f'v{args.version}'],
                        cwd=args.public_repo_dir, capture=True,
                    )
                    f_priv.result()
                    f_pub.result()

        def build_dmg_recorded() -> None:
            with recorder.step('package.dmg', 'stage2') as meta:
                run(['python3', 'scripts/create-release-dmg.py', str(stage), str(dmg_path)])
                meta['bytes'] = dmg_path.stat().st_size

        with ThreadPoolExecutor(max_workers=2) as pool:
            dmg_fut = pool.submit(build_dmg_recorded)
            push_fut = None if args.local_only else pool.submit(push_repos)
            dmg_fut.result()
            if push_fut is not None:
                push_fut.result()

    shutil.copyfile(ROOT / 'docs/release/INSTALL.zh-CN.html', out_dir / 'INSTALL.zh-CN.html')
    shutil.copyfile(ROOT / 'docs/release/RELEASE-NOTES.zh-CN.md', out_dir / 'RELEASE-NOTES.zh-CN.md')

    download_url = f'https://github.com/{args.public_repo}/releases/download/v{args.version}/{dmg_path.name}'
    release_url = f'https://github.com/{args.public_repo}/releases/tag/v{args.version}'
    with recorder.step('feed.sign_stable', 'stage2'):
        run([
            'python3', 'scripts/sign-update-feed.py', 'generate',
            '--manifest', str(out_dir / 'manifest.json'),
            '--dmg', str(dmg_path),
            '--download-url', download_url,
            '--release-url', release_url,
            '--notes', 'docs/release/RELEASE-NOTES.zh-CN.md',
            '--ledger', 'docs/release/release-notes.json',
            '--key', info['signing_key'],
            '--out', str(out_dir / 'stable.json'),
        ])
    dmg_bytes = dmg_path.stat().st_size
    dmg_sha256 = hashlib.sha256(dmg_path.read_bytes()).hexdigest()
    mcpb_name, _ = package_mcp_bundle(ROOT, out_dir, args.version, args.public_repo)
    checksum_files = sorted([
        dmg_path.name, mcpb_name, 'manifest.json', 'stable.json', 'INSTALL.zh-CN.html', 'RELEASE-NOTES.zh-CN.md'
    ])
    write_checksums(out_dir, checksum_files)
    timings['stage2_package_and_push'] = time.monotonic() - t2

    # Stage 3: Parallel distribution + streaming public SHA256 verification
    t3 = time.monotonic()
    manifest_data = json.loads((out_dir / 'manifest.json').read_text(encoding='utf-8'))
    tap_commit: str | None = None
    web_deployed = False
    if not args.local_only:
        assets = [str(out_dir / name) for name in (*checksum_files, 'SHA256SUMS.txt')]
        ledger_releases = load_release_ledger()
        gh_notes_path = Path(info['notes_file'])
        ledger_entry = next((r for r in ledger_releases if r.get('version') == args.version), None)
        if ledger_entry is not None:
            bilingual = render_bilingual_github_notes(
                ledger_entry,
                public_repo=args.public_repo,
                kernel_version=str(manifest_data.get('kernelVersion') or 'v1.14.8'),
            )
            gh_notes_path = out_dir / 'GITHUB-RELEASE-NOTES.md'
            gh_notes_path.write_text(bilingual, encoding='utf-8')

        def publish_and_verify_github() -> None:
            with recorder.step('distribute.github_release', 'stage3'):
                run([
                    'gh', 'release', 'create', f'v{args.version}',
                    '--repo', args.public_repo,
                    '--title', f'Pax Connect v{args.version}',
                    '--notes-file', str(gh_notes_path),
                    *assets,
                ])
            with recorder.step('verify.public_stream', 'stage3', artifact_bytes=dmg_bytes):
                stream_verify_url(download_url, dmg_bytes, dmg_sha256)
            publish_mcp_registry_best_effort(out_dir / 'server.json')

        def prepare_web() -> None:
            with recorder.step('web.build_verify', 'stage3'):
                rel_ts = args.web_dir / 'src' / 'lib' / 'release.ts'
                rel_ts.write_text(
                    render_release_ts(
                        rel_ts.read_text(encoding='utf-8'),
                        version=args.version, build=build_num, size_bytes=dmg_bytes, sha256=dmg_sha256,
                    ),
                    encoding='utf-8',
                )
                if ledger_releases:
                    hist_ts = args.web_dir / 'src' / 'lib' / 'release-history.ts'
                    hist_ts.write_text(render_web_release_history_ts(ledger_releases), encoding='utf-8')
                web_stable = args.web_dir / 'public' / 'releases' / 'stable.json'
                web_stable.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(out_dir / 'stable.json', web_stable)
                run(['npm', 'run', 'check'], cwd=args.web_dir)
                run(['npm', 'run', 'build'], cwd=args.web_dir)
                run(['npm', 'run', 'verify'], cwd=args.web_dir)

        with ThreadPoolExecutor(max_workers=2) as pool:
            gh_fut = pool.submit(publish_and_verify_github)
            web_prep_fut = None if args.skip_web else pool.submit(prepare_web)
            gh_fut.result()
            if web_prep_fut is not None:
                web_prep_fut.result()

        def deploy_and_push_web() -> bool:
            with recorder.step('distribute.web_deploy', 'stage3'):
                run(['git', 'add', 'src/lib/release.ts'], cwd=args.web_dir, capture=True)
                if (args.web_dir / 'src' / 'lib' / 'release-history.ts').is_file():
                    run(['git', 'add', 'src/lib/release-history.ts'], cwd=args.web_dir, capture=True)
                if (args.web_dir / 'public' / 'releases' / 'stable.json').is_file():
                    run(['git', 'add', 'public/releases/stable.json'], cwd=args.web_dir, capture=True)
                if run(['git', 'status', '--porcelain'], cwd=args.web_dir, capture=True):
                    run(['git', 'commit', '-m', f'chore(release): update download metadata for v{args.version}'],
                        cwd=args.web_dir, capture=True)
                with ThreadPoolExecutor(max_workers=2) as wpool:
                    f_deploy = wpool.submit(run, ['npm', 'run', 'deploy'], cwd=args.web_dir)
                    f_push = wpool.submit(run, ['git', 'push', 'origin', 'main'], cwd=args.web_dir, capture=True)
                    f_deploy.result()
                    f_push.result()
            return True

        def update_tap_recorded() -> str:
            with recorder.step('distribute.homebrew_tap', 'stage3'):
                return update_homebrew_tap_api(args.tap_repo, args.version, dmg_sha256)

        def sync_readme_metadata() -> list[str]:
            app_bytes = int((manifest_data.get('artifactSizesBytes') or {}).get('appBundle') or 0)
            with recorder.step('distribute.readme_sync', 'stage3'):
                return _sync_readme_mod().publish_readme_metadata(
                    version=args.version, dmg_bytes=dmg_bytes, app_bytes=app_bytes,
                    public_repo=args.public_repo, public_repo_dir=args.public_repo_dir, run_fn=run,
                )

        with ThreadPoolExecutor(max_workers=3) as pool:
            tap_fut = None if args.skip_tap else pool.submit(update_tap_recorded)
            web_fut = None if args.skip_web else pool.submit(deploy_and_push_web)
            readme_fut = pool.submit(sync_readme_metadata)
            if tap_fut is not None:
                tap_commit = tap_fut.result()
            if web_fut is not None:
                web_deployed = web_fut.result()
            readme_fut.result()
    timings['stage3_distribute_and_verify'] = time.monotonic() - t3

    # Stage 4: Smart cleanup + metrics persistence + structured receipt
    t4 = time.monotonic()
    with recorder.step('cleanup', 'stage4'):
        cleanup_out = run(['./scripts/clean-after-release.sh', args.clean], capture=True)
        print(cleanup_out, file=sys.stderr)
    residual = [
        str(p) for p in (ROOT / 'build').rglob('PaxConnect.app')
        if not str(p).startswith(str(ROOT / 'build' / 'releases'))
    ]
    if residual:
        raise ReleaseError(f'residual non-release app bundles found: {residual}')
    timings['stage4_cleanup'] = time.monotonic() - t4
    timings['total'] = recorder.elapsed_ms() / 1000.0

    metrics_path, metrics_report = finalize_release_metrics(
        version=args.version,
        build=build_num,
        out_dir=out_dir,
        dmg_bytes=dmg_bytes,
        manifest_data=manifest_data,
        recorder=recorder,
        previous=prev_metrics,
        timings=timings,
        cleanup_summary=cleanup_out,
    )

    receipt = {
        'version': args.version,
        'build': build_num,
        'dmg': str(dmg_path),
        'bytes': dmg_bytes,
        'sha256': dmg_sha256,
        'privateCommit': info['private_commit'],
        'publicCommit': public_commit,
        'allowlistTreeHash': tree_hash,
        'releaseUrl': None if args.local_only else release_url,
        'downloadUrl': None if args.local_only else download_url,
        'homebrewTapCommit': tap_commit,
        'websiteDeployed': web_deployed,
        'residualBuildApps': 0,
        'cliChecks': manifest_data.get('cliChecks') or {},
        'metricsFile': str(metrics_path),
        'artifactDeltas': metrics_report['artifactDeltas'],
        'timingsSeconds': {k: round(v, 2) for k, v in timings.items()},
    }
    print(json.dumps(receipt, ensure_ascii=False, indent=2))
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except ReleaseError as exc:
        print(f'release error: {exc}', file=sys.stderr)
        raise SystemExit(1)
