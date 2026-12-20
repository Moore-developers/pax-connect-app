<div align="center">

<img src="docs/images/icon.png" width="128" alt="Pax Connect app icon">

# Pax Connect

**A 24 MB pure AppKit Mac proxy & AI coding cockpit — zero YAML, leak-safe by default, 120Hz native.**

Built in Swift 6 and Go for Apple Silicon. Instant split routing, fail-closed pinned routes, 1-click Claude/browser leak checks, floating context-cost guard, and a 0.12 ms local MCP server — with zero Electron overhead.

[![Platform](https://img.shields.io/badge/macOS_15.0%2B-Apple_Silicon-black?logo=apple)](#install)
![Pure AppKit](https://img.shields.io/badge/UI-Pure_AppKit_%C2%B7_120Hz_Liquid_Glass-0f766e)
![Footprint](https://img.shields.io/badge/DMG-24_MB_%C2%B7_0.1%25_Idle_CPU-10b981)
[![Built on sing-box](https://img.shields.io/badge/core-sing--box_1.14.8-5c6bc0)](https://github.com/SagerNet/sing-box)
[![Latest release](https://img.shields.io/github/v/release/Moore-developers/pax-connect-app?include_prereleases&label=release)](https://github.com/Moore-developers/pax-connect-app/releases/latest)
[![Stars](https://img.shields.io/github/stars/Moore-developers/pax-connect-app?style=flat&color=f59e0b)](https://github.com/Moore-developers/pax-connect-app/stargazers)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

[Download Latest DMG](https://github.com/Moore-developers/pax-connect-app/releases/latest) ·
[Homebrew](#install) ·
[Performance](#native-performance-built-for-apple-silicon) ·
[Compare](#built-for-mac-developers-how-pax-compares) ·
[Website](https://paxproxy.org) ·
[中文](README.zh-CN.md)

</div>

https://github.com/user-attachments/assets/ff5f8fed-ce1c-40df-8d70-400bcb0355e1

<div align="center">

<sub>▶ 30s product preview (60fps) · Watch the full 37s Launch Film at <a href="https://paxproxy.org/en/">paxproxy.org</a> · <code>brew install --cask moore-developers/tap/pax-connect</code></sub>

<br><br>

<img src="docs/images/en/overview.webp" width="880" alt="Pax Connect overview: current route, daily traffic, AI model usage trend and ranking">

<sub>100% local · Zero telemetry · Demo mode with simulated data. Pax Connect ships no servers or nodes — bring your own routes and APIs.</sub>

</div>

---

## Native performance, built for Apple Silicon

Most cross-platform proxies wrap Chromium or WebViews, burn 300–600+ MB idle RAM, and stall when logs grow. Pax Connect is engineered natively down to macOS system frameworks (measured on Apple M1, `darwin/arm64`):

| Metric | Pax Connect | Engineering behind it |
|---|---|---|
| **Installer / `.app` size** | **24 MB DMG · 75 MB `.app`** | 4-in-1 unified Go binary + Swift WMO/Thin LTO + Apple `NIOTS` (zero BoringSSL) + ULMO LZMA |
| **Idle CPU & daemon RAM** | **App 0.0% · Daemon 0.1% CPU · ~115 MB** | Native `/usr/lib/libsqlite3.dylib` + pure C UDFs (-67% to -76% daemon memory footprint) |
| **Proxy toggle & routing** | **0.22 ms** (**1,600×** faster) | Zero-subprocess `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` + automatic daemon self-heal |
| **1M-row logs & 120Hz UI** | **< 15 ms tab switch · 0 white-flash** | In-memory rollups, sub-millisecond live log push, and ProMotion 120Hz GPU charts |
| **Local MCP hot path** | **0.12 ms · 10 focused tools** | Persistent Unix socket HTTP/2 pool, zero subprocesses, 83% smaller LLM tool schema |

> Open **About** inside Pax at any time to verify live CPU/memory charts and clean up local data per category.

---

## Built for Mac developers: how Pax compares

General-purpose proxies get traffic through, but leave terminal routing, leak verification, and AI spend control to scattered scripts. Pax unifies the entire workflow in one native Mac app:

| | **Pax Connect** | **Clash Verge Rev / Clash** | **v2rayN** | **Surge** |
|---|---|---|---|---|
| **Interface & footprint** | Pure AppKit · 120Hz Liquid Glass · **24 MB DMG** | Cross-platform WebView (Tauri) | Cross-platform (Avalonia) | Native macOS / iOS |
| **Defaults** | Zero-YAML CN/overseas split + DoH/WebRTC guard | Rule templates & manual YAML | Manual routing & core setup | Power-user profiles & scripts |
| **Terminal (`claude`, `codex`)** | TUN takeover + point-and-click `.app` / CLI rules | TUN or custom rules | TUN / system proxy | Enhanced Mode |
| **Pinned-route cutoff** | Built-in: blocks new traffic & drops stale sockets | Custom fallback rules | Not built-in | Policy / scripting |
| **Browser & Claude check** | 1-click Mac vs. browser IP, 6 Claude checks, DNS/WebRTC | Not built-in | Not built-in | Not built-in |
| **AI cost & context guard** | 4 tools locally + **floating context monitor** + profiles | Not built-in | Not built-in | Not built-in |
| **Agent-native MCP** | **10 core tools · 0.12 ms** (4 AI clients) | Not built-in | Not built-in | Not built-in |
| **Platform & price** | macOS 15.0+ (Apple Silicon) · Free & Open Source (GPL-3.0) | Win / Mac / Linux · Free | Win / Mac / Linux · Free | Mac / iOS · Paid (\$49.99+) |

> **Choosing the right fit:** Need Windows or Linux? Use **Clash Verge Rev** or **v2rayN**. Need iOS sync and HTTPS MITM debugging? Use **Surge**. On Apple Silicon Mac and want a fast, zero-YAML client purpose-built for AI coding? Try **Pax Connect**.

---

## 1. Leak-safe split routing & 1-click Claude check

<img src="docs/images/en/routing.webp" width="880" alt="Routing rules with built-in packages, application and process priority rules">

- **Zero-YAML split routing from minute one:** Import share links, Base64 subscriptions, Clash YAML, sing-box JSON, or manual `SOCKS5`/`HTTP`/`HTTPS`. Bundled offline Geo rules route **LAN → Direct**, **Google → Proxy** (ahead of CN), **CN → Direct**, and **everything else → Proxy** (plus an optional ad-block package).
- **DNS & WebRTC protection on by default:** Overseas DNS uses proxy DoH (`1.1.1.1`/`8.8.8.8`), domestic DNS uses CN DoH (`223.5.5.5`/`119.29.29.29`) with no plaintext fallback (or enable **Strict DNS Privacy**). Public WebRTC STUN routes through the proxy by default.
- **Three safeguards for sensitive AI accounts:** Enable the built-in **Claude package** (core + Google login/Stripe/Persona); **pinned routes refuse new connections/DNS and close stale sockets** if unhealthy while TUN is active; and **2-hop chains** pair any relay with a clean static or residential exit.
- **On-demand egress & Claude 6-point audit (zero background probing):** Runs a silent loopback check in your default browser to catch Mac-vs-browser IP mismatches, verifies Claude web & API egress, status, CF colo, HTTP/TLS, and local `Claude Code-doctor-probe` Keychain entries, plus multi-source IP & DNS/WebRTC/IPv6 leak checks.

---

## 2. Routes, Cloudflare optimizer, and live traffic

<table>
  <tr>
    <td width="50%"><img src="docs/images/en/connections.webp" alt="Routes list with groups, latency, download speed and daily traffic"><br><b>Routes, 2-hop chains &amp; daily traffic</b><br><sub>Independent latency, speed, and exit tests. Hover daily traffic for 5m / 1h(2h) / 24h thresholds and Top 3 targets.</sub></td>
    <td width="50%"><img src="docs/images/en/traffic.webp" alt="Traffic monitoring by application with actual route and matched rule"><br><b>120Hz per-app traffic &amp; 1M-row logs</b><br><sub>Live exit route, matched rule, connections, and blocks per app, process, or domain — add rules in 1 click or filter millions of SQLite logs in &lt;15 ms.</sub></td>
  </tr>
</table>

- **Built-in Cloudflare IP optimizer:** Benchmark CF edge IPs directly for latency, region, and download speed, and validate candidates against your route draft before saving.
- **Proactive alerts & unified menu bar:** Get macOS alerts on per-app traffic spikes. Toggle proxy, switch routes (auto-closing stale sockets), and glance at AI session status cleanly from the menu bar.

---

## 3. Catch context bloat early — before it burns your quota

<table>
  <tr>
    <td width="50%"><img src="docs/images/en/ai-usage.webp" alt="AI usage overview with estimated cost, tokens, requests and cache hit rate"><br><b>4 coding tools, one 100% local ledger</b><br><sub>Reads <b>Claude Code, Codex, DeepSeek Harness, and Antigravity</b> directly from disk — API-equivalent cost, tokens, cache hit rate, latency, and TPS. Prompts and keys never touch a gateway.</sub></td>
    <td width="50%"><img src="docs/images/en/context-monitor.webp" alt="Floating session context monitor with Safe, Warning, and Over-Limit bands"><br><b>Floating context monitor &amp; savings advisor</b><br><sub>Stays docked while you code, tracking live context growth across <b>Safe / Warning / Over-Limit</b> bands and forecasting how much you save by starting a fresh session.</sub></td>
  </tr>
</table>

<details>
<summary><b>See per-session cost &amp; subagent breakdown screenshot</b></summary>
<br>
<img src="docs/images/en/session-detail.webp" width="880" alt="Session costs showing Safe, Warning, and Over-Limit bands, cost ratio, and extra over-limit cost">
</details>

---

<a id="mcp-access"></a>
## 4. API profiles workbench & 0.12 ms local MCP

<table>
  <tr>
    <td width="50%"><img src="docs/images/en/profiles.webp" alt="API profiles for Claude Code and Codex"><br><b>Hardened API profiles workbench</b><br><sub>Auto-detects official logins, official APIs, and relays for Claude Code &amp; Codex. Save multiple endpoints, validate configs, preview diffs, apply cleanly, or reset in 1 click.</sub></td>
    <td width="50%"><b>Local MCP server (10 core tools · 0.12 ms)</b><br><br>1-click setup in <b>Settings → MCP</b> for <b>Claude Code, Codex, DeepSeek Harness, and Antigravity</b> (with built-in Usage Guide &amp; copyable prompts).<br><br>• <b>83% leaner tool schema:</b> Trimmed from 59 to 10 focused tools across 2 tiers (<code>read</code> default / opt-in <code>control</code>) to save LLM input tokens.<br>• <b>Persistent UDS HTTP/2 pool:</b> 0.12–0.15 ms warm calls, zero subprocesses, full concurrent tool execution.<br><br><sub>Ask your agent directly:</sub><br><sub>• <i>"Check Pax logs for why Anthropic API timed out and run a route diagnostic."</i></sub><br><sub>• <i>"Which session had the highest over-limit context cost this week?"</i></sub></td>
  </tr>
</table>

---

## Install

> **Requirements:** **Apple Silicon** Mac running **macOS 15.0 or later**. Intel Macs are not supported.

### Option 1: Download Latest DMG *(always up to date)*
1. Download the ~24 MB DMG from the [latest release](https://github.com/Moore-developers/pax-connect-app/releases/latest).
2. Drag `PaxConnect.app` into **Applications**, eject the DMG, and launch it.
3. **First launch (unnotarized beta):** Open **System Settings → Privacy & Security**, click **Open Anyway** next to Pax Connect, and confirm. *(Do not disable Gatekeeper.)*

### Option 2: Homebrew Cask
```sh
brew install --cask moore-developers/tap/pax-connect
```
<sub>Maintained at [Moore-developers/homebrew-tap](https://github.com/Moore-developers/homebrew-tap). If the tap lags slightly behind a fresh GitHub release, Pax Connect's built-in updater will bring you right up to date.</sub>

- **Built-in auto-updates:** Check for updates automatically or on demand — downloads stream directly to disk (0 RAM spike) with **Ed25519 signature verification**, SHA-256 checks, and atomic rollback.

<details>
<summary><b>First-run notes &amp; local data</b></summary>

- **Admin password once to install the background engine:** Entered inside Pax to install the LaunchDaemon (`dev.moore.pax-engine`). Never modifies `sudoers` or caches your password.
- **Disable other VPN / TUN apps** before enabling Pax TUN mode.
- **Closing the window keeps Pax running** in the menu bar. Press **⌘Q** to quit completely; turning the proxy off restores your system network.
- **Language & data:** Switch EN / 简体中文 live in Settings. Local data lives in `~/Library/Application Support/Pax Connect/` (`0600` private files — do not share); logs live in `~/Library/Logs/Pax Connect/`.

</details>

---

## Privacy & boundaries

- **Zero telemetry, bring your own routes.** Independent client (not an official sing-box app); provides no proxy servers or API credits.
- **Security boundaries:** Pinned-route cutoff operates while Pax and TUN are active (no OS crash firewall if Pax crashes or TUN exits); app-internal DoH and non-TUN traffic bypass TUN DNS.
- **Cost & storage:** AI costs are local API-equivalent estimates, not provider bills. Credentials use `0600` file permissions, not an encrypted keychain vault.
- **MCP:** Requires Pax to be running; tool results (logs, domains, sessions) may be sent to your AI client's provider. Details: [paxproxy.org/privacy](https://paxproxy.org/privacy/).

---

## Technical details

<details>
<summary><b>Supported protocols &amp; import formats</b></summary>

Share links, Base64 subscriptions, Clash/Mihomo YAML, sing-box JSON, or manual entry (see [`daemon/internal/importers`](daemon/internal/importers)):

- **Tunnel protocols:** `VLESS` (REALITY, Vision, WebSocket, HTTPUpgrade, single-service gRPC with TLS/REALITY) · `VMess` · `Trojan` · `Hysteria2` (salamander) · `AnyTLS` · `Shadowsocks`
- **Manual proxies:** `SOCKS5` · `HTTP` · `HTTPS` (optional auth and SNI)
- Unsupported transports (e.g., VLESS XHTTP, multi-mode gRPC) return explicit import errors.

</details>

<details>
<summary><b>Architecture (strict privilege separation &amp; 4-in-1 binary)</b></summary>

```mermaid
flowchart LR
    App["Pax Connect.app<br/>(Pure AppKit + Apple NIOTS, user)"]
    MCP["pax-mcp<br/>(stdio MCP · 10 tools, user)"]
    D["pax-engine<br/>(single Go engine · root LaunchDaemon / pre-auth unpriv)<br/>embedded patched sing-box 1.14.8 · TUN · DoH · rules · stats"]
    C["pax-mcp / pax-ai-helper<br/>(standalone short-lived CLIs · 0 sing-box / gRPC)<br/>MCP adapter · AI usage ledger · AI profiles"]
    App <-- "gRPC over Unix socket" --> D
    MCP <-- "persistent HTTP/2 UDS" --> D
    D -- "manages" --> C
```

- `pax-engine` unifies core forwarding and control plane in a single Go binary; `pax-mcp` (plus `pax-mcp-launcher` symlink) and `pax-ai-helper` ship as standalone lightweight CLIs with zero sing-box/gRPC dependencies.
- `Pax Connect.app` runs as your user (resident menu bar + on-demand main window destroyed on close); `pax-engine` runs as a root LaunchDaemon only when authorized (embedding checksum-verified patched [sing-box](https://github.com/SagerNet/sing-box) 1.14.8).
- UI and `pax-mcp` communicate solely via typed gRPC in [`api/`](api). Details: [`docs/architecture/runtime.md`](docs/architecture/runtime.md), [`docs/architecture/singbox.md`](docs/architecture/singbox.md).

</details>

<details>
<summary><b>Build from source &amp; repository layout</b></summary>

**Prerequisites:** Apple Silicon Mac (macOS 15.0+), Xcode 26+ (Swift 6), Go 1.26.x ([`daemon/go.mod`](daemon/go.mod)), Python 3, `patch`.

```sh
make daemon                        # unified Go daemon/core binary (arm64) -> build/
make app                           # builds daemon + AppKit app -> build/DerivedData/...
python3 scripts/release.py 2.0.0 --local-only  # ad-hoc signed Release app + ULMO DMG -> build/releases/
```

Go builds run via `scripts/go.sh` (fetches pinned sing-box/sing-tun and applies checksum-verified [`patches/`](patches)). Override `GOPROXY` if needed: `GOPROXY=https://proxy.golang.org,direct make daemon`.

| Path | Contents |
|---|---|
| `api/` | Protobuf definitions (`App/MCP ⇄ daemon`, `daemon ⇄ core`) |
| `daemon/` | Go: unified `pax-engine` + standalone `pax-mcp` / `pax-ai-helper` |
| `macos/` | Pure AppKit app, Xcode project, Swift packages (`PaxUI`, `Features`, `PaxCore`, `PaxClient`) |
| `patches/` | Checksum-verified patches for sing-box and sing-tun |
| `rulesets/` | Bundled offline `.srs` rule sets and manifest |
| `scripts/` | Build, packaging, and codegen scripts |
| `docs/` | Architecture notes, performance reports, and screenshots |

</details>

---

## License & credits

- **Pax Connect (`macos/`, `daemon/`, `patches/`, `scripts/`, `rulesets/`, `docs/`):** **GPL-3.0** ([LICENSE](LICENSE)), linking [sing-box](https://github.com/SagerNet/sing-box).
- **API protobuf definitions (`api/`):** [MIT](api/LICENSE) (GPL-3.0 compatible).

See [LICENSE](LICENSE), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [TRADEMARKS.md](TRADEMARKS.md). Not affiliated with Anthropic, OpenAI, Google, or DeepSeek.

**Credits:** [sing-box](https://github.com/SagerNet/sing-box), [gRPC Swift](https://github.com/grpc/grpc-swift-2) & [SwiftNIO](https://github.com/apple/swift-nio), [v2fly domain-list-community](https://github.com/v2fly/domain-list-community), [MaxMind GeoLite2](https://www.maxmind.com/), [217heidai/adblockfilters](https://github.com/217heidai/adblockfilters), [Simple Icons](https://simpleicons.org/), [Lobe Icons](https://github.com/lobehub/lobe-icons), and [Lucide](https://lucide.dev/).

If Pax Connect saves you time or AI quota, consider giving it a **Star** — or [open an issue](https://github.com/Moore-developers/pax-connect-app/issues) for protocol requests and bug reports.

Copyright (C) 2026 Moore-developers.
