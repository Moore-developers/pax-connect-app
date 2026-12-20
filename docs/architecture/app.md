# 架构：App 模块、UI 骨架与状态渲染（§10、§12、§13）

## 10. App 模块划分

Swift 侧统一为单一 `PaxConnect` App target（内置常驻菜单栏 `MenuBarController` + 按需销毁的主窗 `WorkbenchWindowController`），依赖本地 Swift Packages 且只能向下：

```text
PaxConnect（单 UI 进程 App target：常驻菜单栏 + 按需主窗）
  └─ Features（Dashboard / Routes / Routing / Logs / AIUsage / Settings / About / Import）
       ├─ PaxUI（设计 token、基础控件、PaxCharts、动效）
       └─ PaxCore（领域模型、Stores、PaxLiveHub、PaxReadStore、PaxRefresh、ProxyToggleDiagnostics）
            └─ PaxClient（12B UDS 裸帧、PaxLiveShmReader、事件聚合、模型映射）
                 └─ PaxProto（SwiftProtobuf 生成代码）
```

| 模块 | 内容 | 规则 |
|---|---|---|
| `PaxProto` | `swift-protobuf` 生成物（无 `grpc-swift` / 无 `SwiftNIO`） | 只有 `PaxClient` 可 import |
| `PaxClient` | `FrameTransport`、`PaxFrameClient`、`DaemonConnection`（actor）、`ConnectionSession`（actor）、`PaxLiveShmReader`、proto → 领域模型映射 | 不碰主线程；不暴露 proto 类型 |
| `PaxCore` | 领域模型与 `@Observable` Stores；`PaxLiveHub`（`live.shm` 零拷贝 + `core-frame.sock` 回退）；`PaxReadStore`（`libsqlite3` 只读 `mmap` 直查）；`SiteIconAtlasReader`；`PaxRefresh`；`WindowGraceExitController` | 不 import AppKit，可在纯单元测试里跑 |
| `PaxUI` | `PaxTheme`、`CardView`、`StatusBadge`、`PaxSwitch`、`SegmentedTabs`、`MetricView`、`PaxCharts`、`PaxDataTable` | 不认识业务 Store，只接收值 |
| `Features` | 各页 ViewController 和页面专属 View（含设置页原生后台引擎服务安装/卸载卡） | 通过 Store 读状态、发 Intent；不直接调 `PaxClient` |
| `PaxConnect` App target | `AppDelegate`、`AppDelegate+Termination`、`MenuBarController`、`MenuBarRenderer`、`EngineDaemonInstaller`、`BackendRecovery`、`WorkbenchWindowController` | 组装依赖、常驻菜单栏与按需主窗生命周期 |

### 10.1 界面语言与资源

AppDelegate 创建唯一 `InterfaceLanguageStore`，注入窗口和设置，UserDefaults 仅存 `system` / `zh-Hans` / `en`。`PaxCore` 的 `LanguagePackRepository` 是自定义包校验与私有文件读写 owner；`PresentationContext` 是不可变词条快照与本地呈现版本。资源与替换合同见 [语言包](../changes/pax-connect-network-control-plane/interface-language-packs-1120.md)。`PaxClient` 只保留连接错误语义，产品文案在 `PaxCore`；兼容调用以简中呈现。

Features 页面持 `InterfaceCopyBindings`，只绑定明确的产品控件，不扫描或替换任意显示字符串。Shell 在语言变更／切页时将 context 送入已有子控制器；绑定更新现有控件，不触发业务查询、不重建 Store。`PaxUI` 的设置行、组、侧栏和页头只增加收文字值的更新接口，不依赖 `PaxCore`。已打开的编辑器与报告沿用创建时快照。

## 12. UI 骨架

二进程模式下，**常驻菜单栏**与**按需主窗**同属 `PaxConnect.app` 单 UI 进程，共享同一份 `ConnectionStore` 与 UDS 连接，关窗后主窗对象树与只读 SQLite 句柄立即释放：

```text
PaxConnect.app（常驻单 UI 进程）
└─ AppDelegate
   ├─ MenuBarController + MenuBarRenderer（常驻：NSImage 直绘状态图标/双行网速、4KB live.shm、快捷开关/选线、UserAlert 转发）
   ├─ EngineDaemonInstaller（LaunchDaemon 安装/升级/卸载 + 真实 Hello 探活；Demo 态拉起单一隔离 root pax-engine）
   ├─ BackendRecovery（先立后破 root 交接、统一连接恢复与重连）
   └─ WorkbenchWindowController（按需创建，关窗即 teardownForRelease + 置 nil + 切 .accessory + 泄漏哨兵）
      ├─ NSToolbar
      │   ├─ 页面标题 / 保护状态胶囊
      │   ├─ NSSearchToolbarItem（全局搜索，作用于当前页）
      │   └─ 智能代理开关
      └─ WorkbenchShellViewController（NSSplitViewController）
          ├─ sidebar  : WorkbenchNavigation（产品侧栏）
          ├─ content  : NSTabViewController（tabStyle = .unspecified，由侧栏驱动）
          │   ├─ WorkbenchDashboardViewController
          │   ├─ RouteWorkbenchViewController
          │   ├─ RoutingViewController
          │   ├─ LogsViewController
          │   ├─ AIUsage（概览 / 会话分析 / 日志 / Profiles）
          │   ├─ SettingsViewController（含后台引擎服务管理卡）
          │   └─ AboutViewController（版本信息与开源许可，见 P08）
          └─ inspector: 可选详情容器，按各页合同使用；日志为双击事件打开浮层（P04）
```

**Dashboard（连接工作台）**：`NSScrollView` + flipped document view，固定两档手写布局；净内容宽 ≥700pt 时左 44% RTT 线路质量卡（下含可选线路历史列表）、右 56% 流量，跨列明细，下方事件和条件性异常；不足时堆叠，收紧连接卡。唯一开关在 toolbar，线路选择在质量卡列表，详情可从线路页进入，不再常驻线路网格。页面合同唯一见 `docs/ui/specs/P01-dashboard.md`；token 与组件状态唯一见 `docs/ui/design-system.md`。

普通主窗口按当前屏幕可用区域限制尺寸和位置。默认 1280×860，通常最小 1000×680。当屏幕容不下该最小值时，缩小最小尺寸并保留两档宽度。双击标题栏空白处（含侧栏上方）平滑填满当前屏幕可用区域，窗口边缘贴齐菜单栏和 Dock 留出的范围。再次双击平滑还原原窗口的尺寸和位置，并按当前屏幕校正。左侧导航常驻。极窄窗口的右侧内容可横向滚动。中英文共用这套行为。

`PAX_MODE=demo` 强制使用 `WorkbenchDemoStore` 纯内存演示状态，不连接后台引擎；默认启动与 `PAX_SOCKET` 进入同一工作台的真实装配，动作按 `Hello` 通告的能力启用，未通告的保持禁用。

**菜单栏入口**：由 `PaxConnect` 进程内的 `MenuBarController` 承接统一原生菜单、网速直绘及页面导航（已合入单 UI 进程，不再运行独立菜单栏代理进程），唯一合同见 [P06](../changes/pax-connect-network-control-plane/ui/specs/P06-menubar.md)（MB-01–10）。

**组件映射**：

| 设计元素 | AppKit 实现 |
|---|---|
| 卡片 | `CardView`：layer-backed `NSView`，`updateLayer()` 设圆角、描边、背景、阴影 |
| 表格（域名/IP、日志、分流列表） | view-based `NSTableView` + `NSTableViewDiffableDataSource`，稳定 ID |
| 应用/域名/IP 流量排行 | 复用 `PaxDataTable` 与流量单元格；Dashboard 按 P01 保留摘要行数，分流按 P03 为全量六列表格，不生成虚构占位行 |
| Tabs（全部/代理/直连/未归类） | 自绘 `SegmentedTabs`，或皮肤化 `NSSegmentedControl` |
| 智能代理开关 | `NSSwitch`（原生优先）；设计需要时自绘 `PaxSwitch` |
| 线路选择 | `NSPopover` 内嵌列表；线路页用 inspector |
| 导入线路 | 窗口 sheet（`presentAsSheet`），链接/二维码/订阅/outbound 四个分段 |
| 二维码导入 | 拖入图片或从剪贴板读取，`CIDetector(ofType: CIDetectorTypeQRCode)` 解码 |
| 异常提示 | 当前线路卡片底部的玻璃横条（`GlassSurface`）+ 跳转日志筛选 |
| Toast | 窗口底部玻璃浮层（`GlassSurface`），动画见 §14.2 |

## 13. 状态与渲染规则

```text
通道一（实时标量）：4KB live.shm ──► PaxLiveShmReader ──► PaxLiveHub（自动回退 core-frame.sock）
                                                                │
通道二（控制推送）：engine.sock ──► PaxClient ──► ConnectionSession（250ms 批合并）
                       │                                        │
                       └─ StoreCommitted(401) ──► PaxStorageWatcher ──┐
                                                                      ▼
通道三（只读直查）：SQLite WAL / icons.atlas ──► PaxReadStore ──► 领域 Stores
                    （libsqlite3 READONLY + mmap，冷开首帧直读）    （@MainActor @Observable）
                                                                      │
                                       ┌──────────────────────────────┴──────────────────────────────┐
                                       ▼                                                             ▼
                       自绘视图：在 updateLayer()/layout()/draw()                   列表视图：Observations { store.rows }
                       里直接读 Store → AppKit 自动追踪并失效                       → apply diffable snapshot
```

- **冷开首帧与只读直查**：主窗启动时 `RoutesStore.seedFromLocalDisk()` 与 `PaxReadStore`（`PaxLogsReadStore`、`PaxTrafficReadStore`、`PaxAIUsageReadStore`、`PaxRoutesReadStore`）立即以 `SQLITE_OPEN_READONLY | mmap` 读取本地数据，不等待引擎全量推送；后续由 `pax-engine` 广播的 `StoreCommitted (401)` 经 `PaxStorageWatcher.notifyStoreCommitted(mask:)` 驱动对应域局部补读（`PaxStorageWatcher` 仍保留 VNODE 监测作兜底）。
- **线路用量与提醒**：`RoutesStore` 装配 `RouteUsageMonitor`（结合直读与按需查询），随连接代次取消旧任务。`TrafficAlertsStore` 消费引擎快照/推送；`UserAlert (402)` 由 `PaxConnect` 主进程直接转发系统通知。见 [流量提醒](../changes/pax-connect-network-control-plane/traffic-alerts.md) 与 [线路用量](../changes/pax-connect-network-control-plane/route-usage-alerts.md)。
- **自绘视图**（卡片数值、图表、状态胶囊）：在 `updateLayer()`、`layout()`、`draw(_:)` 中读取 `@Observable` 属性，macOS 26 自动追踪依赖，属性变化只失效读过它的视图，不写 `needsDisplay = true`。
- **列表视图**：用 `Observations { }` 异步序列监听行数据，稳定 ID 不变时仅更新变化单元格，结构变化才更新 diffable snapshot；普通刷新不先清空、不重建容器、不重播入场。规则见 [页面自动更新](../changes/pax-connect-network-control-plane/incremental-page-updates.md) §2–3。
- **命令**：ViewController 调 Store 的 intent（如 `connection.setProxyEnabled(true)`）；Store 记录 `pendingOperationID` 驱动“启动中”，收到 `OperationResult` 后清除；重复点击在 Store 层合并，不产生并发操作。
- **断线**：保留最后快照并显示“与后台服务断开”，不用本地数据覆盖。
- **生命周期**：窗口不可见（`occlusionState` 不含 `.visible`）时 `PaxRefresh` 停止页面查询、保留脏标记；恢复时补读，不补跑隐藏期间的更新。主窗关闭后立即销毁视图树、关闭 SQLite 只读句柄、隐藏 Dock 并回收堆页，`MenuBarController` 与 `pax-engine` 继续后台运行。
- **概览独立读取**：`PaxRefresh` 同一 page 可注册命名异步消费者，复用页面可见集与策略间隔，各自拥有 gate 和可取消在途任务，通知合并一次后继。合同见 [P01 §5](../changes/pax-connect-network-control-plane/ui/specs/P01-dashboard.md#5-刷新与状态)。日志 Store 用固定容量环形缓冲（Dashboard 20 条，日志页走分页直读）。

### 13.1 共享件与消费边界

- **代理入口**：Dashboard 与线路页都经 Features 的 `ProxyTransitionPresenter` 进入同一个 `ConnectionStore`；授权说明、证书风险、已证实的 TUN 冲突保留确认，普通进度 / 失败用 `ProxyStatusAccessory` / `PaxInlineStatus` 在开关旁显示。停止优先，错误归属不被后台测速或订阅覆盖。
- **反馈**：`PaxCore.ConnectionFeedback` 是 `ConnectionStore` 的只读产品问题投影，按授权 / 连接 / 选路 / 来源 / 测量归属动作；“关闭”只影响当前会话呈现，持久错误仍在来源 / 详情里。
- **查询型 Store**：日志 / 流量由 `TelemetryStore` 与 `PaxReadStore` 协同服务，按域信号与最小间隔补读，隐藏停止；对象图标由 shell 注入的 owner 经 `SiteIconAtlasReader` 编排，`PaxUI` 只收值、图片与回调，不直接请求网络。
- **分层**：App 沿 `PaxClient` → `PaxCore` → `Features` 只发产品意图、读产品值；模型映射只在 `PaxClient`；时间 / 流量 / 延迟格式化集中在 `PaxCore`。
