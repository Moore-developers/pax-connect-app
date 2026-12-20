#!/usr/bin/env bash
# make demo：用 Debug App + 隔离的全场景 Demo 数据启动真机体验环境。
# 规则：
#   1. 永远启动 Debug bundle（build/DerivedData/Build/Products/Debug/PaxConnect.app，
#      CFBundleIdentifier=dev.moore.PaxConnect），绝不误启 Release 包。
#   2. 使用隔离的 PAX_DATA_DIR（默认 /tmp/pax-demo-data），不污染用户正式数据。
#   3. 每次启动自动通过 pax-demo-seed 写入覆盖全场景的真实 SQLite 观测与系统事件。
#
# 可选环境变量：
#   DEMO_DATA_DIR=/tmp/pax-demo-data   隔离数据目录（长度须 < 88 字节以兼容 Unix socket）
#   DEMO_CONNECTIONS=1200              生成的连接条数（压测可设 5000 / 15000）
#   DEMO_REBUILD=0                     设为 1 时强制先跑 make fast / make app 重建
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE="$PWD/build/DerivedData/Build/Products/Debug/PaxConnect.app"
EXPECTED_ID="${PAX_BUILD_BUNDLE_ID:-dev.moore.PaxConnect}"
DEMO_DIR="${DEMO_DATA_DIR:-$PWD/build/demo-data}"
DEMO_CONNECTIONS="${DEMO_CONNECTIONS:-1200}"
DEMO_SOURCE="${DEMO_SOURCE:-real}" # real（默认：在线热备份本机全量真实数据，无真实库时自动回退 seed）| seed
DEMO_SCALE="${DEMO_SCALE:-0}"      # 若 > 0，将隔离 demo 库极速倍增到指定活动记录条数（如 1000000）
DEMO_REBUILD="${DEMO_REBUILD:-0}"

plist_value() {
  python3 -I - "$BUNDLE/Contents/Info.plist" "$1" <<'PY'
import plistlib, sys
try:
    with open(sys.argv[1], 'rb') as f:
        print(plistlib.load(f).get(sys.argv[2], ''))
except FileNotFoundError:
    pass
PY
}

# 清理历史遗留的独立 PaxMenuAgent 进程（现已合并进 PaxConnect 单 UI 进程）
pkill -f "PaxMenuAgent.app/Contents/MacOS/PaxMenuAgent" 2>/dev/null || true

if [ ! -d "$BUNDLE" ] || [ "$DEMO_REBUILD" = "1" ]; then
  if [ -d "$BUNDLE" ]; then
    VERSION=0.1.0-dev ./scripts/build-daemon.sh
    BUILT_PRODUCTS_DIR="$(dirname "$BUNDLE")" CONTENTS_FOLDER_PATH="PaxConnect.app/Contents" CONFIGURATION=Debug ./scripts/bundle-daemon.sh
    python3 scripts/fast-dev.py
    if ! codesign --verify --deep --strict "$BUNDLE" >/dev/null 2>&1; then
      codesign --force --sign - "$BUNDLE"
    fi
  else
    make app
  fi
fi

found_id=$(plist_value CFBundleIdentifier)
if [ "$found_id" != "$EXPECTED_ID" ]; then
  echo "error: $BUNDLE 的 CFBundleIdentifier 是 '${found_id}'，不是 Debug '${EXPECTED_ID}'；拒绝启动" >&2
  exit 1
fi
if ! codesign --verify --deep --strict "$BUNDLE" >/dev/null 2>&1; then
  echo "error: $BUNDLE 签名已损坏（可能单独更新了内嵌 daemon 未重签），请设 DEMO_REBUILD=1 重建" >&2
  exit 1
fi

python3 scripts/quiesce-build-app.py "$BUNDLE"

if [ "$DEMO_SOURCE" = "real" ]; then
  REAL_DIR="$HOME/Library/Application Support/Pax Connect"
  REAL_HISTORY="$REAL_DIR/history"
  if [ ! -f "$REAL_HISTORY/logs.db" ]; then
    echo "--- 未找到本机真实历史库 ($REAL_HISTORY/logs.db)，自动回退 DEMO_SOURCE=seed ---"
    DEMO_SOURCE="seed"
  fi
fi

if [ "$DEMO_SOURCE" = "real" ]; then
  echo "--- 在线热备份本机全量真实数据 -> ${DEMO_DIR}（只读源目录，不影响正式版）---"
  rm -rf "$DEMO_DIR"
  mkdir -p -m 700 "$DEMO_DIR/history/journal"
  for f in "$REAL_DIR"/*.json; do
    [ -f "$f" ] && cp -p "$f" "$DEMO_DIR/"
  done
  for d in AIProfiles LanguagePacks diagnostics; do
    [ -d "$REAL_DIR/$d" ] && cp -Rp "$REAL_DIR/$d" "$DEMO_DIR/"
  done
  if [ -f "$REAL_DIR/ai_usage.db" ]; then
    sqlite3 "$REAL_DIR/ai_usage.db" ".timeout 5000" ".backup '${DEMO_DIR}/ai_usage.db'"
    chmod 600 "$DEMO_DIR/ai_usage.db"
  fi
  sqlite3 "$REAL_HISTORY/logs.db" ".timeout 5000" ".backup '${DEMO_DIR}/history/logs.db'"
  if [ -f "$REAL_HISTORY/traffic.db" ]; then
    sqlite3 "$REAL_HISTORY/traffic.db" ".timeout 5000" ".backup '${DEMO_DIR}/history/traffic.db'"
  fi
  chmod 600 "$DEMO_DIR/history/"*.db
else
  echo "--- 注入全场景 Demo 数据 (${DEMO_CONNECTIONS} 连接 -> ${DEMO_DIR}) ---"
  (cd daemon && ../scripts/go.sh run ./cmd/pax-demo-seed -dir "$DEMO_DIR" -connections "$DEMO_CONNECTIONS")
fi

if [ "$DEMO_SCALE" -gt 0 ] 2>/dev/null; then
  echo "--- 极速扩展隔离历史库至 ${DEMO_SCALE} 条活动记录 ---"
  python3 scripts/scale-demo-logs.py "$DEMO_DIR/history/logs.db" "$DEMO_SCALE"
fi

# 二进程单引擎模式启动：冷启动自动拉起临时 --unprivileged 引擎（engine-unpriv.sock，零密码弹窗），
# 点「开启代理」时先立后破替换为单一隔离 root pax-engine（engine.sock，含 live.shm）。
DEMO_SOCK="${DEMO_DIR}/run/engine.sock"
DEMO_UNPRIV_SOCK="${DEMO_DIR}/run/engine-unpriv.sock"
mkdir -p -m 755 "${DEMO_DIR}/run"
if sudo -n true 2>/dev/null; then
  sudo -n pkill -f "pax-engine --engine.*--socket ${DEMO_SOCK}" 2>/dev/null || true
  sudo -n rm -f "${DEMO_SOCK}" "${DEMO_UNPRIV_SOCK}"
fi

if [ "${PAX_UPDATE_DEMO_PROGRESS:-0}" = "1" ]; then
  open -n --env "PAX_DATA_DIR=${DEMO_DIR}" --env "PAX_UPDATE_DEMO_PROGRESS=1" "$BUNDLE"
else
  open -n --env "PAX_DATA_DIR=${DEMO_DIR}" "$BUNDLE"
fi

for _ in $(seq 1 40); do
  if [ -S "$DEMO_SOCK" ] || [ -S "$DEMO_UNPRIV_SOCK" ]; then break; fi
  sleep 0.2
done
if [ ! -S "$DEMO_SOCK" ] && [ ! -S "$DEMO_UNPRIV_SOCK" ]; then
  echo "error: Debug App 启动后未检测到 Demo socket: ${DEMO_SOCK} / ${DEMO_UNPRIV_SOCK}" >&2
  exit 1
fi
echo "demo: 已以单 UI 进程 + 冷启动免密单引擎模式启动 Debug App (${EXPECTED_ID}, build $(plist_value CFBundleVersion))，PAX_DATA_DIR=${DEMO_DIR}（点开启代理时先立后破升级为单一 root pax-engine）"
