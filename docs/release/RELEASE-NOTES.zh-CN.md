# Pax Connect 2.0.0

适用于 macOS 15.0 及以上、Apple Silicon。当前安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **二进程单引擎架构与零轮询事件驱动**：将控制面、sing-box 内核与状态写入合流为统一引擎 `Pax Engine`，并将常驻菜单栏合入 `Pax Connect` 单一界面进程；全面切至 `4KB live.shm`、`12B UDS` 裸帧与 SQLite WAL 只读直查，关窗即销毁主窗视图与读句柄释放内存。
- **L0–L3 自动故障转移与 Wi-Fi 断网重连自愈**：新增域隔离 DNS 重置、内核并发候选竞速（First-Healthy-Wins）、失败域多样性打分、活跃流量门控主线回切与断网重连热身守卫，解决 Wi-Fi 抖动误判全节点不可用、恢复网络闪烁与离线状态被覆盖问题。
- **Pax Connect / Pax Engine 真实性能监控**：关于页改为按需自采 `Pax Connect` 与 `Pax Engine` 双进程 CPU 和真实物理内存（`phys_footprint`，不含磁盘映射缓存），零后台定时唤醒并移除整机进程表扫描。
- **轻量辅助 CLI 合包瘦身、MCP 修复与代码清理**：将 `pax-mcp`、`pax-mcp-launcher` 与 `pax-ai-helper` 合并为单一零 `sing-box` / 零 `gRPC` 多调用二进制，并修复 2.0 引擎拨号与 `--app-bundle` 下直读 SQLite 问题；移除 5 个零调用 RPC 与遗留死代码，修复分流页 Watch 序号断层假重连、通道状态空转，补齐流量监控右键固定线路菜单，并固定防漏浮层浅色卡片风格。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过 `brew upgrade --cask moore-developers/tap/pax-connect` / 应用内更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.10。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v2.0.0](https://github.com/Moore-developers/pax-connect-app/tree/v2.0.0)
