package subfetch

import (
	"math"
	"net/http"
	"strconv"
	"strings"
)

// SubscriptionUserInfo holds sanitized quota metadata parsed from the standard
// `Subscription-Userinfo` HTTP response header. Never stores URLs or secrets.
type SubscriptionUserInfo struct {
	UploadBytes   uint64
	DownloadBytes uint64
	TotalBytes    uint64
	ExpireUnix    int64
}

// ParseSubscriptionUserInfo parses `upload=...; download=...; total=...; expire=...`.
// Returns (info, true) if at least one recognized numeric field is present.
func ParseSubscriptionUserInfo(header string) (SubscriptionUserInfo, bool) {
	var out SubscriptionUserInfo
	found := false
	for _, part := range strings.Split(header, ";") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) != 2 {
			continue
		}
		key := strings.ToLower(strings.TrimSpace(kv[0]))
		rawVal := strings.TrimSpace(kv[1])
		if rawVal == "" {
			continue
		}
		switch key {
		case "upload":
			if v, ok := parseNonNegUint64(rawVal); ok {
				out.UploadBytes = v
				found = true
			}
		case "download":
			if v, ok := parseNonNegUint64(rawVal); ok {
				out.DownloadBytes = v
				found = true
			}
		case "total":
			if v, ok := parseNonNegUint64(rawVal); ok {
				out.TotalBytes = v
				found = true
			}
		case "expire":
			if v, ok := parseInt64(rawVal); ok && v > 0 {
				out.ExpireUnix = v
				found = true
			}
		}
	}
	return out, found
}

// ParseProfileUpdateIntervalHours parses `profile-update-interval` (hours, clamped to [1, 720]).
func ParseProfileUpdateIntervalHours(header string) uint32 {
	raw := strings.TrimSpace(header)
	if raw == "" {
		return 0
	}
	v, ok := parseNonNegUint64(raw)
	if !ok || v == 0 {
		return 0
	}
	if v > 720 {
		return 720
	}
	return uint32(v)
}

func extractSubscriptionHeaders(h http.Header) (*SubscriptionUserInfo, uint32) {
	if h == nil {
		return nil, 0
	}
	var info *SubscriptionUserInfo
	if raw := h.Get("Subscription-Userinfo"); raw != "" {
		if parsed, ok := ParseSubscriptionUserInfo(raw); ok {
			info = &parsed
		}
	}
	interval := ParseProfileUpdateIntervalHours(h.Get("Profile-Update-Interval"))
	return info, interval
}

func parseNonNegUint64(s string) (uint64, bool) {
	if v, err := strconv.ParseUint(s, 10, 64); err == nil {
		return v, true
	}
	if f, err := strconv.ParseFloat(s, 64); err == nil && !math.IsNaN(f) && !math.IsInf(f, 0) && f >= 0 {
		return uint64(f), true
	}
	return 0, false
}

func parseInt64(s string) (int64, bool) {
	if v, err := strconv.ParseInt(s, 10, 64); err == nil {
		return v, true
	}
	if f, err := strconv.ParseFloat(s, 64); err == nil && !math.IsNaN(f) && !math.IsInf(f, 0) {
		return int64(f), true
	}
	return 0, false
}
