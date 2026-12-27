# Pax Connect 性能基线与回归红线（v2.x 活基准）

> 本文为全库与 `README` 性能数据的唯一事实源（SSoT）。早期 1.x / 2.0 迁移过程诊断报告已封存于 git tag `archive/docs-2026-12-26`（`docs/perf/`）。

## 1. 实测硬件与口径

- **测试平台**：Apple Silicon（Apple M1，`darwin/arm64`，macOS 15.0+）
- **产物基线**：`v2.4.0`（build `1906`，Release 构建：`Swift WMO + -Osize + ThinLTO + strip` + ULMO LZMA DMG）
- **核心架构**：二进程单引擎（`PaxConnect.app` 常驻菜单栏 + 按需主窗 + 关窗 `--menubar-only` 静默换班，`pax-engine` 单一 root Go 引擎）

## 2. 核心实测指标

| 指标 | 当前基线 | 底层工程支撑 |
|---|---|---|
| **DMG 安装包体积** | **23.4 MB**（`23,398,349 B` / `22.3 MiB`） | 单一 Go 引擎 `pax-engine` + Apple `NIOTS`（去 BoringSSL）+ ULMO LZMA |
| **`.app` Bundle 体积** | **80.0 MB**（`79,992,938 B` / `76.3 MiB`） | `PaxConnect` 16.9 MB · `pax-engine` 47.5 MB · `pax-mcp` 13.0 MB（`pax-ai-helper` 零体积软链）· `rulesets` 0.15 MB |
| **静默 CPU 占用** | **App `0.0%` · Engine `0.1%`** | 关窗静默换班为轻量菜单栏进程、零后台轮询、按需 Socket Activation |
| **纯后台关窗内存** | **~48–76 MB**（活跃 TUN 实测 `72 MiB` / `~75.5 MB`：App `17 MiB` + 引擎 `55 MiB`；空载引擎回落至 `~28–40 MiB`） | `--menubar-only` 关窗静默换班 + 零脏页 `mmap` 语言包 + Go 内存压力回收 |
| **开窗运行内存** | **~110–155 MB**（首开概览实测 `124 MiB` / `~130 MB`：App `63 MiB` + 引擎 `61 MiB`） | 窗口可见性门控 Liquid Glass + 零 `IOSurface` 纯 `CALayer` 行/表头 + 切页即时收缩 SQLite 读缓存 |
| **开关代理与路由查询** | **0.22 ms**（较子进程方案提速 `1,600×`） | 零子进程 `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` 直调 |
| **百万条日志与 120Hz UI** | **< 15 ms 切页 · 零闪白** | `4 KB live.shm` 共享内存 + 只读 SQLite WAL mmap + ProMotion 120Hz GPU 图表 |
| **AI 会话分析直读** | **< 1 ms**（消除 1000–1400 ms 卡顿） | 限额基线、Protobuf 快照与累计汇总物化落盘，Swift 侧进程内 mmap 直读 |
| **本地 MCP 热路径** | **0.12–0.15 ms · 10 核心工具** | 持久化 Unix Socket HTTP/2 长连接池、零子进程、零 `grpc-go`/`sing-box` 依赖 |

## 3. 自动化性能门禁（`scripts/perf-gate.sh`）

发版或涉及引擎/UI 内存路径改动时，运行 `scripts/perf-gate.sh` 采集各进程 `phys_footprint`、多采样静默 CPU% 与 `.app` 体积：

```sh
./scripts/perf-gate.sh --mode all --preset v1 --idle-seconds 5
```

| 预设 | 总内存上限 | 静默 CPU 上限 | `.app` 体积上限 | 适用场景 |
|---|---|---|---|---|
| `v1` | `360 MB` | `1.0%` | `85 MB` | 完整运行态（含主窗展开）默认回归门槛 |
| `v2` | `60 MB` | `0.2%` | `45 MB` | 轻量静默驻留严格追踪目标 |
| `v3` | `40 MB` | `0.1%` | `42 MB` | 极限瘦身探索目标 |

## 4. 独立 CLI 体积与隔离门禁

由 `scripts/release-materials.py` 在每次 Release 构建时通过 `go version -m` 强制校验：

- `pax-mcp`（及 `pax-mcp-launcher` / `pax-ai-helper` 软链）：**严格 0 `grpc-go`、0 `sing-box`、0 `sing-tun` 依赖**，保证毫秒级冷启动与极低内存占用。
- `build/releases/<ver>/release-metrics.json` 记录每版构建耗时与产物体积相对上一版的增减变化。
