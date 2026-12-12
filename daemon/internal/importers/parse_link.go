package importers

import (
	"encoding/base64"
	"errors"
	"net/url"
	"strconv"
	"strings"

	"pax-connect/daemon/internal/config"
)

var parsers = map[string]func(*url.URL) (config.RouteConfig, error){
	"vless":       parseVLESS,
	"hysteria2":   parseHY2,
	"hy2":         parseHY2,
	"hysteria":    parseHysteriaV1,
	"hy":          parseHysteriaV1,
	"tuic":        parseTUIC,
	"trojan":      parseTrojan,
	"anytls":      parseAnyTLS,
	"ss":          parseShadowsocks,
	"shadowsocks": parseShadowsocks,
	"socks":       parseSOCKSLink,
	"socks5":      parseSOCKSLink,
	"socks5h":     parseSOCKSLink,
	"http":        parseHTTPLink,
	"https":       parseHTTPLink,
}

// ParseLink parses one share link without I/O, persistence, or kernel side effects.
func ParseLink(raw string) (config.RouteConfig, error) {
	raw = strings.TrimSpace(strings.TrimPrefix(raw, "\ufeff"))
	if len(raw) > 32*1024 || strings.ContainsAny(raw, "\n\r") {
		return config.RouteConfig{}, errors.New("invalid_link")
	}
	scheme, rest, hasScheme := strings.Cut(raw, "://")
	if !hasScheme {
		return config.RouteConfig{}, errors.New("invalid_link")
	}
	lowerScheme := strings.ToLower(strings.TrimSpace(scheme))

	var p config.RouteConfig
	var err error
	switch lowerScheme {
	case "vmess":
		p, err = parseVMess(rest)
	case "ssr", "snell":
		return config.RouteConfig{}, errors.New("unsupported_protocol")
	default:
		parser, ok := parsers[lowerScheme]
		if !ok {
			return p, errors.New("unsupported_protocol")
		}
		// Detach #fragment before url.Parse so unescaped `%` (e.g. `#香港 50%倍率`) never breaks parsing.
		withoutFrag, rawFrag, hasFrag := strings.Cut(raw, "#")
		if lowerScheme == "ss" || lowerScheme == "shadowsocks" {
			var normErr error
			withoutFrag, normErr = normalizeLegacyShadowsocksURI(withoutFrag)
			if normErr != nil {
				return p, normErr
			}
		}
		u, e := url.Parse(withoutFrag)
		if e != nil || u.Hostname() == "" {
			return p, errors.New("invalid_link")
		}
		if hasFrag {
			u.Fragment = tolerantFragmentUnescape(rawFrag)
		}
		if u.User == nil && lowerScheme != "socks" && lowerScheme != "socks5" && lowerScheme != "socks5h" &&
			lowerScheme != "http" && lowerScheme != "https" && lowerScheme != "hysteria" && lowerScheme != "hy" {
			return p, errors.New("invalid_link")
		}
		q, e := url.ParseQuery(u.RawQuery)
		if e != nil {
			return p, errors.New("invalid_link")
		}
		for key, values := range q {
			if key == "alpn" || key == "host" {
				continue
			}
			for _, value := range values {
				if value != values[0] {
					return p, errors.New("conflicting_parameter")
				}
			}
		}
		p, err = parser(u)
	}
	if err != nil {
		return config.RouteConfig{}, err
	}
	if err := config.ValidateRoute(p); err != nil {
		return config.RouteConfig{}, err
	}
	return p, nil
}

func tolerantFragmentUnescape(frag string) string {
	if !strings.Contains(frag, "%") {
		return frag
	}
	if unescaped, err := url.PathUnescape(frag); err == nil {
		return unescaped
	}
	var b strings.Builder
	b.Grow(len(frag))
	for i := 0; i < len(frag); i++ {
		if frag[i] == '%' && i+2 < len(frag) {
			if v, err := strconv.ParseUint(frag[i+1:i+3], 16, 8); err == nil {
				b.WriteByte(byte(v))
				i += 2
				continue
			}
		}
		b.WriteByte(frag[i])
	}
	return b.String()
}

func decodeBase64(raw string) ([]byte, error) {
	var b strings.Builder
	b.Grow(len(raw))
	for i := 0; i < len(raw); i++ {
		switch raw[i] {
		case '\n', '\r', ' ', '\t':
		case '-':
			b.WriteByte('+')
		case '_':
			b.WriteByte('/')
		default:
			b.WriteByte(raw[i])
		}
	}
	cleaned := strings.TrimRight(b.String(), "=")
	if cleaned == "" {
		return nil, errors.New("invalid_base64")
	}
	data, err := base64.RawStdEncoding.DecodeString(cleaned)
	if err != nil {
		return nil, errors.New("invalid_base64")
	}
	return data, nil
}

func commonURI(u *url.URL, protocol string) (config.RouteConfig, error) {
	port := 443
	if u.Port() != "" {
		v, err := strconv.ParseUint(u.Port(), 10, 16)
		if err != nil || v == 0 {
			return config.RouteConfig{}, errors.New("invalid_port")
		}
		port = int(v)
	}
	name, _ := itemDisplay(u.Fragment, protocol)
	if name == "" {
		if u.Fragment != "" {
			return config.RouteConfig{}, config.ErrRouteDocument
		}
		name = protocol + "线路"
	}
	return config.RouteConfig{
		NodeProfile:   config.NodeProfile{Name: name, ProtocolName: protocol, Server: u.Hostname(), Port: uint16(port)},
		SchemaVersion: 1,
	}, nil
}

func applyTLS(p *config.RouteConfig, q url.Values) {
	p.ServerName = q.Get("sni")
	if p.ServerName == "" {
		p.ServerName = q.Get("peer")
	}
	if p.ServerName == "" {
		p.ServerName = p.Server
	}
	p.Fingerprint = q.Get("fp")
	if alpnVals := q["alpn"]; len(alpnVals) > 0 {
		var list []string
		for _, v := range alpnVals {
			for _, token := range strings.Split(v, ",") {
				if t := strings.TrimSpace(token); t != "" {
					list = append(list, t)
				}
			}
		}
		p.ALPN = list
	}
	for _, key := range []string{"insecure", "allowInsecure", "allow_insecure"} {
		val := strings.ToLower(strings.TrimSpace(q.Get(key)))
		p.TLSSkipSuggested = p.TLSSkipSuggested || val == "1" || val == "true"
	}
}

func userPassword(u *url.URL) string {
	if u.User == nil {
		return ""
	}
	user := u.User.Username()
	if pass, ok := u.User.Password(); ok {
		return user + ":" + pass
	}
	return user
}
