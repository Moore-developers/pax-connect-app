#!/usr/bin/env python3
"""Normally quit the exact build target and join its bundled processes before overwrite."""
from pathlib import Path
import hashlib
import json
import os
import signal
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
QUIT_HELPER_SOURCE = r'''#import <AppKit/AppKit.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, const char *argv[]) {
    if (argc != 3) return 2;
    pid_t pid = (pid_t)atoi(argv[1]);
    NSString *expected = [NSString stringWithUTF8String:argv[2]];
    @autoreleasepool {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (!app) return 0;
        NSString *actual = app.executableURL.path;
        if (!actual || ![actual isEqualToString:expected]) return 1;
        return [app terminate] ? 0 : 1;
    }
}
'''


def _ensure_quit_helper():
    digest = hashlib.sha256(QUIT_HELPER_SOURCE.encode()).hexdigest()[:12]
    bin_dir = ROOT / '.tools' / 'bin'
    helper = bin_dir / f'pax-quit-{digest}'
    if helper.is_file():
        return helper
    bin_dir.mkdir(parents=True, exist_ok=True)
    src = bin_dir / f'pax-quit-{digest}.m'
    tmp = bin_dir / f'pax-quit-{digest}.tmp'
    src.write_text(QUIT_HELPER_SOURCE)
    try:
        subprocess.run(
            ['clang', '-O2', '-fobjc-arc', '-framework', 'AppKit', str(src), '-o', str(tmp)],
            check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        tmp.replace(helper)
        return helper
    except Exception:
        tmp.unlink(missing_ok=True)
        return None
    finally:
        src.unlink(missing_ok=True)


def process_paths():
    listing = subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True)
    result = {}
    for line in listing.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2:
            result[int(parts[0])] = Path(parts[1])
    return result


def request_quit(pid, executable):
    # NSRunningApplication.terminate enters AppDelegate's terminateLater teardown.
    helper = _ensure_quit_helper()
    if helper is not None:
        subprocess.run([str(helper), str(pid), str(executable)], check=True)
        return
    source = ('import AppKit; '
              f'if let app = NSRunningApplication(processIdentifier: {pid}) {{ '
              f'guard app.executableURL?.path == {json.dumps(str(executable))} else {{ exit(1) }}; '
              'if !app.terminate() { exit(1) } }')
    subprocess.run(['xcrun', 'swift', '-e', source], check=True)


def quiesce(bundle, snapshot=process_paths, quit_app=request_quit,
            clock=time.monotonic, pause=time.sleep):
    bundle = bundle.resolve()
    executable = bundle / 'Contents/MacOS/PaxConnect'
    mcp_binaries = {bundle / 'Contents/MacOS/pax-mcp', bundle / 'Contents/MacOS/pax-mcp-launcher'}
    paths = snapshot()
    targets = {pid: path for pid, path in paths.items() if path.is_relative_to(bundle)}
    for pid, path in targets.items():
        if path == executable:
            quit_app(pid, executable)
        elif path in mcp_binaries:
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
    deadline = clock() + 15
    while True:
        remaining = {pid: path for pid, path in snapshot().items()
                     if path.is_relative_to(bundle)}
        if not remaining:
            return
        if clock() >= deadline:
            details = ', '.join(f'{pid}:{path.name}' for pid, path in sorted(remaining.items()))
            raise RuntimeError(f'Build target still running ({details}); refusing to overwrite signed executables')
        pause(.1)


if __name__ == '__main__':
    quiesce(Path(sys.argv[1]))
