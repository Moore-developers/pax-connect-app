<div align="center">

<img src="docs/images/icon.png" width="128" alt="Pax Connect 应用图标">

# Pax Connect

**纯血 AppKit 原生 Mac 代理客户端——开源、免费、零 YAML 的 Surge / Clash Verge 替代方案。**

基于 Swift 6 与 Go 专为 Apple Silicon 打造，内嵌 `sing-box 1.14.10`（`GPL-3.0`）。开箱即用国内外分流、macOS `pf` 物理网卡防绕过、按应用/CLI 进程 TUN 分流、右键两跳链式代理与白盒纯净度护照体检——另附可选的本地 AI 编程账本与 0.12 ms MCP。

[![平台](https://img.shields.io/badge/macOS_15.0%2B-Apple_Silicon-black?logo=apple)](#安装)
[![最新版本](https://img.shields.io/github/v/release/Moore-developers/pax-connect-app?include_prereleases&label=release)](https://github.com/Moore-developers/pax-connect-app/releases/latest)
[![Stars](https://img.shields.io/github/stars/Moore-developers/pax-connect-app?style=flat&color=f59e0b)](https://github.com/Moore-developers/pax-connect-app/stargazers)
[![许可证: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)
[![Glama MCP](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app/badges/score.svg)](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app)

<!-- pax:release-download:start --><a href="https://github.com/Moore-developers/pax-connect-app/releases/download/v2.4.0/PaxConnect-2.4.0-arm64.dmg"><b>直接下载 DMG（v2.4.0 · 23.4 MB）</b></a><!-- pax:release-download:end --> ·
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

https://github.com/user-attachments/assets/bca73bf1-0455-43c0-a327-46b39294a306

<div align="center">

<sub>▶ 25 秒产品演示（无声）· 按进程锁线防回退、两跳链、pf 防绕过护照、免密热更新与 MCP · <a href="https://paxproxy.org/?utm_source=github&utm_medium=readme&utm_campaign=repo_demo">paxproxy.org</a><br>
100% 本地运行 · 零遥测 · Pax Connect 不提供任何代理节点或 API 额度，请自备线路。</sub>

</div>

<details>
<summary><b>展开查看主界面高清大图与盾牌防漏浮层</b></summary>
<br>
<div align="center">
<img src="docs/images/zh/overview.webp" width="880" alt="Pax Connect 网络概览：当前线路、盾牌防绕过浮层、今日流量与分流排行">
</div>
</details>

---

## 为什么坚持纯血原生架构

多数桌面代理包裹 Electron / WebView，挂机占用 300–600+ MB 内存，遇到按应用分流、两跳住宅链和防漏排查仍得手写 YAML。Pax Connect 采用 **二进程单引擎** 原生架构：

- **macOS `pf` 物理网卡防绕过**：热开关拦截绕过 TUN 偷跑物理网卡的公网流量与 DNS，叠加 IPv6 AAAA 拦截、DoT 853 接管与 WebRTC 防漏。
- **三阶浅色磨砂热更新，免密不断代理**：`pax-engine` 具备独立指纹，界面/AI/MCP 更新经 10 秒全屏退让胶囊与编辑级浮层静默完成，**免密且不断当前连接**。
- **关窗静默换班省内存**：关闭主窗立即销毁 AppKit 视图树、隐藏 Dock 并静默换班为 `--menubar-only` 轻量进程，App 物理内存直降至 **~18 MB**（含 `pax-engine` 总计 **~48–76 MB**）。
- **零 YAML 上手**：直导 Clash/Mihomo YAML、`sing-box` JSON、Base64 订阅及 VLESS/REALITY/Hysteria2/VMess/Trojan/AnyTLS/Shadowsocks 链接。

## 为 Apple Silicon 打磨的原生性能

Apple M1（`darwin/arm64`）实测基线，完整复测口径见 [`docs/perf/baseline.md`](docs/perf/baseline.md)：

| 核心指标 | Pax Connect 实测 | 底层工程实现 |
|---|---|---|
| **安装包 / `.app` 体积** | <!-- pax:release-size-cell:start -->**23.4 MB DMG · 80.0 MB `.app`**<!-- pax:release-size-cell:end --> | 单一 Go 引擎（`pax-engine`）+ Swift WMO/ThinLTO + Apple `NIOTS`（去 BoringSSL）+ ULMO LZMA |
| **静默 CPU 与运行内存** | **App 0.0% · 引擎 0.1% CPU · 后台 48–76 MB / 开窗 110–155 MB** | `--menubar-only` 关窗静默换班（App **~18 MB**）、零 `IOSurface` 表格、`mmap` 语言包与系统 `libsqlite3` |
| **开关代理与路由查询** | **0.22 ms**（提速 **1,600×**） | 零子进程 `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` + 纯 Socket Activation |
| **百万日志与 120Hz UI** | **< 15 ms 切页 · < 1 ms AI 会话** | `4 KB live.shm` + 只读 SQLite WAL mmap（物化会话缓存）+ 120Hz GPU 图表 |
| **本地 MCP 热路径** | **0.12 ms · 10 核心工具** | 持久化 Unix Socket HTTP/2 长连接池、零子进程、零 `sing-box`/`grpc-go` 依赖 |

---

## 与常见 Mac 代理客户端对比

| 对比项 | **Pax Connect** | **Clash Verge Rev** | **v2rayN** | **Surge** |
|---|---|---|---|---|
| **界面与体量** | 纯 AppKit · **~23 MB DMG** | WebView（Tauri） | 跨平台（Avalonia） | 原生 macOS / iOS |
| **内核与格式** | **`sing-box 1.14.10`** · Clash YAML / JSON / VLESS / Hysteria2 | Mihomo / Clash YAML | Xray / sing-box | 闭源自研内核 |
| **开箱默认分流** | 零 YAML 国内外分流 + DoH/WebRTC/`pf` 防绕过 | 规则模板 / 手写 YAML | 手动配置路由与内核 | 高阶规则与脚本 |
| **按应用 / CLI TUN** | 界面点选 `.app` 或可执行文件路径 | TUN 或手写 YAML | TUN / 系统代理 | 增强模式 |
| **两跳链式代理** | 右键 1 秒串中转 + 静态/住宅落地 | 手写 `dialer-proxy` | 较弱 / 手动 | 策略组 / 链式 |
| **固定线路断线拦截** | 内置断线拒连 + 改规则即时断开旧连接 | 需自行编排容灾组 | 无内置 | 策略组 / 脚本 |
| **纯净度与防漏体检** | 白盒纯净度护照、双出口核验与 2× 脱敏分享卡 | 无 | 无 | 无 |
| **无打扰热更新** | 三阶浅色磨砂浮层；界面/MCP 免密不断代理 | 需重启整个应用 | 需重启整个应用 | 原生更新 |
| **可选 AI 与 MCP** | 4 款工具本地账本（<1 ms 会话）+ 10 工具 MCP | 无 | 无 | 无 |
| **平台与价格** | macOS 15.0+（Apple Silicon）· 免费开源（GPL-3.0） | Win / Mac / Linux · 免费 | Win / Mac / Linux · 免费 | Mac / iOS · 付费（\$49.99 起） |

> **选型建议：** 需跨 Windows / Linux 选 **Clash Verge Rev** 或 **v2rayN**；需 iOS 同步与 HTTPS MITM 抓包选 **Surge**；**只在 Apple Silicon Mac 上用，追求纯血轻量、零 YAML 防绕过与 `sing-box` 稳定体验，选 Pax Connect。**

---

## 1. 纯净度护照体检、`pf` 物理网卡防绕过与三阶热更新

<table>
  <tr>
    <td width="58%"><img src="docs/images/zh/purity-passport.webp" alt="脱敏网络纯净度护照分享卡：96 分纯净原生出口、双出口一致、pf 防绕过与多 AI 连通性"><br><b>白盒「纯净度护照」与 2× 脱敏分享卡</b><br><sub>按需一键体检（绝不后台静默探测）：Mac vs 浏览器双出口一致性、原生 RFC 5389 UDP STUN、DNS/IPv6/WebRTC 防漏、Claude/OpenAI/Gemini 连通性、CF 节点城市名，一键导出 2× PNG 或 Markdown 脱敏卡。</sub></td>
    <td width="42%"><img src="docs/images/zh/menubar-update.webp" alt="三阶浅色磨砂菜单栏自动更新浮层，展示引擎无变更免密不断代理预检条"><br><b>三阶浅色磨砂菜单栏更新</b><br><sub>10 秒悬停暂停玻璃胶囊（全屏自动退让）、可展开要点确认浮层、引擎升级影响预检条、24 小时稍后提醒/跳过，以及可随时取消的后台静默下载。</sub></td>
  </tr>
</table>

- **物理网卡防绕过（`pf`）与加密 DNS：** 拦截绕过 TUN 直出的公网流量与 DNS；海外走代理 DoH（`1.1.1.1`/`8.8.8.8`），国内走国内 DoH（`223.5.5.5`/`119.29.29.29`）无明文降级，叠加 IPv6 AAAA 拦截与公网 WebRTC STUN 代理接管。
- **首页盾牌实时联动：** 网络概览盾牌浮层即时同步 `pf` 防绕过、DNS/WebRTC 防护状态与最新纯净度护照结论。

---

## 2. 零 YAML 分流、分组线路工作台与 120Hz 流量监控

<img src="docs/images/zh/routing.webp" width="880" alt="零 YAML 分流规则页：内置离线 Geo 规则包与按应用/CLI 进程优先规则">

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/connections-chain-modal.webp" alt="重设计的可视化两跳链式代理弹窗：可搜索跳点选择、三跳拓扑卡与协议栈预检"><br><b>分组工作台与可视化两跳链式代理</b><br><sub>自定义分组分区、三阶段流式体检与全新链式代理弹窗——可搜索前置/落地跳点、三跳拓扑卡、一键预检与防手写 <code>detour</code>。</sub></td>
    <td width="50%"><img src="docs/images/zh/traffic.webp" alt="重设计的 120fps 四栏日间流量监控列表：应用、域名、系统与 DNS、异常分栏"><br><b>120fps 四栏流量监控与百万日志秒查</b><br><sub>白色日间 4 栏遥测列表覆盖应用、域名、系统与 DNS、异常，接入真实 SQLite 归因、路由决策胶囊与延迟；修改规则即时断开存量旧连接。</sub></td>
  </tr>
</table>

- **免 `HTTP_PROXY` 的按应用 / CLI 分流：** TUN 下直接把 `.app` 或终端程序（`claude`、`codex`、`agy`、浏览器）绑定到任意出口。随包离线 Geo 默认 **局域网直连 → Google 代理**（优先于国内）**→ 国内直连 → 其余海外代理**（附可选广告拦截）。
- **固定线路断线拦截与 CF 优选：** 固定线路失效直接拒连并断开旧连接，绝不静默回退直连；内置 Cloudflare 优选工作台物理直测边缘节点并在完整草稿验证后保存。

---

## 3. 可选开发者工具箱（不开代理也能用）

以下功能完全可选，**绝不拦截或转发任何提示词、API Key 或模型请求**。纯代理用户可直接忽略。

<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/ai-usage.webp" alt="4 款 AI 编程工具本地统一费用账本"><br><b>4 款 AI 工具本地统一账本</b><br><sub>直读本机 <b>Claude Code、Codex、DeepSeek Harness、Antigravity</b> 日志，汇总 API 等值费用（内置 <b>Gemini Helium</b>）、Token、缓存命中率、耗时与 TPS。</sub></td>
    <td width="50%"><img src="docs/images/zh/session-detail.webp" alt="亚毫秒级直读的会话省钱分析工作台"><br><b>亚毫秒级会话分析参谋</b><br><sub>物化限额基线与累计汇总落盘，Swift 侧进程内 mmap SQLite 亚毫秒直读（消除大账本 1000–1400 ms 卡顿），直观对比继续 / 压缩 / 新开 / 换模型开销。</sub></td>
  </tr>
</table>

<details>
<summary><b>展开查看 API Profile 工作台与 0.12 ms 本地 MCP（10 核心工具）</b></summary>
<br>
<table>
  <tr>
    <td width="50%"><img src="docs/images/zh/profiles.webp" alt="Claude Code 与 Codex 的 API Profile 工作台"><br><b>API Profile 工作台</b><br><sub>自动识别 Claude Code 与 Codex 官方账号、官方 API 与中转站，支持配置校验、差异预览、安全写入与一键重置。</sub></td>
    <td width="50%"><b>本地 MCP（10 核心工具 · 0.12 ms）</b><br><br>在 <b>设置 → MCP</b> 一键接入 <b>Claude Code、Codex、DeepSeek Harness 与 Antigravity</b>。<br><br>• <b>工具面精简 83%：</b> 10 个高频核心工具（默认 <code>read</code> / 按需 <code>control</code>），支持纯净度与线路诊断查询。<br>• <b>持久化 UDS HTTP/2 长连接：</b> 热路径 0.12–0.15 ms、零子进程、多工具真并发。<br><br><sub>可尝试提问：<i>「查一下 Pax 日志，看看刚才 Anthropic API 为什么超时，并跑次纯净度诊断。」</i></sub><br><br><sub>已收录于 <a href="https://glama.ai/mcp/servers/Moore-developers/pax-connect-app">Glama MCP 目录</a> · <a href="https://glama.ai/mcp/inspector">MCP Inspector</a>。</sub></td>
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

### 方式二：下载最新 DMG <!-- pax:release-dmg-heading:start -->*（23.4 MB）*<!-- pax:release-dmg-heading:end -->
1. 从 [最新发布页](https://github.com/Moore-developers/pax-connect-app/releases/latest) 下载 `PaxConnect-*-arm64.dmg`。
2. 将 `PaxConnect.app` 拖入「应用程序」，推出 DMG 后启动。
3. **首次打开（临时签名未公证）：** 打开 **系统设置 → 隐私与安全性**，找到 Pax Connect 点击 **仍要打开** 确认。*（请勿关闭 Gatekeeper。）*

- **内置自动更新（Ed25519 验签）：** 流式落盘 + SHA-256 校验 + 原子回滚。仅涉及界面或 MCP 的更新免密静默生效、不断当前代理。*（从 1.x 首次升级到 2.x 请通过 Homebrew 或 DMG 覆盖安装一次。）*

<details>
<summary><b>首次使用注意事项 &amp; 本机数据位置</b></summary>

- **首次开启 TUN 输一次管理员密码：** 注册 `dev.moore.pax-engine` LaunchDaemon（纯 Socket Activation 按需唤醒）。不改 `sudoers`，不缓存密码。
- **开启 TUN 前请先关闭其他 VPN / TUN 软件。**
- **关窗释放内存，退出恢复网络：** 关闭窗口销毁主窗并常驻菜单栏；按 **⌘Q** 彻底退出并还原系统网络。
- **语言与数据：** 设置中可即时切换 简体中文 / English。本机数据位于 `~/Library/Application Support/Pax Connect/`（`0600` 私有权限）；日志位于 `~/Library/Logs/Pax Connect/`。

</details>

---

## 隐私与边界说明

- **零遥测，不提供节点。** 独立客户端（非 `sing-box` 官方产品），不埋点、无账号，不提供代理节点或 API 额度。
- **安全边界：** `pf` 物理网卡防绕过与固定线路断线拦截仅在 Pax 与 TUN 运行期间生效，关闭代理或退出应用时自动撤防以还原系统网络（不做进程崩溃后锁死系统的永久断网防火墙）；应用自带自定义 DoH 或未过 TUN 的流量不在 TUN DNS 接管范围内。
- **费用与凭据：** AI 费用为基于公开单价的本地等值估算，非官方账单；凭据以 `0600` 文件权限存本机，非加密钥匙串保险库。
- **MCP 边界：** 用 MCP 时 Pax 须在运行，返回给 AI 客户端的日志与诊断信息可能被发往对应模型服务商。详见 [paxproxy.org/privacy/](https://paxproxy.org/privacy/?utm_source=github&utm_medium=readme&utm_campaign=repo_privacy)。

---

## 技术细节

<details>
<summary><b>支持的协议与导入格式</b></summary>

支持分享链接、Base64 订阅、Clash/Mihomo YAML、`sing-box` JSON 与手动录入（[`daemon/internal/importers`](daemon/internal/importers)）：

- **隧道协议：** `VLESS`（REALITY、Vision、WebSocket、HTTPUpgrade 及 TLS/REALITY 单服务 gRPC）· `VMess` · `Trojan` · `Hysteria2`（salamander）· `AnyTLS` · `Shadowsocks`
- **手动代理：** `SOCKS5` · `HTTP` · `HTTPS`（支持认证与 SNI）
- 暂不支持的传输方式（如 VLESS XHTTP、多路模式 gRPC）导入时会明确报错。

</details>

<details>
<summary><b>二进程单引擎架构</b></summary>

```mermaid
flowchart LR
    App["PaxConnect.app<br/>（纯 AppKit + Apple NIOTS，当前用户）<br/>常驻菜单栏 + 按需主窗"]
    E["pax-engine<br/>（单一 Go 引擎 · root LaunchDaemon）<br/>内嵌打补丁 sing-box 1.14.10 · TUN · pf · DoH · SQLite 单写"]
    CLI["pax-mcp / pax-ai-helper<br/>（独立短命 CLI · 零 sing-box / grpc-go）"]
    App <-- "4 KB live.shm + 12B UDS 裸帧 + SQLite WAL mmap 只读直查" --> E
    CLI <-- "持久化 HTTP/2 UDS" --> E
```

详见 [`docs/architecture.md`](docs/architecture.md)、[`docs/architecture/runtime.md`](docs/architecture/runtime.md)、[`docs/technical.md`](docs/technical.md)。

</details>

<details>
<summary><b>从源码构建与仓库目录</b></summary>

**前置条件：** Apple Silicon Mac（macOS 15.0+）、Xcode 26+（Swift 6）、Go 1.26.x（[`daemon/go.mod`](daemon/go.mod)）、Python 3、`patch`。

```sh
make daemon                                          # 编译 pax-engine + 独立 CLI（arm64）-> build/
make app                                             # 编译引擎 + AppKit App -> build/DerivedData/...
python3 scripts/release.py <version> --local-only    # 生成临时签名 Release App + ULMO DMG -> build/releases/
```

详见 [`macos/README.md`](macos/README.md) 与 [`docs/release/BUILD.md`](docs/release/BUILD.md)。Go 构建经 `scripts/go.sh` 应用经校验的 [`patches/`](patches) 补丁。

| 路径 | 内容 |
|---|---|
| `api/` · `daemon/` | Protobuf 接口（MIT）· 单一 Go 引擎 `pax-engine` 与独立短命 CLI |
| `macos/` | 纯 AppKit App、Xcode 工程与 Swift 包（`PaxUI`、`Features`、`PaxCore`、`PaxClient`） |
| `patches/` · `rulesets/` | `sing-box`/`sing-tun` 校验补丁 · 内置离线 `.srs` 规则集与清单 |
| `scripts/` · `docs/` | 构建、文档门禁与发版脚本 · 架构、性能基线（`docs/perf/baseline.md`）与截图 |

</details>

---

## 许可证与致谢

- **Pax Connect 整库**（`macos/`、`daemon/`、`patches/`、`scripts/`、`rulesets/`、`docs/`）：**GPL-3.0**（[LICENSE](LICENSE)），链接 [sing-box](https://github.com/SagerNet/sing-box)。
- **接口定义**（`api/`）：[MIT](api/LICENSE)（兼容 GPL-3.0）。

总览见 [LICENSE](LICENSE)、[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 和 [TRADEMARKS.md](TRADEMARKS.md)。与 Anthropic、OpenAI、Google、DeepSeek 无关联。

**致谢：** [sing-box](https://github.com/SagerNet/sing-box)、[SwiftProtobuf](https://github.com/apple/swift-protobuf)、[v2fly domain-list-community](https://github.com/v2fly/domain-list-community)、[MaxMind GeoLite2](https://www.maxmind.com/)、[217heidai/adblockfilters](https://github.com/217heidai/adblockfilters)、[Simple Icons](https://simpleicons.org/)、[Lobe Icons](https://github.com/lobehub/lobe-icons) 与 [Lucide](https://lucide.dev/)。

Copyright (C) 2026 Moore-developers.
