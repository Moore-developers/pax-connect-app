# Pax Connect 1.8.1 Beta

适用于 macOS 15.0 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **下载进度实时准确刷新**：修复应用内下载安装包时进度停在 0% 的问题，全程按分片实时更新百分比与已下载大小。
- **120fps 渐变进度横条与实时网速**：采用与流量分析一致的蓝色渐变横条，搭配等宽数字显示百分比、已下体积与平滑下载速度，校验阶段平滑切换为绿色。
- **状态单调递增不回退**：为下载状态增加并发守卫，杜绝末尾回调乱序覆盖已就绪状态。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` / 应用内更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.8.1](https://github.com/Moore-developers/pax-connect-app/tree/v1.8.1)
