package aiusage

import (
	"encoding/json"
	"strconv"
	"strings"
	"unsafe"
)

type parsedLimitDetails struct {
	ServiceSource      string
	HasInputPrice      bool
	Billed             [3]int64
	ReasoningEffort    string
	NativeContextLimit *int64
}

type fallbackLimitDetails struct {
	ServiceSource      string             `json:"ServiceSource"`
	Prices             [1]json.RawMessage `json:"Prices"`
	Billed             [3]int64           `json:"Billed"`
	ReasoningEffort    string             `json:"ReasoningEffort"`
	NativeContextLimit *int64             `json:"NativeContextLimit"`
}

// parseRawLimitDetails extracts the 5 fields used by session limits from requests.details
// without reflection or heap allocations on the canonical Go json.Marshal format.
// Any unexpected escape or formatting falls back to encoding/json.Unmarshal for 100% parity.
func parseRawLimitDetails(s string, out *parsedLimitDetails) bool {
	*out = parsedLimitDetails{}
	if s == "" || s == "{}" {
		return true
	}
	if parseRawLimitDetailsFast(s, out) {
		return true
	}
	*out = parsedLimitDetails{}
	var fb fallbackLimitDetails
	raw := unsafe.Slice(unsafe.StringData(s), len(s))
	if json.Unmarshal(raw, &fb) != nil {
		return false
	}
	out.ServiceSource = fb.ServiceSource
	out.HasInputPrice = len(fb.Prices[0]) > 0 && string(fb.Prices[0]) != "null"
	out.Billed = fb.Billed
	out.ReasoningEffort = fb.ReasoningEffort
	out.NativeContextLimit = fb.NativeContextLimit
	return true
}

func parseRawLimitDetailsFast(s string, out *parsedLimitDetails) bool {
	if strings.IndexByte(s, '\\') >= 0 {
		return false
	}
	n := len(s)
	i := skipJSONSpace(s, 0)
	if i >= n || s[i] != '{' {
		return false
	}
	i = skipJSONSpace(s, i+1)
	if i < n && s[i] == '}' {
		return true
	}
	for i < n {
		if s[i] != '"' {
			return false
		}
		keyStart := i + 1
		keyEnd := strings.IndexByte(s[keyStart:], '"')
		if keyEnd < 0 {
			return false
		}
		key := s[keyStart : keyStart+keyEnd]
		i = skipJSONSpace(s, keyStart+keyEnd+1)
		if i >= n || s[i] != ':' {
			return false
		}
		i = skipJSONSpace(s, i+1)
		if i >= n {
			return false
		}
		var ok bool
		switch key {
		case "ServiceSource":
			out.ServiceSource, i, ok = parseJSONSimpleString(s, i)
		case "ReasoningEffort":
			out.ReasoningEffort, i, ok = parseJSONSimpleString(s, i)
		case "NativeContextLimit":
			out.NativeContextLimit, i, ok = parseJSONOptionalInt64(s, i)
		case "Prices":
			out.HasInputPrice, i, ok = parseJSONPricesFirstNonNull(s, i)
		case "Billed":
			out.Billed, i, ok = parseJSONBilled3(s, i)
		default:
			i, ok = skipJSONValue(s, i)
		}
		if !ok {
			return false
		}
		i = skipJSONSpace(s, i)
		if i >= n {
			return false
		}
		if s[i] == ',' {
			i = skipJSONSpace(s, i+1)
			continue
		}
		if s[i] == '}' {
			return true
		}
		return false
	}
	return false
}

func skipJSONSpace(s string, i int) int {
	for i < len(s) {
		switch s[i] {
		case ' ', '\t', '\r', '\n':
			i++
		default:
			return i
		}
	}
	return i
}

func parseJSONSimpleString(s string, i int) (string, int, bool) {
	if i+4 <= len(s) && s[i:i+4] == "null" {
		return "", i + 4, true
	}
	if i >= len(s) || s[i] != '"' {
		return "", i, false
	}
	end := strings.IndexByte(s[i+1:], '"')
	if end < 0 {
		return "", i, false
	}
	return s[i+1 : i+1+end], i + 1 + end + 1, true
}

func parseJSONInt64(s string, i int) (int64, int, bool) {
	start := i
	if i < len(s) && s[i] == '-' {
		i++
	}
	digits := i
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		i++
	}
	if i == digits {
		return 0, start, false
	}
	if i < len(s) && (s[i] == '.' || s[i] == 'e' || s[i] == 'E') {
		return 0, start, false
	}
	v, err := strconv.ParseInt(s[start:i], 10, 64)
	if err != nil {
		return 0, start, false
	}
	return v, i, true
}

func parseJSONOptionalInt64(s string, i int) (*int64, int, bool) {
	if i+4 <= len(s) && s[i:i+4] == "null" {
		return nil, i + 4, true
	}
	v, next, ok := parseJSONInt64(s, i)
	if !ok {
		return nil, i, false
	}
	return &v, next, true
}

func parseJSONPricesFirstNonNull(s string, i int) (bool, int, bool) {
	if i+4 <= len(s) && s[i:i+4] == "null" {
		return false, i + 4, true
	}
	if i >= len(s) || s[i] != '[' {
		return false, i, false
	}
	j := skipJSONSpace(s, i+1)
	if j >= len(s) {
		return false, i, false
	}
	hasFirst := false
	if s[j] != ']' {
		hasFirst = !(j+4 <= len(s) && s[j:j+4] == "null")
	}
	next, ok := skipJSONValue(s, i)
	return hasFirst, next, ok
}

func parseJSONBilled3(s string, i int) ([3]int64, int, bool) {
	var out [3]int64
	if i+4 <= len(s) && s[i:i+4] == "null" {
		return out, i + 4, true
	}
	if i >= len(s) || s[i] != '[' {
		return out, i, false
	}
	j := skipJSONSpace(s, i+1)
	if j < len(s) && s[j] == ']' {
		return out, j + 1, true
	}
	idx := 0
	for j < len(s) {
		if idx < 3 {
			v, next, ok := parseJSONInt64(s, j)
			if !ok {
				return out, i, false
			}
			out[idx] = v
			j = skipJSONSpace(s, next)
		} else {
			next, ok := skipJSONValue(s, j)
			if !ok {
				return out, i, false
			}
			j = skipJSONSpace(s, next)
		}
		idx++
		if j >= len(s) {
			return out, i, false
		}
		if s[j] == ',' {
			j = skipJSONSpace(s, j+1)
			continue
		}
		if s[j] == ']' {
			return out, j + 1, true
		}
		return out, i, false
	}
	return out, i, false
}

func skipJSONValue(s string, i int) (int, bool) {
	n := len(s)
	if i >= n {
		return i, false
	}
	switch s[i] {
	case '"':
		end := strings.IndexByte(s[i+1:], '"')
		if end < 0 {
			return i, false
		}
		return i + 1 + end + 1, true
	case '{', '[':
		depth := 0
		inStr := false
		for i < n {
			c := s[i]
			i++
			if inStr {
				if c == '"' {
					inStr = false
				}
				continue
			}
			switch c {
			case '"':
				inStr = true
			case '{', '[':
				depth++
			case '}', ']':
				depth--
				if depth == 0 {
					return i, true
				}
			}
		}
		return i, false
	default:
		start := i
		for i < n {
			switch s[i] {
			case ',', '}', ']', ' ', '\t', '\r', '\n':
				return i, i > start
			default:
				i++
			}
		}
		return i, i > start
	}
}
