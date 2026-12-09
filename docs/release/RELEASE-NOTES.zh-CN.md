# Pax Connect 1.6.2 Beta

适用于 macOS 15.0 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **修复应用内更新重启死锁**：将 `NSApp.terminate(nil)` 移出 `@MainActor` Swift Task 执行，彻底解决点击「重启并安装」后因主线程执行器占用导致卡死在「正在准备重启并安装…」的问题。
- **完善更新状态恢复与看门狗兜底**：用户取消重启确认弹窗、回退打开 DMG，或极端情况下未能正常退出（35 秒超时）时，更新状态自动恢复为待安装，按钮不再永久禁用。
- **更新后自动清理临时缓存**：原子替换并成功拉起新版后自动删除 `~/Library/Caches/dev.moore.PaxConnect/updates/` 下的旧 DMG 与暂存目录，不再残留 ~21 MB 缓存。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` / 应用内更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.6.2](https://github.com/Moore-developers/pax-connect-app/tree/v1.6.2)
