#!/usr/bin/env bash
# 极速增量 Debug 构建并重启（绕过 xcodebuild 启动开销，改 1 行 Swift 约 1–2s）。
# 若 DerivedData 为冷态或工程/资源/Package.swift 变更，会自动回退执行一次完整 make app 建基线。
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE="$PWD/build/DerivedData/Build/Products/Debug/PaxConnect.app"
python3 scripts/fast-dev.py
open "$BUNDLE"
