package main

import (
	"testing"
)

func TestParseThirdPartyScutilProxyExcludesPaxOwnMixedPort(t *testing.T) {
	paxOwned := `<dictionary> {
  ExceptionsList : <array> {
    0 : localhost
    1 : 127.0.0.0/8
    2 : ::1
  }
  HTTPEnable : 1
  HTTPPort : 17890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 17890
  HTTPSProxy : 127.0.0.1
  SOCKSEnable : 1
  SOCKSPort : 17890
  SOCKSProxy : 127.0.0.1
}`
	if got := parseThirdPartyScutilProxy(paxOwned, "sub.example.com", paxOwnMixedPort); got != nil {
		t.Fatalf("expected nil for Pax's own 127.0.0.1:17890 proxy, got %v", got)
	}
}

func TestParseThirdPartyScutilProxySupportsHTTPSAndSOCKS5AndExceptions(t *testing.T) {
	clashHTTPS := `<dictionary> {
  ExceptionsList : <array> {
    0 : localhost
    1 : *.direct.example.cn
  }
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
  HTTPSEnable : 1
  HTTPSPort : 7890
  HTTPSProxy : 127.0.0.1
  Scoped : <dictionary> {
    en0 : <dictionary> {
      HTTPSEnable : 1
      HTTPSPort : 17890
      HTTPSProxy : 127.0.0.1
    }
  }
}`
	got := parseThirdPartyScutilProxy(clashHTTPS, "sub.example.com", paxOwnMixedPort)
	if got == nil || got.String() != "http://127.0.0.1:7890" {
		t.Fatalf("want http://127.0.0.1:7890, got %v", got)
	}
	if bypassed := parseThirdPartyScutilProxy(clashHTTPS, "api.direct.example.cn", paxOwnMixedPort); bypassed != nil {
		t.Fatalf("expected domain in ExceptionsList to bypass system proxy, got %v", bypassed)
	}

	socksOnly := `<dictionary> {
  HTTPEnable : 0
  HTTPSEnable : 0
  SOCKSEnable : 1
  SOCKSPort : 10808
  SOCKSProxy : 127.0.0.1
}`
	gotSocks := parseThirdPartyScutilProxy(socksOnly, "sub.example.com", paxOwnMixedPort)
	if gotSocks == nil || gotSocks.String() != "socks5://127.0.0.1:10808" {
		t.Fatalf("want socks5://127.0.0.1:10808, got %v", gotSocks)
	}

	lanGateway := `<dictionary> {
  HTTPSEnable : 1
  HTTPSPort : 17890
  HTTPSProxy : 192.168.1.2
}`
	gotLAN := parseThirdPartyScutilProxy(lanGateway, "sub.example.com", paxOwnMixedPort)
	if gotLAN == nil || gotLAN.String() != "http://192.168.1.2:17890" {
		t.Fatalf("LAN proxy on port 17890 is not local loopback and should be allowed, got %v", gotLAN)
	}
}
