# Pax Connect 1.7.1 Beta

适用于 macOS 15.0 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **彻底根治应用内更新「正在准备重启并安装…」死锁**：重构自升级停机架构，更新前在正常事件循环内完成带 5 秒硬超时的后台/内核显式停机，再通过 `RunLoop.main` 触发同步 `.terminateNow` 秒退（配合非主队列 3 秒硬退保险丝），物理消除 `DispatchQueue.main` / `@MainActor` 与 AppKit `.terminateLater` 嵌套 RunLoop 的不可重入死锁。
- **可观测且可自愈的原子替换器**：自升级全过程日志写入 `~/Library/Logs/Pax Connect/updater.log`；异常时自动回滚原应用并打开已校验 DMG 兜底；日常 `Cmd+Q` 退出同步加入 8 秒硬超时保护。
- **真机隔离自升级 E2E 回归验证**：新增 `scripts/test-self-update-e2e.sh` 真实进程自升级验收测试，实测旧进程 < 200ms 退出、1 秒内完成原子替换并拉起新版。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` / 应用内更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.7.1](https://github.com/Moore-developers/pax-connect-app/tree/v1.7.1)
