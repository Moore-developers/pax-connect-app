# Pax Connect 2.1.0

适用于 macOS 15.0 及以上、Apple Silicon。当前安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **模型用量新增 Gemini Helium 计价、水位与降级建议**：内置 Gemini Helium（`gemini-4-helium`）Google Cloud 标准 Global 参考价（输入 $1.50 / 缓存读 $0.075 / 输出 $7.50 每百万 Token，2027-01-12 起缓存写 $1.875）与 `350k / 300k` 上下文水位预设；支持 Antigravity Gemini 变体后缀查价归一化（保留原始模型名）并自动补算存量未计价记录，高价模型降级推荐升级为 `gemini-4-helium`。
- **后台引擎独立指纹，非引擎更新免密不断代理**：`pax-engine` 改为注入独立源码/规则集指纹与协议版本号，与 App 版本号解耦。后续仅改界面、模型用量或 MCP 时免密静默换包且不断当前代理；兼容引擎更新支持选择「仅更新应用（不断代理）」，设置页区分「有可用引擎更新」与「版本不兼容」。
- **根治 LaunchDaemon 重连死循环并优化设置页交互**：修复 `pax-engine` 接管 macOS `launchd` 临时 socket 路径触发 `errno 122` / `ENOENT` 启动失败的问题，原地升级自动清理残留旧 socket 并切换为纯 Socket Activation 按需唤醒；客户端新增连续 4 次冷连未就绪熔断、冷启动降级恢复与一键修复闭环，并精修设置页引擎服务按钮排版。

## 更新与数据

2.0.x 用户可直接在应用内点击更新一键升级（也可通过 `brew upgrade --cask moore-developers/tap/pax-connect` 或下载 DMG 覆盖安装）。

> **从 1.x 升级提醒**：由于 2.0 系列已将 `pax-connectd` / `pax-core` 合流为统一引擎 `pax-engine`，1.x 旧版的应用内更新器会因旧组件名校验提示「安装包内部组件完整性校验未通过」。首次从 1.x 升级请通过 Homebrew 或手动下载 DMG 覆盖安装；2.0.0 起支持应用内一键自更新。

既有线路、规则、历史和 AI 用量保存在本机。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.10。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v2.1.0](https://github.com/Moore-developers/pax-connect-app/tree/v2.1.0)
