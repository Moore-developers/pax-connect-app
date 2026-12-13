#!/usr/bin/env bash
# 把已编译的 pax-connectd / pax-core / MCP 放进 App bundle 的 Contents/MacOS/ 并重新签名。
#
# 由 Xcode 的 Run Script 阶段调用（架构 §17：由内向外签名 daemon → App）：
#   "${SRCROOT}/../scripts/bundle-daemon.sh"
#
# 优化：Debug 增量构建下通过输入指纹跳过未变更的拷贝/签名/哈希；变更或 Release 时
# 用 APFS CoW 克隆（cp -c）与 4 路并行 codesign + 单次 Python 计算指纹。
set -euo pipefail
cd "$(dirname "$0")/.."

SOURCE="${SOURCE:-build/pax-connectd}"
: "${BUILT_PRODUCTS_DIR:?需要在 Xcode 构建环境里运行（或手动设置 BUILT_PRODUCTS_DIR）}"
: "${CONTENTS_FOLDER_PATH:?需要在 Xcode 构建环境里运行（或手动设置 CONTENTS_FOLDER_PATH）}"

DESTINATION="${BUILT_PRODUCTS_DIR}/${CONTENTS_FOLDER_PATH}/MacOS"
RESOURCES="${BUILT_PRODUCTS_DIR}/${CONTENTS_FOLDER_PATH}/Resources"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[ -n "${IDENTITY}" ] || IDENTITY="-"
CONFIG="${CONFIGURATION:-${PAX_BUILD_CONFIGURATION:-Debug}}"

for bin in "${SOURCE}" build/pax-core build/pax-mcp build/pax-mcp-launcher; do
  if [ ! -x "$bin" ]; then
    echo "error: 找不到 ${bin}；先运行 make daemon" >&2
    exit 1
  fi
done

STAMP_FILE="build/.bundle-stamp-${CONFIG}"
BUNDLE_STAMP=$(python3 - "$SOURCE" "$IDENTITY" "$DESTINATION" "$RESOURCES" <<'PY'
import hashlib, sys
from pathlib import Path

source, identity, dst, res = sys.argv[1:5]
h = hashlib.sha256(f"{identity}\0{dst}\0{res}\0".encode())
files = [
    Path(source), Path("build/pax-core"), Path("build/pax-mcp"), Path("build/pax-mcp-launcher"),
    Path("macos/PaxConnect/Resources/LaunchDaemons/dev.moore.pax-connect.daemon.plist"),
    Path("scripts/bundle-daemon.sh"), Path("scripts/mcp-notices.py"),
    Path("daemon/go.mod"), Path("daemon/go.sum"),
    Path("docs/release/release-notes.json"),
]
for directory in (Path("rulesets"), Path("third_party/licenses")):
    if directory.is_dir():
        files.extend(sorted(p for p in directory.iterdir() if p.is_file()))
for p in files:
    if p.is_file():
        st = p.stat()
        h.update(f"{p}:{st.st_size}:{st.st_mtime_ns}\n".encode())
print(h.hexdigest())
PY
)

if [ "$CONFIG" != "Release" ] \
  && [ -f "$STAMP_FILE" ] && [ "$(cat "$STAMP_FILE")" = "$BUNDLE_STAMP" ] \
  && [ -x "${DESTINATION}/pax-connectd" ] && [ -x "${DESTINATION}/pax-core" ] \
  && [ -x "${DESTINATION}/pax-mcp" ] && [ -x "${DESTINATION}/pax-mcp-launcher" ] \
  && [ -f "${RESOURCES}/core-fingerprint.txt" ] && [ -f "${RESOURCES}/daemon-fingerprint.txt" ] \
  && [ -f "${RESOURCES}/daemon-version.txt" ] && [ -f "${RESOURCES}/kernel-version.txt" ] \
  && [ -f "${RESOURCES}/mcp-fingerprints.json" ] && [ -f "${RESOURCES}/licenses/mcp/inventory.json" ]; then
  echo "bundle-daemon: 产物与资源未变化，跳过重复拷贝与签名"
  exit 0
fi

clone_file() {
  rm -f "$2"
  cp -c "$1" "$2" 2>/dev/null || cp "$1" "$2"
}

mkdir -p "${DESTINATION}" "${RESOURCES}/rulesets" "${RESOURCES}/licenses"

# 1. APFS CoW 克隆多入口统一二进制 pax-connectd 并签名，其余 3 个入口以相对软链共享同一二进制（省 ~60 MB）。
clone_file "${SOURCE}" "${DESTINATION}/pax-connectd"
echo "codesign embedded multi-call binary with identity=${IDENTITY}"
codesign --force --options runtime --timestamp=none --sign "${IDENTITY}" "${DESTINATION}/pax-connectd"
for name in pax-core pax-mcp pax-mcp-launcher; do
  ln -sf "pax-connectd" "${DESTINATION}/${name}"
done

# 2. 静态路由规则与许可（使用 APFS 克隆，极低 I/O）。
for f in rulesets/*.srs rulesets/manifest.json; do
  clone_file "$f" "${RESOURCES}/rulesets/$(basename "$f")"
done
for f in third_party/licenses/*.txt; do
  clone_file "$f" "${RESOURCES}/licenses/$(basename "$f")"
done
if [ -f docs/release/release-notes.json ]; then
  clone_file docs/release/release-notes.json "${RESOURCES}/release-highlights.json"
fi

# 3. 单次 Python 计算全部指纹并校验嵌入版本，同时刷新 MCP 依赖许可（带缓存）。
python3 - "$DESTINATION" "$RESOURCES" <<'PY'
import hashlib, json, subprocess, sys
from pathlib import Path

dst, res = map(Path, sys.argv[1:])

def sha256(*paths):
    h = hashlib.sha256()
    for p in paths:
        h.update(p.read_bytes())
    return h.hexdigest()

plist = Path('macos/PaxConnect/Resources/LaunchDaemons/dev.moore.pax-connect.daemon.plist')
(res / 'core-fingerprint.txt').write_text(sha256(dst / 'pax-core') + '\n')
(res / 'daemon-fingerprint.txt').write_text(sha256(dst / 'pax-connectd', plist) + '\n')

daemon_ver = subprocess.check_output([str(dst / 'pax-connectd'), '--version'], text=True).strip()
if not daemon_ver:
    raise SystemExit('error: embedded daemon version is empty')
(res / 'daemon-version.txt').write_text(daemon_ver + '\n')

daemon_kernel = subprocess.check_output([str(dst / 'pax-connectd'), '--kernel-version'], text=True).strip()
core_kernel = subprocess.check_output([str(dst / 'pax-core'), '--kernel-version'], text=True).strip()
if daemon_kernel != core_kernel:
    raise SystemExit('error: embedded kernel versions differ')
(res / 'kernel-version.txt').write_text(daemon_kernel + '\n')

mcp_hashes = {name: sha256(dst / name) for name in ('pax-mcp', 'pax-mcp-launcher')}
(res / 'mcp-fingerprints.json').write_text(json.dumps(mcp_hashes, indent=2) + '\n')
PY

python3 scripts/mcp-notices.py "$RESOURCES/licenses/mcp"
printf '%s\n' "$BUNDLE_STAMP" > "${STAMP_FILE}.tmp"
mv "${STAMP_FILE}.tmp" "${STAMP_FILE}"
