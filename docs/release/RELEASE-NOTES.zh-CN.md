# Pax Connect 1.5.0 Beta

适用于 macOS 26 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；现已支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **MCP 接入整理与新增 Antigravity**：将 DSH 桌面与 DSH CLI 合并为单一「DSH」入口并底层原子同步各 profile；新增「Antigravity」单入口（桌面与 CLI 共用 `~/.gemini/config/mcp_config.json`）。
- **内置 sing-box 升级至 `v1.14.8`**：同步升级 `sing-tun` 与全部 8 项 Pax 补丁，带来 TCP DNS 长连接复用、QUIC/uTLS 传输层更新与更干净的连接清理；打包流程新增上游内核版本自动巡检。
- **新增应用自动更新能力**：支持启动后延迟静默检查（每 24 小时最多一次，可在关于页关闭）与菜单栏「检查更新…」手动检查，发现新版本后由用户手动点击下载并执行 Ed25519 签名、SHA-256 与包内组件指纹四重校验，优雅关闭代理后原子替换并支持失败自动回滚。
- **全面英文多语言补齐与界面修复**：清零英文模式下 AI 会话省钱顾问、会话选择器、上下文浮窗、流量详情、状态栏与授权引导页的中文残留，精简多处英文文案；修复日志页双击无详情（改为按日志 ID 无状态直查）；修复 Sessions 页面窄屏横向溢出，并统一 AI Profile 与状态栏菜单为浅色带图标样式。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过新版内置更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。可从设置的「MCP 接入」检查入口并连接客户端。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

网络内核及其余部分为 GPL-3.0，macOS App 为 PolyForm Noncommercial 1.0.0，API 为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.5.0](https://github.com/Moore-developers/pax-connect-app/tree/v1.5.0)
