#!/usr/bin/env bash
# 编译双权限统一引擎 pax-engine 与独立 pax-mcp（arm64）到 build/。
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
OUT="build/pax-engine"
export GOPROXY="${GOPROXY:-https://goproxy.cn,direct}"

# daemon 依赖生成的 gRPC 代码：缺失时先补齐，避免「改了 proto 忘了生成」的假失败。
if [ ! -d daemon/gen/proto/paxv1 ] || [ ! -d daemon/gen/proto/corev1 ]; then
  echo "--- 生成代码缺失，先跑 gen-proto.sh ---"
  ./scripts/gen-proto.sh
fi

mkdir -p build

# 独立计算 pax-engine 与 pax-mcp 的输入指纹；仅重编变更目标，且 pax-engine 指纹不含 App VERSION。
ENGINE_STAMP_FILE="build/.engine-stamp"
MCP_STAMP_FILE="build/.mcp-stamp"
DAEMON_STAMP_FILE="build/.daemon-stamp"
read_stamps=$(python3 - "$VERSION" "$GO_TAGS" <<'PY'
import hashlib, os, subprocess, sys
from pathlib import Path

version, go_tags = sys.argv[1], sys.argv[2]
go_version = subprocess.check_output(['go', 'version'], cwd='daemon', text=True).strip()

def local_pkg_dirs(pkg: str):
    out = subprocess.check_output(
        ['go', 'list', '-f', '{{.ImportPath}}\t{{.Dir}}', '-deps', pkg],
        cwd='daemon', text=True,
    )
    rows = []
    for line in sorted(out.splitlines()):
        imp, d = line.split('\t', 1)
        if imp.startswith('pax-connect/'):
            rows.append((imp, Path(d)))
    return rows

def hash_dir_meta(h, root: Path, recursive: bool = True):
    entries = []
    if not root.is_dir():
        return
    if recursive:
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
    else:
        for e in os.scandir(root):
            if e.name.startswith('.') or not e.is_file(follow_symlinks=False):
                continue
            st = e.stat(follow_symlinks=False)
            entries.append((e.path, st.st_size, st.st_mtime_ns))
    entries.sort()
    for path, size, mtime_ns in entries:
        h.update(f"{path}:{size}:{mtime_ns}\n".encode())

def hash_file_meta(h, rel: str):
    p = Path(rel)
    if p.is_file():
        st = p.stat()
        h.update(f"{rel}:{st.st_size}:{st.st_mtime_ns}\n".encode())

plist_rel = "macos/PaxConnect/Resources/LaunchDaemons/dev.moore.pax-connect.daemon.plist"

he = hashlib.sha256(f"{version}\0{go_tags}\0{go_version}\0".encode())
for imp, d in local_pkg_dirs('./cmd/pax-engine'):
    he.update(f"pkg:{imp}\n".encode())
    hash_dir_meta(he, d, recursive=False)
hash_file_meta(he, 'daemon/go.mod')
hash_file_meta(he, 'daemon/go.sum')
hash_dir_meta(he, Path('patches'), recursive=True)
hash_dir_meta(he, Path('rulesets'), recursive=True)
hash_file_meta(he, plist_rel)
for extra in ('scripts/build-daemon.sh', 'scripts/prepare-tun-module.py', 'scripts/prepare-box-module.py'):
    hash_file_meta(he, extra)
engine_stamp = he.hexdigest()

hm = hashlib.sha256(f"{go_version}\0nogrpc\0".encode())
for imp, d in local_pkg_dirs('./cmd/pax-mcp'):
    hm.update(f"pkg:{imp}\n".encode())
    hash_dir_meta(hm, d, recursive=False)
hash_file_meta(hm, 'daemon/go.mod')
hash_file_meta(hm, 'daemon/go.sum')
hash_file_meta(hm, 'scripts/build-daemon.sh')
mcp_stamp = hm.hexdigest()

combined = hashlib.sha256(f"{engine_stamp}\n{mcp_stamp}\n".encode()).hexdigest()
print(engine_stamp)
print(mcp_stamp)
print(combined)
PY
)
ENGINE_STAMP=$(printf '%s\n' "$read_stamps" | sed -n '1p')
MCP_STAMP=$(printf '%s\n' "$read_stamps" | sed -n '2p')
CURRENT_STAMP=$(printf '%s\n' "$read_stamps" | sed -n '3p')

need_engine=0
need_mcp=0
if [ -n "${PAX_FORCE_DAEMON_BUILD:-}" ] \
  || [ ! -f "$ENGINE_STAMP_FILE" ] \
  || [ "$(cat "$ENGINE_STAMP_FILE")" != "$ENGINE_STAMP" ] \
  || [ ! -x build/pax-engine ]; then
  need_engine=1
fi
if [ -n "${PAX_FORCE_DAEMON_BUILD:-}" ] \
  || [ ! -f "$MCP_STAMP_FILE" ] \
  || [ "$(cat "$MCP_STAMP_FILE")" != "$MCP_STAMP" ] \
  || [ ! -x build/pax-mcp ] || [ ! -x build/pax-mcp-launcher ] \
  || [ ! -x build/pax-ai-helper ]; then
  need_mcp=1
fi

if [ "$need_engine" -eq 0 ] && [ "$need_mcp" -eq 0 ]; then
  echo "--- daemon 产物已是最新（${VERSION}），跳过重编 ---"
  for bin in pax-engine pax-mcp; do
    bytes=$(wc -c < "build/${bin}" | tr -d ' ')
    echo "build-metric: name=${bin} wall_ms=0 cache=hit bytes=${bytes}"
  done
  printf '%s\n' "$CURRENT_STAMP" > "${DAEMON_STAMP_FILE}.tmp"
  mv "${DAEMON_STAMP_FILE}.tmp" "${DAEMON_STAMP_FILE}"
  exit 0
fi

export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-15.0}"
export CGO_CFLAGS="${CGO_CFLAGS:+${CGO_CFLAGS} }-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
export CGO_LDFLAGS="${CGO_LDFLAGS:+${CGO_LDFLAGS} }-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"

metric_dir=$(mktemp -d "${TMPDIR:-/tmp}/pax-build-metrics.XXXXXX")
trap 'rm -rf "$metric_dir"' EXIT

build_one() {
  local name="$1" pkg="$2" tags="$3" ldflags="$4"
  local t0 t1 ms bytes
  t0=$(python3 -c 'import time; print(int(time.monotonic()*1000))')
  if (cd daemon && GOOS=darwin GOARCH=arm64 go build \
    -tags "${tags}" -trimpath -ldflags "${ldflags}" \
    -o "../build/${name}" "${pkg}"); then
    t1=$(python3 -c 'import time; print(int(time.monotonic()*1000))')
    ms=$((t1 - t0))
    bytes=$(wc -c < "build/${name}" | tr -d ' ')
    echo "build-metric: name=${name} wall_ms=${ms} cache=miss bytes=${bytes}" > "${metric_dir}/${name}"
  else
    return 1
  fi
}

pids=()
if [ "$need_engine" -eq 1 ]; then
  python3 scripts/prepare-tun-module.py >/dev/null
  python3 scripts/prepare-box-module.py >/dev/null
  ENGINE_FINGERPRINT=$(python3 - "$GO_TAGS" <<'PY'
import hashlib, subprocess, sys
from pathlib import Path

go_tags = sys.argv[1]
go_version = subprocess.check_output(['go', 'version'], cwd='daemon', text=True).strip()
deps = subprocess.check_output(
    ['go', 'list', '-f', '{{.ImportPath}}\t{{.Dir}}', '-deps', './cmd/pax-engine'],
    cwd='daemon', text=True,
)
h = hashlib.sha256(f"{go_version}\0{go_tags}\0".encode())
for line in sorted(deps.splitlines()):
    imp, d = line.split('\t', 1)
    if not imp.startswith('pax-connect/'):
        continue
    p = Path(d)
    for f in sorted(p.iterdir()):
        if f.is_file() and f.suffix == '.go' and not f.name.endswith('_test.go'):
            h.update(f"{imp}/{f.name}\0".encode())
            h.update(f.read_bytes())
for rel in (
    'daemon/go.mod',
    'daemon/go.sum',
    'macos/PaxConnect/Resources/LaunchDaemons/dev.moore.pax-connect.daemon.plist',
):
    p = Path(rel)
    if p.is_file():
        h.update(f"{rel}\0".encode())
        h.update(p.read_bytes())
for d in (Path('patches'), Path('rulesets')):
    if d.is_dir():
        for f in sorted(d.rglob('*')):
            if f.is_file() and not any(part.startswith('.') for part in f.parts):
                h.update(f"{f.as_posix()}\0".encode())
                h.update(f.read_bytes())
print(h.hexdigest()[:16])
PY
  )
  echo "--- 编译统一引擎 pax-engine（${VERSION}, fp=${ENGINE_FINGERPRINT}）---"
  rm -f build/pax-connectd build/pax-core build/pax-engine
  build_one "pax-engine" "./cmd/pax-engine" "${GO_TAGS}" "-s -w -X main.version=${VERSION} -X main.engineFingerprint=${ENGINE_FINGERPRINT}" &
  pids+=($!)
else
  bytes=$(wc -c < "build/pax-engine" | tr -d ' ')
  echo "build-metric: name=pax-engine wall_ms=0 cache=hit bytes=${bytes}" > "${metric_dir}/pax-engine"
fi

if [ "$need_mcp" -eq 1 ]; then
  echo "--- 编译多调用轻量 CLI pax-mcp（pax-mcp / pax-mcp-launcher / pax-ai-helper）---"
  rm -f build/pax-mcp build/pax-mcp-launcher build/pax-ai-helper
  build_one "pax-mcp" "./cmd/pax-mcp" "nogrpc" "-s -w" &
  pids+=($!)
else
  bytes=$(wc -c < "build/pax-mcp" | tr -d ' ')
  echo "build-metric: name=pax-mcp wall_ms=0 cache=hit bytes=${bytes}" > "${metric_dir}/pax-mcp"
fi

rc=0
for pid in "${pids[@]}"; do
  wait "$pid" || rc=$?
done
if [ "$rc" -ne 0 ]; then
  echo "error: parallel Go build failed (exit ${rc})" >&2
  exit "$rc"
fi

if [ "$need_mcp" -eq 1 ]; then
  ln -sf "pax-mcp" "build/pax-mcp-launcher"
  ln -sf "pax-mcp" "build/pax-ai-helper"
  printf '%s\n' "$MCP_STAMP" > "${MCP_STAMP_FILE}.tmp"
  mv "${MCP_STAMP_FILE}.tmp" "${MCP_STAMP_FILE}"
fi
if [ "$need_engine" -eq 1 ]; then
  printf '%s\n' "$ENGINE_STAMP" > "${ENGINE_STAMP_FILE}.tmp"
  mv "${ENGINE_STAMP_FILE}.tmp" "${ENGINE_STAMP_FILE}"
fi

printf '%s\n' "$CURRENT_STAMP" > "${DAEMON_STAMP_FILE}.tmp"
mv "${DAEMON_STAMP_FILE}.tmp" "${DAEMON_STAMP_FILE}"

for bin in pax-engine pax-mcp; do
  [ -f "${metric_dir}/${bin}" ] && cat "${metric_dir}/${bin}"
done
echo "  $(file "${OUT}" | sed 's/^[^:]*: //')"
echo "  $(du -h "${OUT}" | cut -f1)  ${OUT}"
echo "  $(du -h "build/pax-mcp" | cut -f1)  build/pax-mcp (multi-call: pax-mcp + pax-mcp-launcher + pax-ai-helper)"
