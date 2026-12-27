# 内置分流规则集

随包内置离线 `.srs` 分流规则集，由 `rulesets/manifest.json` 固定记录 SHA-256 校验值，启动时直接离线加载。

- **`geosite-cn.srs`**：来源 [SagerNet/sing-geosite](https://github.com/SagerNet/sing-geosite)（rule-set 提交 `417ea33286a8c3a77fdce9b68ce25d58565dad43`，SHA-256 `2f4af0be08f2ff494a8fcdef992dc92a2267600ce26c9bba17421d1ce9a6715c`）。原始域名数据为 [v2fly/domain-list-community](https://github.com/v2fly/domain-list-community)（MIT），生成器为 GPL-3.0-or-later。
- **`geoip-cn.srs`**：来源 [SagerNet/sing-geoip](https://github.com/SagerNet/sing-geoip)（rule-set 提交 `7fe82a879ad2666526730c195b55a6d8d9147908`，SHA-256 `ebee603fdf402314b44b9f653cdcf6d9cc9c41e84e2b3515e3123c5c920a93bc`）。生成器为 GPL-3.0-or-later，原始数据来自经 [Dreamacro/maxmind-geoip](https://github.com/Dreamacro/maxmind-geoip) 转换的 MaxMind GeoLite2。
- **`geosite-google.srs`**：来源 SagerNet/sing-geosite（rule-set 提交 `5cd46a0648352abddcabf7e2d300ae2ed07af09a`，SHA-256 `992d7ba91ce9c6e1c248d9ef0d58b2a17281415526b6a560dce6368e4f72e1f2`），同样源自社区域名数据（非 Google 官方清单）。
- **`adblock-lite.srs`**：来源 [217heidai/adblockfilters](https://github.com/217heidai/adblockfilters) Release 原样资源（46,960 B，5,898 个域名后缀，GPL-3.0），SHA-256 见 `manifest.json`。

## 许可与再分发说明

- 域名 MIT 许可证、生成器声明、GeoLite2 署名与广告过滤声明统一保存在 [`third_party/licenses/`](../third_party/licenses)。
- GeoLite2 衍生数据的条款说明与当前发布决策见 [docs/release/geolite-redistribution.md](../docs/release/geolite-redistribution.md)；在线手动更新仅从固定官方源双源校验成功后原子落盘。
