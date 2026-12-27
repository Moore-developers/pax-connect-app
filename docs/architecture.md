# Pax Connect 技术架构（AppKit 版）

当前基线：`v2.3.0`（macOS 15.0+ / arm64，二进程单引擎架构：统一 Go 引擎 `pax-engine` + 单 UI 进程 `PaxConnect`［常驻菜单栏 `MenuBarController` + 按需创建、关窗销毁释放内存的纯代码 AppKit 主窗］，辅以短命独立 CLI `pax-mcp` 与 `pax-ai-helper`；`4KB live.shm` + 12B UDS 裸帧 + SQLite WAL 只读直查 + Liquid Glass Tier 0/1/2 + M1–M6 120Hz 动效）。本文及 `docs/architecture/` 是 Pax Connect 当前技术架构的权威索引。

## 怎么读

章节编号（§N）全局稳定，被 `AGENTS.md`、`code-standards.md` 与代码注释引用。按任务只读对应章节（每份 ≤ 20 KB）：

| 文件 | 章节 | 适用场景 |
|---|---|---|
| [architecture/constraints.md](architecture/constraints.md) | §0–§1 约束 | 系统/芯片基线、AppKit 边界、Apple API 范围 |
| [architecture/runtime.md](architecture/runtime.md) | §2–§3、§17 进程与打包 | `pax-engine` / `PaxConnect` / `pax-mcp` / `pax-ai-helper` 拓扑、LaunchDaemon 托管、签名与 bundle |
| [architecture/protocol.md](architecture/protocol.md) | §4 IPC 与协议 | `api/*.proto`、`live.shm` + 12B UDS 裸帧、`StoreCommitted`/`UserAlert`、能力门控与版本号 |
| [architecture/rpc-services.md](architecture/rpc-services.md) | RPC 索引与增量协议 | 产品 RPC 族索引、CF/设置操作合同、跨端呈现语义与实时日志增量直推 |
| [architecture/daemon.md](architecture/daemon.md) | §5–§6、§8–§9 引擎 | `pax-engine` 模块职责、内存弹性预算、SQLite 单写闭环与外部依赖 |
| [architecture/singbox.md](architecture/singbox.md) | §7 sing-box 与模型 | `sing-box` 集成、补丁、测量、DNS/WebRTC/`pf` 保护、跨端模型 |
| [architecture/app.md](architecture/app.md) | §10、§12–§13 App | Swift 包分层、常驻菜单栏与按需主窗骨架、`PaxLiveHub`/`PaxReadStore` 渲染规则 |
| [architecture/ui-system.md](architecture/ui-system.md) | §14–§15 UI 与图表 | 设计 token、Liquid Glass、动效、PaxCharts |
| [architecture/layout-tests.md](architecture/layout-tests.md) | §16、§18 目录与测试 | 目录结构（变更须同步 §16）与测试分层 |

## 维护规则

- 改动合回对应章节原位，**不在文末追加带日期的流水段**；单文件保持 ≤ 20 KB。
- 同一合同只在一处定义，其余用引用；RPC 字段唯一权威为 `api/*.proto`。
- 改 proto → `protocol.md` §4；改跨端模型 → `singbox.md` §7.5；改目录结构 → `layout-tests.md` §16。

## 19. 当前范围与基线

- **最新正式版本基线**：`v2.3.0`（二进程单引擎、macOS `pf` 物理网卡防绕过、风格 C 纯净度护照与脱敏分享卡、三阶浅色磨砂菜单栏更新浮层、亚毫秒级 mmap AI 会话直读、10 核心 MCP 工具）。
- **历史归档**：早期三进程规划、1.x/2.0 迁移性能报告、历史单版发布稿及票号记录已收拢至 git tag `archive/docs-2026-12` 与 `archive/docs-2026-12-26`（可通过 `git show <tag>:<path>` 追溯）。
