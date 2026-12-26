<div align="center">

<img src="docs/images/icon.png" width="128" alt="Pax Connect app icon">

# Pax Connect

**Native 22.8 MB macOS proxy client — an open-source Surge & Clash Verge alternative for Apple Silicon.**

Pure AppKit (Swift 6) + embedded `sing-box 1.14.10` (`GPL-3.0`). Zero YAML, per-app & CLI TUN routing, 2-hop chains, fail-closed pinned routes, and 1-click DNS/WebRTC/egress checks — plus optional local AI coding cost tracking and a 0.12 ms MCP server.

[![Platform](https://img.shields.io/badge/macOS_15.0%2B-Apple_Silicon-black?logo=apple)](#install)
[![Latest release](https://img.shields.io/github/v/release/Moore-developers/pax-connect-app?include_prereleases&label=release)](https://github.com/Moore-developers/pax-connect-app/releases/latest)
[![Stars](https://img.shields.io/github/stars/Moore-developers/pax-connect-app?style=flat&color=f59e0b)](https://github.com/Moore-developers/pax-connect-app/stargazers)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)
[![Glama MCP](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app/badges/score.svg)](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app)

[**Download DMG (v2.2.0 · 22.8 MB)**](https://github.com/Moore-developers/pax-connect-app/releases/download/v2.2.0/PaxConnect-2.2.0-arm64.dmg) ·
[Homebrew](#install) ·
[Compare](#how-pax-compares) ·
[Performance](#native-performance-built-for-apple-silicon) ·
[Website](https://paxproxy.org/en/?utm_source=github&utm_medium=readme&utm_campaign=repo_nav) ·
[中文](README.zh-CN.md)

</div>

```sh
brew install --cask moore-developers/tap/pax-connect
```

<div align="center">
<sub>If Pax Connect replaces a heavy proxy or saves you hours of YAML tuning, please consider giving it a <a href="https://github.com/Moore-developers/pax-connect-app/stargazers"><b>Star</b></a> — at 75★ it qualifies for the official <code>homebrew-cask</code> catalog.<br>
Guides &amp; free tools: <a href="https://paxproxy.org/en/guides/antigravity-proxy/?utm_source=github&utm_medium=readme&utm_campaign=repo_guides">Antigravity Proxy</a> · <a href="https://paxproxy.org/en/guides/codex-proxy/?utm_source=github&utm_medium=readme&utm_campaign=repo_guides">Codex &amp; CLI Proxy</a> · <a href="https://paxproxy.org/en/tools/dns-leak-test/?utm_source=github&utm_medium=readme&utm_campaign=repo_guides">Online DNS/WebRTC Check</a></sub>
</div>

<br>

https://github.com/user-attachments/assets/604c9e5a-a065-4cc3-be1a-495ebdac8889

<div align="center">

<sub>▶ 24s product demo (muted) · Per-app routing, fail-closed lock, 2-hop chains &amp; egress diagnostics · <a href="https://paxproxy.org/en/?utm_source=github&utm_medium=readme&utm_campaign=repo_demo">paxproxy.org/en/</a><br>
100% local · Zero telemetry · Pax Connect ships no servers or proxy nodes — bring your own subscriptions and routes.</sub>

</div>

<details>
<summary><b>View full-resolution overview screenshot</b></summary>
<br>
<div align="center">
<img src="docs/images/en/overview.webp" width="880" alt="Pax Connect overview: active route, daily traffic, routing breakdown and optional local AI usage">
</div>
</details>

---

## Why Pax Connect (v2.1)

Most desktop proxies wrap Electron/Chromium or WebViews, consume 300–600+ MB idle RAM, and still force manual YAML rules when you need per-app routing, leak checks, or 2-hop residential chains. Pax Connect v2 is engineered as a **two-process, single-engine** native Mac client:

- **Zero-drop background updates:** `pax-engine` has its own source/ruleset fingerprint decoupled from the app version. UI, AI usage, and MCP updates swap silently **without asking for your password or dropping your active proxy**.
- **True native efficiency:** Closing the window tears down the AppKit view tree, closes read-only SQLite handles, and hides the Dock icon — leaving only the menu bar item and the single `pax-engine` process.
- **Built for daily Mac proxy work first:** Import Clash/Mihomo YAML, `sing-box` JSON, Base64 subscriptions, or VLESS/REALITY/Hysteria2/VMess/Trojan/AnyTLS/Shadowsocks links directly — zero YAML editing required.

## Native performance, built for Apple Silicon

Measured on Apple M1 (`darwin/arm64`):

| Metric | Pax Connect | Engineering behind it |
|---|---|---|
| **Installer / `.app` size** | **22.8 MB DMG · 76 MB `.app`** | Two-process single-engine Go binary (`pax-engine`) + Swift WMO/Thin LTO + Apple `NIOTS` (zero BoringSSL) + ULMO LZMA |
| **Idle CPU & daemon RAM** | **App 0.0% · Engine 0.1% CPU · ~115 MB** | Native `/usr/lib/libsqlite3.dylib` + pure C UDFs + window-destroy memory reclamation |
| **Proxy toggle & routing** | **0.22 ms** (**1,600×** faster) | Zero-subprocess `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` + on-demand LaunchDaemon Socket Activation |
| **1M-row logs & 120Hz UI** | **< 15 ms tab switch · 0 white-flash** | `4 KB` shared-memory live feed + read-only SQLite WAL mmap + ProMotion 120Hz GPU charts |
| **Local MCP hot path** | **0.12 ms · 10 core tools** | Persistent Unix socket HTTP/2 pool, zero subprocesses, 83% leaner LLM tool schema |

> Open **About** inside Pax at any time to inspect live CPU/memory charts and clean local data by category.

---

## How Pax compares

| | **Pax Connect** | **Clash Verge Rev** | **v2rayN** | **Surge** |
|---|---|---|---|---|
| **UI & footprint** | Pure AppKit · **22.8 MB DMG** | Cross-platform WebView (Tauri) | Cross-platform (Avalonia) | Native macOS / iOS |
| **Core & formats** | **`sing-box 1.14.10`** · imports Clash YAML, JSON, VLESS, Hysteria2 | Mihomo / Clash YAML | Xray / sing-box | Proprietary engine |
| **Default routing** | Zero-YAML CN/overseas split + DoH/WebRTC guard | Rule templates & manual YAML | Manual routing & core setup | Power-user profiles & scripts |
| **Per-app & CLI TUN** | Point-and-click `.app` / executable path rules | TUN or custom YAML | TUN / system proxy | Enhanced Mode |
| **2-hop proxy chains** | Right-click 1-second relay → static/residential exit | Manual `dialer-proxy` YAML | Limited / manual | Policy / chaining |
| **Pinned-route cutoff** | Built-in: blocks new traffic & drops stale sockets | Custom fallback rules | Not built-in | Policy / scripting |
| **Leak & egress checks** | 1-click Mac vs. browser IP, DNS/WebRTC/IPv6, Claude 6-point audit | Not built-in | Not built-in | Not built-in |
| **Non-disruptive updates** | UI/MCP updates apply without dropping active proxy | Full app restart | Full app restart | Native updates |
| **Optional AI & MCP** | Local cost guard (4 tools) + 10-tool 0.12 ms MCP | Not built-in | Not built-in | Not built-in |
| **Platform & price** | macOS 15.0+ (Apple Silicon) · Free & GPL-3.0 | Win / Mac / Linux · Free | Win / Mac / Linux · Free | Mac / iOS · Paid (\$49.99+) |

> **Choosing the right fit:** Need Windows or Linux? Pick **Clash Verge Rev** or **v2rayN**. Need iOS sync and HTTPS MITM scripting? Pick **Surge**. On an Apple Silicon Mac and want a lightweight, open-source, zero-YAML `sing-box` client with built-in leak protection? Try **Pax Connect**.

---

## 1. Zero-YAML split routing, 2-hop chains & leak checks

<img src="docs/images/en/routing.webp" width="880" alt="Routing rules with built-in packages, application and process priority rules">

- **Instant CN/overseas split:** Import share links, Base64 subscriptions, Clash/Mihomo YAML, `sing-box` JSON, or manual `SOCKS5`/`HTTP`/`HTTPS`. Bundled offline Geo rules route **LAN → Direct**, **Google → Proxy** (ahead of CN), **CN → Direct**, and **everything else → Proxy** (plus optional ad-block).
- **Per-app & CLI routing without global proxy:** Bind `.app` bundles or terminal executables (such as `claude`, `codex`, `agy` / Antigravity, browsers, or dev tools) directly to any exit — no `HTTP_PROXY` env vars required under TUN.
- **2-hop chains & fail-closed pinned routes:** Right-click to pair any relay node with a clean static or residential exit. When TUN is active, **pinned routes refuse new connections/DNS and close stale sockets** if the bound node drops — no silent fallback to direct.
- **DNS & WebRTC protection on by default:** Overseas DNS uses proxy DoH (`1.1.1.1`/`8.8.8.8`), domestic DNS uses CN DoH (`223.5.5.5`/`119.29.29.29`) with no plaintext fallback (or switch on **Strict DNS Privacy**). Public WebRTC STUN routes through the proxy.
- **On-demand 1-click egress & Claude 6-point audit (zero background probing):** Compares Mac vs. default browser exit IPs via a silent loopback page, runs multi-source IP & DNS/WebRTC/IPv6 checks, and audits Claude web/API egress, status, CF colo, HTTP/TLS, and local Keychain probes.

---

## 2. Routes, Cloudflare IP optimizer & 120Hz traffic monitor

<table>
  <tr>
    <td width="50%"><img src="docs/images/en/connections.webp" alt="Routes list with groups, latency, download speed and daily traffic"><br><b>Routes, 2-hop chains &amp; daily traffic</b><br><sub>Independent latency, speed, and exit tests. Hover daily traffic for 5m / 1h(2h) / 24h breakdowns and Top 3 targets.</sub></td>
    <td width="50%"><img src="docs/images/en/traffic.webp" alt="Traffic monitoring by application with actual route and matched rule"><br><b>120Hz per-app traffic &amp; 1M-row logs</b><br><sub>Live exit route, matched rule, connections, and blocks per app, process, or domain — add rules in 1 click or filter millions of SQLite logs in &lt;15 ms.</sub></td>
  </tr>
</table>

- **Built-in Cloudflare IP optimizer:** Benchmark CF edge IPs for latency, region, and download speed, and validate candidates against your route draft before saving.
- **Traffic alerts & unified menu bar:** Get macOS alerts on per-app spikes. Toggle proxy, switch routes (auto-closing stale sockets), and check status right from the menu bar.

---

## 3. Optional developer toolkit (works even with proxy off)

Everything below is strictly optional and **never intercepts AI prompts, API keys, or requests**. If you only want a pure Mac proxy, you can ignore it entirely.

<table>
  <tr>
    <td width="50%"><img src="docs/images/en/ai-usage.webp" alt="AI usage overview with estimated cost, tokens, requests and cache hit rate"><br><b>Local AI cost ledger (4 coding tools)</b><br><sub>Reads <b>Claude Code, Codex, DeepSeek Harness, and Antigravity</b> directly from disk — API-equivalent cost (incl. <b>Gemini Helium</b>), tokens, cache hit rate, latency, and TPS.</sub></td>
    <td width="50%"><img src="docs/images/en/session-detail.webp" alt="Session savings advisor with Safe, Warning, and Over-Limit bands and 3/10/20-step cost comparison"><br><b>Session savings advisor (in main window)</b><br><sub>Ranks long sessions by 10–20 step savings across <b>Safe / Warning / Over-Limit</b> bands, comparing Keep vs. Compact vs. New Session vs. Switch Model.</sub></td>
  </tr>
</table>

<details>
<summary><b>API Profiles workbench &amp; 0.12 ms local MCP (10 tools)</b></summary>
<br>
<table>
  <tr>
    <td width="50%"><img src="docs/images/en/profiles.webp" alt="API profiles for Claude Code and Codex"><br><b>API profiles workbench</b><br><sub>Auto-detects official logins, APIs, and relays for Claude Code &amp; Codex with config validation, diff previews, clean apply, and 1-click reset.</sub></td>
    <td width="50%"><b>Local MCP server (10 core tools · 0.12 ms)</b><br><br>1-click setup in <b>Settings → MCP</b> for <b>Claude Code, Codex, DeepSeek Harness, and Antigravity</b>.<br><br>• <b>83% leaner schema:</b> Trimmed from 59 to 10 focused tools (<code>read</code> default / opt-in <code>control</code>) to save input tokens.<br>• <b>Persistent UDS HTTP/2 pool:</b> 0.12–0.15 ms warm calls, zero subprocesses, full concurrent execution.<br><br><sub>Try asking: <i>"Check Pax logs for why Anthropic API timed out and run a route diagnostic."</i></sub><br><br><sub>Listed on <a href="https://glama.ai/mcp/servers/Moore-developers/pax-connect-app">Glama MCP Directory</a> (inspect metadata, score, or try via <a href="https://glama.ai/mcp/inspector">MCP Inspector</a>).</sub></td>
  </tr>
</table>
</details>

---

## Install

> **Requirements:** **Apple Silicon** Mac running **macOS 15.0 or later**. Intel Macs are not supported.

### Option 1: Homebrew Cask *(recommended)*
```sh
brew install --cask moore-developers/tap/pax-connect
```
<sub>Maintained at [Moore-developers/homebrew-tap](https://github.com/Moore-developers/homebrew-tap). Upgrade anytime with `brew upgrade --cask moore-developers/tap/pax-connect` or Pax's built-in updater.</sub>

### Option 2: Download Latest DMG *(22.8 MB)*
1. Download `PaxConnect-*-arm64.dmg` from the [latest release](https://github.com/Moore-developers/pax-connect-app/releases/latest).
2. Drag `PaxConnect.app` into **Applications**, eject the DMG, and launch it.
3. **First launch (unnotarized beta):** Open **System Settings → Privacy & Security**, click **Open Anyway** next to Pax Connect, and confirm. *(Do not disable Gatekeeper.)*

- **Built-in updates (Ed25519 verified):** Streaming to disk with SHA-256 verification and atomic rollback. Starting from v2.1, UI/MCP-only updates apply without dropping your active proxy or prompting for a password. *(Upgrading from 1.x? Install 2.x once via Homebrew or DMG due to the unified `pax-engine` layout.)*

<details>
<summary><b>First-run notes &amp; local data locations</b></summary>

- **One-time admin password for TUN:** Entered inside Pax to register the `dev.moore.pax-engine` LaunchDaemon (pure Socket Activation). Never modifies `sudoers` or caches your password.
- **Disable other VPN / TUN apps** before turning on Pax TUN mode.
- **Window close vs. quit:** Closing the window releases the UI and stays in the menu bar. Press **⌘Q** to quit completely; disabling the proxy restores system network settings.
- **Language & data:** Switch EN / 简体中文 live in Settings. Local data lives in `~/Library/Application Support/Pax Connect/` (`0600` private permissions — do not share); logs live in `~/Library/Logs/Pax Connect/`.

</details>

---

## Privacy & boundaries

- **Zero telemetry, bring your own routes.** Independent client (not an official `sing-box` app); provides no proxy servers or API credits.
- **Security boundaries:** Pinned-route cutoff operates while Pax and TUN are active (no OS crash firewall if Pax crashes or TUN exits); app-internal DoH and non-TUN traffic bypass TUN DNS.
- **Cost & storage:** AI costs are local API-equivalent estimates, not provider bills. Credentials use `0600` file permissions, not an encrypted keychain vault.
- **MCP:** Requires Pax running; tool results (logs, domains, sessions) may be sent to your AI client's provider. Privacy policy: [paxproxy.org/en/privacy/](https://paxproxy.org/en/privacy/?utm_source=github&utm_medium=readme&utm_campaign=repo_privacy).

---

## Technical details

<details>
<summary><b>Supported protocols &amp; import formats</b></summary>

Share links, Base64 subscriptions, Clash/Mihomo YAML, `sing-box` JSON, or manual entry (see [`daemon/internal/importers`](daemon/internal/importers)):

- **Tunnel protocols:** `VLESS` (REALITY, Vision, WebSocket, HTTPUpgrade, single-service gRPC with TLS/REALITY) · `VMess` · `Trojan` · `Hysteria2` (salamander) · `AnyTLS` · `Shadowsocks`
- **Manual proxies:** `SOCKS5` · `HTTP` · `HTTPS` (optional auth and SNI)
- Unsupported transports (e.g., VLESS XHTTP, multi-mode gRPC) return explicit import errors.

</details>

<details>
<summary><b>Two-process single-engine architecture (v2.x)</b></summary>

```mermaid
flowchart LR
    App["PaxConnect.app<br/>(Pure AppKit + Apple NIOTS, user)<br/>resident menu bar + on-demand window"]
    E["pax-engine<br/>(single Go engine · root LaunchDaemon)<br/>embedded patched sing-box 1.14.10 · TUN · DoH · rules · SQLite writer"]
    CLI["pax-mcp / pax-ai-helper<br/>(standalone short-lived CLIs · 0 sing-box / gRPC)"]
    App <-- "4 KB live.shm + 12B UDS frames + read-only SQLite WAL" --> E
    CLI <-- "persistent HTTP/2 UDS" --> E
```

- `PaxConnect.app` owns the menu bar and on-demand window (destroyed on close to reclaim heap pages) and reads SQLite WAL / `live.shm` directly.
- `pax-engine` unifies core forwarding and control plane in a single Go binary with an independent source/ruleset fingerprint and embeds checksum-verified patched [sing-box](https://github.com/SagerNet/sing-box) `1.14.10`.
- `pax-mcp` and `pax-ai-helper` ship as standalone lightweight CLIs with zero `sing-box`/gRPC dependencies. Details: [`docs/architecture/runtime.md`](docs/architecture/runtime.md), [`docs/architecture/singbox.md`](docs/architecture/singbox.md).

</details>

<details>
<summary><b>Build from source &amp; repository layout</b></summary>

**Prerequisites:** Apple Silicon Mac (macOS 15.0+), Xcode 26+ (Swift 6), Go 1.26.x ([`daemon/go.mod`](daemon/go.mod)), Python 3, `patch`.

```sh
make daemon                                    # build pax-engine + CLIs (arm64) -> build/
make app                                       # build engine + AppKit app -> build/DerivedData/...
python3 scripts/release.py 2.1.0 --local-only  # ad-hoc signed Release app + ULMO DMG -> build/releases/
```

Go builds run via `scripts/go.sh` (fetches pinned `sing-box`/`sing-tun` and applies checksum-verified [`patches/`](patches)). Override `GOPROXY` if needed: `GOPROXY=https://proxy.golang.org,direct make daemon`.

| Path | Contents |
|---|---|
| `api/` | Protobuf definitions (`App/MCP ⇄ engine`) |
| `daemon/` | Go: unified `pax-engine` + standalone `pax-mcp` / `pax-ai-helper` |
| `macos/` | Pure AppKit app, Xcode project, Swift packages (`PaxUI`, `Features`, `PaxCore`, `PaxClient`) |
| `patches/` | Checksum-verified patches for `sing-box` and `sing-tun` |
| `rulesets/` | Bundled offline `.srs` rule sets and manifest |
| `scripts/` | Build, packaging, release, and codegen scripts |
| `docs/` | Architecture notes, performance reports, and screenshots |

</details>

---

## License & credits

- **Pax Connect (`macos/`, `daemon/`, `patches/`, `scripts/`, `rulesets/`, `docs/`):** **GPL-3.0** ([LICENSE](LICENSE)), linking [sing-box](https://github.com/SagerNet/sing-box).
- **API protobuf definitions (`api/`):** [MIT](api/LICENSE) (GPL-3.0 compatible).

See [LICENSE](LICENSE), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [TRADEMARKS.md](TRADEMARKS.md). Not affiliated with Anthropic, OpenAI, Google, or DeepSeek.

**Credits:** [sing-box](https://github.com/SagerNet/sing-box), [gRPC Swift](https://github.com/grpc/grpc-swift-2) & [SwiftNIO](https://github.com/apple/swift-nio), [v2fly domain-list-community](https://github.com/v2fly/domain-list-community), [MaxMind GeoLite2](https://www.maxmind.com/), [217heidai/adblockfilters](https://github.com/217heidai/adblockfilters), [Simple Icons](https://simpleicons.org/), [Lobe Icons](https://github.com/lobehub/lobe-icons), and [Lucide](https://lucide.dev/).

If Pax Connect helps you, consider giving it a **Star** — or [open an issue](https://github.com/Moore-developers/pax-connect-app/issues) for protocol requests and bug reports.

Copyright (C) 2026 Moore-developers.
