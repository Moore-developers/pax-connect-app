#!/usr/bin/env bash
# A new local package must have a new CFBundleVersion even when marketing version is unchanged.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIGURATION="${PAX_BUILD_CONFIGURATION:-Debug}"
case "$CONFIGURATION" in Debug|Release) ;; *) echo "error: invalid build configuration" >&2; exit 1 ;; esac
python3 scripts/quiesce-build-app.py "$PWD/build/DerivedData/Build/Products/$CONFIGURATION/PaxConnect.app"
mkdir -p build .tools/xcode-cache
BUILD_NUMBER=$(python3 - <<'PY'
import fcntl
import plistlib
from pathlib import Path

state = Path('build/app-build-number')
with state.open('a+') as file:
    fcntl.flock(file, fcntl.LOCK_EX)
    file.seek(0)
    previous = file.read().strip()
    installed = Path('/Applications/PaxConnect.app/Contents/Info.plist')
    number = max(2, int(previous) if previous else 0)
    if installed.exists():
        info = plistlib.loads(installed.read_bytes())
        if info.get('CFBundleIdentifier') == 'dev.moore.PaxConnect':
            value = info.get('CFBundleVersion', '')
            if str(value).isdigit():
                number = max(number, int(value))
    number += 1
    if number > 9999:
        raise SystemExit('Local build sequence exhausted; advance versioning policy before packaging.')
    file.seek(0)
    file.truncate()
    file.write(str(number) + '\n')
    file.flush()
    print(number)
PY
)
set --
if [ -n "${PAX_BUILD_BUNDLE_ID:-}" ]; then
  set -- "$@" "PRODUCT_BUNDLE_IDENTIFIER=${PAX_BUILD_BUNDLE_ID}"
fi
if [ -n "${PAX_RELEASE_VERSION:-}" ]; then
  set -- "$@" "MARKETING_VERSION=${PAX_RELEASE_VERSION}"
fi
# 启用 Xcode Compilation Cache（独立存于 .tools/xcode-cache 跨清理复用），强制仅编 arm64 并关闭 CLI 无需的 Index Store。
set -- "$@" \
  "ARCHS=arm64" \
  "ONLY_ACTIVE_ARCH=YES" \
  "COMPILATION_CACHE_ENABLE_CACHING=YES" \
  "COMPILATION_CACHE_CAS_PATH=$PWD/.tools/xcode-cache" \
  "COMPILER_INDEX_STORE_ENABLE=NO"
if [ "$CONFIGURATION" = "Debug" ]; then
  set -- "$@" "SWIFT_EMIT_LOC_STRINGS=NO"
else
  # Release 瘦身与极限优化：WMO 全模块优化、Full LTO、去反射元数据、死代码消除与符号剥离。
  set -- "$@" \
    "DEPLOYMENT_POSTPROCESSING=YES" \
    "STRIP_INSTALLED_PRODUCT=YES" \
    "STRIP_STYLE=non-global" \
    "COPY_PHASE_STRIP=YES" \
    "DEAD_CODE_STRIPPING=YES" \
    "ENABLE_TESTABILITY=NO" \
    "SWIFT_COMPILATION_MODE=wholemodule" \
    "SWIFT_OPTIMIZATION_LEVEL=-Osize" \
    "SWIFT_REFLECTION_METADATA_LEVEL=without-names" \
    "GCC_OPTIMIZATION_LEVEL=s" \
    "ASSETCATALOG_COMPILER_OPTIMIZATION=space" \
    "LLVM_LTO=YES_THIN"
  if [ -z "${PAX_WITH_DSYM:-}" ]; then
    # 本地 Release 候选不随 DMG 分发 .dSYM；需要符号表时可设 PAX_WITH_DSYM=1。
    set -- "$@" "DEBUG_INFORMATION_FORMAT=dwarf"
  fi
fi

xcodebuild -project macos/PaxConnect.xcodeproj -scheme PaxConnect \
  -configuration "$CONFIGURATION" -derivedDataPath build/DerivedData \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
  CURRENT_PROJECT_VERSION="${BUILD_NUMBER}" "$@" build

# Debug 构建后清理无用日志，防止长期堆积（不影响增量编译命脉）。
if [ "$CONFIGURATION" = "Debug" ]; then
  rm -rf build/DerivedData/Logs build/DerivedData/Index.noindex
else
  # 仅对最终链接完成的可执行文件剥离静态全局符号表（不动中间 .o 目标），并保留 entitlements 重签。
  RELEASE_APP="build/DerivedData/Build/Products/Release/PaxConnect.app"
  if [ -x "${RELEASE_APP}/Contents/MacOS/PaxConnect" ]; then
    strip "${RELEASE_APP}/Contents/MacOS/PaxConnect"
    codesign --force --sign - -o runtime --preserve-metadata=entitlements --generate-entitlement-der "${RELEASE_APP}"
  fi
fi
