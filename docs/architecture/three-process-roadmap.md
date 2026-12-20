# Pax Connect 终局三进程高性能架构与 4 步渐进坍缩路线

> **定位**：个人 macOS 15.0+（Apple Silicon `arm64`）纯代码 AppKit 网络工具，**无付费 Apple Developer 账号（Ad-hoc 签名）**，内嵌 Go `sing-box` 内核。
> [!NOTE]
> **历史演进归档**：本文记录早期三进程规划（`PaxMenu` / `PaxMenuAgent` 已合入单 UI 进程 `PaxConnect`，独立包与脚本已移除）。当前生产拓扑为**二进程单引擎**（`PaxConnect` + `pax-engine` + 短命 `pax-mcp`/`pax-ai-helper`），以 [architecture.md](../architecture.md) 为准。

> **终局拓扑**：**`pax-engine`（单一 root 常驻引擎）+ `PaxMenu`（纯菜单栏常驻壳）+ `Pax Connect UI`（开窗即生、关窗即死 `0 MB`）**。
> **演进策略**：基于 2.0 现有 88% 已验证硬资产（21.5 万行代码 + 8 万行单测）做 **Stage 1 → Stage 4 原地拓扑坍缩**，不推倒重写，每阶段独立可发版、可回滚，`make test` 与免密隔离 `make demo` 全程不断档。

---

## 一、终局三进程职责与资源红线

| 进程组件 | 部署位置 | 存活策略与提权方式 | 物理内存与 CPU 硬红线 | 唯一职责 | 严禁越界 |
|---|---|---|---|---|---|
| **`pax-engine`** | `/Library/PrivilegedHelperTools/dev.moore.pax-engine` | `root`；由 `/Library/LaunchDaemons/dev.moore.pax-engine.plist` Socket Activation 按需唤醒并常驻；点「彻底退出」时 `os.Exit(0)` 停机（`SuccessfulExit: false` 防强拉） | 代理 OFF `12–15 MB`<br>代理 ON `20–28 MB`<br>静息 `0.0%` CPU | `sing-box` TUN/DNS/分流转发；换网与睡眠自愈；自动故障切换；并发测速/订阅/规则编译；**全部 SQLite（`logs.db`、`traffic.db`、`ai_usage.db`）与 `icons.atlas` 唯一单写者** | 不渲染 UI；不开 TCP 管理口；无客户端连接零推送 |
| **`PaxMenu`** | `Pax Connect.app/Contents/Helpers/PaxMenu.app` | 登录用户；`LSUIElement=1` 常驻 | `10–12 MB`<br>静息 `0.0%` CPU | `NSImage` 状态栏图标与双行网速直绘（零子视图）；快捷开关/选线菜单；拉起主窗；`<50` 行薄转发系统原生通知 | 不连 SQLite；不跑后台轮询 Timer；不解析规则/订阅 |
| **`Pax Connect UI`** | `Pax Connect.app/Contents/MacOS/PaxConnect` | 登录用户；**开窗启动，关窗即刻 `exit(0)`** | 开窗 `45–65 MB`<br>**关窗 `0 MB`** | 全部页面 120FPS（`<8.33 ms`）渲染；系统 `libsqlite3` 只读 `mmap` 直查；发控制意图；用户态专属读取（如 Keychain 诊断） | 不后台驻留；不双写业务缓存；`@MainActor` 严禁同步 I/O |
| *(配套 CLI)* **`pax-mcp`** | `Pax Connect.app/Contents/MacOS/pax-mcp` | AI 客户端按需 stdio 拉起即退 | 平时 `0 MB`<br>运行 `<8 MB` | 读工具直查 SQLite WAL（`<3 ms`）；控制工具直连 `engine.sock` | 不常驻；不嵌 `sing-box` |

- **无开发者证书提权原则**：Go `sing-box` + `sing-tun` 直接调 Darwin 内核 `utun_control`、`PF_ROUTE`、`SCPreferences`、`proc_pidinfo`，内核只验 `euid == 0`，不依赖 `SMAppService.daemon` 或 `NetworkExtension`。通过首次输一次密码写 `/Library/PrivilegedHelperTools`（`root:wheel 0755`）+ `/Library/LaunchDaemons`（`0644`），实现终身免输密码；`pax-engine` 通过 `LOCAL_PEERCRED` 锁定登录用户 `UID/GID` 并解析真实 `~/Library/Application Support/Pax Connect/`，写文件统一 `fchown(uid, gid)` (`0600`)。

---

## 二、三通道极简通信与存储架构

1. **通道一：`4KB live.shm` Seqlock 实时标量页**
   - 单页 `4,096` 字节 `MAP_SHARED` 内存映射，64B 缓存行对齐 Seqlock 序号 + 全局状态/主线路/全局与分流字节/速率/连接数/64 个活跃出站槽位。
   - `pax-engine` 流量变化时 2 次原子写（`~3 ns`）；`PaxMenu` 与 `Pax Connect UI` 可见时直接内存读（`~15 ns`）；无流量或锁屏时 **0 次/秒跨进程唤醒**。
2. **通道二：`12B engine.sock` 二进制裸帧控制与边沿推送**
   - 复用现有 12 字节大端帧 `[4B Len][2B MsgType][4B ReqID][2B Flags]`（本机往返 `~8 µs`，零 gRPC/HTTP2/SwiftNIO）。
   - 仅保留 ~18 个写/控制命令（全面清退 `Query*` 历史查询 RPC）与 4 类边沿推送：`PushStateChanged`、`PushStoreCommitted(domainMask, revision)`（16B 落盘提交帧，替代 300 行 `kqueue` 盯 `-wal` 文件）、`PushUserAlert`（交 `PaxMenu` 弹通知）、`PushTaskProgress`。
3. **通道三：内核页缓存只读直查（SQLite WAL `mmap` + `icons.atlas`）**
   - `pax-engine` 经 `4,096` 槽无锁 MPSC Ring 每 `1.5s` 单事务批写；`logs.db` 明细采用 4 槽按小时环形分表（`DROP/TRUNCATE` `<0.3 ms` 淘汰）；`traffic.db` 整型字典写时物化 `5m`/`1h` 与 HDR 直方图；`ai_usage.db` 由 `pax-engine` 在 E-Core 增量单写；`icons.atlas` 为 16KB 页对齐 `64×64` BGRA 像素图集。
   - `Pax Connect UI` 复用现有 `PaxReadStore`（`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` + `64 MiB mmap` + `2 MiB` 页缓存封顶）在后台 `PaxQueryActor` 短命查询（`0.3–5 ms`）。

---

## 三、2.0 资产复用盘点（保留 88%，净删 3.5 万+ 行胶水）

| 现有模块 | 复用策略 |
|---|---|
| `Features` + `PaxUI`（81k 行 Swift） | **98% 直用**（保留零约束 Cell、虚拟化列表、单 `CADisplayLink`、`PaxCharts`、Liquid Glass） |
| `PaxReadStore` + `SiteIconAtlasReader`（5.2k 行 Swift） | **95% 直用**（仅把 `PaxStorageWatcher` 替换为 `PushStoreCommitted` 帧驱动） |
| `singbox` + `patches/` + `measurement` + `importers` + `aiusage`（~55k 行 Go） | **96% 直用**（整体收归 `pax-engine` 单进程） |
| `ipc/frame.go` + `FrameTransport.swift`（~2k 行） | **100% 直用**（唯一控制总线） |
| `PaxMenuAgent`（2.2k 行 Swift） | **75% 瘦身复用**（删 1s 轮询与后台调度器，蜕变为 10–12 MB 纯 `PaxMenu`） |
| `PaxdLauncher` / `CoreLauncher` / `history_writer.go` / `grpc.NewServer` / `*_grpc.pb.go` | **分阶段彻底删除** |

---

## 四、四阶段渐进坍缩路线（Stage 1 → Stage 4）

### Stage 1：后端二合一为单一 `pax-engine` + SQLite 直写闭环（当前启动）
- **核心目标**：彻底消灭「root `pax-core` + user `pax-core --user`」双 Go 进程并存和「JSON `.wal` 两跳入库」。
- **关键改动**：
  1. **进程内合流（`inprocCoreSession`）**：在 Go 进程内用直接内存接口桥接 `controller` 与 `core.Server`（含直通 `Runtime` 观测回调、切线、暂停恢复、自愈与代理清理），取消 `controller → coreclient → UDS → core` 跨进程环回；
  2. **统一 `pax-engine` 入口与 `LOCAL_PEERCRED` 用户绑定**：
     - 正式单引擎模式（`--engine`）：监听单一 `engine.sock`（`0660`），经 `LOCAL_PEERCRED` 校验同组桌面用户 `UID/GID` 并绑定用户数据目录，新建库/配置文件统一 `fchown(uid, gid)`（`0600`）；
     - 保留 `--dev-ephemeral`（及兼容现有 `--user` 测试/demo 入口）：供 `make demo` 与单测在普通用户态免 `sudo` 隔离运行，不抢占正式引擎、不污染正式数据；
  3. **取消 JSON `.wal` 两跳中转 + 按小时分表快速淘汰**：观测事件由 `sing-box` 内存通道直接注入 `historystore` 1.5s 单事务写 `logs.db` / `traffic.db`（不再经 `core/history_writer.go` `json.Marshal` 落盘再由另一进程回放）；`logs.db` 支持 4 槽按小时分表 `DROP/TRUNCATE` 快速淘汰（`<0.5 ms`）；
  4. **E-Core AI 用量单写合流**：`pax-engine` 按需/目录事件触发 `aiusage` 增量单写 `ai_usage.db`（同样 `fchown` 归属用户）。
- **验收标准**：单进程 `pax-engine` 启动即可同时服务 TUN 转发、控制帧与实时 SQLite WAL 写入；无第二套 Go 进程；`NO_CACHE=1 make test` 全绿；`make demo` 隔离运行正常。

### Stage 2：切换 `/Library/LaunchDaemons` 免证书托管 + 主窗关窗即退
- 新增 `EngineDaemonInstaller`：首次启用或 `EngineSHA256` 变更时一次 `sudo` 部署 `/Library/PrivilegedHelperTools/dev.moore.pax-engine`（`root:wheel 0755`）与 `/Library/LaunchDaemons/dev.moore.pax-engine.plist`（Socket Activation + `KeepAlive: { SuccessfulExit: false }`），设置页提供一键卸载；
- 剥离 `PaxdLauncher` 与 `CoreLauncher`，主窗直连 `engine.sock` + Zero-Flash Gate（`80–120 ms` 冷开出真数据），关窗即刻 `exit(0)` 物理归零。

### Stage 3：`4KB live.shm` Seqlock + `16B StoreCommitted` + 纯净化 `PaxMenu`
- 复用精简 `internal/shmring` 落地 4KB `live.shm` Seqlock 实时标量页（有流量 `3 ns` 原子写，无流量 0 动作）；
- `pax-engine` 每次 SQLite WAL 批事务提交后广播 16B `PushStoreCommitted(domainMask, revision)`，UI 侧彻底移除 `PaxStorageWatcher`（`kqueue` 盯 `-wal`）；
- `PaxMenuAgent` 删去 1s `readUsage` 轮询、`EphemeralDaemonRunner` 与 `AIUsageFSEventsWatcher`，蜕变为 `10–12 MB`、`0` 静息唤醒的纯 `PaxMenu`（仅菜单 + `live.shm` 网速 + `<50` 行通知转发）。

### Stage 4：清零 gRPC 遗产 + 规则堆外 `mmap` + CI 性能门禁封顶
- 移除 `core/run.go` 残留 `grpc.NewServer`、`*_grpc.pb.go`、废弃 `Query*` proto 消息与 `daemon/go.mod` 中的 `google.golang.org/grpc`；
- GeoIP/Geosite/Adblock 规则集只读堆外扁平 `mmap` + 稳态 `GOMEMLIMIT=36MiB` / 测速态 `128MiB` 动态水位 + `FreeOSMemory()`；
- `scripts/perf-gate.sh` 锁死终局红线：关窗常驻 `≤ 40 MB`、静息 CPU `0.0%`、冷开主窗 `≤ 120 ms`、120FPS 滚动 P99 `< 8.33 ms`、`.app ≤ 38 MB`。
