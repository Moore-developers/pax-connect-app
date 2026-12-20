#!/usr/bin/env python3
"""Validate a release bundle and gather dependency notices beside it (never re-sign)."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TAGS = 'with_gvisor,with_quic,with_utls,with_clash_api,pax_tun_guard'


def run(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def digest(*paths):
    value = hashlib.sha256()
    for path in paths:
        value.update(path.read_bytes())
    return value.hexdigest()


def verify_binary(contents: Path, binary: str):
    executable = contents / 'MacOS' / binary
    run('codesign', '--verify', '--strict', '--verbose=2', str(executable))
    if run('lipo', '-archs', str(executable)) != 'arm64':
        raise SystemExit(f'unexpected architecture: {binary}')
    # Catch local dylib or build-directory references in distributed code.
    libraries = run('otool', '-L', str(executable)).splitlines()[1:]
    for line in libraries:
        path = line.strip().split(' ', 1)[0]
        if not path.startswith(('/System/Library/', '/usr/lib/', '@rpath/', '@executable_path/', '@loader_path/')):
            raise SystemExit(f'nonportable library in {binary}: {path}')


def _licenses_cache_key() -> str:
    h = hashlib.sha256(f'{TAGS}\0'.encode())
    inputs = [
        ROOT / 'daemon/go.mod',
        ROOT / 'daemon/go.sum',
        ROOT / 'macos/PaxConnect.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved',
    ]
    third_party = ROOT / 'third_party/licenses'
    if third_party.is_dir():
        inputs.extend(sorted(p for p in third_party.rglob('*') if p.is_file()))
    for path in inputs:
        if path.is_file():
            h.update(f'{path.relative_to(ROOT)}\0'.encode())
            h.update(path.read_bytes())
    return h.hexdigest()[:20]


def _clone_tree(src: Path, dst: Path):
    res = subprocess.run(['cp', '-cR', str(src), str(dst)], stderr=subprocess.DEVNULL)
    if res.returncode != 0:
        shutil.copytree(src, dst)


def gather_notices(destination):
    cache_dir = ROOT / '.tools/licenses-cache' / _licenses_cache_key()
    if (cache_dir / 'inventory.json').is_file():
        _clone_tree(cache_dir, destination)
        inventory = json.loads((destination / 'inventory.json').read_text())
        return [entry['dependency'] for entry in inventory if not entry['notices']]

    modules = run('./../scripts/go.sh', 'list', '-deps', '-tags', TAGS,
                  '-f', '{{if .Module}}{{.Module.Dir}}{{end}}',
                  './cmd/pax-engine', './cmd/pax-mcp', cwd=ROOT / 'daemon')
    dirs = {Path(line) for line in modules.splitlines() if line}
    dirs.discard(ROOT / 'daemon')
    checkouts = ROOT / 'build/DerivedData/SourcePackages/checkouts'
    dirs.update(path for path in checkouts.iterdir() if path.is_dir())
    inventory = []
    for index, folder in enumerate(sorted(dirs)):
        # Keep all matching root notices, not only the main license.
        notices = sorted(path for path in folder.iterdir() if path.is_file()
                         and path.name.upper().startswith(('LICENSE', 'LICENCE', 'COPYING', 'NOTICE')))
        label = f'{index:03d}-{folder.name}'
        for notice in notices:
            target = destination / label / notice.name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(notice, target)
        inventory.append({'dependency': folder.name, 'notices': [p.name for p in notices]})
    shutil.copytree(ROOT / 'third_party/licenses', destination / 'bundled-resources')
    (destination / 'inventory.json').write_text(json.dumps(inventory, indent=2) + '\n')
    missing = [entry['dependency'] for entry in inventory if not entry['notices']]
    (destination / 'README.txt').write_text(
        'Dependency root license/notice inventory for this build. Nested third-party notices,\n'
        'source distribution obligations and bundled data terms still require review.\n'
        'This inventory alone is not a compliance declaration.\n'
        + 'Dependencies without root notices: ' + ', '.join(missing) + '\n')
    cache_dir.parent.mkdir(parents=True, exist_ok=True)
    tmp_cache = cache_dir.parent / f'.tmp-{cache_dir.name}-{os.getpid()}'
    try:
        _clone_tree(destination, tmp_cache)
        tmp_cache.rename(cache_dir)
    except OSError:
        shutil.rmtree(tmp_cache, ignore_errors=True)
    return missing


def main():
    app, output = (Path(arg).resolve() for arg in sys.argv[1:])
    contents = app / 'Contents'
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    if info['CFBundleIdentifier'] != 'dev.moore.PaxConnect':
        raise SystemExit('wrong bundle identity')
    if info['LSMinimumSystemVersion'] != '15.0':
        raise SystemExit('unexpected minimum system')

    binaries = ('PaxConnect', 'pax-engine', 'pax-mcp', 'pax-mcp-launcher', 'pax-ai-helper')
    go_binaries = ('pax-engine', 'pax-mcp', 'pax-mcp-launcher', 'pax-ai-helper')
    resources = contents / 'Resources'
    plist = contents / 'Library/LaunchDaemons/dev.moore.pax-connect.daemon.plist'

    macos_dir = (contents / 'MacOS').resolve()
    resolved_bins = {}
    for name in binaries:
        target = (contents / 'MacOS' / name).resolve()
        if not target.is_file() or target.parent != macos_dir:
            raise SystemExit(f'invalid binary or symlink target: {name} -> {target}')
        resolved_bins[name] = target

    unique_verify = {}
    for name in binaries:
        unique_verify.setdefault(resolved_bins[name], name)
    unique_go = {}
    for name in go_binaries:
        unique_go.setdefault(resolved_bins[name], name)

    with ThreadPoolExecutor(max_workers=6) as pool:
        verify_futs = [pool.submit(verify_binary, contents, b) for b in unique_verify.values()]
        deep_fut = pool.submit(run, 'codesign', '--verify', '--deep', '--strict', str(app))
        buildinfo_futs = {
            target: pool.submit(run, 'go', 'version', '-m', str(target))
            for target in unique_go
        }
        bin_sha_futs = {target: pool.submit(digest, target) for target in unique_go}
        daemon_fp_fut = pool.submit(digest, contents / 'MacOS/pax-engine', plist)
        notices_fut = pool.submit(gather_notices, output / 'licenses')

        for fut in verify_futs:
            fut.result()
        deep_fut.result()
        buildinfos = {target: fut.result() for target, fut in buildinfo_futs.items()}
        for name in go_binaries:
            (output / f'{name}-buildinfo.txt').write_text(buildinfos[resolved_bins[name]] + '\n')
        bin_shas = {target: fut.result() for target, fut in bin_sha_futs.items()}
        checks = {
            'core-fingerprint.txt': bin_shas[resolved_bins['pax-engine']],
            'daemon-fingerprint.txt': daemon_fp_fut.result(),
        }
        computed_mcp = {name: bin_shas[resolved_bins[name]] for name in ('pax-mcp', 'pax-mcp-launcher', 'pax-ai-helper')}
        missing = notices_fut.result()

    mcp_hashes = json.loads((resources / 'mcp-fingerprints.json').read_text())
    for name, expected in computed_mcp.items():
        if mcp_hashes.get(name) != expected:
            raise SystemExit(f'MCP fingerprint mismatch: {name}')
    for name, expected in checks.items():
        if (resources / name).read_text().strip() != expected:
            raise SystemExit(f'fingerprint mismatch: {name}')
    version = info['CFBundleShortVersionString']
    daemon_version = run(str(contents / 'MacOS/pax-engine'), '--version')
    if daemon_version != version:
        raise SystemExit(f'daemon version mismatch: {daemon_version}')
    kernels = [run(str(contents / 'MacOS' / name), '--kernel-version')
               for name in ('pax-engine',)]
    if len(set(kernels)) != 1 or kernels[0] != (resources / 'kernel-version.txt').read_text().strip():
        raise SystemExit('kernel version mismatch')

    engine_id = json.loads(run(str(contents / 'MacOS/pax-engine'), '--engine-identity'))
    bundled_engine_id_path = resources / 'engine-identity.json'
    if not bundled_engine_id_path.is_file():
        raise SystemExit('missing Resources/engine-identity.json')
    bundled_engine_id = json.loads(bundled_engine_id_path.read_text())
    if engine_id != bundled_engine_id or not engine_id.get('fingerprint') or int(engine_id.get('protocol', 0)) <= 0:
        raise SystemExit(f'engine identity mismatch: binary={engine_id!r} resource={bundled_engine_id!r}')

    # Fail-closed isolation check: standalone CLIs must link zero gRPC / sing-box / sing-tun.
    forbidden_deps = ('google.golang.org/grpc', 'github.com/sagernet/sing-box', 'github.com/sagernet/sing-tun')
    for cli_name in ('pax-mcp', 'pax-ai-helper'):
        bi = buildinfos[resolved_bins[cli_name]]
        for dep in forbidden_deps:
            if f'\tdep\t{dep}\t' in bi:
                raise SystemExit(f'forbidden dependency in {cli_name}: {dep}')

    # Fast CLI smoke check for pax-ai-helper (no flags -> exit 2 missing_command, zero side effects).
    helper_res = subprocess.run(
        [str(contents / 'MacOS/pax-ai-helper')],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=5,
    )
    if helper_res.returncode != 2 or 'missing_command' not in helper_res.stderr:
        raise SystemExit(
            f'pax-ai-helper smoke check failed: rc={helper_res.returncode} stderr={helper_res.stderr.strip()!r}'
        )

    def dir_bytes(path: Path) -> int:
        if not path.is_dir():
            return 0
        return sum(p.stat().st_size for p in path.rglob('*') if p.is_file() and not p.is_symlink())

    artifact_sizes = {
        'PaxConnect': resolved_bins['PaxConnect'].stat().st_size,
        'pax-engine': resolved_bins['pax-engine'].stat().st_size,
        'pax-mcp': resolved_bins['pax-mcp'].stat().st_size,
        'pax-ai-helper-symlink': 0 if (contents / 'MacOS/pax-ai-helper').is_symlink() else resolved_bins['pax-ai-helper'].stat().st_size,
        'rulesets': dir_bytes(resources / 'rulesets'),
        'appBundle': dir_bytes(app),
    }

    manifest = {
        'version': info['CFBundleShortVersionString'], 'build': info['CFBundleVersion'],
        'bundleIdentifier': info['CFBundleIdentifier'], 'architecture': 'arm64',
        'minimumMacOS': info['LSMinimumSystemVersion'],
        'sourceCommit': os.environ.get('PAX_SOURCE_COMMIT') or run('git', 'rev-parse', 'HEAD'),
        'workingTreeChanges': run('git', 'status', '--porcelain').splitlines(),
        'daemonVersion': daemon_version,
        'engineFingerprint': engine_id['fingerprint'],
        'engineProtocol': engine_id['protocol'],
        'kernelVersion': (resources / 'kernel-version.txt').read_text().strip(),
        'signing': 'ad-hoc', 'notarized': False, 'releaseStatus': 'stable',
        'fingerprints': {**checks, **mcp_hashes},
        'artifactSizesBytes': artifact_sizes,
        'cliChecks': {
            'pax-engine': 'ok',
            'pax-mcp': 'zero-grpc-zero-singbox',
            'pax-ai-helper': 'zero-grpc-zero-singbox+smoke-ok',
        },
        'dependenciesWithoutRootNotices': missing,
        'knownLimitations': ['clean-machine downloaded installation and network acceptance not verified',
                             'GeoLite redistribution terms review remains open; existing data retained by publisher decision'],
    }
    (output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(json.dumps(manifest, indent=2))


if __name__ == '__main__':
    main()
