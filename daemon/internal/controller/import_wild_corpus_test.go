package controller

import (
	"context"
	"encoding/base64"
	"strings"
	"testing"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/subfetch"
)

func TestWildEcosystemAllFormatsAndSingboxProtocolsImport100Percent(t *testing.T) {
	t.Parallel()
	const (
		uid    = "11111111-1111-4111-8111-111111111111"
		pubKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
		ss2022 = "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="
	)

	vmessTCPJSON := base64.RawURLEncoding.EncodeToString([]byte(
		`{"v":"2","ps":"VMess-TCP-3xui","add":"vm1.example.test","port":443,"id":"` + uid + `","aid":0,"scy":"auto","net":"tcp","type":"http","host":"偽装.example.test","path":"/v1","tls":"tls","sni":"vm1.example.test","subid":"extra-3xui-field","index":7}`,
	))
	vmessGRPCJSON := base64.StdEncoding.EncodeToString([]byte(
		`{"v":"2","ps":"VMess-gRPC","add":"vm2.example.test","port":"8443","id":"` + uid + `","aid":"0","net":"grpc","path":"GunSvc","tls":"tls","sni":"vm2.example.test","alpn":"h2"}`,
	))
	vmessWSEDJSON := base64.RawStdEncoding.EncodeToString([]byte(
		`{"v":"2","ps":"VMess-WS-ED","add":"vm3.example.test","port":"443","id":"` + uid + `","net":"ws","host":"cdn.example.test","path":"/ws?ed=2048","tls":"tls"}`,
	))
	shadowrocketVMess := "vmess://" + base64.RawStdEncoding.EncodeToString([]byte("auto:"+uid+"@vm4.example.test:443")) +
		"?remarks=Shadowrocket-VMess&obfs=websocket&path=/sr&obfsParam=cdn.example.test&tls=1&peer=sni.example.test&alterId=0"
	legacySS := "ss://" + base64.StdEncoding.EncodeToString([]byte("aes-256-gcm:my-pass-123@ss-legacy.example.test:8388")) + "#Legacy-SS-50%倍率"
	sip002ObfsSS := "ss://" + base64.RawURLEncoding.EncodeToString([]byte("chacha20-poly1305:secret")) +
		"@ss-obfs.example.test:8388/?plugin=simple-obfs%3Bobfs%3Dhttp%3Bobfs-host%3Dbing.com&uot=1#SS-SimpleObfs"
	sip002V2RaySS := "ss://" + base64.RawURLEncoding.EncodeToString([]byte("aes-192-gcm:secret")) +
		"@ss-v2.example.test:443/?plugin=v2ray-plugin%3Btls%3Bhost%3Dcdn.example.test%3Bpath%3D%2Fv2#SS-V2RayPlugin"
	tuicB64 := "tuic://" + base64.RawStdEncoding.EncodeToString([]byte(uid+":tuic-secret")) + "@tuic2.example.test:443?sni=tuic2.example.test#TUIC-Base64User"
	v2raynSOCKS := "socks://" + base64.StdEncoding.EncodeToString([]byte("alice:wonderland")) + "@socks-v2.example.test:1080#V2RayN-SOCKS"

	longEmojiName := strings.Repeat("🇭🇰🔥", 25) + "香港旗舰 IEPL 专线 01 | 50%倍率 100%原生解锁"

	shareLinks := []string{
		"STATUS=🚀↑:1.25GB,↓:18.4GB,TOT:500GB📅Expires:2027-12-31",
		"REMARKS=旗舰全协议机场",
		"# 官网: https://portal.example.test",
		"vless://" + uid + "@reality.example.test:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=" + pubKey + "&sid=0012&spx=%2F&tfo=1&packetEncoding=xudp#" + longEmojiName,
		"vless://" + uid + "@vless-tls.example.test:443?type=tcp&security=tls&sni=vless-tls.example.test&flow=xtls-rprx-vision&alpn=h2&alpn=http%2F1.1#VLESS-TCP-TLS",
		"vless://" + uid + "@vless-plain.example.test:8080?type=tcp&security=none&headerType=http&host=a.example.test,b.example.test&path=%2F#VLESS-Plain-HTTP",
		"vless://" + uid + "@vless-ws.example.test:443?type=ws&security=tls&host=ws.example.test&path=%2Fedge%3Fed%3D2048#VLESS-WS-EarlyData",
		"vless://" + uid + "@vless-h2.example.test:443?type=h2&security=tls&sni=vless-h2.example.test&path=%2Fh2#VLESS-H2",
		"vless://" + uid + "@vless-quic.example.test:443?type=quic&security=tls&sni=vless-quic.example.test#VLESS-QUIC",
		"vmess://" + vmessTCPJSON,
		"vmess://" + vmessGRPCJSON,
		"vmess://" + vmessWSEDJSON,
		shadowrocketVMess,
		"vmess://" + uid + "@vm5.example.test:443?encryption=auto&type=httpupgrade&security=tls&host=up.example.test&path=%2Fup#Xray-VMess-URI",
		"trojan://trojan-pw@tr-grpc.example.test:443?type=grpc&security=tls&serviceName=trGun&spx=%2F#Trojan-gRPC",
		"trojan://trojan-pw@tr-reality.example.test:443?type=tcp&security=reality&pbk=" + pubKey + "&sid=00ab&sni=www.apple.com#Trojan-Reality",
		"trojan://trojan-pw@tr-h2.example.test:443?type=h2&security=tls&sni=tr-h2.example.test&path=%2Ftr#Trojan-H2",
		legacySS,
		sip002ObfsSS,
		sip002V2RaySS,
		"ss://2022-blake3-aes-256-gcm:" + ss2022 + "@ss2022.example.test:8388#SS2022",
		"hy2://hy2-pass@hy2-hop.example.test:443?sni=hy2-hop.example.test&mport=20000-30000,40000&upmbps=100&downmbps=500&obfs=salamander&obfs-password=sala&pinSHA256=deadbeef#HY2-PortHop",
		"tuic://" + uid + ":tuic-pw@tuic1.example.test:443?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=tuic1.example.test&reduce_rtt=1#TUIC-v5",
		tuicB64,
		"hysteria://hy1.example.test:443?auth=hy1-auth&peer=hy1.example.test&upmbps=50&downmbps=200&obfs=xplus&obfsParam=hy1-obfs&mport=31000-32000#Hysteria-v1",
		"anytls://any-pw@any.example.test:443?sni=any.example.test&tfo=1&padding-scheme=ignored#AnyTLS-TFO",
		"socks5://user:pass@socks1.example.test:1080#SOCKS5-Plain",
		v2raynSOCKS,
		"http://huser:hpass@http1.example.test:8080#HTTP-Proxy",
		"https://huser:hpass@https1.example.test:8443#HTTPS-Proxy",
	}
	expectedShareCount := len(shareLinks) - 3 // minus STATUS, REMARKS, # comment

	// Unpadded mixed Base64 with BOM and header comment containing https://
	rawB64 := strings.TrimRight(base64.StdEncoding.EncodeToString([]byte(strings.Join(shareLinks, "\n"))), "=")
	b64WithHeader := "\ufeff# Sub header https://portal.example.test\nSTATUS=OK\n" + rawB64

	clashYAML := `
common-tls: &base_tls
  tls: true
  skip-cert-verify: false
  client-fingerprint: chrome

proxies:
  - name: "YAML-VLESS-Reality-LeadingZero"
    <<: *base_tls
    type: vless
    server: c-vless.example.test
    port: "443"
    uuid: 11111111-1111-4111-8111-111111111111
    servername: www.cloudflare.com
    flow: xtls-rprx-vision
    udp: true
    tfo: true
    ip-version: ipv4-prefer
    reality-opts:
      public-key: ` + pubKey + `
      short-id: 0012
      spider-x: "/"
  - {name: YAML-VLESS-WS-ED-Mux, type: vless, server: c-ws.example.test, port: 443, uuid: ` + uid + `, tls: true, network: ws, ws-opts: {path: "/ws?ed=2048", headers: {Host: cdn.example.test}}, smux: {enabled: true, protocol: h2mux, max-streams: 16, padding: true}}
  - {name: YAML-VMess-TCP, type: vmess, server: c-vm1.example.test, port: 443, uuid: ` + uid + `, alterId: "0", cipher: auto, tls: true, servername: c-vm1.example.test, udp: true}
  - {name: YAML-VMess-gRPC, type: vmess, server: c-vm2.example.test, port: 443, uuid: ` + uid + `, alterId: 0, cipher: aes-128-gcm, tls: true, network: grpc, grpc-opts: {grpc-service-name: vmGun}}
  - {name: YAML-Trojan-NumPass, type: trojan, server: c-tr1.example.test, port: 443, password: 00123456, sni: c-tr1.example.test, network: ws, ws-opts: {path: /tr, max-early-data: 2048, early-data-header-name: Sec-WebSocket-Protocol}}
  - {name: YAML-Trojan-gRPC, type: trojan, server: c-tr2.example.test, port: 443, password: trpw, sni: c-tr2.example.test, network: grpc, grpc-opts: {grpc-service-name: trGun}}
  - {name: YAML-SS-Obfs, type: ss, server: c-ss1.example.test, port: 8388, cipher: chacha20-poly1305, password: 987654321, plugin: obfs, plugin-opts: {mode: tls, host: bing.com}, udp-over-tcp: true, udp-over-tcp-version: 2}
  - {name: YAML-SS-V2Ray, type: ss, server: c-ss2.example.test, port: 443, cipher: aes-256-gcm, password: sspw, plugin: v2ray-plugin, plugin-opts: {mode: websocket, tls: true, host: v2.example.test, path: /v2, mux: false}}
  - {name: YAML-HY2-Hop, type: hysteria2, server: c-hy2.example.test, ports: "20000-30000, 35000", hop-interval: 30, up: "100 Mbps", down: "500 Mbps", password: hy2pw, obfs: salamander, obfs-password: sala}
  - {name: YAML-HY1, type: hysteria, server: c-hy1.example.test, port: 443, ports: 40000-41000, auth-str: hy1auth, up: 50, down: 200, obfs: xplus, alpn: h3}
  - {name: YAML-TUIC-v5, type: tuic, server: c-tuic.example.test, port: 443, uuid: ` + uid + `, password: 12345, congestion-controller: bbr, udp-relay-mode: native, reduce-rtt: true, heartbeat-interval: 10000}
  - {name: YAML-AnyTLS, type: anytls, server: c-any.example.test, port: 443, password: anypw, idle-session-timeout: 30}
  - {name: YAML-ShadowTLS, type: shadow-tls, server: c-stls.example.test, port: 443, password: stlspw, version: 3, host: cloudflare.com}
  - {name: YAML-SOCKS5, type: socks5, server: c-socks.example.test, port: 1080, username: u, password: p, udp: true}
  - {name: YAML-HTTPS, type: http, server: c-https.example.test, port: 8443, username: u, password: p, tls: true, sni: c-https.example.test}
`

	singboxJSONC := `
// sing-box JSONC configuration with comments & trailing commas
{
  /* ignored dns & route blocks */
  "outbounds": [
    {"type": "selector", "tag": "proxy", "outbounds": ["sb-tuic"]},
    {"type": "tuic", "tag": "sb-tuic", "server": "sb-tuic.example.test", "server_port": "443", "uuid": "` + uid + `", "password": "pw", "congestion_control": "bbr", "tls": {"enabled": true, "alpn": ["h3"]}},
    {"type": "hysteria2", "tag": "sb-hy2-ports-only", "server": "sb-hy2.example.test", "server_ports": ["20000:25000"], "hop_interval": "30s", "up_mbps": 100, "down_mbps": 500, "password": "pw", "tls": {"enabled": true}},
    {"type": "hysteria", "tag": "sb-hy1", "server": "sb-hy1.example.test", "server_port": 443, "auth_str": "pw", "up_mbps": 50, "down_mbps": 200, "tls": {"enabled": true}},
    {"type": "shadowtls", "tag": "sb-stls", "server": "sb-stls.example.test", "server_port": 443, "version": 3, "password": "pw", "tls": {"enabled": true, "server_name": "apple.com"}},
    {"type": "shadowsocks", "tag": "sb-ss-plugin", "server": "sb-ss.example.test", "server_port": 8388, "method": "xchacha20-ietf-poly1305", "password": "pw", "plugin": "simple-obfs", "plugin_opts": "obfs=http;obfs-host=bing.com"},
    {"type": "vmess", "tag": "sb-vmess-tcp", "server": "sb-vm.example.test", "server_port": 443, "uuid": "` + uid + `", "security": "auto", "tls": {"enabled": true}},
    {"type": "trojan", "tag": "sb-trojan-grpc", "server": "sb-tr.example.test", "server_port": 443, "password": "pw", "tls": {"enabled": true}, "transport": {"type": "grpc", "service_name": "gun"}},
    {"type": "direct", "tag": "direct"},
  ],
}
`

	subStoreBareArray := `[
  // Sub-Store bare JSON array export
  {"type": "vless", "tag": "arr-vless", "server": "arr1.example.test", "server_port": 443, "uuid": "` + uid + `", "tls": {"enabled": true}},
  {"type": "tuic", "tag": "arr-tuic", "server": "arr2.example.test", "server_port": 443, "uuid": "` + uid + `", "password": "pw", "tls": {"enabled": true, "alpn": "h3"}},
]`

	sip008JSON := `{
  "version": 1,
  "servers": [
    {"id": "1", "remarks": "SIP008-HK", "server": "sip1.example.test", "server_port": 8388, "password": "pw1", "method": "aes-256-gcm", "plugin": "obfs-local", "plugin_opts": "obfs=tls;obfs-host=cloudflare.com"},
    {"id": "2", "remarks": "SIP008-JP", "server": "sip2.example.test", "server_port": "8389", "password": 123456, "method": "chacha20-ietf-poly1305"}
  ]
}`

	bareYAMLList := `
- {name: BareList-1, type: trojan, server: bl1.example.test, port: 443, password: pw}
- {name: BareList-2, type: vmess, server: bl2.example.test, port: 443, uuid: ` + uid + `}
`

	cases := []struct {
		name      string
		payload   string
		wantCount int
	}{
		{"plain_share_links", strings.Join(shareLinks, "\n"), expectedShareCount},
		{"dirty_base64_share_links", b64WithHeader, expectedShareCount},
		{"clash_yaml_all_protocols", clashYAML, 15},
		{"base64_wrapped_clash_yaml", base64.StdEncoding.EncodeToString([]byte(clashYAML)), 15},
		{"singbox_jsonc_all_protocols", singboxJSONC, 7},
		{"substore_bare_json_array", subStoreBareArray, 2},
		{"sip008_shadowsocks_json", sip008JSON, 2},
		{"bare_yaml_proxy_sequence", bareYAMLList, 2},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, _ := newSubscriptionController(t, &fakeFetcher{})
			ctx := context.Background()
			results, stop := operationSink(c)
			defer stop()

			preview, err := c.PreviewRoutes(ctx, &pb.PreviewRoutesRequest{Source: tc.payload})
			if err != nil {
				t.Fatalf("PreviewRoutes failed: %v", err)
			}
			if len(preview.Items) != tc.wantCount {
				t.Fatalf("expected %d items, got %d", tc.wantCount, len(preview.Items))
			}
			var ids []string
			for i, it := range preview.Items {
				if it.ErrorCode != "" || it.Route == nil {
					t.Fatalf("item %d (%s / %s) rejected with error %q", i, it.DisplayName, it.ProtocolName, it.ErrorCode)
				}
				ids = append(ids, it.ItemId)
			}
			ack, err := c.ConfirmImportRoutes(ctx, &pb.ConfirmImportRoutesRequest{
				Token:                   preview.Token,
				ExpectedCatalogRevision: preview.CatalogRevision,
				ItemIds:                 ids,
			})
			if err != nil {
				t.Fatalf("ConfirmImportRoutes RPC error: %v", err)
			}
			if res := awaitResult(t, results, ack.OperationId); !res.Ok {
				t.Fatalf("ConfirmImportRoutes commit failed: %v", res)
			}
			snap := waitComplete(t, c)
			if len(snap.Routes) != tc.wantCount {
				t.Fatalf("persisted %d routes, want %d", len(snap.Routes), tc.wantCount)
			}
		})
	}
}

type uaNegotiatingFetcher struct {
	seenUAs []string
}

func (f *uaNegotiatingFetcher) FetchSubscription(ctx context.Context, rawURL string) ([]byte, error) {
	b, _, err := f.FetchSubscriptionRequest(ctx, rawURL, "")
	return b, err
}

func (f *uaNegotiatingFetcher) FetchSubscriptionRequest(_ context.Context, _ string, ua string) ([]byte, subfetch.Report, error) {
	f.seenUAs = append(f.seenUAs, ua)
	if strings.Contains(ua, "Clash") {
		// Simulate quirky panel WAF rejecting Clash UA with 403 while accepting v2rayN fallback UA.
		return nil, subfetch.Report{Status: 403, Code: "fetch_forbidden"}, subfetch.ErrForbidden
	}
	link := "trojan://recovered-pw@recovered.example.test:443#RecoveredViaFallbackUA"
	return []byte(base64.StdEncoding.EncodeToString([]byte(link))), subfetch.Report{Status: 200, Phase: "complete"}, nil
}

func TestSubscriptionUANegotiationAutoRecoversFromPanel403AndSanitizesQuotedURL(t *testing.T) {
	t.Parallel()
	fetcher := &uaNegotiatingFetcher{}
	c, _ := newSubscriptionController(t, fetcher)
	ctx := context.Background()

	// Wrap URL in accidental whitespace, zero-width space, and smart quotes.
	dirtyURL := "  \u200b“https://panel.example.test/api/v1/client/subscribe?token=abc”\n"
	preview, err := c.PreviewRoutes(ctx, &pb.PreviewRoutesRequest{Source: dirtyURL, IsSubscription: true})
	if err != nil {
		t.Fatalf("expected automatic UA fallback recovery, got err=%v", err)
	}
	if len(preview.Items) != 1 || preview.Items[0].Route == nil || preview.Items[0].DisplayName != "RecoveredViaFallbackUA" {
		t.Fatalf("unexpected preview items: %+v", preview.Items)
	}
	if len(fetcher.seenUAs) != 2 || fetcher.seenUAs[1] != subfetch.FallbackUserAgent {
		t.Fatalf("expected 2 attempts ending with FallbackUserAgent, got %v", fetcher.seenUAs)
	}
}
