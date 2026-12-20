#!/usr/bin/env bash
# 把已编译的 pax-engine / pax-mcp / pax-mcp-launcher 放进 App bundle 的 Contents/MacOS/ 并重新签名。
#
# 由 Xcode 的 Run Script 阶段调用（架构 §17：由内向外签名 daemon → App）：
#   "${SRCROOT}/../scripts/bundle-daemon.sh"
#
# 优化：Debug 增量构建下通过输入指纹跳过未变更的拷贝/签名/哈希；变更或 Release 时
# 用 APFS CoW 克隆（cp -c）与 4 路并行 codesign + 单次 Python 计算指纹。
set -euo pipefail
cd "$(dirname "$0")/.."

SOURCE="${SOURCE:-build/pax-engine}"
: "${BUILT_PRODUCTS_DIR:?需要在 Xcode 构建环境里运行（或手动设置 BUILT_PRODUCTS_DIR）}"
: "${CONTENTS_FOLDER_PATH:?需要在 Xcode 构建环境里运行（或手动设置 CONTENTS_FOLDER_PATH）}"

DESTINATION="${BUILT_PRODUCTS_DIR}/${CONTENTS_FOLDER_PATH}/MacOS"
RESOURCES="${BUILT_PRODUCTS_DIR}/${CONTENTS_FOLDER_PATH}/Resources"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[ -n "${IDENTITY}" ] || IDENTITY="-"
CONFIG="${CONFIGURATION:-${PAX_BUILD_CONFIGURATION:-Debug}}"

for bin in "${SOURCE}" build/pax-mcp build/pax-mcp-launcher build/pax-ai-helper; do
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
    Path(source), Path("build/pax-mcp"), Path("build/pax-mcp-launcher"), Path("build/pax-ai-helper"),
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
  && [ -x "${DESTINATION}/pax-engine" ] \
  && [ -x "${DESTINATION}/pax-mcp" ] && [ -x "${DESTINATION}/pax-mcp-launcher" ] \
  && [ -x "${DESTINATION}/pax-ai-helper" ] \
  && [ -f "${RESOURCES}/core-fingerprint.txt" ] && [ -f "${RESOURCES}/daemon-fingerprint.txt" ] \
  && [ -f "${RESOURCES}/daemon-version.txt" ] && [ -f "${RESOURCES}/kernel-version.txt" ] \
  && [ -f "${RESOURCES}/engine-identity.json" ] \
  && [ -f "${RESOURCES}/mcp-fingerprints.json" ] && [ -f "${RESOURCES}/licenses/mcp/inventory.json" ]; then
  echo "bundle-daemon: 产物与资源未变化，跳过重复拷贝与签名"
  exit 0
fi

clone_file() {
  rm -f "$2"
  cp -c "$1" "$2" 2>/dev/null || cp "$1" "$2"
}

mkdir -p "${DESTINATION}" "${RESOURCES}/rulesets" "${RESOURCES}/licenses"

# 1. APFS CoW 克隆双权限统一引擎 pax-engine 并签名；
#    pax-mcp（含 pax-mcp-launcher 与 pax-ai-helper 软链）共享单一轻量二进制（零 sing-box / gRPC）。
rm -f "${DESTINATION}/pax-connectd" "${DESTINATION}/pax-core" "${DESTINATION}/pax-ai-helper" "${DESTINATION}/pax-mcp-launcher"
clone_file "${SOURCE}" "${DESTINATION}/pax-engine"
echo "codesign embedded pax-engine binary with identity=${IDENTITY}"
codesign --force --options runtime --timestamp=none --sign "${IDENTITY}" "${DESTINATION}/pax-engine"
clone_file "build/pax-mcp" "${DESTINATION}/pax-mcp"
codesign --force --options runtime --timestamp=none --sign "${IDENTITY}" "${DESTINATION}/pax-mcp"
ln -sf "pax-mcp" "${DESTINATION}/pax-mcp-launcher"
ln -sf "pax-mcp" "${DESTINATION}/pax-ai-helper"

# 1b. 单 UI 进程架构下不再嵌入独立 PaxMenuAgent.app；主动清理历史增量构建残留。
HELPERS="${BUILT_PRODUCTS_DIR}/${CONTENTS_FOLDER_PATH}/Helpers"
rm -rf "${HELPERS}/PaxMenuAgent.app"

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
(res / 'core-fingerprint.txt').write_text(sha256(dst / 'pax-engine') + '\n')
(res / 'daemon-fingerprint.txt').write_text(sha256(dst / 'pax-engine', plist) + '\n')

daemon_ver = subprocess.check_output([str(dst / 'pax-engine'), '--version'], text=True).strip()
if not daemon_ver:
    raise SystemExit('error: embedded pax-engine version is empty')
(res / 'daemon-version.txt').write_text(daemon_ver + '\n')

core_kernel = subprocess.check_output([str(dst / 'pax-engine'), '--kernel-version'], text=True).strip()
(res / 'kernel-version.txt').write_text(core_kernel + '\n')

engine_id_raw = subprocess.check_output([str(dst / 'pax-engine'), '--engine-identity'], text=True).strip()
engine_id = json.loads(engine_id_raw)
if not isinstance(engine_id.get('fingerprint'), str) or not engine_id['fingerprint']:
    raise SystemExit(f'error: invalid engine fingerprint in {engine_id_raw!r}')
if not isinstance(engine_id.get('protocol'), int) or isinstance(engine_id.get('protocol'), bool) or engine_id['protocol'] <= 0:
    raise SystemExit(f'error: invalid engine protocol in {engine_id_raw!r}')
(res / 'engine-identity.json').write_text(json.dumps(engine_id) + '\n')

mcp_hashes = {name: sha256(dst / name) for name in ('pax-mcp', 'pax-mcp-launcher', 'pax-ai-helper')}
(res / 'mcp-fingerprints.json').write_text(json.dumps(mcp_hashes, indent=2) + '\n')
PY

python3 scripts/mcp-notices.py "$RESOURCES/licenses/mcp"
printf '%s\n' "$BUNDLE_STAMP" > "${STAMP_FILE}.tmp"
mv "${STAMP_FILE}.tmp" "${STAMP_FILE}"
