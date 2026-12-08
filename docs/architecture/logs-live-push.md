# 实时日志增量直推协议（`history.logs.live_push.v1`）

- **能力门控**：`Hello.capabilities` 通告 `history.logs.live_push.v1`；旧后台不通告该能力时 App 自动沿用 `QueryLogs`/`QueryLogObjects` 拉取路径。
- **推送帧**：`WatchEvent.log_live_delta = 20`（`LogLiveDelta{records=1, log_deletion_generation=2, summary_generation=3, journal_generation=4}`）。
- **发送条件**：仅在 `SetViewVisibility` 声明 `logs` 页面可见且存在活跃 `Watch` 订阅时，由 `pax-connectd` 有界内存 Hot Ring 按批次合并即时推送（单帧上限 64 条），绕过 `HistoryPublish` 节流与客户端 `ConnectionSession` 250ms 合批。
- **客户端消费与回落**：
  - `TelemetryStore` 校验 `log_deletion_generation`、`summary_generation`、`journal_generation` 与当前 `HistoryState` 一致后立即分发，不匹配则丢弃。
  - `LogsWorkbench` 处于已初始化、未作废、第 1 页且未暂停阅读（`followsLatestPage`）、无搜索词时，直接在内存中增量合并 `liveRecords` 与左侧 `liveObjects` 计数，并跳过 `PaxRefresh` 的 `QueryLogs`/`QueryLogObjects` 反查 RPC（0 RPC、0 SQLite 热读）。
  - 翻页、暂停阅读、搜索、切换 Tab/对象/时段或发生清除/重建作废时无缝回落 `QueryLogs`/`QueryLogObjects`（Phase B 直查路径）。
- **零 SQLite `recentLogs`**：`publishHistory` 所需的 `recent_logs` 在冷启动首次从 `logs.db` 预热 Hot Ring 后直接由内存环提供，实时刷屏期间不再触发 SQLite 读。
