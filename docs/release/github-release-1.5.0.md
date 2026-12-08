Pax Connect 1.5.0 Beta，适用于 macOS 26 及以上、Apple Silicon。

- MCP 接入整理：合并 DSH 桌面与 CLI 为单入口（底层原子同步各 profile），新增 Antigravity 单入口（桌面与 CLI 共用 `~/.gemini/config/mcp_config.json`）。
- 内置 sing-box 升级至 v1.14.8（含 `sing-tun` 与全部 8 项 Pax 补丁同步变基），打包前自动巡检上游版本。
- 新增应用自动更新能力：自动检查（可开关）+ 手动点击下载安装，支持 Ed25519 验签、SHA-256 与包内指纹校验及原子替换回滚。
- 全面补齐英文模式多语言与简洁文案，修复日志页双击无详情、Sessions 宽屏溢出，并统一 Profile 与状态栏菜单为浅色带图标样式。

退出旧版后将新 App 拖到「应用程序」。既有线路、规则和历史数据保存在本机。旧 MCP 会话需要重连。

安装包采用临时签名，尚未通过 Apple 公证。首次打开若被 macOS 拦截，请参照附件安装说明。内置 sing-box v1.14.8，沿用既有 GeoLite 来源。

附件提供 DMG、SHA256 校验文件、构建 manifest、自动更新清单 stable.json、离线安装说明和完整版本说明。

[对应源码](https://github.com/Moore-developers/pax-connect-app/tree/v1.5.0) · [反馈问题](https://github.com/Moore-developers/pax-connect-app/issues)
