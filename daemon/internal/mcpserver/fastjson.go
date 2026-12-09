package mcpserver

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
)

const wireResponseLimit = 256 << 10
const arrayByteBudget = 96 << 10

func projection(message proto.Message) (map[string]any, error) {
	if message == nil {
		return map[string]any{}, nil
	}
	raw, err := (protojson.MarshalOptions{EmitUnpopulated: false}).Marshal(message)
	if err != nil {
		return nil, err
	}
	var value map[string]any
	if err = json.Unmarshal(raw, &value); err != nil {
		return nil, err
	}
	redact(value)
	return value, nil
}

// trimSliceToBudget keeps as many leading items as fit in maxBytes in O(N) time
// (one marshal per element), replacing the previous O(N^2) full-document loop.
func trimSliceToBudget(items []any, maxItems, maxBytes int) ([]any, bool) {
	if maxItems <= 0 {
		maxItems = 50
	}
	if maxBytes <= 0 {
		maxBytes = arrayByteBudget
	}
	truncated := false
	if len(items) > maxItems {
		items = items[:maxItems]
		truncated = true
	}
	used := 2 // []
	out := make([]any, 0, len(items))
	for _, item := range items {
		raw, err := json.Marshal(item)
		if err != nil {
			continue
		}
		if len(out) > 0 && used+len(raw)+1 > maxBytes {
			truncated = true
			break
		}
		used += len(raw) + 1
		out = append(out, item)
	}
	return out, truncated
}

func stringArg(args map[string]any, key, fallback string) string {
	if v, ok := args[key].(string); ok {
		return strings.TrimSpace(v)
	}
	return fallback
}

func intArg(args map[string]any, key string, fallback, minVal, maxVal int) int {
	val := fallback
	switch v := args[key].(type) {
	case float64:
		val = int(v)
	case int:
		val = v
	case json.Number:
		if n, err := v.Int64(); err == nil {
			val = int(n)
		}
	}
	if val < minVal {
		return minVal
	}
	if val > maxVal {
		return maxVal
	}
	return val
}

func boolArg(args map[string]any, key string) bool {
	v, _ := args[key].(bool)
	return v
}

func stringSliceArg(args map[string]any, key string) []string {
	raw, ok := args[key].([]any)
	if !ok {
		return nil
	}
	out := make([]string, 0, len(raw))
	for _, v := range raw {
		if s, ok := v.(string); ok && strings.TrimSpace(s) != "" {
			out = append(out, strings.TrimSpace(s))
		}
	}
	return out
}

func parseTimeRange(args map[string]any, defaultSpan, maxSpan time.Duration) (time.Time, time.Time, error) {
	now := time.Now().UTC()
	fromStr := stringArg(args, "from", "")
	untilStr := stringArg(args, "until", "")
	if fromStr == "" && untilStr == "" {
		return now.Add(-defaultSpan), now, nil
	}
	until := now
	if untilStr != "" {
		t, err := time.Parse(time.RFC3339Nano, untilStr)
		if err != nil {
			t, err = time.Parse(time.RFC3339, untilStr)
			if err != nil {
				return time.Time{}, time.Time{}, errors.New("invalid_range")
			}
		}
		until = t.UTC()
	}
	from := until.Add(-defaultSpan)
	if fromStr != "" {
		t, err := time.Parse(time.RFC3339Nano, fromStr)
		if err != nil {
			t, err = time.Parse(time.RFC3339, fromStr)
			if err != nil {
				return time.Time{}, time.Time{}, errors.New("invalid_range")
			}
		}
		from = t.UTC()
	}
	if !from.Before(until) || until.Sub(from) > maxSpan {
		return time.Time{}, time.Time{}, errors.New("invalid_range")
	}
	return from, until, nil
}

func parseArguments(raw json.RawMessage) (map[string]any, error) {
	if len(raw) == 0 || string(raw) == "null" {
		return map[string]any{}, nil
	}
	var out map[string]any
	if err := json.Unmarshal(raw, &out); err != nil {
		return nil, errors.New("invalid_argument")
	}
	if out == nil {
		return map[string]any{}, nil
	}
	return out, nil
}

func errorCode(err error) string {
	if err == nil {
		return ""
	}
	msg := err.Error()
	switch msg {
	case "permission_denied", "daemon_unavailable", "app_unavailable", "app_mismatch",
		"protocol_mismatch", "invalid_argument", "invalid_range", "result_too_large",
		"capability_unavailable", "route_not_found", "daemon_restarted", "timeout":
		return msg
	}
	st := status.Convert(err)
	if strings.HasPrefix(st.Message(), "protocol version mismatch:") {
		return "protocol_mismatch"
	}
	switch st.Code() {
	case codes.Unavailable:
		return "daemon_unavailable"
	case codes.DeadlineExceeded, codes.Canceled:
		return "timeout"
	case codes.PermissionDenied, codes.Unauthenticated:
		return "permission_denied"
	case codes.ResourceExhausted:
		return "busy"
	case codes.Unimplemented:
		return "capability_unavailable"
	}
	if codePattern.MatchString(st.Message()) && st.Message() != "" {
		return st.Message()
	}
	if st.Code() == codes.InvalidArgument {
		return "invalid_argument"
	}
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) {
		return "timeout"
	}
	return "internal_error"
}

func revisionText(v uint64) string {
	return strconv.FormatUint(v, 10)
}
