# Pax Connect 2.0.2

适用于 macOS 15.0 及以上、Apple Silicon。当前安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **自动更新一次授权同步后台引擎**：当检测到系统 LaunchDaemon 的 `pax-engine` 与新包不一致时，更新确认弹窗合并管理员密码输入（支持输错重试），先预检密码再停止代理、原地升级系统服务并原子换包重启；引擎未变更时保持零密码弹窗。
- **设置页支持原地「更新服务」**：后台引擎版本不一致时，主按钮由「卸载后台服务」改为「更新服务」（一次授权原地升级），并保留次按钮「卸载」，无需再先卸载后重装。

## 更新与数据

2.0.x 用户可直接在应用内点击更新一键升级（也可通过 `brew upgrade --cask moore-developers/tap/pax-connect` 或下载 DMG 覆盖安装）。

> **从 1.x 升级提醒**：由于 2.0 系列已将 `pax-connectd` / `pax-core` 合流为统一引擎 `pax-engine`，1.x 旧版的应用内更新器会因旧组件名校验提示「安装包内部组件完整性校验未通过」。首次从 1.x 升级请通过 Homebrew 或手动下载 DMG 覆盖安装；2.0.0 起支持应用内一键自更新。

既有线路、规则、历史和 AI 用量保存在本机。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.10。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v2.0.2](https://github.com/Moore-developers/pax-connect-app/tree/v2.0.2)
