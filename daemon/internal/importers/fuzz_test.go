package importers

import (
	"testing"
)

func FuzzParseSubscription(f *testing.F) {
	seeds := []string{
		"vless://11111111-1111-4111-8111-111111111111@example.com:443?security=reality&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=0012&spx=%2F#HK%2050%",
		"ss://YWVzLTI1Ni1nY206cGFzc0BleGFtcGxlLmNvbTo4Mzg4#Legacy",
		"hy2://pass@example.com:443?mport=10000-20000&obfs=salamander&obfs-password=pw#HY2",
		"tuic://11111111-1111-4111-8111-111111111111:pw@example.com:443?congestion_control=bbr#TUIC",
		"proxies:\n  - &a {name: A, type: trojan, server: example.com, port: \"443\", password: 00123}\n  - {<<: *a, name: B}\n",
		"// comment\n[{\"type\":\"shadowsocks\",\"tag\":\"A\",\"server\":\"example.com\",\"server_port\":8388,\"method\":\"aes-128-gcm\",\"password\":\"pw\",}]",
		"{\"version\":1,\"servers\":[{\"remarks\":\"S\",\"server\":\"example.com\",\"server_port\":8388,\"method\":\"aes-256-gcm\",\"password\":\"pw\"}]}",
	}
	for _, s := range seeds {
		f.Add([]byte(s))
	}
	f.Fuzz(func(t *testing.T, data []byte) {
		batch, _ := ParseSubscription(data)
		if len(batch.Items) > maxSubscriptionItems+1 {
			t.Fatalf("exceeded item bound: %d", len(batch.Items))
		}
	})
}
