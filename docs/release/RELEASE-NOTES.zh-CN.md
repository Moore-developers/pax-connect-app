# Pax Connect 1.8.0 Beta

适用于 macOS 15.0 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **一句话直看本次更新好处**：关于页更新栏以语义状态胶囊区分「已是最新 / 发现新版本」与核心更新亮点，升级价值一眼看懂。
- **120fps 全量更新历史浮层**：点击更新栏即可弹出丝滑浮层，按时间倒序浏览全部历史版本，随界面语言自动切换中英文。
- **中英双语发布说明全端同步**：GitHub Release 同步提供英文与简体中文正式说明，官网首屏与更新日志页随时可查全部历史版本。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` / 应用内更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.8.0](https://github.com/Moore-developers/pax-connect-app/tree/v1.8.0)
