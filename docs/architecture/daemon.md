# 架构：Go 引擎模块、数据流与外部依赖（§5、§6、§8、§9）

## 5. Go 引擎（`pax-engine`）内部模块与边界

Stage 1–4 合流后，原用户态 `pax-connectd` 与 root `pax-core` 收归为单一引擎二进制 `pax-engine`（[daemon/cmd/pax-engine](../../daemon/cmd/pax-engine)），在生产态于同一 Go 运行时内进程内直连 `controller` 与 `core`（`inprocCoreSession`），取消跨进程环回与 JSON `.wal` 两跳中转。

| 模块 | 职责 | 对外接口 | 主要依赖 |
|---|---|---|---|
| AppKit Features | 展示状态和发出用户意图 | 各领域 Store、导航 | AppKit、PaxUI、PaxCore |
| PaxClient / PaxLiveHub / PaxReadStore | 12B UDS 裸帧收发、`live.shm` 零拷贝读、SQLite 只读 `mmap` 直查 | 领域模型、事件流、读仓库 | SwiftProtobuf、`libsqlite3` |
| Controller | 产品状态机、操作队列、策略、保护状态、流量提醒和错误解释 | 12B 帧分发 + `StoreCommitted` / `UserAlert` 推送 | storage、network、routing、singbox、historystore |
| Core / SingBoxAdapter | TUN / 系统代理 / DNS / 路由 / 选路 / 熔断 / 观测；内嵌 `sing-box v1.14.10` + `patches/` | 进程内 `inprocCoreSession`（兼容内部 `PaxCore` RPC） | 固定内嵌版本、`sing-tun` 守卫 |
| ShmRing (`live.shm`) | 4 KiB Seqlock 实时标量页写入（全局速率、连接数、64 活跃出站槽位） | `MAP_SHARED` 只读页（`0600` + `fchown`） | Darwin `mmap`、原子写 |
| HistoryStore + MemoryJournal | 观测内存通道直接批量单事务写 `logs.db` / `traffic.db`；按小时分表快速淘汰；写完广播 `StoreCommitted` | SQLite WAL + 16B 失效帧 | 系统 `/usr/lib/libsqlite3.dylib`（`sqlitedriver`） |
| AIUsage / AIProfile（`pax-ai-helper`） | 独立短生命周期无特权二进制（零 sing-box/gRPC 依赖），经 `.pax-ai-helper.lock` 串行负责 CLI 日志增量单写 `ai_usage.db`、分析/重算与 Profile 绑定 | stdin/stdout Protobuf + `ai_usage.db` WAL | `aiprofile`、`aiusage`、`sqlitedriver` |
| Importers / SubFetch / SiteIcon | 统一解析节点来源、订阅抓取与 `icons.atlas` 像素图集缓存 | `NodeProfile`、`icons.atlas` | 协议解析器、HTTPS |
| RuleSetManager / Routing | Geo / Adblock rule-set 下载、缓存、版本校验、更新和回滚；规则匹配与命中解释 | `RuleSetMeta`、`RoutingDecision` | HTTPS、本地缓存、SQLite |
| Measurement / CFOptimizer / Network / Environment | 无 TUN 线路探测、CF 边缘筛选、只读物理网络/地址族探测、45s 环境与网络诊断 | 诊断/测量结果投影 | singbox 冻结测量出站、SystemConfiguration |

- 依赖方向：AppKit Features → `PaxCore`（Store / `PaxReadStore` / `PaxLiveHub`）→ `PaxClient`（12B UDS 帧）→ `pax-engine`（Controller / 业务模块 → `inprocCoreSession` → `SingBoxAdapter` → `sing-box`）。
- 禁止 App 直接引用 `sing-box` 类型、执行 shell、写系统网络配置、写 SQLite 或解析完整 `sing-box` JSON。
- 禁止将 `sing-box` 的内部对象或 proto 作为 Pax Connect 公共 API；即使内部兼容路径保留 `google.golang.org/grpc`，也与产品协议和错误模型完全隔离。

### 5.1 状态 owner、内存弹性与持久化

- **弹性内存预算（`EngineMemoryBudget`）**：`pax-engine` 在 [runtime_mem.go](../../daemon/cmd/pax-engine/runtime_mem.go) 实行双档引用计数水位——静息/常规转发态锁定 `GOMEMLIMIT=128 MiB`、`GOGC=50`；并发测速、订阅刷新或规则编译等爆发任务通过 `FrameLazyHooks` 进入爆发态抬升至 `256 MiB`、`GOGC=100`，任务全部结束后回落至 `128 MiB` 并归还空闲页（清道夫经无锁 `runtime/metrics` 监测，避免 STW）。
- **产品状态与单写边界**：`pax-engine` 内只有 `controller` 的串行 owner（`ConfigureOperations` 队列）写目录、偏好、来源与代理意图；任务进度（`testOwner`）只是短寿命投影，不写入已保存的测量事实；observer 回传不可变值且在池锁外执行。
- **私有文件**：产品配置与状态统一经 `storage.PrivateFile`（受保护路径 / owner / `0600` + root 态 `fchown`、有界字节、同步 + 原子替换）；损坏文件不被空文件覆盖：
  - `route-measurements.json`、`route-history.json`、`route-usage.json`：线路测量最近结果、历史样本与用量；
  - `measurement-preferences.json`、`network-privacy.json`、`routing-library.json`、`cf-evidence.json`、`traffic-alert-settings.json`、`traffic-alert-state.json`：测量偏好、保护设置、规则包库、CF 证据、流量提醒设置与当前轮次状态；
  - `physical_egress_cache`：本机出口缓存，仅物理观察线程写；
  - `logs.db`、`traffic.db` 与 `icons.atlas`：由 `pax-engine` 单写，`ai_usage.db` 由短生命周期 `pax-ai-helper` 单写，App 经 `PaxReadStore` / `SiteIconAtlasReader` 只读 `mmap` 直查。
- **直写历史链路与调度**：循环统一用 `internal/cadence`（业务间隔集中在 `intervals.go`）。生产态取消 JSON `.wal` 两跳中转，观测事件由 `sing-box` 经 `MemoryJournal` 直接注入 `historystore` 按批单事务落库 `logs.db` / `traffic.db`（空轮询不写库、不改版本号，只在满 60s、状态切换、停顿超 8s 或随下批数据落一行 `poll{from_ms,at_ms}`）；每次 WAL 事务提交后向已连接客户端广播 16B `StoreCommitted(domainMask, revision)` 驱动 UI 局部补读。流量提醒由独立有界 cadence 任务评估并广播 `UserAlert`（402）交由 `PaxMenuAgent` 转发通知。自动测延迟 30s 一点；日志保留 1/12/24 小时（支持按小时分表快速淘汰），流量聚合保留 30 天，详见 [history-storage](../changes/pax-connect-network-control-plane/history-storage.md)。
- **AI 会话分析与本地用量**：`internal/aiusage` 与 `internal/aiprofile` 已彻底移出 `pax-engine`，由独立短生命周期无特权二进制 `pax-ai-helper`（经 `.pax-ai-helper.lock` 串行）负责 CLI 日志扫描、分析、重算与 `ai_usage.db`（schema 13）单写；`cmd/pax-ai-usage-rebuild` 是重建入口。App 端由 `PaxAIUsageReadStore`、`pax-mcp` 由只读 SQLite 直查 `ai_usage.db` 并按需调用 `pax-ai-helper`。合同见 [AI 采集](../changes/pax-connect-network-control-plane/ai-usage-collection.md) 与 [上限视图 §7](../changes/pax-connect-network-control-plane/ui/specs/P07d-ai-session-limits.md#7-数据接入)。
- **语言与呈现语义**：语言偏好及自定义包由 App 独立持有，不入引擎配置。事件可选文本语义随 journal 及 `col_texts` 落盘；环境检测网页词条只存于短会话并在结束时释放。
- **地址族、环境检测与网络诊断**：`internal/network` 只做只读物理路径 / 路由归属与 SystemConfiguration 地址族采集，不写系统网络；`controller` 在队列外编排 45s 显式环境检测（固定 loopback 单次浏览器回传 + Mac 探测）与网络诊断（复用 `testOwner` 名额，无持久化或系统修改），合同见 [network-diagnostics.md](../changes/pax-connect-network-control-plane/network-diagnostics.md)。
- **列式日志库与首次引导**：日志库 v4 的列式事实/聚合、SQL 分页、快照与失败隔离见 [history-log-index.md](../changes/pax-connect-network-control-plane/history-log-index.md)；首次使用在建库前冻结身份，合同见 [first-run-onboarding.md](../changes/pax-connect-network-control-plane/first-run-onboarding.md)。子包边界见 [module-boundaries.md](../code-standards/module-boundaries.md)。

## 6. 运行流程与数据流

- **启动**：App 优先直连 `/private/var/run/pax-engine.sock`（`launchd` Socket Activation 按需拉起 `pax-engine`，Demo 态直连单一隔离 root `pax-engine` 的 `engine.sock`）→ `Hello` + `GetSnapshot`；同时 App 本地 `PaxReadStore` 立即只读预热磁盘目录与历史库实现冷开首帧。
- **开启智能代理**：`controller` 校验配置并经 `RuleSetManager` 加载有效规则，通过进程内 `inprocCoreSession` 启动 `SingBoxAdapter`（TUN、DNS、路由、线路组）；`ProtectionChecker` 检查实际接管结果并发布 `PROTECTED` 或 `DEGRADED`。
- **分流**：`pax-engine` 生成优先级明确的 `sing-box` route 与 DNS 配置，`sing-box` 执行匹配；优先级与 Geo 规则维护见 [routing-precedence.md](../changes/pax-connect-network-control-plane/decisions/routing-precedence.md) 与 [geo-dns-protection.md](../changes/pax-connect-network-control-plane/decisions/geo-dns-protection.md)。
- **实时与历史统计**：`sing-box` 产生连接与上下行事件 → 高频瞬时速率与出站字节原子写入 `4KB live.shm`；明细与聚合经 `MemoryJournal` 批量单事务写入 `logs.db` / `traffic.db` 并广播 `StoreCommitted`；App 与 `PaxMenuAgent` 分别按可见性零拷贝读 `live.shm` 或经 `PaxReadStore` 只读 `mmap` 查库。
- **关闭**：代理 OFF 调用 `SingBoxAdapter.Close`，核对 TUN 与本引擎 mixed-port 系统代理清理并发布结果；引擎保持低内存待命（点「彻底退出」则执行有序停机退出）。

### 6.1 数据生产与消费边界

```text
sing-box 产生：测速、连接、上下行、命中规则、应用信息、原始日志、核心状态
pax-engine 控制：生成 DNS/TUN/route/rule-set 配置，检查保护状态与规则集版本
pax-engine 写入：原子写 4KB live.shm；经 MemoryJournal 单事务写 logs.db / traffic.db；广播 16B StoreCommitted 与 UserAlert
pax-ai-helper 写入：按需短生命周期进程（flock 串行）写 ai_usage.db 与 AIProfiles/
App / MCP 消费：可见时零拷贝读 live.shm；经 PaxReadStore / 只读 SQLite mmap 查库；经 12B UDS 裸帧与 pax-engine 收发控制命令与推送
```

线路探测统一经 `singbox` adapter 的真实出站执行，不在 App 或其他包重复实现代理协议。CF 独立模块负责物理出口到 CF 边缘的候选发现、TCP 精测与显式下载筛选（入口证据），`controller` 再经 `singbox` 验证具体线路适用性。

## 8. 接口与外部依赖

| 名称 | 类型 | 用途 | 协议或配置入口 | 兼容要求 |
|---|---|---|---|---|
| Pax Engine UDS 帧总线 | 内部主控制面 | App / PaxMenu / MCP 与 `pax-engine` 控制命令、快照与边沿推送 | UDS（`/private/var/run/pax-engine.sock`）+ 12B 裸帧头 + Protobuf 载荷（`api/*.proto`）；Swift 侧零 gRPC / 零 SwiftNIO | 不暴露 sing-box proto |
| `4KB live.shm` | 实时标量共享页 | 全局与活跃出站瞬时速率/字节/连接数 | `MAP_SHARED` 单页 Seqlock（`PAXLIVE1` ABI） | 零拷贝只读，无流量零唤醒 |
| 本地 SQLite WAL / `icons.atlas` | 只读查询通道 | 日志、流量、AI 用量、路由快照与站点图标读取 | 系统 `libsqlite3` `READONLY + mmap` 直查（`PaxReadStore`） | `logs/traffic` 由 `pax-engine` 单写，`ai_usage` 由 `pax-ai-helper` 单写 |
| `sing-box` 内部能力 | 内核控制面 | 状态、日志、连接、outbound 与测速 | 进程内 Go 对象直连；内部兼容路径保留 `google.golang.org/grpc` 与 `StartedService` | 仅限 Go 内部，不暴露给 App |
| 节点链接 / 订阅 / 二维码 / 配置 | 外部输入 | VLESS/VMess/Trojan/SS/SOCKS/HTTP、Clash YAML、sing-box JSON | 分享链接、HTTPS、图像解码；[提取线路](../changes/pax-connect-network-control-plane/route-import-assessment-1119.md#第一期实施方案) | 刷新失败保留旧版本 |
| Geo / Adblock rule-set | 外部数据 | 默认分流与广告拦截 | HTTPS 下载、本地缓存和版本校验 | 更新失败保留上一版 |
| 加密 DNS | 外部服务 | DNS 解析和保护 | DoH/DoT/DoQ，由 sing-box 配置 | 不默认降级明文 DNS |

## 9. 关键约束

- **安全**：UDS 限制目录/文件权限并通过 `LOCAL_PEERCRED` 校验对端 UID/GID；root 写用户文件统一 `fchown` 且 `0600`；订阅与 rule-set 使用 HTTPS；密钥不写普通日志；加密 DNS 失败不静默降级明文；系统网络恢复幂等。
- **性能与内存门禁**：`pax-engine` 稳态 `GOMEMLIMIT=36 MiB` / 爆发 `128 MiB` + 释放归还；关窗常驻总内存红线 `≤ 40 MB`、静息 CPU `≤ 0.1%`（`scripts/perf-gate.sh` v3 门禁）；SQLite 经 `MemoryJournal` 异步批写、日志按小时分表快速淘汰；配置操作串行化。
- **数据保留**：日志与连接明细保留 1/12/24 小时（默认 24），流量聚合保留 30 天，详见 [history-storage](../changes/pax-connect-network-control-plane/history-storage.md)；清理任务不得阻塞 runtime 事件消费。
- **可靠性**：快照版本、事件 `seq`、断线重连、`StoreCommitted` 版本推进、last-known-good 配置和 rule-set 回滚；保护检查失败不得误报为已保护。
- **相关文档**：`docs/product.md`、`docs/technical.md`、`docs/architecture/three-process-roadmap.md`。
