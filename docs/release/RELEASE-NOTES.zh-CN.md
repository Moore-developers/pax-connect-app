# Pax Connect 1.7.0 Beta

适用于 macOS 15.0 及以上、Apple Silicon。Beta 安装包采用临时签名，尚未通过 Apple 公证；支持应用内自动检查更新与 Ed25519 验签。

## 本次更新

- **线路导入与批量管理全面升级**：支持全量 sing-box 协议与高吞吐批量导入管线，新增 120fps 导入面板、线路分组、出口国家/地区标识与原子批量删除 RPC（`DeleteRoutes`）。
- **秒级切线与网络自愈**：支持快速连点抢占（Latest-Wins）切换线路、一步切线与 Fail-Fast 竞速，并加入亚秒级断网/Wi-Fi 恢复、故障转移（Failover）与 Captive Portal 阀门保护。
- **内核通信与渲染性能优化**：池化 `coreclient` RPC 连接、过滤虚拟网卡 `netwatch` 噪声事件、按需裁剪未引用的固定线路 DNS、加速 CF/线路测速与纯代理 FakeIP，同时引入零拷贝 mmap 图标图集与热启动流量视图。
- **120fps 统一弹窗与体验打磨**：统一 `PaxPopover` 交互与白话错误提示，完善订阅拉取对隧道 FakeIP / 系统代理的兼容性，优化流量列表「加载更多」整行点击与诊断弹窗排版。

## 更新与数据

退出旧版后，将新 App 放进「应用程序」（或通过 `brew install --cask moore-developers/tap/pax-connect` / 应用内更新器升级）。既有线路、规则、历史和 AI 用量保存在本机。升级后，已打开的旧 MCP 会话需要重连。

## 安装与许可

首次打开可能被 macOS 拦截，具体步骤见随包安装说明。使用 Pax 网络接管前，请先处理其他 VPN 或 TUN 占用。

Pax Connect 整库采用 GPL-3.0，API 定义（`api/`）为 MIT。许可文本随 DMG 附带。内置 sing-box v1.14.8。最终 build 与源码提交见 manifest。GeoLite 衍生数据的条款核实记录见随附源码。

[对应公开源码 v1.7.0](https://github.com/Moore-developers/pax-connect-app/tree/v1.7.0)
