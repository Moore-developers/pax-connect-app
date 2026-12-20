# 架构：进程、权限、启动与打包（§2、§3、§17）

## 2. 进程拓扑

当前实现为**二进程单引擎架构**，由统一 Go 引擎 `pax-engine` 与单 UI 进程 `PaxConnect`（常驻菜单栏 `MenuBarController` + 按需创建、关窗彻底销毁的主窗）组成；历史演进追溯见 [three-process-roadmap.md](three-process-roadmap.md) 与 [core-process-model.md](../changes/pax-connect-network-control-plane/decisions/core-process-model.md)。

```text
PaxConnect.app（当前用户，单 UI 进程：常驻菜单栏 + 按需主窗）
  ├─ MenuBarController（常驻：NSImage 状态图标/网速直绘、快捷开关/选线、UserAlert 系统通知；无流量/锁屏零唤醒）
  ├─ WorkbenchWindowController（按需创建，关窗即 teardownForRelease + 关闭只读 SQLite 句柄 + 切 .accessory + malloc_zone_pressure_relief + 泄漏哨兵）
  ├─ 4KB live.shm（MAP_SHARED Seqlock 零拷贝读实时标量）
  ├─ 12B UDS 裸帧 → /private/var/run/pax-engine.sock（或未授权态 engine-unpriv.sock）
  └─ libsqlite3 只读 mmap 直查 ~/Library/Application Support/Pax Connect/*.db 与 icons.atlas

pax-engine（单一 Go 引擎，内嵌 sing-box v1.14.10 + 进程内 controller + MemoryJournal）
  ├─ 生产态（root，--engine）：/Library/PrivilegedHelperTools/dev.moore.pax-engine
  │    └─ 由 /Library/LaunchDaemons/dev.moore.pax-engine.plist Socket Activation 按需唤醒并常驻
  │    └─ 进程内 inprocCoreSession 直连 core 与 controller，无跨进程环回
  │    └─ 统一负责 TUN / 系统代理 / 路由 / DNS / 出站、订阅测速与全部 SQLite WAL 唯一单写
  └─ 隔离体验态（root，--engine --data-dir <dir> --socket <sock>）：单一隔离 root 引擎，不碰正式 LaunchDaemon 与数据
```

App 不直连 sing-box 管理接口。代理 OFF 通过 ClearProfile / CloseService 交还 TUN 与系统代理，`pax-engine` 保留待命；点「彻底退出」时引擎有序停机退出（`exit(0)`），因 plist 声明 `SuccessfulExit: false`，`launchd` 不会强行拉起。第三方 TUN 仅识别和提示，由用户手动关闭。

`pax-mcp` 为 AI 客户端独立启动的 stdio 适配进程（独立编译，无 sing-box 依赖），只连已运行引擎，不参与三进程生命周期。开发入口 `daemon/cmd/pax-mcp`，构建后可显式 `--app-bundle <绝对路径>` 核验签名、引擎/plist 指纹与 Hello 归属，默认 `/Applications/PaxConnect.app`；`--socket` 是显式开发入口，仍核验同 UID peer 与能力，不能与 bundle 参数并用，两者均不自动启动后台。稳定入口 `pax-mcp-launcher` 为指向 `pax-engine` 的软链（经 `internal/entrypoints` 按 `argv[0]` 分发），配合共享 `mcpinstall` 边界在 App 设置显式安装/修复；用户私有 bin 目录的 launcher 与 `mcp-install.json` 均原子替换，启动只刷新已有安装。登记以 bundle 路径/CDHash/引擎指纹/构建号定位，升级后的旧适配进程返回 `app_mismatch` 并要求重连。接入合同见 [client-integration.md](../changes/pax-mcp/client-integration.md)。

### 2.1 引擎核心运行合同

- **ON / 选路**：ON 把可用目录冻结为引擎内原生 proxy selector，当前选中线路由 controller 持有，每次 Apply 后明确重选，不依赖 selector 持久化。普通切线保留实例与 TUN，经 `SelectOutbound` 切换后只关闭经 proxy 的旧线路 TCP/UDP，保留仍固定该线路的连接；迟到连接由核心每 200ms 扫尾，过滤已关闭记录并回读确认。目标不在冻结配置内时走同一 ApplyCatalog 显式 reload，失败恢复前次私有 profile 与选择。
- **指定线路熔断**：运行出站的检查、准入取消、定向断开和恢复见 [熔断合同](../changes/pax-connect-network-control-plane/fixed-route-breaker.md)。由核心串行 owner 提交；worker 不持生命周期锁联网。准入独立于被动观测，不开放额外管理口或系统防逃逸能力。
- **切线结果**：请求响应丢失时回读 Hello 真实选中 tag；已提交但旧连接关闭未确认返回 `route_connections_pending`，真实线路未知返回 `core_selection_unknown`，不假装已回滚。Stop / CancelOperation 都可取消准备与切换，目录版本由串行 owner 冻结。
- **第三方 TUN**：Apply 在任何 runtime / 系统代理写入前观察公开目标路由，只认自己预先指定的 utun 名；第三方占用时识别 NE 或 fd owner，返回 `tun_conflict_other` 与受控名称 / kind / interface 参数，识别不了不猜。UI 提示用户到对应 App 或系统设置手动关闭；Pax 不发 SIGTERM / SIGKILL / `scutil` 停止，也不调用第三方控制 API。
- **关闭与残留**：ClearProfile / Shutdown / 停机在内核 Clear 且状态 IDLE 后，只清仍指向 `127.0.0.1` 与本引擎 mixed-port 的系统代理，并有界回读 `scutil` 确认；未释放或读取失败不确认成功。不恢复第三方旧值，无 CAS / journal。
- **进程替换**：兼容过渡路径 `--replace` 使用 root 私有 `process.lock` / `process.json`（`core/lease.go`），仅当记录的 PID / UID / 启动时间与目标进程仍匹配才 TERM，必要时重核后 KILL；不得用于其它 App 或第三方工具。App 取消、关闭、断线和退出使授权续接 token 失效。
- **网络与睡眠**：引擎用本实例的 `DefaultInterfaceMonitor` 读取物理默认接口（忽略 utun / lo0 / 无效样本），确认物理接口改变才 CloseAll。`PaxMenuAgent` / App 的 `willSleep` / `didWake` 经 `NotifyPowerEvent` 转为 `DevicePause` / `DeviceWake`，醒来只关旧连接、不构造实例；`PowerEventForwarder` 保留最新事件重试到确认，序号仅在成功后推进。
- **地址族**：开启与重建时按物理网络冻结 IPv4-only / 双栈；明确关闭或无公网 IPv6 不阻止 IPv4 启动，未知仍不得伪装关闭。模式变化沿已有网络身份/重建路径处理，不修改 macOS 配置。规则及诊断见 [IPv4 运行](../changes/pax-connect-network-control-plane/ipv4-only-network-plan.md)。
- **核心重写合同**：ApplyProfile 的白名单与重写规则见 [protocol.md](protocol.md) §4。

## 3. 权限与启动

- **免开发者证书 LaunchDaemon 托管（生产默认）**：Go `sing-box` + `sing-tun` 直接调用 Darwin 内核 `utun_control`、`PF_ROUTE`、`SCPreferences` 与 `proc_pidinfo`，内核仅校验 `euid == 0`，不依赖 Apple Developer 账号、`SMAppService.daemon` 或 `NetworkExtension`。首次启用或 `pax-engine` SHA-256 变化时，由 `EngineDaemonInstaller`（或 `sudo scripts/install-engine-daemon.sh install`）一次提权部署：
  - `/Library/PrivilegedHelperTools/dev.moore.pax-engine`（`root:wheel 0755`）及伴随 `dev.moore.pax-engine.rulesets`；
  - `/Library/LaunchDaemons/dev.moore.pax-engine.plist`（`root:wheel 0644`，声明 `EngineSocket` 监听 `/private/var/run/pax-engine.sock`，`SockPathMode=0660`，`KeepAlive: { SuccessfulExit: false }`）。
  - 之后无需再输密码，设置页提供原生后台引擎服务的安装/状态/卸载操作。
- **用户目录与所有权守卫**：root 态 `pax-engine` 通过 `LOCAL_PEERCRED` 校验连接对端 UID/GID（启动无连接时解析 `/dev/console` 桌面用户），定位 `~/Library/Application Support/Pax Connect/`；新建或覆盖 SQLite、私有 JSON 与 `live.shm` 统一 `fchown(uid, gid)` 并保持 mode `0600`。
- **隔离体验与单测模式**：`make demo` 通过 `EngineDaemonInstaller.startIsolatedRootEngine`（或 `sudo` 预拉）启动单一隔离 root `pax-engine --engine --data-dir build/demo-data --socket build/demo-data/run/engine.sock`，与生产态 100% 同构（单进程 + `live.shm`）且不碰正式 LaunchDaemon 与数据；Go 内部单测经 `engineOptions{privileged: false}` 在无 root 环境下验证单进程逻辑。旧 root 数据仍仅由用户手动运行一次性管道 `sudo scripts/migrate-root-data.sh --export | scripts/migrate-root-data.sh --import` 迁移。
- **界面语言资源**：界面语言与 `.paxlang` 导入类型由 App `Info.plist` 声明；`PaxCore` 资源 bundle 保存内置语言数据，网页内置字典从同源生成并随引擎嵌入，`build-daemon.sh` 先核对生成结果。自定义包只写 `Application Support/Pax Connect/LanguagePacks`，不修改签名 bundle。

## 17. 构建、签名与安装

发布到 GitHub 及官网默认沿 [WORKFLOW.md](../release/WORKFLOW.md)，本节只定义产物与运行合同。

```text
scripts/gen-proto.sh       → Go + Swift Protobuf / 消息代码（工具版本锁定在脚本里）
scripts/build-daemon.sh    → 编译 build/pax-engine（统一引擎，arm64）+ build/pax-mcp（-tags nogrpc）+ pax-mcp-launcher 软链
scripts/build-menu-agent.sh→ 编译 build/PaxMenuAgent.app（菜单栏常驻壳）
scripts/build-app.sh       → 分配递增 CFBundleVersion → xcodebuild；Run Script 调用 scripts/bundle-daemon.sh
codesign                   → 由内向外：pax-engine / pax-mcp / PaxMenuAgent.app → PaxConnect.app
notarytool                 → Developer ID 分发通道的公证；临时签名（Ad-hoc）候选通道不使用
```

- **启动与连接选择**：
  - `PaxConnect.app` 单进程常驻顶部菜单栏（`MenuBarController`），主窗按需创建、关窗即销毁；
  - 默认优先直连 `/private/var/run/pax-engine.sock`（由 `launchd` Socket Activation 按需拉起 `pax-engine`）；
  - 未安装 LaunchDaemon（或隔离 Demo 引擎尚未启动）时，冷启动在独立 `engine-unpriv.sock` 拉起临时无特权引擎（零密码弹窗）；点「开启代理」时先立后破部署并完成真实 UDS `Hello` 探活后无缝切到 root `engine.sock` 并续接开启；`PAX_SOCKET` 保留外部引擎调试入口，`PAX_MODE=demo` 为纯内存演示。
- **生命周期与关窗/退出边界**：
  - 点主窗红叉 / `⌘W` 关闭主窗时，`AppDelegate.handleMainWindowClosed` 销毁 `WorkbenchWindowController` 视图树、关闭 SQLite 只读连接、切 `.accessory` 隐藏 Dock、归还空闲堆页并运行 2 秒泄漏哨兵，**保留菜单栏常驻与 `pax-engine` 后台运行**；
  - 显式 `⌘Q` 或菜单栏点「关闭代理并退出 / 退出 Pax Connect」时，向 `pax-engine` 发送 `ShutdownAppSession` 优雅清理系统代理/TUN 后停机（`SuccessfulExit: false` 防 `launchd` 强拉）并退出 App。
- **恢复**：[后台恢复合同](../changes/pax-connect-network-control-plane/backend-recovery.md)。`BackendRecovery` 统一启动/手动/退出恢复任务；引擎存活只重连并复用已有运行态，无法确认归属时明确降级，不自动 Apply/Clear。
- **存储**：用户数据统一位于 `~/Library/Application Support/Pax Connect/`（隔离体验可通过 `PAX_DATA_DIR` 覆盖），私有文件 mode `0600`；`diagnostics.jsonl` 沿用受控结构与 1 MiB 单备份轮转（`0600/NOFOLLOW`）。
- **本地打包与下载候选**：`make app` 分配递增构建号，由 `scripts/bundle-daemon.sh` 以 APFS CoW 克隆 `pax-engine`、多调用 `pax-mcp`（含 `pax-mcp-launcher` / `pax-ai-helper` 软链）、rulesets 与许可并由内向外签名。`python3 scripts/release.py <ver> --local-only` 使用 Release 配置（WMO + `-Osize` + ThinLTO + strip）统一版本号并产出 `build/releases/` DMG、校验文件、manifest 与 `release-metrics.json`；并核对签名、arm64、运行库、零 gRPC/sing-box 轻量 CLI 门禁与指纹。安装和发布条件见 [INSTALL.zh-CN.md](../release/INSTALL.zh-CN.md) 及 [RELEASE-NOTES.zh-CN.md](../release/RELEASE-NOTES.zh-CN.md)。
