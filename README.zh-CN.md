<div align="center">

<img src="docs/images/icon.png" width="128" alt="Pax Connect 应用图标">

# Pax Connect

**24 MB 纯血 AppKit Mac 代理与 AI 开发驾驶舱——零 YAML、防漏不断线、120Hz 原生顺滑。**

基于 Swift 6 与 Go 为 Apple Silicon 打造。默认国内外分流、固定线路断线拦截、一键 Claude/浏览器防漏体检、悬浮上下文省钱监控窗与 0.12 ms 本地 MCP，彻底告别 Electron 冗余开销。

[![平台](https://img.shields.io/badge/macOS_15.0%2B-Apple_Silicon-black?logo=apple)](#安装)
![纯原生 AppKit](https://img.shields.io/badge/UI-Pure_AppKit_%C2%B7_120Hz_Liquid_Glass-0f766e)
![轻量占用](https://img.shields.io/badge/DMG-24_MB_%C2%B7_0.1%25_Idle_CPU-10b981)
[![内核 sing-box](https://img.shields.io/badge/core-sing--box_1.14.8-5c6bc0)](https://github.com/SagerNet/sing-box)
[![最新版本](https://img.shields.io/github/v/release/Moore-developers/pax-connect-app?include_prereleases&label=release)](https://github.com/Moore-developers/pax-connect-app/releases/latest)
[![Stars](https://img.shields.io/github/stars/Moore-developers/pax-connect-app?style=flat&color=f59e0b)](https://github.com/Moore-developers/pax-connect-app/stargazers)
[![许可证: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

[下载最新 DMG](https://github.com/Moore-developers/pax-connect-app/releases/latest) ·
[Homebrew](#安装) ·
[原生性能](#为-apple-silicon-打磨的极致原生性能) ·
[竞品对比](#专为-mac-开发者打造与通用客户端的区别) ·
[官网](https://paxproxy.org) ·
[English](README.md)

</div>

https://github.com/user-attachments/assets/4c396180-1d3d-4587-979a-04e9462e467e

<div align="center">

<sub>▶ 37 秒产品宣传片（60fps）· 前往 <a href="https://paxproxy.org">paxproxy.org</a> 观看完整高清版 · <code>brew install --cask moore-developers/tap/pax-connect</code></sub>

<br><br>

<img src="docs/images/zh/overview.webp" width="880" alt="Pax Connect 网络概览：当前线路、今日流量、模型用量趋势与排行">

<sub>100% 本地运行 · 零遥测 · 演示模式为模拟数据。Pax Connect 不提供任何代理节点或服务，线路和 API 请自备。</sub>

</div>

---

## 为 Apple Silicon 打磨的极致原生性能

多数跨平台代理包裹 Chromium / WebView，挂机吃掉 300–600+ MB 内存，日志一多就转圈卡顿。Pax Connect 从界面到内核直连 macOS 系统底层（以下均为 Apple M1 `darwin/arm64` 实测基线）：

| 核心指标 | Pax Connect 实测 | 底层工程实现 |
|---|---|---|
| **安装包 / `.app` 体积** | **24 MB DMG · 75 MB `.app`** | Go 4 合 1 统一二进制 + Swift WMO/Thin LTO + 切 Apple `NIOTS`（去 BoringSSL）+ ULMO LZMA |
| **静默 CPU 与后台内存** | **App 0.0% · 后台 0.1% CPU · ~115 MB** | 切换 macOS 原生 `/usr/lib/libsqlite3.dylib` + 纯 C UDF（后台物理内存直降 67%–76%） |
| **开关代理与路由查询** | **0.22 ms**（提速 **1,600×**） | 零子进程 `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` + 后台自动自愈 |
| **百万条日志与 120Hz UI** | **< 15 ms 切页 · 零闪白** | 内存 rollup + 亚毫秒级实时日志推送 + ProMotion 120Hz GPU 图表 |
| **本地 MCP 热路径** | **0.12 ms · 10 核心工具** | 持久化 Unix Socket HTTP/2 长连接池、零子进程、工具定义削减 83% 省 Token |

> 随时打开应用内「**关于**」页，可直接查看实时 CPU/内存性能图表，并按项目一键清理本地磁盘数据。

---

## 专为 Mac 开发者打造：与通用客户端的区别

通用代理工具负责把网接通，但高频使用 Claude Code、Codex、Antigravity 时，终端分流、防漏校验与 Token 成本控制仍得东拼西凑。Pax 将整套链路收进同一个原生 Mac 应用：

| 对比项 | **Pax Connect** | **Clash Verge Rev / Clash** | **v2rayN** | **Surge** |
|---|---|---|---|---|
| **界面与体量** | 纯 AppKit · 120Hz Liquid Glass · **24 MB DMG** | 跨平台 WebView（Tauri） | 跨平台框架（Avalonia） | 原生 macOS / iOS |
| **开箱默认** | 零 YAML 国内外分流 + DoH/WebRTC 保护 | 需规则模板或手写 YAML | 需手动调路由与内核 | 面向高阶规则与脚本 |
| **终端（`claude`、`codex`）** | TUN 接管 + 界面点选 `.app` / CLI 程序 | TUN 或手写规则 | TUN / 系统代理 | 增强模式 |
| **固定线路断线拦截** | 内置：绑定线路失效直接拒连并断旧连接 | 需自行编写容灾策略组 | 无内置 | 策略组 / 脚本 |
| **浏览器与 Claude 体检** | 一键对比 Mac vs 浏览器出口、Claude 6 项、DNS/WebRTC | 无 | 无 | 无 |
| **AI 成本与上下文防膨胀** | 4 款工具本地账单 + **悬浮省钱监控窗** + API 配置 | 无 | 无 | 无 |
| **Agent 原生 MCP** | **10 核心工具 · 0.12 ms**（支持 4 端一键接入） | 无 | 无 | 无 |
| **平台与价格** | macOS 15.0+（Apple Silicon）· 免费开源（GPL-3.0） | Win / Mac / Linux · 免费 | Win / Mac / Linux · 免费 | Mac / iOS · 付费（\$49.99 起） |

> **选型建议：** 需要跨 Windows / Linux 使用，选 **Clash Verge Rev** 或 **v2rayN**；需要 iOS 同步与 HTTPS MITM 抓包，选 **Surge**；**只在 Apple Silicon Mac 上开发，追求 24 MB 极致原生质感、零配置与 AI 防漏省钱体验，选 Pax Connect。**

---

## 1. 零 YAML 分流、断线拦截与一键 Claude 体检

<img src="docs/images/zh/routing.webp" width="880" alt="分流规则页：内置规则包、按应用与进程优先规则">

- **开箱即用的国内外分流：** 支持分享链接、Base64 订阅、Clash YAML、sing-box JSON 与手动 `SOCKS5`/`HTTP`/`HTTPS`。随包内置离线 Geo 规则，默认 **局域网直连 → Google 代理**（优先于国内）**→ 国内直连 → 其余海外代理**（附可选广告拦截包）。
- **DNS 与 WebRTC 保护默认启用：** TUN 接管 DNS，海外走代理 DoH（`1.1.1.1`/`8.8.8.8`）、国内走国内 DoH（`223.5.5.5`/`119.29.29.29`），绝不降级明文（可切 **严格 DNS 隐私**）；公网 WebRTC STUN 默认走代理。
- **AI 账号三道防线：** 一键开启内置 **Claude 规则包**（覆盖 Claude 及 Google 登录/Stripe/Persona）；TUN 运行期间**固定线路失效直接拒连并主动断开旧连接**，绝不静默回退直连；支持 **两跳链式线路**（中转 + 干净静态/住宅落地）。
- **按需一键体检（绝不后台静默探测）：** 唤起默认浏览器无痕本地回环采样，抓出「系统与浏览器出口不一致」；同步核查 Claude 网页/API 出口、官方状态、CF 边缘节点、HTTP/TLS 与本机 `Claude Code-doctor-probe` 钥匙串残留，并对照多源 IP 与 DNS/WebRTC/IPv6 泄露证据。

---

## 2. 线路管理、CF 优选与实时流量

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/connections.webp" alt="线路管理列表：分组、当前线路、延迟、下载速度与今日流量"><br><b>线路管理、两跳线路与今日流量</b><br><sub>延迟、地区与下载测速互不干扰；悬停今日上传/下载即显 5 分钟 / 1(2) 小时 / 24 小时标尺与今日前三目标。</sub></td>
    <td width="50%"><img src="docs/images/zh/traffic.webp" alt="按应用显示实际线路与命中规则的流量监控"><br><b>120Hz 流量去向与百万级日志秒查</b><br><sub>按应用、进程或域名看真实出口、命中规则、连接数与拦截数，一键补规则，百万条本地 SQLite 日志 &lt;15 ms 切页检索。</sub></td>
  </tr>
</table>

- **内置 Cloudflare 优选工作台：** 物理直测 CF 边缘节点的延迟、地区与下载速度，经完整线路草稿验证连通后再保存生效。
- **超额提醒与融合菜单栏：** 按应用设置跨线路流量阈值，超额发送 macOS 系统通知；菜单栏常驻一键开关、切线（主动清理旧连接）与 AI 会话状态速览。

---

## 3. 提前刹住上下文膨胀，省下不必要的 AI 账单

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/ai-usage.webp" alt="模型用量概览：估算费用、Token、请求数与缓存命中率"><br><b>4 款 AI 工具，100% 本地统一核算</b><br><sub>直读本机 <b>Claude Code、Codex、DeepSeek Harness、Antigravity</b> 日志，汇总 API 等值费用、Token、缓存率、耗时与 TPS。零网关、不经过提示词与 Key。</sub></td>
    <td width="50%"><img src="docs/images/zh/context-monitor.webp" alt="悬浮上下文监控窗：安全、预警、超限三段状态与省钱提示"><br><b>悬浮上下文监控窗与省钱顾问</b><br><sub>写代码时常驻屏幕一角，按 <b>安全 / 预警 / 超限</b> 三段实时盯住长上下文倍增开销，明确提示何时新开会话以及预计可省金额。</sub></td>
  </tr>
</table>

<details>
<summary><b>展开查看单条会话与子代理开销明细截图</b></summary>
<br>
<img src="docs/images/zh/session-detail.webp" width="880" alt="会话开销分析：安全、预警、超限三段比例条与费用倍率、超限增费">
</details>

---

<a id="mcp接入"></a>
## 4. API Profile 工作台与 0.12 ms 本地 MCP

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/profiles.webp" alt="Claude Code 与 Codex 的 API 配置"><br><b>加固版 API Profile 工作台</b><br><sub>自动识别 Claude Code 与 Codex 的官方账号、官方 API 与中转站。支持多套配置校验、差异预览、安全写入与一键重置。</sub></td>
    <td width="50%"><b>本地 MCP（10 核心工具 · 0.12 ms）</b><br><br>在 <b>设置 → MCP</b> 一键接入 <b>Claude Code、Codex、DeepSeek Harness 与 Antigravity</b>（内置原生「使用指南」与一键复制示例 Prompt）。<br><br>• <b>工具面精简 83%：</b> 从 59 个收敛为 10 个高频核心工具，2 档权限（默认 <code>read</code> / 按需 <code>control</code>），大幅节省 Agent 每轮 Input Token。<br>• <b>持久化 UDS HTTP/2 长连接：</b> 热路径 0.12–0.15 ms、零子进程、支持多工具真并发调用。<br><br><sub>可以直接对你的 AI 助手说：</sub><br><sub>• <i>「查一下 Pax 日志，看看刚才 Anthropic API 为什么超时，并跑次线路诊断。」</i></sub><br><sub>• <i>「帮我看看这周哪条会话上下文超限多花的钱最多。」</i></sub></td>
  </tr>
</table>

---

## 安装

> **系统要求：** **Apple Silicon** 的 Mac，系统 **macOS 15.0 及以上**。不支持 Intel Mac。

### 方式一：下载最新 DMG *（始终为最新版本）*
1. 从 [最新发布页](https://github.com/Moore-developers/pax-connect-app/releases/latest) 下载约 24 MB 的 DMG。
2. 将 `PaxConnect.app` 拖入「应用程序」，推出 DMG 后启动。
3. **首次打开（暂无公证）：** 打开 **系统设置 → 隐私与安全性**，找到 Pax Connect 点击 **仍要打开** 确认。*（请勿关闭 Gatekeeper。）*

### 方式二：Homebrew Cask
```sh
brew install --cask moore-developers/tap/pax-connect
```
<sub>维护于 [Moore-developers/homebrew-tap](https://github.com/Moore-developers/homebrew-tap)。若 Tap 版本短暂滞后于 GitHub 最新发布，安装后可直接在应用内一键升级到最新版。</sub>

- **内置自动更新：** 支持自动检查或手动点击更新，采用**流式落盘（0 内存峰值）+ Ed25519 验签 + SHA-256 校验 + 原子替换回滚**，装一次即可安心升级。

<details>
<summary><b>首次使用注意事项 &amp; 本机数据位置</b></summary>

- **首次授权输一次管理员密码：** 在 Pax 安全输入框中输入，用于安装 LaunchDaemon（`dev.moore.pax-engine`）。不改 `sudoers`，不缓存密码。
- **开启 TUN 前请先关闭其他 VPN / TUN 软件。**
- **关闭窗口不退出应用**（保留菜单栏常驻）。按 **⌘Q** 彻底退出 Pax 及全部后台；关闭代理即还原系统网络。
- **语言与数据：** 设置中可即时切换 简体中文 / English。本机数据保存在 `~/Library/Application Support/Pax Connect/`（`0600` 私有权限，含凭据请勿分享）；错误日志在 `~/Library/Logs/Pax Connect/`。

</details>

---

## 隐私与边界说明

- **零遥测，不提供节点。** Pax Connect 是独立客户端（非 sing-box 官方产品），不埋点、不建账号，也不提供代理节点或 API 额度。
- **安全边界：** 固定线路断线拦截只在 Pax 与 TUN 运行期间生效，不含崩溃后的系统级防火墙兜底；应用自带 DoH 或未经过 TUN 的流量不在 TUN DNS 接管范围内。
- **费用与凭据：** AI 费用是基于公开单价与本地日志的 API 等值估算，并非账单；凭据以 `0600` 文件权限存本机，非加密保险库。
- **MCP 边界：** 用 MCP 时 Pax 须已运行，查询所得日志、域名与会话可能被 AI 客户端发往其模型服务商。详见 [paxproxy.org/privacy](https://paxproxy.org/privacy/)。

---

## 技术细节

<details>
<summary><b>支持的协议与导入格式</b></summary>

支持分享链接、Base64 订阅、Clash/Mihomo YAML、sing-box JSON 与手动录入（见 [`daemon/internal/importers`](daemon/internal/importers)）：

- **隧道协议：** `VLESS`（含 REALITY、Vision、WebSocket、HTTPUpgrade，及 TLS/REALITY 下单服务 gRPC）· `VMess` · `Trojan` · `Hysteria2`（salamander）· `AnyTLS` · `Shadowsocks`
- **手动代理：** `SOCKS5` · `HTTP` · `HTTPS`（支持认证与 SNI）
- 暂不支持的格式（如 VLESS XHTTP、多路模式 gRPC）导入时会直接报错说明原因。

</details>

<details>
<summary><b>工作原理（进程权限隔离与 4 合 1 统一二进制）</b></summary>

```mermaid
flowchart LR
    App["Pax Connect.app<br/>（纯 AppKit + Apple NIOTS，当前用户）"]
    MCP["pax-mcp<br/>（stdio MCP · 10 工具，当前用户）"]
    D["pax-engine<br/>（统一 Go 单引擎 · root LaunchDaemon / 冷启动免密态）<br/>内嵌打补丁 sing-box 1.14.8 · TUN · DoH · 分流 · 统计"]
    C["pax-mcp / pax-ai-helper<br/>（独立短命 CLI · 零 sing-box / gRPC）<br/>MCP 适配 · AI 用量账本 · AI 配置"]
    App <-- "Unix socket 上的 gRPC" --> D
    MCP <-- "持久化 HTTP/2 UDS" --> D
    D -- "管理" --> C
```

- `pax-engine` 合流核心转发与控制面为单一 Go 二进制；`pax-mcp`（含 `pax-mcp-launcher` 软链）与 `pax-ai-helper` 作为独立轻量 CLI 打包（零 sing-box / gRPC 依赖）。
- `Pax Connect.app` 以普通用户运行（常驻菜单栏 + 按需创建、关窗销毁主窗）；`pax-engine` 授权后以 root LaunchDaemon 常驻，内嵌经校验的打补丁 [sing-box](https://github.com/SagerNet/sing-box) 1.14.8。
- 界面和 `pax-mcp` 均通过 [`api/`](api) 的 gRPC 接口通信。详见 [`docs/architecture/runtime.md`](docs/architecture/runtime.md)、[`docs/architecture/singbox.md`](docs/architecture/singbox.md)。

</details>

<details>
<summary><b>从源码构建与仓库目录</b></summary>

**前置条件：** Apple Silicon Mac（macOS 15.0+）、Xcode 26+（Swift 6）、Go 1.26.x（[`daemon/go.mod`](daemon/go.mod)）、Python 3、`patch`。

```sh
make daemon                        # 构建 4 合 1 Go 后台与内核（arm64）-> build/
make app                           # 构建 daemon + AppKit App -> build/DerivedData/...
python3 scripts/release.py 2.0.0 --local-only  # 生成临时签名 Release App + ULMO DMG -> build/releases/
```

Go 构建经由 `scripts/go.sh` 拉取固定版本 sing-box/sing-tun 并应用经校验的 [`patches/`](patches) 补丁。可覆盖 `GOPROXY`：`GOPROXY=https://proxy.golang.org,direct make daemon`。

| 路径 | 内容 |
|---|---|
| `api/` | Protobuf 定义（`App/MCP ⇄ 后台`、`后台 ⇄ 内核`） |
| `daemon/` | Go：统一 `pax-engine` + 独立 `pax-mcp` / `pax-ai-helper` |
| `macos/` | 纯 AppKit App、Xcode 工程与 Swift 包（`PaxUI`、`Features`、`PaxCore`、`PaxClient`） |
| `patches/` | 给 sing-box 与 sing-tun 的校验补丁 |
| `rulesets/` | 内置离线 `.srs` 规则集与清单 |
| `scripts/` | 构建、打包与代码生成脚本 |
| `docs/` | 架构文档、性能实测报告与截图 |

</details>

---

## 许可证与致谢

- **Pax Connect 整库**（`macos/`、`daemon/`、`patches/`、`scripts/`、`rulesets/`、`docs/`）：**GPL-3.0**（[LICENSE](LICENSE)），链接 [sing-box](https://github.com/SagerNet/sing-box)。
- **接口定义**（`api/`）：[MIT](api/LICENSE)（兼容 GPL-3.0）。

总览见 [LICENSE](LICENSE)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 和 [TRADEMARKS.md](TRADEMARKS.md)。与 Anthropic、OpenAI、Google、DeepSeek 无关联。

**致谢：** [sing-box](https://github.com/SagerNet/sing-box)、[gRPC Swift](https://github.com/grpc/grpc-swift-2) 与 [SwiftNIO](https://github.com/apple/swift-nio)、[v2fly domain-list-community](https://github.com/v2fly/domain-list-community)、[MaxMind GeoLite2](https://www.maxmind.com/)、[217heidai/adblockfilters](https://github.com/217heidai/adblockfilters)、[Simple Icons](https://simpleicons.org/)、[Lobe Icons](https://github.com/lobehub/lobe-icons) 与 [Lucide](https://lucide.dev/)。

如果 Pax Connect 帮到了你或省下了 AI 额度，欢迎点个 **Star** 支持一下；遇到协议或分流问题，欢迎随时提 [Issue](https://github.com/Moore-developers/pax-connect-app/issues)。

Copyright (C) 2026 Moore-developers.
