package environment

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"net"
	"net/netip"
	"time"
)

const (
	stunBindingRequest  = 0x0001
	stunBindingResponse = 0x0101
	stunMagicCookie     = 0x2112A442
	stunAttrMapped      = 0x0001
	stunAttrXORMapped   = 0x0020
)

var udpStunTargets = []string{
	"stun1.l.google.com:19302",
	"stun2.l.google.com:19302",
}

// udpStunCheck sends a bounded native RFC 5389 20-byte UDP STUN Binding Request
// over the active network path to independently verify whether the current route
// relays UDP packets and what public IP it maps to.
func udpStunCheck(ctx context.Context) Check {
	started := time.Now()
	check := Check{
		Kind:   "udp_stun",
		Target: udpStunTargets[0],
		State:  "failed",
		At:     started,
	}
	bounded, cancel := context.WithTimeout(ctx, 3500*time.Millisecond)
	defer cancel()

	type outcome struct {
		target string
		ip     string
		err    error
	}
	results := make(chan outcome, len(udpStunTargets))
	for _, target := range udpStunTargets {
		go func(t string) {
			ip, err := probeUDPStunTarget(bounded, t)
			results <- outcome{target: t, ip: ip, err: err}
		}(target)
	}

	var firstErr error
	for range udpStunTargets {
		res := <-results
		if res.err == nil && res.ip != "" {
			cancel()
			check.Target = res.target
			check.State = "observed"
			check.Value = res.ip
			check.DurationMS = uint64(time.Since(started).Milliseconds())
			return check
		}
		if firstErr == nil && res.err != nil {
			firstErr = res.err
		}
	}
	check.DurationMS = uint64(time.Since(started).Milliseconds())
	if errors.Is(firstErr, context.DeadlineExceeded) || bounded.Err() == context.DeadlineExceeded {
		check.State = "timeout"
		check.ErrorCode = "udp_stun_timeout"
		return check
	}
	var netErr net.Error
	if errors.As(firstErr, &netErr) && netErr.Timeout() {
		check.State = "timeout"
		check.ErrorCode = "udp_stun_timeout"
		return check
	}
	check.ErrorCode = probeError(firstErr)
	if check.ErrorCode == "" {
		check.ErrorCode = "udp_stun_timeout"
		check.State = "timeout"
	}
	return check
}

func probeUDPStunTarget(ctx context.Context, target string) (string, error) {
	conn, err := (&net.Dialer{}).DialContext(ctx, "udp4", target)
	if err != nil {
		return "", err
	}
	defer func() { _ = conn.Close() }()

	req, txID, err := buildSTUNBindingRequest()
	if err != nil {
		return "", err
	}
	buf := make([]byte, 512)
	// RFC 5389 inspired retransmission schedule within the 3.5s overall budget.
	waits := []time.Duration{700 * time.Millisecond, 1000 * time.Millisecond, 1500 * time.Millisecond}
	var lastErr error
	for _, wait := range waits {
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
		if _, err := conn.Write(req); err != nil {
			return "", err
		}
		deadline := time.Now().Add(wait)
		if d, ok := ctx.Deadline(); ok && d.Before(deadline) {
			deadline = d
		}
		if err := conn.SetReadDeadline(deadline); err != nil {
			return "", err
		}
		n, err := conn.Read(buf)
		if err == nil {
			if ip, ok := parseSTUNMappedIP(buf[:n], txID); ok {
				return ip, nil
			}
			lastErr = errors.New("probe_response_invalid")
			continue
		}
		lastErr = err
		var netErr net.Error
		if !errors.As(err, &netErr) || !netErr.Timeout() {
			return "", err
		}
	}
	if lastErr == nil {
		lastErr = context.DeadlineExceeded
	}
	return "", lastErr
}

func buildSTUNBindingRequest() ([]byte, []byte, error) {
	packet := make([]byte, 20)
	binary.BigEndian.PutUint16(packet[0:2], stunBindingRequest)
	binary.BigEndian.PutUint16(packet[2:4], 0)
	binary.BigEndian.PutUint32(packet[4:8], stunMagicCookie)
	if _, err := rand.Read(packet[8:20]); err != nil {
		return nil, nil, err
	}
	return packet, packet[8:20], nil
}

// parseSTUNMappedIP parses an RFC 5389 Binding Success Response and extracts
// XOR-MAPPED-ADDRESS (preferred) or MAPPED-ADDRESS if it is a valid public IP.
func parseSTUNMappedIP(data, expectedTxID []byte) (string, bool) {
	if len(data) < 20 || len(expectedTxID) != 12 {
		return "", false
	}
	if binary.BigEndian.Uint16(data[0:2]) != stunBindingResponse {
		return "", false
	}
	msgLen := int(binary.BigEndian.Uint16(data[2:4]))
	if 20+msgLen > len(data) {
		return "", false
	}
	if binary.BigEndian.Uint32(data[4:8]) != stunMagicCookie {
		return "", false
	}
	if !bytes.Equal(data[8:20], expectedTxID) {
		return "", false
	}

	var fallback string
	for pos := 20; pos+4 <= 20+msgLen; {
		attrType := binary.BigEndian.Uint16(data[pos : pos+2])
		attrLen := int(binary.BigEndian.Uint16(data[pos+2 : pos+4]))
		pos += 4
		if pos+attrLen > 20+msgLen {
			break
		}
		val := data[pos : pos+attrLen]
		padded := (attrLen + 3) &^ 3
		pos += padded

		switch attrType {
		case stunAttrXORMapped:
			if ip := decodeSTUNAddress(val, data[4:20], true); ip != "" {
				return ip, true
			}
		case stunAttrMapped:
			if fallback == "" {
				fallback = decodeSTUNAddress(val, nil, false)
			}
		}
	}
	if fallback != "" {
		return fallback, true
	}
	return "", false
}

func decodeSTUNAddress(val, cookieAndTx []byte, xor bool) string {
	if len(val) < 8 {
		return ""
	}
	switch val[1] {
	case 0x01: // IPv4
		var b [4]byte
		copy(b[:], val[4:8])
		if xor {
			for i := range b {
				b[i] ^= cookieAndTx[i]
			}
		}
		return publicIP(netip.AddrFrom4(b).String())
	case 0x02: // IPv6
		if len(val) < 20 {
			return ""
		}
		var b [16]byte
		copy(b[:], val[4:20])
		if xor {
			for i := range b {
				b[i] ^= cookieAndTx[i]
			}
		}
		return publicIP(netip.AddrFrom16(b).String())
	default:
		return ""
	}
}
