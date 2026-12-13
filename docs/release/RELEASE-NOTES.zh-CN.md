# Pax Connect 1.9.0 Beta

适用于 macOS 15.0 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **菜单栏正下方即时更新提醒**：接入自有静态边缘源与 ETag 轻量检测，发版后不抢焦点即可在菜单栏图标正下方第一时间收到新版本提示。
- **120fps 自适应更新确认浮层**：点击提示条原地展开浅色通透浮层，随更新条目自动适配尺寸，支持「稍后提醒」或「立即更新」。
- **浮层内直看 120fps 进度条并秒级重启**：点击「立即更新」无需跳转关于页，浮层内直接展示蓝色渐变进度横条与实时网速，校验通过后约 1 秒完成升级。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` / 应用内更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.9.0](https://github.com/Moore-developers/pax-connect-app/tree/v1.9.0)
