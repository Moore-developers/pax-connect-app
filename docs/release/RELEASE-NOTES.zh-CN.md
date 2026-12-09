# Pax Connect 1.6.1 Beta

适用于 macOS 15.0 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **底层原生化与内存/体积大幅瘦身**：后台 SQLite 引擎切换为 macOS 原生 `/usr/lib/libsqlite3.dylib` + 纯 C 高频 UDF，实机后台物理内存直降 67%–76%（静默 App 0.0% / 后台 0.1% CPU）；传输层切换 Apple `NIOTS` 移除 BoringSSL，配合 Swift WMO/Thin LTO 与 Go PGO，Release `.app` 与 DMG 体积进一步缩减至约 75 MB / 24 MB；更新下载器升级为流式落盘（0 内存峰值）。
- **零子进程代理开关与后台自愈**：代理开关与路由查询改用 `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` 原生 API（提速 1,600×），并加入后台未就绪自动拉起、破冷却与重授权自愈；AI 目录扫描实现 O(1) 指纹短路。
- **本地 MCP 精简与千倍提速**：59 个工具收敛为 10 个核心工具、2 档权限（`read` / `read,control`），持久化 UDS HTTP/2 长连接池将热路径压至 0.12–0.15 ms 并支持真并发；设置页新增原生「使用指南」弹窗与一键复制示例 Prompt。
- **关于页实时性能监控与磁盘清理**：在「关于」页新增实时 CPU/内存性能图表与分项磁盘清理入口；菜单栏融合上下文状态项并精简层级；加固 AI Profile 保险库、配置校验与一键重置。
- **全链路存储与 UI 热路径优化**：优化定价游标、会话限额增量更新、站点图标按 host 精准回调、DNS 批量查询与 Swift UI 列表 diff / 尾插 / GPU 动效。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过应用内更新器 / Homebrew Cask 升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.6.1](https://github.com/Moore-developers/pax-connect-app/tree/v1.6.1)
