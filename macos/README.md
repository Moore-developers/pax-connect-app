# macOS App 工程与本地开发指南

工程入口为 `macos/PaxConnect.xcodeproj`（共享 scheme `PaxConnect`），目标平台 **macOS 15.0+（Apple Silicon `arm64`）**，全纯代码 AppKit（Swift 6，零 SwiftUI / XIB / Storyboard）。

## 1. 模块分层

依赖关系严格单向，业务层不直接接触 `sing-box` 类型或特权系统命令：

```text
PaxConnect (App 壳：常驻菜单栏 MenuBarController + 按需创建/关窗销毁的主窗)
  └─ Features (概览 / 线路 / 分流 / 日志 / 流量 / AI 用量 / 设置 / 关于)
       ├─ PaxUI (PaxTheme / PaxCard / PaxButton / PaxDataTable / PaxCharts)
       └─ PaxCore (领域 Stores / Intent / 只读直查 PaxReadStore / live.shm 消费)
            └─ PaxClient (12B UDS 裸帧通信 / 协议映射)
                 └─ PaxProto (由 api/*.proto 生成)
```

详细架构与渲染边界见 [docs/architecture/app.md](../docs/architecture/app.md) 与 `docs/ui/design-system.md`。

## 2. 本地构建

前置依赖：Apple Silicon Mac（macOS 15.0+）、Xcode 26+（Swift 6）、Go 1.26.x、Python 3、`patch`。

```sh
# 1. 编译统一 Go 引擎 pax-engine 与轻量独立 CLI (pax-mcp / pax-ai-helper)
make daemon

# 2. 编译并组装完整 Debug App（自动递增构建号、内嵌引擎、rulesets 与许可）
make app
```

- 产物路径：`build/DerivedData/Build/Products/Debug/PaxConnect.app`（本地 ad-hoc 签名，非沙盒）。
- 直接在 Xcode 内编译前，请先执行一次 `make daemon`；TUN 能力依赖 `scripts/go.sh` 注入的校验补丁与 `pax_tun_guard` build tag。
- 改 `api/*.proto` 后运行 `scripts/gen-proto.sh` 同步 Go 与 Swift 生成代码。

## 3. 隔离真机体验与调试

日常开发与 UI 验收默认使用隔离环境，**不抢占正式 LaunchDaemon，不污染本机正式数据**：

```sh
# 首次或改动代码后重编并启动隔离体验（只读热备份至 build/demo-data）
DEMO_REBUILD=1 make demo

# 未改代码仅重启体验实例
make demo
```

- **默认连接策略**：未设置 `PAX_SOCKET` 时，App 优先直连已安装的 root `pax-engine`（`/var/run/pax-engine/engine.sock`）；未安装时以冷启动免密模式拉起 `pax-engine --engine --unprivileged`，开启代理时一次授权升级为单一 root LaunchDaemon（`dev.moore.pax-engine`）。
- **Xcode 连接外部调试引擎**：Product → Scheme → Edit Scheme → Run → Arguments，勾选 `PAX_SOCKET=/tmp/pax-dev/pax.sock`。
- **正式交付重启**：仅在需要替换/重启本机正式版时执行 `make relaunch`。

## 4. 测试、检查与 UI 截图验收

```sh
make test                              # 全量 Go + Swift 测试（启用 CAS 缓存）
make test-swift PKG=PaxCore FILTER=    # 定向 Swift 单测（PaxClient / PaxCore）
scripts/check.sh --plan                # 查看当前改动触发的最小检查集
make lint                              # golangci-lint + swift-format + 单文件体积检查
scripts/ui-shot.sh --click 概览 --out .scratch/shot.png   # 实窗 UI 截图验收
```

> 历史早期开发日志（2026-10 切片记录）已封存于 git tag `archive/docs-2026-12-26:macos/README.md`。
