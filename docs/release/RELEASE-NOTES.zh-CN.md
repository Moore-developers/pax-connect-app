# Pax Connect 2.3.0

适用于 macOS 15.0 及以上、Apple Silicon。当前安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **三阶菜单栏自动更新浮层重设计与后台下载闭环**：全新浅色磨砂三阶渐进提示——10 秒悬停暂停自动收拢的顶部轻浮胶囊（全屏自动退让）、可点击展开要点的编辑级确认浮层、以及菜单栏常驻实时入口兜底；新增引擎升级影响预检条、24 小时稍后提醒与跳过版本、支持隐藏到后台继续下载与随时取消，彻底消除下载过程重绘跳顶。
- **网络诊断脱敏分享卡片与 DNS / WebRTC / AI 探测校准**：新增脱敏诊断分享卡片，支持 2× 高清 PNG 复制/保存与 Markdown 导出；修复 Mac 侧 FakeIP DNS 防漏触发并新增原生 RFC 5389 UDP STUN、Gemini 与 6 站稳态探测，同时将 Cloudflare 节点代码自动翻译为中英文城市名。
- **AI 会话分析亚毫秒级直读与冷关闭 WAL 库容错修复**：将会话限额基线、Protobuf 快照与单会话累计汇总物化落盘，Swift 侧经 `mmap` SQLite 直接亚毫秒读取，消除大账本上 1000–1400ms 的冷/热加载卡顿；同步修复上游工具干净关闭移除 WAL 文件后只读打开报错的问题。

## 更新与数据

本次更新包含后台引擎 `pax-engine` 与 `pax-ai-helper` 改动。2.0.x / 2.1.x / 2.2.x 用户在应用内点击更新时，可按提示输入一次管理员密码同步原地升级后台引擎（也可通过 `brew upgrade --cask moore-developers/tap/pax-connect` 或下载 DMG 覆盖安装）。

> **从 1.x 升级提醒**：由于 2.0 系列已将 `pax-connectd` / `pax-core` 合流为统一引擎 `pax-engine`，1.x 旧版的应用内更新器会因旧组件名校验提示「安装包内部组件完整性校验未通过」。首次从 1.x 升级请通过 Homebrew 或手动下载 DMG 覆盖安装；2.0.0 起支持应用内一键自更新。

既有线路、规则、历史和 AI 用量保存在本机。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.10。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v2.3.0](https://github.com/Moore-developers/pax-connect-app/tree/v2.3.0)
