# Pax Connect 2.0.1

适用于 macOS 15.0 及以上、Apple Silicon。当前安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **修复后台引擎 socket 权限导致无法连接**：修复 `launchd` 按默认 `daemon` 属组创建 `/private/var/run/pax-engine.sock` 导致当前桌面用户被拒（`EACCES`）并卡在「正在重连后台…」的问题：plist 显式指定 `admin` 属组，`Pax Engine` 接管 socket 后立即收紧为 `ownerUID:0600`，与独立监听路径保持一致。
- **修复重复安装后台服务时的 `launchctl exit=5`**：在 `launchctl bootout` 后增加异步卸载等待（最多 2 秒），确认旧任务退出后再执行 `bootstrap`，消除重试升级时的 `Input/output error`。
- **更新失败态保留目标版本上下文**：`AppUpdateState.failed` 现在保留目标版本 `feed`，失败后不再丢失新版本标题与发布说明入口，避免界面误回退为当前版本号。

## 更新与数据

2.0.0 用户可直接在应用内点击更新一键升级（也可通过 `brew upgrade --cask moore-developers/tap/pax-connect` 或下载 DMG 覆盖安装）。

> **从 1.x 升级提醒**：由于 2.0 系列已将 `pax-connectd` / `pax-core` 合流为统一引擎 `pax-engine`，1.x 旧版的应用内更新器会因旧组件名校验提示「安装包内部组件完整性校验未通过」。首次从 1.x 升级请通过 Homebrew 或手动下载 DMG 覆盖安装；2.0.0 起支持应用内一键自更新。

既有线路、规则、历史和 AI 用量保存在本机。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.10。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v2.0.1](https://github.com/Moore-developers/pax-connect-app/tree/v2.0.1)
