#!/usr/bin/env bash
# 编译 pax-connectd、pax-core 与两个 MCP 入口（arm64）到 build/。
#
#   ./scripts/build-daemon.sh
#   VERSION=1.2.3 ./scripts/build-daemon.sh        # 注入版本号（进启动自检日志）
#   PAX_FORCE_DAEMON_BUILD=1 ./scripts/build-daemon.sh  # 跳过输入指纹缓存强制重编
#
# 共用协议传输标签；core 的 StartedService 必须有 with_clash_api。
# pax_tun_guard 与 scripts/go.sh 保留固定 sing-tun 路由保护。
set -euo pipefail
cd "$(dirname "$0")/.."
python3 scripts/language-browser-catalog.py --check

VERSION="${VERSION:-0.1.0-dev}"
GO_TAGS="${GO_TAGS:-with_gvisor,with_quic,with_utls},with_clash_api,pax_tun_guard"
OUT="build/pax-connectd"
export GOPROXY="${GOPROXY:-https://goproxy.cn,direct}"

# daemon 依赖生成的 gRPC 代码：缺失时先补齐，避免「改了 proto 忘了生成」的假失败。
if [ ! -d daemon/gen/proto/paxv1 ] || [ ! -d daemon/gen/proto/corev1 ]; then
  echo "--- 生成代码缺失，先跑 gen-proto.sh ---"
  ./scripts/gen-proto.sh
fi

mkdir -p build

# 计算所有 Go 源码、补丁与构建参数的快速指纹；未变更且 4 个产物齐备时直接跳过。
DAEMON_STAMP_FILE="build/.daemon-stamp"
CURRENT_STAMP=$(python3 - "$VERSION" "$GO_TAGS" <<'PY'
import hashlib, os, sys
from pathlib import Path

version, go_tags = sys.argv[1], sys.argv[2]
h = hashlib.sha256(f"{version}\0{go_tags}\0".encode())

def walk_meta(root: Path):
    entries = []
    stack = [root]
    while stack:
        cur = stack.pop()
        try:
            with os.scandir(cur) as it:
                for e in it:
                    if e.name.startswith('.') or e.name == 'vendor':
                        continue
                    if e.is_dir(follow_symlinks=False):
                        stack.append(Path(e.path))
                    elif e.is_file(follow_symlinks=False):
                        st = e.stat(follow_symlinks=False)
                        entries.append((e.path, st.st_size, st.st_mtime_ns))
        except FileNotFoundError:
            pass
    entries.sort()
    for path, size, mtime_ns in entries:
        h.update(f"{path}:{size}:{mtime_ns}\n".encode())

walk_meta(Path("daemon"))
walk_meta(Path("patches"))
for extra in ("scripts/build-daemon.sh", "scripts/prepare-tun-module.py", "scripts/prepare-box-module.py"):
    p = Path(extra)
    if p.is_file():
        st = p.stat()
        h.update(f"{extra}:{st.st_size}:{st.st_mtime_ns}\n".encode())
print(h.hexdigest())
PY
)

if [ -z "${PAX_FORCE_DAEMON_BUILD:-}" ] \
  && [ -f "$DAEMON_STAMP_FILE" ] \
  && [ "$(cat "$DAEMON_STAMP_FILE")" = "$CURRENT_STAMP" ] \
  && [ -x build/pax-connectd ] && [ -x build/pax-core ] \
  && [ -x build/pax-mcp ] && [ -x build/pax-mcp-launcher ]; then
  echo "--- daemon 产物已是最新（${VERSION}），跳过重编 ---"
  exit 0
fi

# 一次性准备 sing-tun / sing-box 补丁（命中 stamp 时 ~15ms），避免 4 个并行构建重复调用。
python3 scripts/prepare-tun-module.py >/dev/null
python3 scripts/prepare-box-module.py >/dev/null

echo "--- 编译多入口统一二进制 pax-connectd（${VERSION}），并软链 pax-core / pax-mcp / pax-mcp-launcher ---"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
export CGO_CFLAGS="${CGO_CFLAGS:+${CGO_CFLAGS} }-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
export CGO_LDFLAGS="${CGO_LDFLAGS:+${CGO_LDFLAGS} }-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
(cd daemon && GOOS=darwin GOARCH=arm64 go build \
  -tags "${GO_TAGS}" -trimpath \
  -ldflags "-s -w -X main.version=${VERSION}" \
  -o "../${OUT}" ./cmd/pax-connectd)

for name in pax-core pax-mcp pax-mcp-launcher; do
  ln -sf "pax-connectd" "build/${name}"
done

printf '%s\n' "$CURRENT_STAMP" > "${DAEMON_STAMP_FILE}.tmp"
mv "${DAEMON_STAMP_FILE}.tmp" "${DAEMON_STAMP_FILE}"

echo "  $(file "${OUT}" | sed 's/^[^:]*: //')"
echo "  $(du -h "${OUT}" | cut -f1)  ${OUT}"
