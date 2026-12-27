# Pax Connect 核心机制与可靠性设计

> 本文聚焦跨端运行状态机、配置原子重载、DNS / TUN / `pf` 防绕过与故障恢复约束。进程拓扑与打包见 [architecture/runtime.md](architecture/runtime.md)，模块与协议细节见 [architecture/daemon.md](architecture/daemon.md)、[architecture/protocol.md](architecture/protocol.md) 与 [architecture/singbox.md](architecture/singbox.md)。

## 1. 系统职责边界（二进程单引擎）

- **`PaxConnect.app`（用户态纯 AppKit）**：常驻菜单栏 `MenuBarController` + 按需创建、关窗即销毁视图树与只读 SQLite 句柄的主窗；经 `4 KB live.shm`、12B UDS 裸帧（`engine.sock`）和只读 SQLite WAL mmap 消费数据并发出产品意图；仅向引擎转发睡眠/唤醒事件（`NotifyPowerEvent`），不直接操作路由、DNS、`pf` 或 `sing-box`。
- **`pax-engine`（单一 Go 引擎，root LaunchDaemon）**：合流控制面与内嵌打补丁 `sing-box 1.14.10`，唯一负责 TUN、DNS、系统代理、`pf` 物理网卡防绕过、网络变化监听、配置版本回滚与 `logs.db` / `traffic.db` 单写。
- **`pax-mcp` / `pax-ai-helper`（无特权短命 CLI）**：零 `grpc-go`、零 `sing-box` 依赖；`pax-ai-helper` 经 `.pax-ai-helper.lock` 串行单写 `ai_usage.db` 与 `AIProfiles/`。

## 2. 运行状态机与保护语义

```text
OFF ── SetProxyEnabled(true) ──► STARTING ── 核心就绪 ──► RUNNING
RUNNING ── 网络变化 / 节点失效 ──► RECOVERING ── 恢复 ──► RUNNING
RUNNING ── ApplyConfig ─────────► RELOADING  ── 成功 ──► RUNNING
                                             └── 失败 ──► ROLLING_BACK ──► RUNNING / ERROR
任意状态 ── SetProxyEnabled(false) / 退出 ──► STOPPING ──► OFF
```

核心运行态与用户保护态严格分离：

- **`RUNNING`**：内嵌 `sing-box` 实例与 TUN 通道已运行。
- **`PROTECTED`**：经 DNS、出口与防绕过策略核验，当前保护完整生效。
- **`DEGRADED`**：核心仍在转发，但存在证书校验跳过、出口异常或部分防漏条件未满足，需向用户明示降级原因。

## 3. 配置管理、原子重载与串行化

所有配置变更、订阅更新、规则增删与线路切换统一进入单一 `ConfigOperationQueue` 串行执行：

1. **串行与覆盖**：同一时刻仅执行一个配置操作；排队中的旧选路可被最新选路合并覆盖；每个操作绑定 `operation_id`，超时或取消后绝不延迟提交过期草稿。
2. **变更分级**：
   - **轻量热更新**：切线（验证成功后立即断开旧连接）、日志级别调整、用户分流规则热替换（同步断开匹配旧连接）。
   - **完整原子重载（`ApplyConfig`）**：DNS、TUN、inbound、两跳链或底层出站结构变化。
3. **原子落盘与回滚**：
   - 校验产品 schema 与 `sing-box CheckConfig` → 写入 `pending.json` → 切换并等待核心 `Started` → 校验 TUN/DNS/出口。
   - 成功则原子提交至 `active.json` 并归还桌面用户文件属主（`0600`）；失败立即停止新实例并回滚至 `last-known-good`，杜绝配置错误导致永久断网。

## 4. TUN、DNS 与 `pf` 物理网卡防绕过

### 4.1 流量接管与分流优先级

- 默认使用 TUN 全进程接管（支持 `.app` 路径与终端可执行文件绑定，免 `HTTP_PROXY` 环境变量），同时保留按需混合出口与规则热更新。
- 内置离线 Geo 规则优先级固定为：**局域网直连 → 用户自定义规则 → Google 代理（先于 CN）→ CN 直连 → 其余海外代理**（广告拦截包可选开启）。
- **固定线路断线拦截（Fail-Closed）**：TUN 运行期间，若应用/规则绑定的固定线路失效，直接拒绝新连接与 DNS 并主动关闭存量旧连接，不静默回退直连。

### 4.2 防漏与 `pf` 物理网卡防绕过

- **加密 DNS 防漏**：海外流量默认走代理 DoH（`1.1.1.1` / `8.8.8.8`），国内走国内 DoH（`223.5.5.5` / `119.29.29.29`），无明文降级；支持开启严格 DNS 隐私、IPv6 AAAA 拦截与 DoT 853 / DNS 接管加固。
- **WebRTC 防护**：公网 STUN（含 IPv6/UDP）默认经代理接管，防止浏览器旁路暴露真实出口。
- **macOS `pf` 物理网卡防绕过（v2.2.0+）**：在 TUN 启用期间通过独立 `pf` 锚点拦截绕过虚拟网卡直接走物理网卡的公网流量与 DNS（热开关，升级默认开启）；在关闭代理、异常退出清理或切换撤防时严格释放 `pf` token，防止残留锁死系统网络。

## 5. 网络监控、健康检查与恢复边界

- **原生系统事件监听**：`pax-engine` 零子进程直连 macOS `SCDynamicStore` / `SCPreferences` / `PF_ROUTE` 监听 Wi-Fi、以太网、热点、默认路由与 DNS 变化，不依赖 App 在线；App 仅在系统睡眠/唤醒时上报 `NotifyPowerEvent`。
- **分层健康诊断**：区分本地物理网卡、TUN 入口、DNS 解析、代理出口、双栈（IPv4/IPv6）与多 AI 平台连通性，记录精确阶段、耗时、来源与失败原因，不靠单一布尔值掩盖故障。
- **幂等网络恢复**：停止代理、切换网络或引擎重启自检时，按幂等顺序清理本实例 TUN 接口、路由与 `pf` 锚点，还原系统代理与 DNS，保证关闭 Pax Connect 后本机网络完好无损。

## 6. 事件流、断线续传与数据安全

- **单一事件流 + 快照权威**：客户端仅维护一条带单调递增 `seq` 与 `snapshot_version` 的 `Watch` 流（辅以 `4 KB live.shm` 高频实时指标与日志内存环直推）；断线后按指数退避重连，经 `Hello` 握手（核对协议与独立引擎指纹）→ `GetSnapshot` → `Watch(from_seq)` 恢复，丢弃旧于快照的事件，杜绝状态撕裂。
- **安全与权限边界**：
  - Unix Socket 仅限本机访问，经 `LOCAL_PEERCRED` 校验调用方 UID；launchd 托管 socket 显式绑定属组并在接管后立即收紧至 `ownerUID:0600`。
  - 所有本机私有数据（`~/Library/Application Support/Pax Connect/`）目录 `0700`、文件 `0600`；日志严格脱敏，绝不写入代理密码、订阅凭据或 API Key；支持按类别一键清理。
  - **已知边界**：`pf` 防绕过与固定线路阻断仅在 Pax 与 TUN 运行期间生效，不作为进程崩溃后的系统级永久断网防火墙；应用自带非标准 DoH 或显式绕过系统栈的流量不受 TUN DNS 接管。

> 早期 2026-10 历史技术设计稿已封存于 git tag `archive/docs-2026-12-26:docs/technical.md`。
