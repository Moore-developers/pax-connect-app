<div align="center">

<img src="docs/images/icon.png" width="128" alt="Pax Connect app icon">

# Pax Connect

**Pure native macOS proxy client — an open-source Surge & Clash Verge alternative for Apple Silicon.**

Pure AppKit (Swift 6) + embedded `sing-box 1.14.10` (`GPL-3.0`). Zero YAML, macOS `pf` physical-NIC bypass guard, per-app & CLI TUN routing, 2-hop chains, and white-box Purity Passport diagnostics — plus optional local AI coding cost tracking and a 0.12 ms MCP server.

[![Platform](https://img.shields.io/badge/macOS_15.0%2B-Apple_Silicon-black?logo=apple)](#install)
[![Latest release](https://img.shields.io/github/v/release/Moore-developers/pax-connect-app?include_prereleases&label=release)](https://github.com/Moore-developers/pax-connect-app/releases/latest)
[![Stars](https://img.shields.io/github/stars/Moore-developers/pax-connect-app?style=flat&color=f59e0b)](https://github.com/Moore-developers/pax-connect-app/stargazers)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)
[![Glama MCP](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app/badges/score.svg)](https://glama.ai/mcp/servers/Moore-developers/pax-connect-app)

<!-- pax:release-download:start --><a href="https://github.com/Moore-developers/pax-connect-app/releases/download/v2.4.0/PaxConnect-2.4.0-arm64.dmg"><b>Download DMG (v2.4.0 · 23.4 MB)</b></a><!-- pax:release-download:end --> ·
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

https://github.com/user-attachments/assets/7e57c0f0-fcdd-4c08-b214-0a2ef3b2cc89

<div align="center">

<sub>▶ 25s product demo (muted) · Fail-closed per-app pin, 2-hop chains, pf guard, hot updates &amp; MCP · <a href="https://paxproxy.org/en/?utm_source=github&utm_medium=readme&utm_campaign=repo_demo">paxproxy.org/en/</a><br>
100% local · Zero telemetry · Pax Connect ships no servers or proxy nodes — bring your own subscriptions and routes.</sub>

</div>

<details>
<summary><b>View full-resolution overview &amp; live privacy shield popover</b></summary>
<br>
<div align="center">
<img src="docs/images/en/overview.webp" width="880" alt="Pax Connect overview with active route, live privacy shield popover showing pf bypass guard, and daily traffic">
</div>
</details>

---

## Why Native Mac Engineering Matters

Most desktop proxies wrap Electron or WebViews, sit at 300–600+ MB idle RAM, and still force manual YAML rules when you need per-app routing, leak checks, or 2-hop residential chains. Pax Connect is built from scratch as a **two-process, single-engine** native Mac client:

- **macOS `pf` physical-NIC bypass guard:** Hot-toggleable firewall anchor blocks public traffic and DNS slipping around TUN, paired with IPv6 AAAA blocking, DoT-853 takeover, and WebRTC STUN protection.
- **Three-tier frosted-light updates, zero proxy drop:** `pax-engine` carries an independent fingerprint so UI, AI, and MCP updates swap silently via a 10s glass pill & editorial popover — **no password prompt, no dropped connections**.
- **Window-close memory reclamation:** Closing the window tears down the AppKit view tree, hides the Dock icon, and quietly hands off to a `--menubar-only` process — dropping App footprint to **~18 MB** (**~48–76 MB** total with `pax-engine`).
- **Zero-YAML workflow:** Direct import for Clash/Mihomo YAML, `sing-box` JSON, Base64 subscriptions, and VLESS/REALITY/Hysteria2/VMess/Trojan/AnyTLS/Shadowsocks links.

## Native performance, built for Apple Silicon

Measured on Apple M1 (`darwin/arm64`; full methodology and budgets in [`docs/perf/baseline.md`](docs/perf/baseline.md)):

| Metric | Pax Connect | Engineering behind it |
|---|---|---|
| **Installer / `.app` size** | <!-- pax:release-size-cell:start -->**23.4 MB DMG · 80.0 MB `.app`**<!-- pax:release-size-cell:end --> | Single Go engine (`pax-engine`) + Swift WMO/ThinLTO + Apple `NIOTS` (zero BoringSSL) + ULMO LZMA |
| **Idle CPU & RAM** | **App 0.0% · Engine 0.1% CPU · 48–76 MB bg / 110–155 MB open** | `--menubar-only` quiet handoff (App **~18 MB**), zero-`IOSurface` `CALayer` tables, `mmap` i18n, native `libsqlite3` |
| **Proxy toggle & routing** | **0.22 ms** (**1,600×** faster) | Zero-subprocess `SCPreferences` / `SCDynamicStore` / `PF_ROUTE` + pure Socket Activation |
| **1M-row logs & 120Hz UI** | **< 15 ms tab switch · < 1 ms AI sessions** | `4 KB live.shm` + read-only SQLite WAL mmap (materialized session caches) + 120Hz GPU charts |
| **Local MCP hot path** | **0.12 ms · 10 core tools** | Persistent Unix socket HTTP/2 pool, zero subprocesses, zero `sing-box`/`grpc-go` deps |

---

## How Pax compares

| | **Pax Connect** | **Clash Verge Rev** | **v2rayN** | **Surge** |
|---|---|---|---|---|
| **UI & footprint** | Pure AppKit · **~23 MB DMG** | WebView (Tauri) | Cross-platform (Avalonia) | Native macOS / iOS |
| **Core & formats** | **`sing-box 1.14.10`** · Clash YAML, JSON, VLESS, Hysteria2 | Mihomo / Clash YAML | Xray / sing-box | Proprietary engine |
| **Default routing** | Zero-YAML CN/overseas split + DoH/WebRTC/`pf` guard | Rule templates / YAML | Manual routing & core | Profiles & scripts |
| **Per-app & CLI TUN** | Point-and-click `.app` / executable path rules | TUN or YAML | TUN / system proxy | Enhanced Mode |
| **2-hop proxy chains** | Right-click 1-second relay → static/residential exit | Manual `dialer-proxy` | Limited / manual | Policy / chaining |
| **Pinned-route cutoff** | Built-in fail-closed + immediate stale-socket teardown | Custom fallback rules | Not built-in | Policy / scripting |
| **Purity & leak checks** | White-box Purity Passport, split-exit check & redacted share card | Not built-in | Not built-in | Not built-in |
| **Non-disruptive updates** | Three-tier frosted popover; UI/MCP swap without dropping proxy | Full app restart | Full app restart | Native updates |
| **Optional AI & MCP** | 4-tool local ledger (<1 ms sessions) + 10-tool 0.12 ms MCP | Not built-in | Not built-in | Not built-in |
| **Platform & price** | macOS 15.0+ (Apple Silicon) · Free & GPL-3.0 | Win / Mac / Linux · Free | Win / Mac / Linux · Free | Mac / iOS · Paid (\$49.99+) |

> **Choosing the right fit:** Need Windows or Linux? Pick **Clash Verge Rev** or **v2rayN**. Need iOS sync and HTTPS MITM scripting? Pick **Surge**. On Apple Silicon and want a lightweight, open-source, zero-YAML `sing-box` client with built-in leak protection? Try **Pax Connect**.

---

## 1. Purity Passport diagnostics, `pf` bypass guard & zero-drop updates

<table>
  <tr>
    <td width="58%"><img src="docs/images/en/purity-passport.webp" alt="Redacted Network Purity Passport share card showing score 96, split-exit alignment, pf bypass guard, and AI reachability"><br><b>White-box Purity Passport &amp; 2× redacted share card</b><br><sub>On-demand inspection (zero background probing): Mac vs. browser split-exit check, RFC 5389 UDP STUN, DNS/IPv6/WebRTC probes, multi-AI reachability (Claude/OpenAI/Gemini), localized Cloudflare city POPs, and 1-click 2× PNG / Markdown export.</sub></td>
    <td width="42%"><img src="docs/images/en/menubar-update.webp" alt="Three-tier frosted-light menu bar update popover with engine impact pre-flight notice"><br><b>Three-tier frosted-light updates</b><br><sub>10s hover-pausable glass pill (auto-defers in full-screen), expandable highlights, engine-impact pre-flight notice, 24h snooze, skip-version, and cancellable background downloads.</sub></td>
  </tr>
</table>

- **Physical-NIC bypass guard (`pf`) & DNS hardening:** Blocks public traffic and DNS escaping around the TUN interface; overseas DNS uses proxy DoH (`1.1.1.1`/`8.8.8.8`), domestic uses CN DoH (`223.5.5.5`/`119.29.29.29`) with no plaintext fallback, plus IPv6 AAAA blocking and public WebRTC STUN proxying.
- **Live Overview shield sync:** The Overview shield popover mirrors active `pf` bypass guard, DNS/WebRTC protection, and your latest Purity Passport verdict in real time.

---

## 2. Zero-YAML routing, grouped routes & 120Hz traffic

<img src="docs/images/en/routing.webp" width="880" alt="Zero-YAML routing rules with offline Geo packages and per-app/CLI priority rules">

<table>
  <tr>
    <td width="50%"><img src="docs/images/en/connections-chain-modal.webp" alt="Redesigned 2-hop chained proxy sheet with searchable hop pickers, 3-hop topology cards, and preflight diagnostics over grouped routes"><br><b>Grouped routes &amp; visual 2-hop proxy chains</b><br><sub>Custom group sections, 3-stage streaming checks, and a redesigned Create/Edit chain sheet with searchable hop pickers, 3-hop topology cards, and live preflight diagnostics — zero hand-written <code>detour</code>.</sub></td>
    <td width="50%"><img src="docs/images/en/traffic.webp" alt="Redesigned 4-column daylight 120fps traffic monitor across App, Domain, System &amp; DNS, and Anomalies"><br><b>120fps 4-column traffic &amp; 1M-row logs</b><br><sub>Daylight 4-column telemetry across App, Domain, System &amp; DNS, and Anomalies with real SQLite attribution, route badges, latency, and instant stale-socket teardown on rule edits.</sub></td>
  </tr>
</table>

- **Per-app & CLI routing without `HTTP_PROXY`:** Bind `.app` bundles or terminal binaries (`claude`, `codex`, `agy`, browsers) directly to any exit under TUN. Bundled offline Geo routes **LAN → Direct**, **Google → Proxy** (ahead of CN), **CN → Direct**, **else → Proxy** (plus optional ad-block).
- **Fail-closed pinned routes & Cloudflare IP optimizer:** Pinned routes block new connections/DNS and close stale sockets if the bound node drops — no silent direct fallback. Built-in CF optimizer benchmarks edge IPs and validates full drafts before saving.

---

## 3. Optional developer toolkit (works even with proxy off)

Strictly optional and **never intercepts AI prompts, API keys, or requests**. Pure proxy users can ignore this section entirely.

<table>
  <tr>
    <td width="50%"><img src="docs/images/en/ai-usage.webp" alt="Local AI cost ledger covering Claude Code, Codex, DeepSeek Harness, and Antigravity"><br><b>Local AI cost ledger (4 coding tools)</b><br><sub>Reads <b>Claude Code, Codex, DeepSeek Harness, and Antigravity</b> directly from disk — API-equivalent cost (incl. <b>Gemini Helium</b>), tokens, cache hit rate, latency, and TPS.</sub></td>
    <td width="50%"><img src="docs/images/en/session-detail.webp" alt="Session savings advisor with materialized sub-millisecond mmap reads"><br><b>Sub-millisecond session advisor</b><br><sub>Materialized baselines &amp; rollups load in &lt;1 ms via in-process mmap SQLite — ranking long sessions by savings across Keep, Compact, New Session, and Switch Model.</sub></td>
  </tr>
</table>

<details>
<summary><b>API Profiles workbench &amp; 0.12 ms local MCP (10 tools)</b></summary>
<br>
<table>
  <tr>
    <td width="50%"><img src="docs/images/en/profiles.webp" alt="API profiles workbench for Claude Code and Codex"><br><b>API profiles workbench</b><br><sub>Auto-detects official logins, APIs, and relays for Claude Code &amp; Codex with config validation, diff previews, clean apply, and 1-click reset.</sub></td>
    <td width="50%"><b>Local MCP server (10 core tools · 0.12 ms)</b><br><br>1-click setup in <b>Settings → MCP</b> for <b>Claude Code, Codex, DeepSeek Harness, and Antigravity</b>.<br><br>• <b>83% leaner schema:</b> 10 focused tools (<code>read</code> default / opt-in <code>control</code>), including purity &amp; route diagnostics.<br>• <b>Persistent UDS HTTP/2 pool:</b> 0.12–0.15 ms warm calls, zero subprocesses, full concurrent execution.<br><br><sub>Try asking: <i>"Check Pax logs for why Anthropic API timed out and run a purity diagnostic."</i></sub><br><br><sub>Listed on <a href="https://glama.ai/mcp/servers/Moore-developers/pax-connect-app">Glama MCP Directory</a> · <a href="https://glama.ai/mcp/inspector">MCP Inspector</a>.</sub></td>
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
<sub>Maintained at [Moore-developers/homebrew-tap](https://github.com/Moore-developers/homebrew-tap). Upgrade with `brew upgrade --cask moore-developers/tap/pax-connect` or Pax's built-in updater.</sub>

### Option 2: Download Latest DMG <!-- pax:release-dmg-heading:start -->*(23.4 MB)*<!-- pax:release-dmg-heading:end -->
1. Download `PaxConnect-*-arm64.dmg` from the [latest release](https://github.com/Moore-developers/pax-connect-app/releases/latest).
2. Drag `PaxConnect.app` into **Applications**, eject the DMG, and launch it.
3. **First launch (unnotarized ad-hoc build):** Open **System Settings → Privacy & Security**, click **Open Anyway** next to Pax Connect, and confirm. *(Do not disable Gatekeeper.)*

- **Built-in updates (Ed25519 verified):** Streaming download with SHA-256 verification and atomic rollback. UI/MCP-only updates apply without dropping your active proxy or prompting for a password. *(Upgrading from 1.x? Install 2.x once via Homebrew or DMG.)*

<details>
<summary><b>First-run notes &amp; local data locations</b></summary>

- **One-time admin password for TUN:** Registers `dev.moore.pax-engine` LaunchDaemon (pure Socket Activation). Never modifies `sudoers` or caches your password.
- **Disable other VPN / TUN apps** before enabling Pax TUN mode.
- **Window close vs. quit:** Closing the window frees UI memory and stays in the menu bar. Press **⌘Q** to quit completely and restore system network settings.
- **Language & data:** Live EN / 简体中文 toggle in Settings. Data lives in `~/Library/Application Support/Pax Connect/` (`0600` private permissions); logs in `~/Library/Logs/Pax Connect/`.

</details>

---

## Privacy & boundaries

- **Zero telemetry, bring your own routes.** Independent client (not an official `sing-box` app); provides no proxy servers or API credits.
- **Security boundaries:** `pf` physical-NIC bypass guard and pinned-route cutoff operate while Pax and TUN are active and disarm cleanly on proxy off / quit to restore system network (not an OS crash lock-out firewall). App-internal custom DoH and non-TUN traffic bypass TUN DNS.
- **Cost & storage:** AI costs are local API-equivalent estimates, not provider bills. Credentials use `0600` file permissions, not an encrypted keychain vault.
- **MCP:** Requires Pax running; returned diagnostics/logs may be sent to your AI client's model provider. Privacy policy: [paxproxy.org/en/privacy/](https://paxproxy.org/en/privacy/?utm_source=github&utm_medium=readme&utm_campaign=repo_privacy).

---

## Technical details

<details>
<summary><b>Supported protocols &amp; import formats</b></summary>

Share links, Base64 subscriptions, Clash/Mihomo YAML, `sing-box` JSON, or manual entry ([`daemon/internal/importers`](daemon/internal/importers)):

- **Tunnel protocols:** `VLESS` (REALITY, Vision, WebSocket, HTTPUpgrade, single-service gRPC with TLS/REALITY) · `VMess` · `Trojan` · `Hysteria2` (salamander) · `AnyTLS` · `Shadowsocks`
- **Manual proxies:** `SOCKS5` · `HTTP` · `HTTPS` (optional auth and SNI)
- Unsupported transports (e.g., VLESS XHTTP, multi-mode gRPC) return explicit import errors.

</details>

<details>
<summary><b>Two-process single-engine architecture</b></summary>

```mermaid
flowchart LR
    App["PaxConnect.app<br/>(Pure AppKit + Apple NIOTS, user)<br/>resident menu bar + on-demand window"]
    E["pax-engine<br/>(single Go engine · root LaunchDaemon)<br/>embedded patched sing-box 1.14.10 · TUN · pf · DoH · SQLite writer"]
    CLI["pax-mcp / pax-ai-helper<br/>(standalone short-lived CLIs · 0 sing-box / grpc-go)"]
    App <-- "4 KB live.shm + 12B UDS frames + read-only SQLite WAL mmap" --> E
    CLI <-- "persistent HTTP/2 UDS" --> E
```

Details: [`docs/architecture.md`](docs/architecture.md), [`docs/architecture/runtime.md`](docs/architecture/runtime.md), [`docs/technical.md`](docs/technical.md).

</details>

<details>
<summary><b>Build from source &amp; repository layout</b></summary>

**Prerequisites:** Apple Silicon Mac (macOS 15.0+), Xcode 26+ (Swift 6), Go 1.26.x ([`daemon/go.mod`](daemon/go.mod)), Python 3, `patch`.

```sh
make daemon                                          # build pax-engine + CLIs (arm64) -> build/
make app                                             # build engine + AppKit app -> build/DerivedData/...
python3 scripts/release.py <version> --local-only    # ad-hoc signed Release app + ULMO DMG -> build/releases/
```

See [`macos/README.md`](macos/README.md) and [`docs/release/BUILD.md`](docs/release/BUILD.md). Go builds run via `scripts/go.sh` applying checksum-verified [`patches/`](patches).

| Path | Contents |
|---|---|
| `api/` · `daemon/` | Protobuf (`App/MCP ⇄ engine`, MIT) · unified `pax-engine` + standalone CLIs |
| `macos/` | Pure AppKit app, Xcode project, Swift packages (`PaxUI`, `Features`, `PaxCore`, `PaxClient`) |
| `patches/` · `rulesets/` | Checksum-verified `sing-box`/`sing-tun` patches · bundled offline `.srs` rule sets |
| `scripts/` · `docs/` | Build, doc-hygiene & release scripts · architecture, `docs/perf/baseline.md` & screenshots |

</details>

---

## License & credits

- **Pax Connect (`macos/`, `daemon/`, `patches/`, `scripts/`, `rulesets/`, `docs/`):** **GPL-3.0** ([LICENSE](LICENSE)), linking [sing-box](https://github.com/SagerNet/sing-box).
- **API protobuf definitions (`api/`):** [MIT](api/LICENSE) (GPL-3.0 compatible).

See [LICENSE](LICENSE), [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and [TRADEMARKS.md](TRADEMARKS.md). Not affiliated with Anthropic, OpenAI, Google, or DeepSeek.

**Credits:** [sing-box](https://github.com/SagerNet/sing-box), [SwiftProtobuf](https://github.com/apple/swift-protobuf), [v2fly domain-list-community](https://github.com/v2fly/domain-list-community), [MaxMind GeoLite2](https://www.maxmind.com/), [217heidai/adblockfilters](https://github.com/217heidai/adblockfilters), [Simple Icons](https://simpleicons.org/), [Lobe Icons](https://github.com/lobehub/lobe-icons), and [Lucide](https://lucide.dev/).

Copyright (C) 2026 Moore-developers.

[![As seen on Open Source Alternatives](https://www.opensourcealternatives.to/badge-osa.svg)](https://www.opensourcealternatives.to)
