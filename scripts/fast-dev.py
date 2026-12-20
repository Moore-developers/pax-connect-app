#!/usr/bin/env python3
"""Sub-2s incremental Debug builder bypassing xcodebuild's SPM graph startup tax.

Reuses prebuilt third-party .o/.swiftmodule artifacts in build/DerivedData/Build/Products/Debug,
incrementally compiles only changed local Swift modules via `swiftc -incremental`, and directly
links PaxConnect.debug.dylib + ad-hoc signs PaxConnect.app. Automatically falls back to `make app`
when DerivedData is cold or project/package/resource layout changes.
"""
import hashlib
import json
import os
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PRODUCTS = ROOT / 'build/DerivedData/Build/Products/Debug'
INTERMEDIATES = ROOT / 'build/DerivedData/Build/Intermediates.noindex'
APP_BUNDLE = PRODUCTS / 'PaxConnect.app'
DEBUG_DYLIB = APP_BUNDLE / 'Contents/MacOS/PaxConnect.debug.dylib'
LINK_FILE_LIST = INTERMEDIATES / 'PaxConnect.build/Debug/PaxConnect.build/Objects-normal/arm64/PaxConnect.LinkFileList'
FAST_ROOT = ROOT / '.tools/fast-dev'
STATE_FILE = FAST_ROOT / 'state.json'
LAYOUT_STAMP = FAST_ROOT / 'layout.stamp'
DAEMON_SYNC_STAMP = FAST_ROOT / 'daemon.stamp'

MODULES = [
    {
        'name': 'PaxProto',
        'sources': [ROOT / 'macos/Packages/PaxProto/Sources/PaxProto'],
        'extra_files': [],
        'deps': [],
        'is_app': False,
    },
    {
        'name': 'PaxClient',
        'sources': [ROOT / 'macos/Packages/PaxClient/Sources/PaxClient'],
        'extra_files': [],
        'deps': ['PaxProto'],
        'is_app': False,
    },
    {
        'name': 'PaxCore',
        'sources': [ROOT / 'macos/Packages/PaxCore/Sources/PaxCore'],
        'extra_files': [INTERMEDIATES / 'PaxCore.build/Debug/PaxCore-t.build/DerivedSources/resource_bundle_accessor.swift'],
        'deps': ['PaxClient'],
        'is_app': False,
    },
    {
        'name': 'PaxUI',
        'sources': [ROOT / 'macos/Packages/PaxUI/Sources/PaxUI'],
        'extra_files': [INTERMEDIATES / 'PaxUI.build/Debug/PaxUI-t.build/DerivedSources/resource_bundle_accessor.swift'],
        'deps': [],
        'is_app': False,
    },
    {
        'name': 'Features',
        'sources': [ROOT / 'macos/Packages/Features/Sources/Features'],
        'extra_files': [INTERMEDIATES / 'Features.build/Debug/Features-t.build/DerivedSources/resource_bundle_accessor.swift'],
        'deps': ['PaxCore', 'PaxUI'],
        'is_app': False,
    },
    {
        'name': 'PaxConnect',
        'sources': [ROOT / 'macos/PaxConnect/App', ROOT / 'macos/PaxConnect/Daemon'],
        'extra_files': [INTERMEDIATES / 'PaxConnect.build/Debug/PaxConnect.build/DerivedSources/GeneratedAssetSymbols.swift'],
        'deps': ['Features', 'PaxCore'],
        'is_app': True,
    },
]


def collect_swift_files(mod):
    files = []
    for src_dir in mod['sources']:
        if src_dir.is_dir():
            for dirpath, dirnames, filenames in os.walk(src_dir):
                dirnames[:] = [d for d in dirnames if not d.startswith('.')]
                for fn in filenames:
                    if fn.endswith('.swift'):
                        files.append(Path(dirpath) / fn)
    for extra in mod['extra_files']:
        if extra.is_file():
            files.append(extra)
    files.sort()
    return files


def snapshot_files(paths):
    snap = {}
    for p in paths:
        st = p.stat()
        snap[str(p)] = [st.st_size, st.st_mtime_ns]
    return snap


def collect_layout_files():
    watched = [
        ROOT / 'macos/PaxConnect.xcodeproj/project.pbxproj',
        ROOT / 'macos/PaxConnect/Info.plist',
    ]
    watched.extend(sorted((ROOT / 'macos/Packages').glob('*/Package.swift')))
    files = [p for p in watched if p.is_file()]
    for res_dir in (
        ROOT / 'macos/PaxConnect/Resources',
        ROOT / 'macos/Packages/Features/Sources/Features/Resources',
        ROOT / 'macos/Packages/PaxCore/Sources/PaxCore/Resources',
        ROOT / 'macos/Packages/PaxUI/Sources/PaxUI/Resources',
    ):
        if res_dir.is_dir():
            for dirpath, dirnames, filenames in os.walk(res_dir):
                dirnames[:] = [d for d in dirnames if not d.startswith('.')]
                for fn in filenames:
                    if fn == '.DS_Store':
                        continue
                    fp = Path(dirpath) / fn
                    if fp.is_file():
                        files.append(fp)
    return sorted(set(files))


def compute_layout_stamp():
    h = hashlib.sha256()
    for p in collect_layout_files():
        st = p.stat()
        h.update(f'{p}:{st.st_size}:{st.st_mtime_ns}\n'.encode())
    return h.hexdigest()


def sha256_file(path: Path):
    return hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else ''


def needs_full_bootstrap(layout_stamp: str):
    if not DEBUG_DYLIB.is_file() or not LINK_FILE_LIST.is_file():
        return 'Debug 产物缺失（冷启动）'
    for mod in MODULES:
        for extra in mod['extra_files']:
            if not extra.is_file():
                return f'缺少派生源码 {extra.name}'
    if LAYOUT_STAMP.is_file():
        if LAYOUT_STAMP.read_text().strip() != layout_stamp:
            return '工程/Package/资源配置已变更'
    else:
        dylib_mtime_ns = DEBUG_DYLIB.stat().st_mtime_ns
        if any(p.stat().st_mtime_ns > dylib_mtime_ns for p in collect_layout_files()):
            return '冷基线发现工程/Package/资源文件新于 Debug 产物'
    return None


def module_artifact_mtime_ns(mod):
    if not DEBUG_DYLIB.is_file():
        return None
    mtime = DEBUG_DYLIB.stat().st_mtime_ns
    if not mod['is_app']:
        mod_obj = PRODUCTS / f"{mod['name']}.o"
        if not mod_obj.is_file():
            return None
        return min(mtime, mod_obj.stat().st_mtime_ns)
    return mtime


def detect_changed_modules(state, module_files, cold_baseline: bool):
    changed_modules = set()
    for mod in MODULES:
        name = mod['name']
        files = module_files[name]
        if cold_baseline:
            artifact_mtime = module_artifact_mtime_ns(mod)
            if artifact_mtime is None or any(f.stat().st_mtime_ns > artifact_mtime for f in files):
                changed_modules.add(name)
        else:
            snap = snapshot_files(files)
            prev = state.get('modules', {}).get(name, {}).get('files', {})
            if snap != prev:
                changed_modules.add(name)
    return changed_modules


def clear_stale_obj_flags(state):
    if not DEBUG_DYLIB.is_file():
        return
    current_mtime = DEBUG_DYLIB.stat().st_mtime_ns
    if state.get('dylib_mtime_ns') != current_mtime:
        for mod_state in state.get('modules', {}).values():
            mod_state['obj_dir_active'] = False


def capture_baseline_state():
    state = {'modules': {}}
    if DEBUG_DYLIB.is_file():
        state['dylib_mtime_ns'] = DEBUG_DYLIB.stat().st_mtime_ns
    for mod in MODULES:
        files = collect_swift_files(mod)
        state['modules'][mod['name']] = {
            'files': snapshot_files(files),
            'obj_dir_active': False,
        }
    return state


def run_full_bootstrap(layout_stamp: str):
    subprocess.run(['make', 'app'], cwd=ROOT, check=True)
    FAST_ROOT.mkdir(parents=True, exist_ok=True)
    LAYOUT_STAMP.write_text(layout_stamp + '\n')
    daemon_stamp = ROOT / 'build/.daemon-stamp'
    if daemon_stamp.is_file():
        DAEMON_SYNC_STAMP.write_text(daemon_stamp.read_text())
    STATE_FILE.write_text(json.dumps(capture_baseline_state(), indent=2) + '\n')


def collect_module_maps():
    maps = []
    mm_dir = INTERMEDIATES / 'GeneratedModuleMaps'
    if mm_dir.is_dir():
        for p in sorted(mm_dir.glob('*.modulemap')):
            maps.append(str(p))
    return maps


def build_module(mod, files, sdk: str, module_maps: list[str], jobs: int):
    name = mod['name']
    mod_dir = FAST_ROOT / 'modules' / name
    obj_dir = mod_dir / 'obj'
    obj_dir.mkdir(parents=True, exist_ok=True)

    output_map = {'': {'swift-dependencies': str(mod_dir / 'master.swiftdeps')}}
    obj_files = []
    used_stems = {}
    for f in files:
        stem = f.stem
        count = used_stems.get(stem, 0)
        used_stems[stem] = count + 1
        unique = stem if count == 0 else f'{stem}_{count}'
        obj = obj_dir / f'{unique}.o'
        obj_files.append(obj)
        output_map[str(f)] = {
            'object': str(obj),
            'swift-dependencies': str(obj_dir / f'{unique}.swiftdeps'),
            'dependencies': str(obj_dir / f'{unique}.d'),
        }

    map_path = mod_dir / 'output-file-map.json'
    map_path.write_text(json.dumps(output_map))

    swiftmodule_out = PRODUCTS / f'{name}.swiftmodule' / 'arm64-apple-macos.swiftmodule'
    before_abi = sha256_file(swiftmodule_out) if not mod['is_app'] else ''
    module_cache = ROOT / 'build/DerivedData/ModuleCache.noindex'

    cmd = [
        'swiftc', '-incremental', f'-j{jobs}',
        '-module-name', name,
        '-emit-object',
        '-output-file-map', str(map_path),
        '-target', 'arm64-apple-macosx15.0',
        '-sdk', sdk,
        '-swift-version', '6',
        '-Onone', '-g', '-DDEBUG', '-enable-testing',
        '-module-cache-path', str(module_cache),
        '-I', str(PRODUCTS),
        '-F', str(PRODUCTS),
    ]
    for mm in module_maps:
        cmd.extend(['-Xcc', f'-fmodule-map-file={mm}'])
    if not mod['is_app']:
        swiftmodule_out.parent.mkdir(parents=True, exist_ok=True)
        cmd.extend(['-parse-as-library', '-emit-module', '-emit-module-path', str(swiftmodule_out)])
    cmd.extend(str(f) for f in files)

    t0 = time.monotonic()
    subprocess.run(cmd, cwd=ROOT, check=True)
    dt = time.monotonic() - t0
    print(f'  swiftc {name}: {dt:.2f}s', flush=True)

    if not mod['is_app']:
        # Merge module objects into Products/Debug/<name>.o so LinkFileList & xcodebuild stay consistent.
        merged = PRODUCTS / f'{name}.o'
        merged_tmp = PRODUCTS / f'{name}.o.tmp'
        filelist = mod_dir / 'objects.list'
        filelist.write_text('\n'.join(str(o) for o in obj_files) + '\n')
        subprocess.run(
            ['ld', '-r', '-arch', 'arm64', '-filelist', str(filelist), '-o', str(merged_tmp)],
            cwd=ROOT, check=True,
        )
        merged_tmp.replace(merged)
        after_abi = sha256_file(swiftmodule_out)
        return before_abi != after_abi, obj_files
    return False, obj_files


def link_and_sign(app_obj_files, sdk: str, toolchain_swift: str):
    orig_lines = [line.strip() for line in LINK_FILE_LIST.read_text().splitlines() if line.strip()]
    if app_obj_files is not None:
        # Replace PaxConnect.build/*.o entries with fast-dev's freshly compiled app objects.
        kept = [line for line in orig_lines if '/PaxConnect.build/' not in line]
        final_lines = [str(o) for o in app_obj_files] + kept
    else:
        final_lines = orig_lines

    link_list = FAST_ROOT / 'link.list'
    link_list.write_text('\n'.join(final_lines) + '\n')

    tmp_dylib = DEBUG_DYLIB.with_suffix('.dylib.tmp')
    t0 = time.monotonic()
    subprocess.run([
        'clang++', '-dynamiclib',
        '-target', 'arm64-apple-macosx15.0',
        '-isysroot', sdk,
        '-install_name', '@rpath/PaxConnect.debug.dylib',
        '-Wl,-alias,_main,___debug_main_executable_dylib_entry_point',
        '-Wl,-rpath,@executable_path/../Frameworks',
        '-Wl,-rpath,@loader_path',
        f'-L{toolchain_swift}',
        f'-L{sdk}/usr/lib/swift',
        '-L/usr/lib/swift',
        f'-Wl,-filelist,{link_list}',
        '-lz',
        '-o', str(tmp_dylib),
    ], cwd=ROOT, check=True)
    tmp_dylib.replace(DEBUG_DYLIB)
    link_dt = time.monotonic() - t0

    t1 = time.monotonic()
    subprocess.run(['codesign', '--force', '--sign', '-', str(DEBUG_DYLIB)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.run(['codesign', '--force', '--sign', '-', str(APP_BUNDLE)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    sign_dt = time.monotonic() - t1
    print(f'  link: {link_dt:.2f}s | codesign: {sign_dt:.2f}s', flush=True)


def main():
    t_start = time.monotonic()
    FAST_ROOT.mkdir(parents=True, exist_ok=True)
    layout_stamp = compute_layout_stamp()

    reason = needs_full_bootstrap(layout_stamp)
    if reason:
        print(f'fast-dev: {reason}，回退执行一次完整 make app 建基线...', flush=True)
        run_full_bootstrap(layout_stamp)
        print(f'fast-dev: 基线建立完成（{time.monotonic() - t_start:.2f}s）', flush=True)
        return

    # 1. Go daemon fast check (~0.13s if unchanged).
    subprocess.run(['./scripts/build-daemon.sh'], cwd=ROOT, check=True)
    daemon_stamp_file = ROOT / 'build/.daemon-stamp'
    current_daemon = daemon_stamp_file.read_text().strip() if daemon_stamp_file.is_file() else ''
    prev_daemon = DAEMON_SYNC_STAMP.read_text().strip() if DAEMON_SYNC_STAMP.is_file() else ''
    daemon_changed = bool(current_daemon) and current_daemon != prev_daemon

    # 2. Scan local Swift modules (~10ms).
    cold_baseline = not STATE_FILE.is_file()
    if cold_baseline:
        state = capture_baseline_state()
    else:
        state = json.loads(STATE_FILE.read_text())
        clear_stale_obj_flags(state)

    module_files = {mod['name']: collect_swift_files(mod) for mod in MODULES}
    changed_modules = detect_changed_modules(state, module_files, cold_baseline)

    if not changed_modules and not daemon_changed:
        if cold_baseline:
            LAYOUT_STAMP.write_text(layout_stamp + '\n')
            if current_daemon:
                DAEMON_SYNC_STAMP.write_text(current_daemon + '\n')
            STATE_FILE.write_text(json.dumps(state, indent=2) + '\n')
        print(f'fast-dev: Swift 与 Go 均无变更，跳过编译与链接（{time.monotonic() - t_start:.2f}s）', flush=True)
        return

    # Quiesce running Debug app before touching signed binaries inside bundle.
    subprocess.run(['python3', str(ROOT / 'scripts/quiesce-build-app.py'), str(APP_BUNDLE)], check=True)

    if daemon_changed:
        env = os.environ.copy()
        env['BUILT_PRODUCTS_DIR'] = str(PRODUCTS)
        env['CONTENTS_FOLDER_PATH'] = 'PaxConnect.app/Contents'
        env['CONFIGURATION'] = 'Debug'
        env['EXPANDED_CODE_SIGN_IDENTITY'] = '-'
        subprocess.run(['./scripts/bundle-daemon.sh'], cwd=ROOT, env=env, check=True)
        DAEMON_SYNC_STAMP.write_text(current_daemon + '\n')

    if changed_modules:
        sdk = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
        dev_dir = subprocess.check_output(['xcode-select', '-p'], text=True).strip()
        toolchain_swift = f'{dev_dir}/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx'
        module_maps = collect_module_maps()
        jobs = os.cpu_count() or 8

        dirty = set(changed_modules)
        app_obj_files = None
        for mod in MODULES:
            name = mod['name']
            if name not in dirty:
                continue
            files = module_files[name]
            abi_changed, obj_files = build_module(mod, files, sdk, module_maps, jobs)
            state.setdefault('modules', {})[name] = {
                'files': snapshot_files(files),
                'obj_dir_active': True,
            }
            if mod['is_app']:
                app_obj_files = obj_files
            elif abi_changed:
                for downstream in MODULES:
                    if name in downstream['deps']:
                        dirty.add(downstream['name'])

        # If PaxConnect wasn't rebuilt this run but was previously built by fast-dev, reuse its obj files.
        if app_obj_files is None and state.get('modules', {}).get('PaxConnect', {}).get('obj_dir_active'):
            pax_obj_dir = FAST_ROOT / 'modules/PaxConnect/obj'
            if pax_obj_dir.is_dir():
                app_obj_files = sorted(pax_obj_dir.glob('*.o'))

        link_and_sign(app_obj_files, sdk, toolchain_swift)
        if DEBUG_DYLIB.is_file():
            state['dylib_mtime_ns'] = DEBUG_DYLIB.stat().st_mtime_ns
        STATE_FILE.write_text(json.dumps(state, indent=2) + '\n')
    elif daemon_changed:
        subprocess.run(['codesign', '--force', '--sign', '-', str(APP_BUNDLE)], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if cold_baseline:
            if DEBUG_DYLIB.is_file():
                state['dylib_mtime_ns'] = DEBUG_DYLIB.stat().st_mtime_ns
            STATE_FILE.write_text(json.dumps(state, indent=2) + '\n')

    LAYOUT_STAMP.write_text(layout_stamp + '\n')
    if current_daemon:
        DAEMON_SYNC_STAMP.write_text(current_daemon + '\n')
    print(f'fast-dev: 完成（{time.monotonic() - t_start:.2f}s）', flush=True)


if __name__ == '__main__':
    main()
