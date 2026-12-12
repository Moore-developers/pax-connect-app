package importers

import (
	"errors"
	"net/url"
	"pax-connect/daemon/internal/config"
	"strings"
)

func parseTUIC(u *url.URL) (config.RouteConfig, error) {
	p, err := commonURI(u, "tuic")
	if err != nil {
		return p, err
	}
	q := u.Query()
	uuid := u.User.Username()
	password, hasPass := u.User.Password()
	if !hasPass {
		// Some panels encode `BASE64(uuid:password)` in userinfo.
		if decoded, dErr := decodeBase64(uuid); dErr == nil {
			if id, pw, ok := strings.Cut(string(decoded), ":"); ok {
				uuid, password = id, pw
			}
		}
	}
	p.UUID = uuid
	p.Password = password
	p.Transport = "quic"
	p.Security = "tls"
	applyTLS(&p, q)
	if len(p.ALPN) == 0 {
		p.ALPN = []string{"h3"}
	}

	tls := map[string]any{"enabled": true, "server_name": p.ServerName, "alpn": p.ALPN}
	if p.TLSSkipSuggested {
		tls["insecure"] = true
	}
	if q.Get("disable_sni") == "1" || strings.EqualFold(q.Get("disable_sni"), "true") {
		tls["disable_sni"] = true
	}

	out := map[string]any{
		"type":        "tuic",
		"tag":         p.Name,
		"server":      p.Server,
		"server_port": p.Port,
		"uuid":        p.UUID,
		"password":    p.Password,
		"tls":         tls,
	}
	if cc := strings.ToLower(strings.TrimSpace(firstNonEmpty(q.Get("congestion_control"), q.Get("congestion-controller")))); cc != "" {
		switch cc {
		case "bbr", "cubic", "new_reno":
			out["congestion_control"] = cc
		case "newreno":
			out["congestion_control"] = "new_reno"
		}
	}
	if relay := strings.ToLower(strings.TrimSpace(firstNonEmpty(q.Get("udp_relay_mode"), q.Get("udp-relay-mode")))); relay == "native" || relay == "quic" {
		out["udp_relay_mode"] = relay
	}
	if q.Get("reduce_rtt") == "1" || strings.EqualFold(q.Get("reduce_rtt"), "true") ||
		q.Get("zero_rtt_handshake") == "1" || strings.EqualFold(q.Get("zero_rtt_handshake"), "true") {
		out["zero_rtt_handshake"] = true
	}
	return routeFromObject(out)
}

func parseHysteriaV1(u *url.URL) (config.RouteConfig, error) {
	p, err := commonURI(u, "hysteria")
	if err != nil {
		return p, err
	}
	q := u.Query()
	p.Transport = "quic"
	p.Security = "tls"
	applyTLS(&p, q)
	if len(p.ALPN) == 0 && q.Get("protocol") == "" {
		p.ALPN = []string{"h3"}
	}

	tls := map[string]any{"enabled": true, "server_name": p.ServerName}
	if len(p.ALPN) > 0 {
		tls["alpn"] = p.ALPN
	}
	if p.TLSSkipSuggested {
		tls["insecure"] = true
	}
	up, okUp := parseClashBandwidthMbps(firstNonEmpty(q.Get("upmbps"), q.Get("up")))
	down, okDown := parseClashBandwidthMbps(firstNonEmpty(q.Get("downmbps"), q.Get("down")))
	if !okUp || !okDown {
		return p, config.ErrRouteDocument
	}
	if up == 0 {
		up = 50
	}
	if down == 0 {
		down = 200
	}
	out := map[string]any{
		"type":        "hysteria",
		"tag":         p.Name,
		"server":      p.Server,
		"server_port": p.Port,
		"up_mbps":     up,
		"down_mbps":   down,
		"tls":         tls,
	}
	if auth := firstNonEmpty(q.Get("auth"), userPassword(u)); auth != "" {
		out["auth_str"] = auth
	}
	if obfs := firstNonEmpty(q.Get("obfsParam"), q.Get("obfs")); obfs != "" && obfs != "xplus" {
		out["obfs"] = obfs
	}
	if mport := firstNonEmpty(q.Get("mport"), q.Get("ports")); mport != "" {
		ranges, rErr := parseClashPortRanges(mport)
		if rErr != nil || len(ranges) == 0 {
			return p, config.ErrRouteDocument
		}
		out["server_ports"] = ranges
	}
	return routeFromObject(out)
}

func parseSOCKSLink(u *url.URL) (config.RouteConfig, error) {
	if u.Port() == "" || (u.Path != "" && u.Path != "/") {
		return config.RouteConfig{}, errors.New("invalid_link")
	}
	p, err := commonURI(u, "socks")
	if err != nil {
		return p, err
	}
	p.Transport = "tcp"
	p.Security = "none"
	if u.User != nil {
		user := u.User.Username()
		pass, hasPass := u.User.Password()
		if hasPass {
			p.Username, p.Password = user, pass
		} else if user != "" {
			// V2RayN encodes `socks://BASE64(user:pass)@host:port#name`.
			decoded, dErr := decodeBase64(user)
			if dErr != nil {
				return p, errors.New("invalid_link")
			}
			uName, uPass, ok := strings.Cut(string(decoded), ":")
			if !ok {
				return p, errors.New("invalid_link")
			}
			if uName != "" || uPass != "" {
				p.Username, p.Password = uName, uPass
			}
		}
	}
	return routeFromObject(jsonObjectMap(config.DocumentForRoute(p)))
}

func parseHTTPLink(u *url.URL) (config.RouteConfig, error) {
	// Distinguish explicit HTTP(S) proxy share links (`http(s)://[user:pass@]host:port[#name]`)
	// from arbitrary web/subscription URLs that carry paths or query strings.
	if u.Port() == "" || (u.Path != "" && u.Path != "/") || u.RawQuery != "" {
		return config.RouteConfig{}, errors.New("invalid_link")
	}
	p, err := commonURI(u, "http")
	if err != nil {
		return p, err
	}
	p.Transport = "tcp"
	p.Security = "none"
	if strings.EqualFold(u.Scheme, "https") {
		p.Security = "tls"
		p.ServerName = p.Server
	}
	if u.User != nil {
		user := u.User.Username()
		pass, hasPass := u.User.Password()
		if !hasPass && user != "" {
			return p, errors.New("invalid_link")
		}
		p.Username, p.Password = user, pass
	}
	return routeFromObject(jsonObjectMap(config.DocumentForRoute(p)))
}

func jsonObjectMap(raw []byte) map[string]any {
	obj, _ := config.ParseDocument(raw)
	return obj
}
