Pax Connect 1.6.2 Beta，适用于 macOS 15.0 及以上、Apple Silicon。

- **修复应用内更新重启死锁**：将 `NSApp.terminate(nil)` 延迟出 `@MainActor` Task 执行，彻底解决点击「重启并安装」后卡死在「正在准备重启并安装…」的问题。
- **更新状态兜底恢复**：取消确认弹窗、回退打开 DMG 或 35 秒未退出时自动恢复为待安装状态，杜绝按钮永久禁用。
- **更新后自动清理缓存**：原子替换并成功拉起新版后自动清理暂存的 DMG 缓存目录，释放约 21 MB 磁盘空间。

退出旧版后将新 App 拖到「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` 升级；从 1.6.2 起后续版本可稳定使用应用内一键自动更新）。既有线路、规则和历史数据保存在本机。旧 MCP 会话需要重连。

安装包采用临时签名，尚未通过 Apple 公证。首次打开若被 macOS 拦截，请参照附件安装说明。内置 sing-box v1.14.8，沿用既有 GeoLite 来源。

附件提供 DMG、SHA256 校验文件、构建 manifest、自动更新清单 stable.json、离线安装说明和完整版本说明。

[对应源码](https://github.com/Moore-developers/pax-connect-app/tree/v1.6.2) · [反馈问题](https://github.com/Moore-developers/pax-connect-app/issues)
