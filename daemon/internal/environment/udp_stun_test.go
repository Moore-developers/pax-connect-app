package environment

import (
	"encoding/binary"
	"net/netip"
	"testing"
)

func TestSTUNParseXORMappedIPv4AndIPv6(t *testing.T) {
	req, txID, err := buildSTUNBindingRequest()
	if err != nil || len(req) != 20 || len(txID) != 12 {
		t.Fatalf("invalid STUN request: len=%d tx=%d err=%v", len(req), len(txID), err)
	}

	// Build a valid IPv4 XOR-MAPPED-ADDRESS response for 12.12.118.57:54321.
	ip4 := netip.MustParseAddr("12.12.118.57").As4()
	resp := make([]byte, 32)
	binary.BigEndian.PutUint16(resp[0:2], stunBindingResponse)
	binary.BigEndian.PutUint16(resp[2:4], 12)
	binary.BigEndian.PutUint32(resp[4:8], stunMagicCookie)
	copy(resp[8:20], txID)
	binary.BigEndian.PutUint16(resp[20:22], stunAttrXORMapped)
	binary.BigEndian.PutUint16(resp[22:24], 8)
	resp[25] = 0x01
	binary.BigEndian.PutUint16(resp[26:28], uint16(54321)^uint16(stunMagicCookie>>16))
	for i := 0; i < 4; i++ {
		resp[28+i] = ip4[i] ^ resp[4+i]
	}
	got, ok := parseSTUNMappedIP(resp, txID)
	if !ok || got != "12.12.118.57" {
		t.Fatalf("IPv4 XOR-MAPPED parse failed: got=%q ok=%v", got, ok)
	}

	// Wrong transaction ID must be rejected.
	badTx := append([]byte(nil), txID...)
	badTx[0] ^= 0xff
	if _, ok := parseSTUNMappedIP(resp, badTx); ok {
		t.Fatal("accepted STUN response with mismatched transaction ID")
	}

	// Build a valid IPv6 XOR-MAPPED-ADDRESS response for 2606:4700:4700::1111.
	ip6 := netip.MustParseAddr("2606:4700:4700::1111").As16()
	resp6 := make([]byte, 44)
	binary.BigEndian.PutUint16(resp6[0:2], stunBindingResponse)
	binary.BigEndian.PutUint16(resp6[2:4], 24)
	binary.BigEndian.PutUint32(resp6[4:8], stunMagicCookie)
	copy(resp6[8:20], txID)
	binary.BigEndian.PutUint16(resp6[20:22], stunAttrXORMapped)
	binary.BigEndian.PutUint16(resp6[22:24], 20)
	resp6[25] = 0x02
	for i := 0; i < 16; i++ {
		resp6[28+i] = ip6[i] ^ resp6[4+i]
	}
	got6, ok6 := parseSTUNMappedIP(resp6, txID)
	if !ok6 || got6 != "2606:4700:4700::1111" {
		t.Fatalf("IPv6 XOR-MAPPED parse failed: got=%q ok=%v", got6, ok6)
	}

	// Private IP in STUN response must not be accepted as a public IP.
	priv := netip.MustParseAddr("192.168.1.10").As4()
	for i := 0; i < 4; i++ {
		resp[28+i] = priv[i] ^ resp[4+i]
	}
	if got, ok := parseSTUNMappedIP(resp, txID); ok {
		t.Fatalf("accepted private IP from STUN: %q", got)
	}
}

func TestIsFakeIPRanges(t *testing.T) {
	for _, yes := range []string{"198.18.0.1", "198.19.255.254", "fc00::1", "fc3f:ffff::1"} {
		if !IsFakeIPString(yes) {
			t.Fatalf("expected FakeIP: %s", yes)
		}
	}
	for _, no := range []string{"198.20.0.1", "198.17.255.255", "1.1.1.1", "fd00::1", "fc40::1", "2606:4700::1", "invalid"} {
		if IsFakeIPString(no) {
			t.Fatalf("unexpected FakeIP: %s", no)
		}
	}
}
