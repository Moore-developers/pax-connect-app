#!/usr/bin/env bash
# Release 打包完成后自动清理过程文件与 Debug App（绝对不触碰本机用户数据、构建号与最终发布产物）。
#
# 用法：
#   ./scripts/clean-after-release.sh [smart|all|none]
#
# 模式：
#   smart（默认）：清理 Debug App、Release 临时产物、Intermediates、Index、Logs、Go 副本、
#                  staging/dmg 临时目录与 macos/Packages/*/.build；保留轻量 Compilation Cache、
#                  SDK 预编译模块与 SourcePackages，让下次构建依然秒级。
#   all          ：在 smart 基础上彻底清空 build/DerivedData 与 .tools/{xcode,dmg,mcp-notices}-cache。
#   none         ：跳过清理。
#
# 绝对保护（永不触碰）：
#   - ~/Library/Application Support/Pax Connect/、~/.pax/、~/Library/Preferences/、/Applications/PaxConnect.app
#   - build/app-build-number（本机递增构建号）
#   - build/releases/（最终 Release 交付产物）
set -euo pipefail

MODE="${1:-${PAX_RELEASE_CLEAN:-smart}}"
case "$MODE" in
  none)
    echo "clean-after-release: mode=none，跳过清理"
    exit 0
    ;;
  smart|all) ;;
  *)
    echo "error: invalid clean mode '$MODE' (expected smart|all|none)" >&2
    exit 1
    ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# 白名单安全删除：只允许删除仓库内 build/、macos/Packages/*/.build 或 .tools/*-cache。
safe_rm() {
  local target="$1"
  [ -e "$target" ] || [ -L "$target" ] || return 0
  case "$target" in
    "$ROOT/build/app-build-number"|"$ROOT/build/releases"|"$ROOT/build/releases/"*)
      echo "error: refusing to remove protected path: $target" >&2
      exit 1
      ;;
    "$ROOT/build/"*|"$ROOT/macos/Packages/"*"/.build"|"$ROOT/.tools/"*"-cache"|"$ROOT/.tools/fast-dev")
      rm -rf "$target"
      ;;
    *)
      echo "error: refusing to remove path outside allowlist: $target" >&2
      exit 1
      ;;
  esac
}

measure_kb() {
  local total=0 kb
  for p in "$ROOT/build" "$ROOT/macos/Packages"/*/.build "$ROOT/.tools/xcode-cache" "$ROOT/.tools/dmg-cache" "$ROOT/.tools/mcp-notices-cache"; do
    if [ -e "$p" ]; then
      kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
      total=$((total + ${kb:-0}))
    fi
  done
  echo "$total"
}

BEFORE_KB=$(measure_kb)

# 1. 若 Debug App 存在，先核验身份并优雅退出，再清理。
DEBUG_APP="$ROOT/build/DerivedData/Build/Products/Debug/PaxConnect.app"
EXPECTED_ID="${PAX_BUILD_BUNDLE_ID:-dev.moore.PaxConnect}"
if [ -d "$DEBUG_APP" ]; then
  found_id=$(python3 -I - "$DEBUG_APP/Contents/Info.plist" <<'PY'
import plistlib, sys
try:
    with open(sys.argv[1], 'rb') as f:
        print(plistlib.load(f).get('CFBundleIdentifier', ''))
except FileNotFoundError:
    pass
PY
)
  if [ "$found_id" != "$EXPECTED_ID" ]; then
    echo "error: $DEBUG_APP 的 CFBundleIdentifier 是 '${found_id}'，不是 '${EXPECTED_ID}'；拒绝清理" >&2
    exit 1
  fi
  python3 "$ROOT/scripts/quiesce-build-app.py" "$DEBUG_APP"
fi

# 2. 清理 Debug/Release 中间产物、Go 副本与临时目录。
for target in \
  "$ROOT/build/DerivedData/Build/Products/Debug" \
  "$ROOT/build/DerivedData/Build/Products/Release" \
  "$ROOT/build/DerivedData/Build/Intermediates.noindex" \
  "$ROOT/build/DerivedData/Index.noindex" \
  "$ROOT/build/DerivedData/Logs" \
  "$ROOT/build/pax-connectd" \
  "$ROOT/build/pax-engine" \
  "$ROOT/build/pax-core" \
  "$ROOT/build/pax-mcp" \
  "$ROOT/build/pax-mcp-launcher" \
  "$ROOT/build/pax-ai-helper" \
  "$ROOT/build/ui-shot" \
  "$ROOT/build/.daemon-stamp" \
  "$ROOT/build/.engine-stamp" \
  "$ROOT/build/.mcp-stamp" \
  "$ROOT/build/.bundle-stamp-Debug" \
  "$ROOT/build/.bundle-stamp-Release" \
  "$ROOT/.tools/fast-dev"; do
  safe_rm "$target"
done

for tmp in "$ROOT/build"/release-stage.* "$ROOT/build"/release-dmg-*; do
  [ -e "$tmp" ] && safe_rm "$tmp"
done

for pkg_build in "$ROOT/macos/Packages"/*/.build; do
  [ -e "$pkg_build" ] && safe_rm "$pkg_build"
done

# 3. all 模式额外清空剩余的 DerivedData 与持久化编译缓存。
if [ "$MODE" = "all" ]; then
  safe_rm "$ROOT/build/DerivedData"
  safe_rm "$ROOT/.tools/xcode-cache"
  safe_rm "$ROOT/.tools/dmg-cache"
  safe_rm "$ROOT/.tools/mcp-notices-cache"
fi

AFTER_KB=$(measure_kb)
FREED_MB=$(python3 -c "print(f'{max(0, ($BEFORE_KB - $AFTER_KB)) / 1024:.1f}')")
REMAIN_MB=$(python3 -c "print(f'{$AFTER_KB / 1024:.1f}')")
echo "clean-after-release (${MODE}): 已释放 ${FREED_MB} MB，剩余构建目录占用 ${REMAIN_MB} MB（已保留 build/releases/、build/app-build-number 与全部本机用户数据）"
