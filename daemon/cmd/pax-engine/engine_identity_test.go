package main

import (
	"encoding/json"
	"testing"
)

func TestFormatEngineIdentity(t *testing.T) {
	raw := formatEngineIdentity()
	var got engineIdentityPayload
	if err := json.Unmarshal([]byte(raw), &got); err != nil {
		t.Fatalf("invalid engine identity json %q: %v", raw, err)
	}
	if got.Fingerprint == "" {
		t.Fatalf("expected non-empty fingerprint in %q", raw)
	}
	if got.Protocol != engineProtocol || got.Protocol <= 0 {
		t.Fatalf("expected protocol %d (>0), got %d", engineProtocol, got.Protocol)
	}
}
