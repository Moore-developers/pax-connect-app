Pax Connect 1.6.1 Beta，适用于 macOS 15.0 及以上、Apple Silicon。

- **底层原生化与极致瘦身**：后台 SQLite 切至 macOS 原生 `libsqlite3.dylib`（后台物理内存直降 67%–76%，静默 App 0.0% / 后台 0.1% CPU）；gRPC 切 Apple `NIOTS` 移除 BoringSSL，配合 Swift WMO/Thin LTO 与 Go PGO，Release `.app` ~75 MB / DMG ~24 MB；应用内更新器升级为流式落盘（0 内存峰值）。
- **零子进程代理开关与后台自愈**：代理切换与路由查询改用 `SCPreferences` / `PF_ROUTE` 原生 API（提速 1,600×），新增后台自愈消除“后台未启动”误报，AI 目录扫描 O(1) 指纹短路。
- **本地 MCP 精简与千倍提速**：59 工具收敛为 10 核心工具、2 档权限（`read` / `read,control`），持久化 UDS HTTP/2 长连接热路径 0.12–0.15 ms，设置页新增原生「使用指南」弹窗。
- **新功能与体验打磨**：「关于」页新增实时 CPU/内存性能图表与分项磁盘清理；菜单栏融合上下文状态项；加固 AI Profile 保险库、校验与一键重置；全链路存储与 UI 热路径提速。

退出旧版后将新 App 拖到「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` / 应用内更新升级）。既有线路、规则和历史数据保存在本机。旧 MCP 会话需要重连。

安装包采用临时签名，尚未通过 Apple 公证。首次打开若被 macOS 拦截，请参照附件安装说明。内置 sing-box v1.14.8，沿用既有 GeoLite 来源。

附件提供 DMG、SHA256 校验文件、构建 manifest、自动更新清单 stable.json、离线安装说明和完整版本说明。

[对应源码](https://github.com/Moore-developers/pax-connect-app/tree/v1.6.1) · [反馈问题](https://github.com/Moore-developers/pax-connect-app/issues)
