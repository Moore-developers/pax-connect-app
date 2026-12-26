<div align="center">

<img src="docs/images/icon.png" width="128" alt="Pax Connect 应用图标">

# Pax Connect

**22.8 MB 纯血 AppKit 原生 Mac 代理客户端——开源、免费、零 YAML 的 Surge / Clash Verge 替代方案。**

基于 Swift 6 与 Go 专为 Apple Silicon 打造，内嵌 `sing-box 1.14.10`（`GPL-3.0`）。开箱即用国内外分流、按应用/CLI 进程 TUN 分流、右键两跳链式代理、固定线路断线拦截与一键 DNS/WebRTC/出口体检——另附可选的本地 AI 编程账本与 0.12 ms MCP。

[![平台](https://img.shields.io/badge/macOS_15.0%2B-Apple_Silicon-black?logo=apple)](#安装)
[![最新版本](https://img.shields.io/github/v/release/Moore-developers/pax-connect-app?include_prereleases&label=release)](https://github.com/Moore-developers/pax-connect-app/releases/latest)
[![Stars](https://img.shields.io/github/stars/Moore-developers/pax-connect-app?style=flat&color=f59e0b)](https://github.com/Moore-developers/pax-connect-app/stargazers)
[![许可证: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)
[![Glama MCP](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app/badges/score.svg)](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app)

[**直接下载 DMG（v2.1.2 · 22.8 MB）**](https://github.com/Moore-developers/pax-connect-app/releases/download/v2.1.2/PaxConnect-2.1.2-arm64.dmg) ·
[Homebrew](#安装) ·
[竞品对比](#与常见-mac-代理客户端对比) ·
[原生性能](#为-apple-silicon-打磨的原生性能) ·
[官网](https://paxproxy.org/?utm_source=github&utm_medium=readme&utm_campaign=repo_nav) ·
[English](README.md)

</div>

```sh
brew install --cask moore-developers/tap/pax-connect
```

<div align="center">
<sub>如果 Pax Connect 帮你告别了笨重的跨平台代理或繁琐的 YAML 配置，欢迎点个 <a href="https://github.com/Moore-developers/pax-connect-app/stargazers"><b>Star</b></a>——满 75★ 即可提交转正官方 <code>homebrew-cask</code> 主库。<br>
实用指南与工具：<a href="https://paxproxy.org/guides/antigravity-proxy/?utm_source=github&utm_medium=readme&utm_campaign=repo_guides">Antigravity 代理分流</a> · <a href="https://paxproxy.org/guides/codex-proxy/?utm_source=github&utm_medium=readme&utm_campaign=repo_guides">Codex / CLI 代理设置</a> · <a href="https://paxproxy.org/tools/dns-leak-test/?utm_source=github&utm_medium=readme&utm_campaign=repo_guides">免费在线 DNS/WebRTC 防漏检测</a></sub>
</div>

<br>

https://github.com/user-attachments/assets/de4ecf27-e2c1-4d6a-9c64-4a7ae0b5bcb1

<div align="center">

<sub>▶ 24 秒产品演示（无声）· 按进程分流、断线拦截、两跳链式代理与一键出口体检 · <a href="https://paxproxy.org/?utm_source=github&utm_medium=readme&utm_campaign=repo_demo">paxproxy.org</a><br>
100% 本地运行 · 零遥测 · Pax Connect 不提供任何代理节点或 API 额度，请自备线路。</sub>

</div>

<details>
<summary><b>展开查看主界面高清大图</b></summary>
<br>
<div align="center">
<img src="docs/images/zh/overview.webp" width="880" alt="Pax Connect 网络概览：当前线路、今日流量、分流排行与可选 AI 模型用量">
</div>
</details>

---

## v2.1 核心升级

多数桌面代理包裹 Electron / WebView，挂机占用 300–600+ MB 内存，遇到按应用分流、两跳住宅链和防漏排查仍得手写 YAML。Pax Connect v2 重构为 **二进程单引擎** 原生架构：

- **非引擎更新免密不断代理**：后台 `pax-engine` 拥有独立源码与规则集指纹，与 App 版本解耦。后续仅更新界面、模型用量或 MCP 时，免密静默换包、**当前代理不断线**。
- **关窗即释放内存**：主窗按需创建、关窗销毁视图树并关闭 SQLite 只读句柄、隐藏 Dock 图标，后台只保留常驻菜单栏与单个 `pax-engine`。
- **纯粹围绕 Mac 日常代理体验**：直导 Clash/Mihomo YAML、`sing-box` JSON、Base64 订阅及 VLESS/REALITY/Hysteria2/VMess/Trojan/AnyTLS/Shadowsocks 分享链接，零 YAML 上手。

## 为 Apple Silicon 打磨的原生性能

以下均为 Apple M1（`darwin/arm64`）实测基线：

| 核心指标 | Pax Connect 实测 | 底层工程实现 |
|---|---|---|
| **安装包 / `.app` 体积** | **22.8 MB DMG · 76 MB `.app`** | 二进程单引擎（`pax-engine`）+ Swift WMO/Thin LTO + Apple `NIOTS`（去 BoringSSL）+ ULMO LZMA |
| **静默 CPU 与后台内存** | **App 0.0% · 引擎 0.1% CPU · ~115 MB** | macOS 原生 `/usr/lib/libsqlite3.dylib` + 纯 C UDF + 关窗销毁回收堆页 |
| **开关代理与路由查询** | **0.22 ms**（提速 **1,600×**） | 零子进程 `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` + 纯 Socket Activation 按需唤醒 |
| **百万条日志与 120Hz UI** | **< 15 ms 切页 · 零闪白** | `4 KB live.shm` 共享内存 + 只读 SQLite WAL mmap + ProMotion 120Hz GPU 图表 |
| **本地 MCP 热路径** | **0.12 ms · 10 核心工具** | 持久化 Unix Socket HTTP/2 长连接池、零子进程、工具定义削减 83% 省 Token |

> 随时打开应用内「**关于**」页查看实时 CPU/内存曲线，并按项目一键清理本地数据。

---

## 与常见 Mac 代理客户端对比

| 对比项 | **Pax Connect** | **Clash Verge Rev** | **v2rayN** | **Surge** |
|---|---|---|---|---|
| **界面与体量** | 纯 AppKit · **22.8 MB DMG** | 跨平台 WebView（Tauri） | 跨平台框架（Avalonia） | 原生 macOS / iOS |
| **内核与格式** | **`sing-box 1.14.10`** · 直导 Clash YAML / JSON / VLESS / Hysteria2 | Mihomo / Clash YAML | Xray / sing-box | 闭源自研内核 |
| **开箱默认分流** | 零 YAML 国内外分流 + DoH/WebRTC 保护 | 规则模板或手写 YAML | 手动配置路由与内核 | 面向高阶规则与脚本 |
| **按应用 / CLI TUN** | 界面点选 `.app` 或可执行文件路径 | TUN 或手写 YAML | TUN / 系统代理 | 增强模式 |
| **两跳链式代理** | 右键 1 秒串中转 + 静态/住宅落地 | 手写 `dialer-proxy` YAML | 较弱 / 手动 | 策略组 / 链式 |
| **固定线路断线拦截** | 内置：节点挂了直接拒连并断旧连接 | 需自行编排容灾组 | 无内置 | 策略组 / 脚本 |
| **防漏与出口体检** | 一键对比 Mac vs 浏览器出口、DNS/WebRTC/IPv6、Claude 6 项 | 无 | 无 | 无 |
| **热更新体验** | 界面 / MCP 更新免密不断代理 | 需重启整个应用 | 需重启整个应用 | 原生更新 |
| **可选 AI 工具与 MCP** | 4 款工具本地账本 + 10 核心 MCP | 无 | 无 | 无 |
| **平台与价格** | macOS 15.0+（Apple Silicon）· 免费开源（GPL-3.0） | Win / Mac / Linux · 免费 | Win / Mac / Linux · 免费 | Mac / iOS · 付费（\$49.99 起） |

> **选型建议：** 需要跨 Windows / Linux 使用，选 **Clash Verge Rev** 或 **v2rayN**；需要 iOS 同步与 HTTPS MITM 抓包，选 **Surge**；**只在 Apple Silicon Mac 上用，追求 22.8 MB 纯原生轻量、零 YAML 防漏与 `sing-box` 稳定体验，选 Pax Connect。**

---

## 1. 零 YAML 分流、两跳链式代理与防漏体检

<img src="docs/images/zh/routing.webp" width="880" alt="分流规则页：内置规则包、按应用与进程优先规则">

- **开箱即用国内外分流：** 支持分享链接、Base64 订阅、Clash/Mihomo YAML、`sing-box` JSON 与手动 `SOCKS5`/`HTTP`/`HTTPS`。随包内置离线 Geo 规则，默认 **局域网直连 → Google 代理**（优先于国内）**→ 国内直连 → 其余海外代理**（附可选广告拦截包）。
- **免环境变量的按应用 / CLI 分流：** 直接把 `.app` 应用或终端程序（如 `claude`、`codex`、`agy` / Antigravity、浏览器）绑定到指定出口，无需反复折腾 `HTTP_PROXY`。
- **右键两跳链与断线拦截：** 任意中转节点一键串联纯净静态/住宅落地；TUN 运行期间，**固定线路失效直接拒连并断开旧连接**，绝不静默回退直连。
- **DNS 与 WebRTC 默认保护：** 海外走代理 DoH（`1.1.1.1`/`8.8.8.8`），国内走国内 DoH（`223.5.5.5`/`119.29.29.29`），无明文降级（可开 **严格 DNS 隐私**）；公网 WebRTC STUN 默认走代理。
- **按需一键体检（绝不后台静默探测）：** 无痕本地回环抓出「系统与浏览器出口不一致」；支持多源 IP 与 DNS/WebRTC/IPv6 泄露检查，以及 Claude 网页/API 出口、官方状态、CF 边缘节点、HTTP/TLS 与钥匙串残留 6 项体检。

---

## 2. 线路管理、CF 优选与 120Hz 实时流量

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/connections.webp" alt="线路管理列表：分组、当前线路、延迟、下载速度与今日流量"><br><b>线路管理、两跳线路与今日流量</b><br><sub>延迟、地区与下载测速互不干扰；悬停今日上传/下载即显 5 分钟 / 1(2) 小时 / 24 小时标尺与今日前三目标。</sub></td>
    <td width="50%"><img src="docs/images/zh/traffic.webp" alt="按应用显示实际线路与命中规则的流量监控"><br><b>120Hz 流量去向与百万级日志秒查</b><br><sub>按应用、进程或域名看真实出口、命中规则、连接数与拦截数，一键补规则，百万条本地 SQLite 日志 &lt;15 ms 切页检索。</sub></td>
  </tr>
</table>

- **内置 Cloudflare 优选工作台：** 物理直测 CF 边缘节点的延迟、地区与下载速度，经完整线路草稿验证连通后再保存生效。
- **超额提醒与融合菜单栏：** 按应用设置跨线路流量阈值，超额发送系统通知；菜单栏常驻一键开关、切线（主动清理旧连接）与状态速览。

---

## 3. 可选开发者工具箱（不开代理也能用）

以下功能完全可选，**绝不转发任何提示词、API Key 或模型请求**。如果只想用纯 Mac 代理客户端，完全可以忽略。

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/ai-usage.webp" alt="模型用量概览：估算费用、Token、请求数与缓存命中率"><br><b>4 款 AI 工具本地统一账本</b><br><sub>直读本机 <b>Claude Code、Codex、DeepSeek Harness、Antigravity</b> 日志，汇总 API 等值费用（内置 <b>Gemini Helium</b>）、Token、缓存率、耗时与 TPS。</sub></td>
    <td width="50%"><img src="docs/images/zh/session-detail.webp" alt="会话开销分析：安全、预警、超限三段比例条与 3/10/20 步省钱对比"><br><b>主窗会话省钱参谋</b><br><sub>按 <b>安全 / 预警 / 超限</b> 三段分析长上下文倍增开销，同屏对比继续 / 压缩 / 新开 / 换低价模型的 3/10/20 步回本曲线与预计可省金额。</sub></td>
  </tr>
</table>

<details>
<summary><b>展开查看 API Profile 工作台与 0.12 ms 本地 MCP（10 核心工具）</b></summary>
<br>
<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/profiles.webp" alt="Claude Code 与 Codex 的 API 配置"><br><b>API Profile 工作台</b><br><sub>自动识别 Claude Code 与 Codex 官方账号、官方 API 与中转站，支持配置校验、差异预览、安全写入与一键重置。</sub></td>
    <td width="50%"><b>本地 MCP（10 核心工具 · 0.12 ms）</b><br><br>在 <b>设置 → MCP</b> 一键接入 <b>Claude Code、Codex、DeepSeek Harness 与 Antigravity</b>。<br><br>• <b>工具面精简 83%：</b> 从 59 个收敛为 10 个高频核心工具（默认 <code>read</code> / 按需 <code>control</code>），大幅节省输入 Token。<br>• <b>持久化 UDS HTTP/2 长连接：</b> 热路径 0.12–0.15 ms、零子进程、支持多工具真并发。<br><br><sub>可尝试提问：<i>「查一下 Pax 日志，看看刚才 Anthropic API 为什么超时，并跑次线路诊断。」</i></sub><br><br><sub>已收录于 <a href="https://glama.ai/mcp/servers/Moore-developers/pax-connect-app">Glama MCP 目录</a>（可查看目录页与评分，或经 <a href="https://glama.ai/mcp/inspector">MCP Inspector</a> 查阅）。</sub></td>
  </tr>
</table>
</details>

---

## 安装

> **系统要求：** **Apple Silicon** 的 Mac，系统 **macOS 15.0 及以上**。不支持 Intel Mac。

### 方式一：Homebrew Cask *（推荐）*
```sh
brew install --cask moore-developers/tap/pax-connect
```
<sub>维护于 [Moore-developers/homebrew-tap](https://github.com/Moore-developers/homebrew-tap)。后续可通过 `brew upgrade --cask moore-developers/tap/pax-connect` 或应用内一键更新升级。</sub>

### 方式二：下载最新 DMG *（22.8 MB）*
1. 从 [最新发布页](https://github.com/Moore-developers/pax-connect-app/releases/latest) 下载 `PaxConnect-*-arm64.dmg`。
2. 将 `PaxConnect.app` 拖入「应用程序」，推出 DMG 后启动。
3. **首次打开（暂无公证）：** 打开 **系统设置 → 隐私与安全性**，找到 Pax Connect 点击 **仍要打开** 确认。*（请勿关闭 Gatekeeper。）*

- **内置自动更新（Ed25519 验签）：** 流式落盘（零内存峰值）+ SHA-256 校验 + 原子替换回滚。v2.1 起，仅涉及界面或 MCP 的更新免密静默生效、不断当前代理。*（从 1.x 首次升级到 2.x 请通过 Homebrew 或手动下载 DMG 覆盖安装一次。）*

<details>
<summary><b>首次使用注意事项 &amp; 本机数据位置</b></summary>

- **首次开启 TUN 输一次管理员密码：** 用于注册 `dev.moore.pax-engine` LaunchDaemon（纯 Socket Activation 按需唤醒）。不改 `sudoers`，不缓存密码。
- **开启 TUN 前请先关闭其他 VPN / TUN 软件。**
- **关窗不退出，释放内存：** 关闭窗口仅销毁主窗视图树并常驻菜单栏；按 **⌘Q** 彻底退出，关闭代理即还原系统网络。
- **语言与数据：** 设置中可即时切换 简体中文 / English。本机数据保存在 `~/Library/Application Support/Pax Connect/`（`0600` 私有权限，请勿分享）；日志在 `~/Library/Logs/Pax Connect/`。

</details>

---

## 隐私与边界说明

- **零遥测，不提供节点。** Pax Connect 是独立客户端（非 `sing-box` 官方产品），不埋点、不建账号，也不提供代理节点或 API 额度。
- **安全边界：** 固定线路断线拦截只在 Pax 与 TUN 运行期间生效，不含崩溃后的系统级防火墙兜底；应用自带 DoH 或未经过 TUN 的流量不在 TUN DNS 接管范围内。
- **费用与凭据：** AI 费用是基于公开单价与本地日志的 API 等值估算，并非账单；凭据以 `0600` 文件权限存本机，非加密保险库。
- **MCP 边界：** 用 MCP 时 Pax 须已运行，查询所得日志、域名与会话可能被 AI 客户端发往其模型服务商。详见 [paxproxy.org/privacy/](https://paxproxy.org/privacy/?utm_source=github&utm_medium=readme&utm_campaign=repo_privacy)。

---

## 技术细节

<details>
<summary><b>支持的协议与导入格式</b></summary>

支持分享链接、Base64 订阅、Clash/Mihomo YAML、`sing-box` JSON 与手动录入（见 [`daemon/internal/importers`](daemon/internal/importers)）：

- **隧道协议：** `VLESS`（含 REALITY、Vision、WebSocket、HTTPUpgrade，及 TLS/REALITY 下单服务 gRPC）· `VMess` · `Trojan` · `Hysteria2`（salamander）· `AnyTLS` · `Shadowsocks`
- **手动代理：** `SOCKS5` · `HTTP` · `HTTPS`（支持认证与 SNI）
- 暂不支持的格式（如 VLESS XHTTP、多路模式 gRPC）导入时会直接报错说明原因。

</details>

<details>
<summary><b>二进程单引擎架构（v2.x）</b></summary>

```mermaid
flowchart LR
    App["PaxConnect.app<br/>（纯 AppKit + Apple NIOTS，当前用户）<br/>常驻菜单栏 + 按需主窗"]
    E["pax-engine<br/>（统一 Go 单引擎 · root LaunchDaemon）<br/>内嵌打补丁 sing-box 1.14.10 · TUN · DoH · 分流 · SQLite 单写"]
    CLI["pax-mcp / pax-ai-helper<br/>（独立短命 CLI · 零 sing-box / gRPC）"]
    App <-- "4 KB live.shm + 12B UDS 裸帧 + SQLite WAL 只读直查" --> E
    CLI <-- "持久化 HTTP/2 UDS" --> E
```

- `PaxConnect.app` 负责菜单栏常驻与按需主窗（关窗即销毁释放堆页），直读本地 SQLite WAL 与 `live.shm`。
- `pax-engine` 合流核心转发与控制面为单一 Go 二进制，具备独立源码/规则集指纹，内嵌经校验的打补丁 [sing-box](https://github.com/SagerNet/sing-box) `1.14.10`。
- `pax-mcp` 与 `pax-ai-helper` 为独立轻量 CLI（零 `sing-box` / gRPC 依赖）。详见 [`docs/architecture/runtime.md`](docs/architecture/runtime.md)、[`docs/architecture/singbox.md`](docs/architecture/singbox.md)。

</details>

<details>
<summary><b>从源码构建与仓库目录</b></summary>

**前置条件：** Apple Silicon Mac（macOS 15.0+）、Xcode 26+（Swift 6）、Go 1.26.x（[`daemon/go.mod`](daemon/go.mod)）、Python 3、`patch`。

```sh
make daemon                                    # 构建 pax-engine + 独立 CLI（arm64）-> build/
make app                                       # 构建引擎 + AppKit App -> build/DerivedData/...
python3 scripts/release.py 2.1.0 --local-only  # 生成临时签名 Release App + ULMO DMG -> build/releases/
```

Go 构建经由 `scripts/go.sh` 拉取固定版本 `sing-box`/`sing-tun` 并应用经校验的 [`patches/`](patches) 补丁。可覆盖 `GOPROXY`：`GOPROXY=https://proxy.golang.org,direct make daemon`。

| 路径 | 内容 |
|---|---|
| `api/` | Protobuf 定义（`App/MCP ⇄ 引擎`） |
| `daemon/` | Go：统一 `pax-engine` + 独立 `pax-mcp` / `pax-ai-helper` |
| `macos/` | 纯 AppKit App、Xcode 工程与 Swift 包（`PaxUI`、`Features`、`PaxCore`、`PaxClient`） |
| `patches/` | 给 `sing-box` 与 `sing-tun` 的校验补丁 |
| `rulesets/` | 内置离线 `.srs` 规则集与清单 |
| `scripts/` | 构建、打包、发版与代码生成脚本 |
| `docs/` | 架构文档、性能实测报告与截图 |

</details>

---

## 许可证与致谢

- **Pax Connect 整库**（`macos/`、`daemon/`、`patches/`、`scripts/`、`rulesets/`、`docs/`）：**GPL-3.0**（[LICENSE](LICENSE)），链接 [sing-box](https://github.com/SagerNet/sing-box)。
- **接口定义**（`api/`）：[MIT](api/LICENSE)（兼容 GPL-3.0）。

总览见 [LICENSE](LICENSE)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 和 [TRADEMARKS.md](TRADEMARKS.md)。与 Anthropic、OpenAI、Google、DeepSeek 无关联。

**致谢：** [sing-box](https://github.com/SagerNet/sing-box)、[gRPC Swift](https://github.com/grpc/grpc-swift-2) 与 [SwiftNIO](https://github.com/apple/swift-nio)、[v2fly domain-list-community](https://github.com/v2fly/domain-list-community)、[MaxMind GeoLite2](https://www.maxmind.com/)、[217heidai/adblockfilters](https://github.com/217heidai/adblockfilters)、[Simple Icons](https://simpleicons.org/)、[Lobe Icons](https://github.com/lobehub/lobe-icons) 与 [Lucide](https://lucide.dev/)。

如果 Pax Connect 帮到了你，欢迎点个 **Star** 支持一下；遇到协议或分流问题，欢迎提 [Issue](https://github.com/Moore-developers/pax-connect-app/issues)。

Copyright (C) 2026 Moore-developers.
