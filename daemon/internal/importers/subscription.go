package importers

import (
	"encoding/json"
	"errors"
	"net/url"
	"pax-connect/daemon/internal/config"
	"strings"
	"unicode"
	"unicode/utf8"
)

type ParsedItem struct {
	Name     string
	Protocol string
	Line     int
	Route    *config.RouteConfig
	Error    string
}
type ParsedBatch struct{ Items []ParsedItem }

const maxSubscriptionItems = 1000

var (
	errImportTooLarge = errors.New("import_too_large")
	errImportEmpty    = errors.New("empty_import")
	errImportFormat   = errors.New("subscription_format_unsupported")
	errRemoteProvider = errors.New("subscription_provider_unsupported")
)

// ParseSubscription decodes inline Clash proxies, sing-box/SIP008 JSON(C) outbounds,
// or Base64/plain share-link lists.
func ParseSubscription(body []byte) (ParsedBatch, error) {
	if len(body) > 2*1024*1024 {
		return ParsedBatch{}, errImportTooLarge
	}
	text := strings.TrimPrefix(string(body), "\ufeff")
	if format := subscriptionFormat(text); format != "" {
		return parseStructured(text, format)
	}
	if !hasNonCommentLinkScheme(text) {
		payload := stripSubscriptionHeaderLines(text)
		decoded, err := decodeBase64(payload)
		if err != nil {
			return ParsedBatch{}, err
		}
		text = strings.TrimPrefix(string(decoded), "\ufeff")
		if format := subscriptionFormat(text); format != "" {
			return parseStructured(text, format)
		}
	}
	return parseLinks(text)
}

func isSubscriptionCommentOrMeta(line string) bool {
	if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "//") {
		return true
	}
	upper := strings.ToUpper(line)
	return strings.HasPrefix(upper, "STATUS=") || strings.HasPrefix(upper, "REMARKS=")
}

func hasNonCommentLinkScheme(text string) bool {
	for line := range strings.SplitSeq(text, "\n") {
		line = strings.TrimSpace(line)
		if isSubscriptionCommentOrMeta(line) {
			continue
		}
		if strings.Contains(line, "://") {
			return true
		}
	}
	return false
}

func stripSubscriptionHeaderLines(text string) string {
	var b strings.Builder
	for line := range strings.SplitSeq(text, "\n") {
		trimmed := strings.TrimSpace(line)
		if isSubscriptionCommentOrMeta(trimmed) {
			continue
		}
		b.WriteString(trimmed)
	}
	return b.String()
}

func parseLinks(text string) (ParsedBatch, error) {
	var batch ParsedBatch
	for index, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if isSubscriptionCommentOrMeta(line) {
			continue
		}
		if len(batch.Items) >= maxSubscriptionItems {
			return ParsedBatch{}, errImportTooLarge
		}
		p, err := ParseLink(line)
		name, protocol := linkDisplay(line)
		if err == nil && p.Name != "" {
			name = p.Name
			protocol = p.ProtocolName
		}
		item := ParsedItem{Line: index + 1, Name: name, Protocol: protocol}
		if err != nil {
			item.Error = err.Error()
		} else {
			item.Route = &p
		}
		batch.Items = append(batch.Items, item)
	}
	if len(batch.Items) == 0 {
		return batch, errImportEmpty
	}
	return batch, nil
}

// Detect structured JSON/JSONC/YAML before looking for links.
func subscriptionFormat(text string) string {
	cleanedJSON := stripJSONC(text)
	trimmedJSON := strings.TrimSpace(cleanedJSON)
	if len(trimmedJSON) > 0 && (trimmedJSON[0] == '{' || trimmedJSON[0] == '[') && json.Valid([]byte(trimmedJSON)) {
		return "json"
	}
	for line := range strings.SplitSeq(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		switch line[0] {
		case '<':
			return "unsupported"
		case '[':
			if strings.HasPrefix(strings.TrimSpace(line[1:]), "{") {
				return "yaml"
			}
			return "unsupported"
		case '{':
			return "yaml"
		}
		if line == "-" || strings.HasPrefix(line, "- ") || strings.HasPrefix(line, "-\t") {
			return "yaml"
		}
		colon := strings.IndexByte(line, ':')
		if strings.HasPrefix(line, "---") || strings.HasPrefix(line, "%YAML") ||
			colon >= 0 && (colon == len(line)-1 || line[colon+1] == ' ' || line[colon+1] == '\t') {
			return "yaml"
		}
		break
	}
	return ""
}

func parseStructured(text, format string) (ParsedBatch, error) {
	if !utf8.ValidString(text) {
		return ParsedBatch{}, errImportFormat
	}
	switch format {
	case "json":
		return parseSingboxSubscription(stripJSONC(text))
	case "yaml":
		return parseClashSubscription(text)
	default:
		return ParsedBatch{}, errImportFormat
	}
}

func itemDisplay(name, protocol string) (string, string) {
	if strings.ContainsFunc(name, unicode.IsControl) || !utf8.ValidString(name) {
		name = ""
	} else if len(name) > 128 {
		end := 128
		for end > 0 && !utf8.RuneStart(name[end]) {
			end--
		}
		name = strings.TrimSpace(name[:end])
	}
	if len(protocol) > 24 || strings.ContainsFunc(protocol, unicode.IsControl) {
		protocol = ""
	}
	return name, protocol
}

// Error rows expose only a bounded display name and protocol, never auth/server/query.
func linkDisplay(raw string) (string, string) {
	scheme, rest, ok := strings.Cut(raw, "://")
	if !ok {
		return "", ""
	}
	protocol := strings.ToLower(strings.TrimSpace(scheme))
	var name string
	if idx := strings.LastIndexByte(rest, '#'); idx >= 0 {
		frag := rest[idx+1:]
		if unescaped, err := url.QueryUnescape(frag); err == nil {
			name = unescaped
		} else {
			name = frag
		}
	}
	if protocol == "vmess" && !strings.Contains(rest, "@") {
		b64 := rest
		if idx := strings.IndexByte(b64, '#'); idx >= 0 {
			b64 = b64[:idx]
		}
		data, err := decodeBase64(b64)
		if err == nil && len(data) <= 32*1024 {
			var fields struct {
				Name string `json:"ps"`
			}
			if json.Unmarshal(data, &fields) == nil && fields.Name != "" {
				name = fields.Name
			}
		}
	}
	return itemDisplay(name, protocol)
}

// stripJSONC replaces // line comments, /* */ block comments, and trailing commas
// before } or ] with spaces while preserving every newline byte so line offsets stay exact.
func stripJSONC(src string) string {
	if !strings.Contains(src, "//") && !strings.Contains(src, "/*") && !strings.Contains(src, ",") {
		return src
	}
	buf := []byte(src)
	n := len(buf)
	inStr := false
	for i := 0; i < n; i++ {
		c := buf[i]
		if inStr {
			if c == '\\' && i+1 < n {
				i++
				continue
			}
			if c == '"' {
				inStr = false
			}
			continue
		}
		if c == '"' {
			inStr = true
			continue
		}
		if c == '/' && i+1 < n {
			if buf[i+1] == '/' {
				buf[i], buf[i+1] = ' ', ' '
				for i += 2; i < n && buf[i] != '\n'; i++ {
					if buf[i] != '\r' {
						buf[i] = ' '
					}
				}
				continue
			}
			if buf[i+1] == '*' {
				buf[i], buf[i+1] = ' ', ' '
				for i += 2; i < n; i++ {
					if buf[i] == '*' && i+1 < n && buf[i+1] == '/' {
						buf[i], buf[i+1] = ' ', ' '
						i++
						break
					}
					if buf[i] != '\n' && buf[i] != '\r' {
						buf[i] = ' '
					}
				}
				continue
			}
		}
	}
	// Second linear pass: erase trailing commas before } or ].
	inStr = false
	lastComma := -1
	for i := 0; i < n; i++ {
		c := buf[i]
		if inStr {
			if c == '\\' && i+1 < n {
				i++
				continue
			}
			if c == '"' {
				inStr = false
			}
			continue
		}
		switch c {
		case '"':
			inStr = true
			lastComma = -1
		case ',':
			lastComma = i
		case '}', ']':
			if lastComma >= 0 {
				buf[lastComma] = ' '
				lastComma = -1
			}
		case ' ', '\t', '\r', '\n':
		default:
			lastComma = -1
		}
	}
	return string(buf)
}
