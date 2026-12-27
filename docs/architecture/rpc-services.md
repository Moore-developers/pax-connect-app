# 产品 RPC 服务索引与增量协议

本文件由 [protocol.md §4](protocol.md#4-ipc-与协议) 索引，集中维护产品 RPC 族边界与增量操作协议；字段编号唯一以 `api/*.proto` 为准。

## 1. RPC 服务族总表

`history.application_workbench_page.v1` 门控 `QueryLogs` 的应用工作台分页模式：显式选择时省略筛选选项，总数绑定令牌与筛选，游标按排序时间和记录键定位；令牌过期后通过 `recovery_offset` 在新快照恢复目标页，越界取末页。

| 族 | 主要 RPC | 能力前缀 | 现行合同 |
|---|---|---|---|
| 握手 / 快照 / 事件 | `Hello`、`GetSnapshot`、`Watch`、`SetViewVisibility` | `proxy.*`、`paxd.user` | [protocol.md](protocol.md) §4 |
| 开关 / 选路 / 电源 | `SetProxyEnabled`、`SelectRoute`、`CancelOperation`、`NotifyPowerEvent` | `proxy.core`、`proxy.power_events`、`routes.select.*` | [runtime.md](runtime.md) §2.1 |
| 线路目录 / 编辑 / 组合 | `PreviewRoutes`、`ConfirmImportRoutes`、`Add/Update/DeleteRoute`、`GetRouteEditor`、`SaveRouteGroups`、`SaveChainRoute`、`UpdateRouteTLS`、`ConfirmRouteTLSBatch` | `routes.catalog` / `.import` / `.groups` / `.chains` / `.tls.batch` | P02-routes.md |
| 订阅 | `RefreshSubscription`、`DeleteSubscription`、`RestoreSubscriptionRoute` | `subscriptions.*` | 刷新 URL 仅引擎持有，可借已保存线路取数 |
| 线路测量 | `TestRoute`、`Get/Save/EvaluateMeasurementPreferences`、`GetPhysicalEgress` | `routes.test.*`、`routes.measure.*`、`routes.download.*`、`measurement.*`、`network.physical_egress` | [singbox.md](singbox.md) §7 |
| CF 优选 | `QueryCFCandidates`、`ValidateCFCandidate`、`QueryCFWorkspace`、`RunCFTask`、`StartCFValidation`、`SaveValidatedCFRoute` | `routes.cf.*` | 见下方 §2 |
| 网络诊断与纯净度 | `GetTrafficPathDiagnostics`、`DiagnoseConnection/StartConnectionDiagnostic`、`DiagnoseNetwork/StartNetworkDiagnostic`、`InspectEnvironment/StartEnvironmentSources`、`RecheckCurrentPath` | `network.*diagnostics*`、`network.operations.v1`、`connection.current_path.*` | network-diagnostics.md |
| 日志 / 流量 / 历史 | `QueryLogs`、`QueryLogObjects`、`GetLogDetail`、`QueryLogUpdates`、`ClearLogs`、`QueryTraffic`、`QueryTrafficDetail`、`QueryObjectIcon`、`BatchQueryObjectIcons`、`QueryRouteHistory`、`QueryRouteUsage` | `history.*`、`objects.icons.v1`、`routes.history` / `.usage` | history-storage.md、traffic-source-classification.md |
| 分流规则 | `QueryRoutingRules`、`QueryRoutingLibrary`、`MutateRoutingLibrary`、`QueryGeoRules` | `routing.*` | P03-routing.md |
| 网络保护 / 设置 | `GetNetworkPrivacy`、`SaveNetworkPrivacy`、`UpdateSettings` | `network.privacy.v1`、`history.retention.v1` | P05-settings.md 与下方 §3 |
| AI 配置与历史 | `AIProfilesService`（含 `ListAIProfileHistory`） | `ai.profiles.v1` / `ai.cli_apply.v1` / `ai.profiles.operations.v1` / `ai.profiles.history.v1` | P07-ai-usage.md、P07a-ai-profiles.md |
| AI 用量与会话分析 | `AIUsageService`（`QueryAIUsageBuckets`、`SummarizeAIUsage`、`ListAIUsageLogs`、`RepriceAIUsage`、`ListAntigravityModels`、`QueryAIUsageAnalysis`、`QueryAISessionCatalog`） | `ai.usage.v1` / `.cost_range.v1` / `.limits.*`（含 `cache_bands.v1`）/ `.antigravity_models.v1`、`ai.sessions.catalog.*` | ai-usage-collection.md、P07d-ai-sessions.md |

- **应用排行与线路用量**：`TrafficQuery.group_applications` 按应用身份跨去向合并（作用域绑定读令牌，`blocked_count` 是 `failed_count` 子集）。`routes.usage.overview.v1`（`api/route_usage.proto`）批量返回今日/一小时字节及峰值负荷，单线路查询附 `alert_progress` 与每来源 Top 2 域名归属。
- **诊断提供者证据**：`NetworkDiagnosticProvider`（`api/network_diagnostics.proto`）保留确切查询 IP/地址族、已返回能力、逐源状态/耗时与备用原因，`source/fact` 按 `provider_id` 归因。

## 2. CF 操作协议（`routes.cf.operations.v1`）

- 提供 `StartCFValidation`、`SaveValidatedCFRoute`，并为 `RunCFTask` 增加 `OperationContext`。`CFWorkspaceRequest` 可省略 `document_json` 读取已保存私有草稿，`expected_config_revision` 在 owner 内复核；MCP 仅传版本引用，不读取私有 `Document`。
- CF 共享结果模型位于 `operation.proto`；任务终态仅冻结工作区摘要，明细行通过 `QueryCFWorkspace` 分页读取。
- 验证冻结合并秘密后的完整草稿、CF IP、源线路/组合配置版本、网络 epoch 及原物理观察 generation；每 owner 最多保留 100 份（单请求 ≤ 128 KiB、草稿 ≤ 64 KiB、TTL 5 分钟、总内存上界 32 MiB，重启不恢复）。新验证使同线路旧 token 失效；保存在唯一配置队列校验终态、版本、过期与 token 后原子提交，不自动切线或开代理。

## 3. 设置与日志操作协议（`settings.operations.v1`）

- 将 `SaveNetworkPrivacy`、`SaveMeasurementPreferences`、`UpdateSettings`、`ClearLogs` 接入 `OperationContext` 与 `GetOperation`；前两者保持同步返回，后两者 ACK 仅代表受理（受理后不随连接断开撤销，本地提交不可取消）。
- 设置走唯一配置队列，日志清理由日志单写者提交；`SettingsOperationResult` 按 `privacy` / `measurement` / `retention` / `clear` 冻结实际值、版本与清理代数，CAS 冲突返回最新 revision。

## 4. 跨端呈现语义（`presentation.proto`）

- **当前上下文**：`AIUsageLimitCurrent.native_context_limit = 4` 为客户端记录的原生容量，独立于经济预设 `limit`。
- **会话上限行**：`AIUsageLimitRow` 追加 `session_count = 16`、`title_source = 17`、`raw_title = 18`，仅为展示提供事实，不从自由文字推断。
- **呈现语义**：`presentation.proto` 定义可选 `ProductText(code/params)`、事件文案与环境检测 `BrowserPresentation`（能力 `network.browser_presentation.v1`），网页词条仅存 45 秒会话，不改检测事实或全局语言。

## 5. 实时日志增量直推协议（`history.logs.live_push.v1`）

- **能力门控与推送帧**：`Hello.capabilities` 通告 `history.logs.live_push.v1`；`WatchEvent.log_live_delta = 20` 携带批次记录与 `log_deletion_generation` / `summary_generation` / `journal_generation`。
- **发送条件**：仅在 `SetViewVisibility` 声明 `logs` 可见且存在活跃 `Watch` 时，由 `pax-engine` 有界内存 Hot Ring 按批次即时推送（单帧上限 64 条），绕过 `HistoryPublish` 节流与客户端 250 ms 合批。
- **消费与回落**：`TelemetryStore` 核对三项代数一致后直接分发；`LogsWorkbench` 在第 1 页跟随且无搜索词时内存增量合并（0 RPC、0 SQLite 热读），翻页/暂停/搜索或清除作废时无缝回落 `QueryLogs`/`QueryLogObjects` 直查；`recent_logs` 由冷启动预热后的 Hot Ring 直接提供。
