"""Parallel Go + Swift full test runner with Content-Addressed Test Cache (CAS).

Usage:
  python3 scripts/test-runner.py [--no-cache] [--timeout 10m] [--exclude-secondary]
"""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
GO_TAGS = 'with_quic,with_gvisor,with_utls,with_clash_api,pax_tun_guard'
GO_SECONDARY = (
    '^(TestIdleControllerDoesNotReparseCatalogTLSEverySecond|'
    'TestHistoryBurstRemainsQueryableAndBounded|'
    'TestRoutingMatchFixtureRecordedScenarios)$'
)
SWIFT_SECONDARY = (
    '(AIRepriceTests/messages|LocationExposureTests/assessed|'
    'TrafficChartFormattingTests/connectionTime|'
    'OnboardingStoreTests/returningUsersAreNotForcedThroughWelcome)([(]|$)'
)


def git_cache_dir() -> Path:
    out = subprocess.check_output(
        ['git', 'rev-parse', '--git-path', 'pax-test-cache'], cwd=ROOT, text=True
    ).strip()
    path = (ROOT / out).resolve()
    path.mkdir(parents=True, exist_ok=True)
    return path


def tool_fingerprint(binary: str, extra_paths: list[Path] | None = None) -> str:
    """Fast (~0.1ms) toolchain fingerprint using binary realpath + mtime/size."""
    resolved = shutil.which(binary)
    parts = [resolved or 'missing']
    paths = [Path(resolved).resolve()] if resolved else []
    if extra_paths:
        paths.extend(extra_paths)
    for p in paths:
        try:
            st = p.stat()
            parts.append(f'{p}:{st.st_size}:{st.st_mtime_ns}')
        except OSError:
            pass
    return '|'.join(parts)


def hash_tree(paths: list[Path], exts: set[str], extra: list[str]) -> str:
    h = hashlib.sha256()
    for item in extra:
        h.update(item.encode())
        h.update(b'\0')
    files: list[Path] = []
    for base in paths:
        if not base.exists():
            continue
        if base.is_file():
            files.append(base)
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(
                d for d in dirnames
                if d not in {'.build', '.git', 'DerivedData', 'node_modules', '__pycache__'}
            )
            for name in sorted(filenames):
                p = Path(dirpath) / name
                if not exts or p.suffix in exts or name in {'go.mod', 'go.sum', 'Package.swift', 'Package.resolved'}:
                    files.append(p)
    for p in sorted(set(files)):
        rel = p.relative_to(ROOT).as_posix()
        st = p.stat()
        h.update(rel.encode())
        h.update(b'\0')
        # Content hash guarantees zero false positives across rebases/mtime changes.
        h.update(str(st.st_size).encode())
        h.update(b'\0')
        h.update(p.read_bytes())
        h.update(b'\0')
    return h.hexdigest()[:24]


def run_cmd(cmd: list[str], cwd: Path, env: dict[str, str]) -> tuple[int, str, float]:
    t0 = time.monotonic()
    proc = subprocess.run(
        cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
    )
    return proc.returncode, proc.stdout, time.monotonic() - t0


def run_go_suite(timeout: str, exclude_secondary: bool, no_cache: bool, env: dict[str, str]) -> tuple[int, str, float]:
    t0 = time.monotonic()
    count_flag = ['-count=1'] if no_cache else []
    main_cmd = [
        '../scripts/go.sh', 'test',
        '-tags', f'integration,{GO_TAGS}',
        '-timeout', timeout,
    ] + count_flag
    if exclude_secondary:
        main_cmd.extend(['-skip', GO_SECONDARY])
    main_cmd.append('./...')

    extra_cmds = [
        ['../scripts/go.sh', 'test', '-timeout', timeout] + count_flag + ['github.com/sagernet/sing-tun', '-run', '^TestPax'],
        ['../scripts/go.sh', 'test', '-timeout', timeout] + count_flag + ['github.com/sagernet/sing-box/common/settings', '-run', '^TestPaxProxy'],
        ['../scripts/go.sh', 'test', '-timeout', timeout] + count_flag + ['github.com/sagernet/sing-box/dns', 'github.com/sagernet/sing-box/common/process', '-run', '^TestPaxDNS'],
    ]

    daemon_dir = ROOT / 'daemon'
    outputs: list[str] = ['--- go test (parallel) ---\n']
    rc = 0
    with ThreadPoolExecutor(max_workers=4) as pool:
        futs = [pool.submit(run_cmd, cmd, daemon_dir, env) for cmd in [main_cmd] + extra_cmds]
        for fut in futs:
            code, out, _ = fut.result()
            outputs.append(out)
            if code != 0 and rc == 0:
                rc = code
    return rc, ''.join(outputs), time.monotonic() - t0


def run_swift_pkg(pkg: str, timeout: str, exclude_secondary: bool, env: dict[str, str]) -> tuple[int, str, float]:
    cmd = [
        sys.executable, str(ROOT / 'scripts' / 'test-swift.py'),
        '--timeout', timeout,
    ]
    if exclude_secondary:
        cmd.extend(['--skip', SWIFT_SECONDARY])
    cmd.append(pkg)
    return run_cmd(cmd, ROOT, env)


def main() -> int:
    no_cache = os.environ.get('NO_CACHE', '') in {'1', 'true', 'yes'}
    timeout = os.environ.get('TEST_TIMEOUT', '10m')
    exclude_secondary = False

    args = sys.argv[1:]
    while args:
        a = args.pop(0)
        if a == '--no-cache':
            no_cache = True
        elif a == '--timeout':
            timeout = args.pop(0)
        elif a == '--exclude-secondary':
            exclude_secondary = True

    t_all = time.monotonic()
    cache_dir = git_cache_dir()
    env = os.environ.copy()
    env['PAX_FAST_TEST_DB'] = '1'

    go_ver = tool_fingerprint('go', [ROOT / 'scripts' / 'go.sh', ROOT / 'daemon' / 'go.mod'])
    swift_ver = tool_fingerprint('swift', [Path('/Applications/Xcode.app/Contents/Info.plist')])

    targets = [
        (
            'go',
            lambda: hash_tree(
                [ROOT / 'daemon', ROOT / 'patches' / 'sing-tun', ROOT / 'patches' / 'sing-box', ROOT / 'api'],
                {'.go', '.proto', '.sql', '.json'},
                ['go-v1', go_ver, GO_TAGS, str(exclude_secondary)],
            ),
            lambda: run_go_suite(timeout, exclude_secondary, no_cache, env),
        ),
        (
            'swift-PaxClient',
            lambda: hash_tree(
                [ROOT / 'macos' / 'Packages' / 'PaxProto', ROOT / 'macos' / 'Packages' / 'PaxClient'],
                {'.swift', '.json'},
                ['swift-v1', swift_ver, str(exclude_secondary)],
            ),
            lambda: run_swift_pkg('macos/Packages/PaxClient', timeout, exclude_secondary, env),
        ),
        (
            'swift-PaxCore',
            lambda: hash_tree(
                [
                    ROOT / 'macos' / 'Packages' / 'PaxProto',
                    ROOT / 'macos' / 'Packages' / 'PaxClient',
                    ROOT / 'macos' / 'Packages' / 'PaxCore',
                ],
                {'.swift', '.json', '.strings'},
                ['swift-v1', swift_ver, str(exclude_secondary)],
            ),
            lambda: run_swift_pkg('macos/Packages/PaxCore', timeout, exclude_secondary, env),
        ),
    ]

    with ThreadPoolExecutor(max_workers=3) as hash_pool:
        hashes = {name: hash_pool.submit(fn) for name, fn, _ in targets}
        digests = {name: fut.result() for name, fut in hashes.items()}

    results: dict[str, tuple[int, str, float, bool]] = {}
    to_run = []
    for name, _, runner in targets:
        digest = digests[name]
        marker = cache_dir / f'{name}-{digest}.json'
        if not no_cache and marker.exists():
            results[name] = (0, f'⚡ CAS HIT {name} ({digest})\n', 0.0, True)
        else:
            to_run.append((name, digest, marker, runner))

    if to_run:
        # Run Go, PaxClient, and PaxCore concurrently (each Swift package uses its own warm .build).
        with ThreadPoolExecutor(max_workers=len(to_run)) as pool:
            futs = [(name, digest, marker, pool.submit(runner)) for name, digest, marker, runner in to_run]
            for name, digest, marker, fut in futs:
                code, out, dt = fut.result()
                results[name] = (code, out, dt, False)
                if code == 0:
                    tmp = marker.with_suffix('.tmp')
                    tmp.write_text(json.dumps({'target': name, 'hash': digest, 'duration_s': round(dt, 3)}))
                    tmp.replace(marker)

    exit_code = 0
    for name, _, _ in targets:
        code, out, dt, cached = results[name]
        print(out, end='', flush=True)
        if not cached:
            status = 'PASS' if code == 0 else 'FAIL'
            print(f'[{status}] {name} ({dt:.2f}s)', flush=True)
        if code != 0 and exit_code == 0:
            exit_code = code

    total = time.monotonic() - t_all
    mode = 'NO_CACHE' if no_cache else 'CAS'
    print(f'=== make test ({mode}) finished in {total:.2f}s ===', flush=True)
    return exit_code


if __name__ == '__main__':
    raise SystemExit(main())
