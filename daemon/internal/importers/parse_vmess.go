package importers

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"pax-connect/daemon/internal/config"
	"strconv"
	"strings"
)

func parseVMess(raw string) (config.RouteConfig, error) {
	withoutFrag, rawFrag, hasFrag := strings.Cut(raw, "#")
	fragName := ""
	if hasFrag {
		fragName = tolerantFragmentUnescape(rawFrag)
	}
	// Detect URL-style VMess: either `uuid@host:port?...` (Xray standard) or
	// Shadowrocket `BASE64(cipher:uuid@host:port)?remarks=...&obfs=...`.
	if strings.Contains(withoutFrag, "@") || strings.Contains(withoutFrag, "?") {
		return parseVMessURLStyle(withoutFrag, fragName)
	}
	return parseVMessJSONBase64(withoutFrag, fragName)
}

func parseVMessJSONBase64(b64Part, fallbackName string) (config.RouteConfig, error) {
	data, err := decodeBase64(b64Part)
	if err != nil {
		return config.RouteConfig{}, err
	}
	var fields map[string]json.RawMessage
	decoder := json.NewDecoder(bytes.NewReader(data))
	if decoder.Decode(&fields) != nil {
		return config.RouteConfig{}, errors.New("invalid_vmess")
	}
	var extra any
	if decoder.Decode(&extra) != io.EOF {
		return config.RouteConfig{}, errors.New("invalid_vmess")
	}
	get := func(key string) string {
		v, exists := fields[key]
		if !exists || len(v) == 0 || string(v) == "null" {
			return ""
		}
		var s string
		if json.Unmarshal(v, &s) == nil {
			return s
		}
		var number json.Number
		if json.Unmarshal(v, &number) == nil {
			return number.String()
		}
		var b bool
		if json.Unmarshal(v, &b) == nil {
			if b {
				return "true"
			}
			return "false"
		}
		return ""
	}
	port, err := strconv.ParseUint(strings.TrimSpace(get("port")), 10, 16)
	if err != nil || port == 0 {
		return config.RouteConfig{}, errors.New("invalid_port")
	}
	aid := 0
	if aidRaw := strings.TrimSpace(get("aid")); aidRaw != "" {
		aid, err = strconv.Atoi(aidRaw)
		if err != nil || aid < 0 || aid > 65535 {
			return config.RouteConfig{}, errors.New("invalid_vmess")
		}
	}
	rawNet := strings.ToLower(strings.TrimSpace(get("net")))
	var transport string
	switch rawNet {
	case "", "tcp", "raw":
		transport = "tcp"
	case "ws", "websocket":
		transport = "ws"
	case "httpupgrade":
		transport = "httpupgrade"
	case "h2", "http":
		transport = "http"
	case "grpc":
		transport = "grpc"
	case "quic":
		transport = "quic"
	case "xhttp", "splithttp":
		return config.RouteConfig{}, errors.New("unsupported_transport_xhttp")
	default:
		return config.RouteConfig{}, errors.New("unsupported_transport")
	}

	headerType := strings.ToLower(strings.TrimSpace(get("type")))
	if headerType != "" && headerType != "none" && headerType != "gun" && !(headerType == "http" && transport == "tcp") {
		return config.RouteConfig{}, errors.New("unsupported_field")
	}

	sec := strings.ToLower(strings.TrimSpace(get("tls")))
	switch sec {
	case "", "none", "0", "false":
		sec = "none"
	case "tls", "1", "true":
		sec = "tls"
	default:
		return config.RouteConfig{}, errors.New("invalid_vmess")
	}
	if transport == "quic" && sec == "none" {
		sec = "tls"
	}

	name := get("ps")
	if name == "" {
		name = fallbackName
	}
	name, _ = itemDisplay(name, "vmess")
	if name == "" {
		name = "VMess线路"
	}

	scy := strings.ToLower(strings.TrimSpace(get("scy")))
	if scy == "" {
		scy = "auto"
	}
	host := strings.TrimSpace(get("host"))
	path := strings.TrimSpace(get("path"))
	sni := strings.TrimSpace(get("sni"))
	if sni == "" {
		if host != "" && (transport == "ws" || transport == "httpupgrade" || transport == "http") {
			firstHost, _, _ := strings.Cut(host, ",")
			sni = strings.TrimSpace(firstHost)
		} else {
			sni = strings.TrimSpace(get("add"))
		}
	}

	p := config.RouteConfig{
		NodeProfile:   config.NodeProfile{Name: name, ProtocolName: "vmess", Server: strings.TrimSpace(get("add")), Port: uint16(port)},
		SchemaVersion: 1,
		UUID:          strings.TrimSpace(get("id")),
		AlterID:       aid,
		VMessSecurity: scy,
		Transport:     transport,
		Security:      sec,
		ServerName:    sni,
		WSHost:        host,
		WSPath:        path,
		Fingerprint:   strings.TrimSpace(get("fp")),
	}
	if p.WSPath == "" && (transport == "ws" || transport == "httpupgrade" || transport == "http") {
		p.WSPath = "/"
	}
	if alpnStr := get("alpn"); alpnStr != "" {
		for _, tok := range strings.Split(alpnStr, ",") {
			if t := strings.TrimSpace(tok); t != "" {
				p.ALPN = append(p.ALPN, t)
			}
		}
	}
	p.TLSSkipSuggested = get("allowInsecure") == "1" || get("allowInsecure") == "true" || get("insecure") == "1" || get("insecure") == "true"

	return finalizeVMessRoute(p, headerType, path)
}

func parseVMessURLStyle(withoutFrag, fragName string) (config.RouteConfig, error) {
	mainPart, rawQuery, _ := strings.Cut(withoutFrag, "?")
	if !strings.Contains(mainPart, "@") {
		decoded, err := decodeBase64(mainPart)
		if err != nil {
			return config.RouteConfig{}, err
		}
		mainPart = string(decoded)
	}
	u, err := url.Parse("vmess://" + mainPart)
	if err != nil || u.Hostname() == "" || u.User == nil {
		return config.RouteConfig{}, errors.New("invalid_vmess")
	}
	q, err := url.ParseQuery(rawQuery)
	if err != nil {
		return config.RouteConfig{}, errors.New("invalid_vmess")
	}

	user := u.User.Username()
	cipher := strings.ToLower(strings.TrimSpace(q.Get("encryption")))
	uuid := user
	if pass, hasPass := u.User.Password(); hasPass {
		cipher = strings.ToLower(user)
		uuid = pass
	} else if !strings.Contains(user, "-") {
		if decoded, dErr := decodeBase64(user); dErr == nil {
			if c, id, ok := strings.Cut(string(decoded), ":"); ok {
				cipher = strings.ToLower(c)
				uuid = id
			}
		}
	}
	if cipher == "" {
		cipher = "auto"
	}

	u.Fragment = fragName
	if u.Fragment == "" {
		u.Fragment = q.Get("remarks")
	}
	p, err := commonURI(u, "vmess")
	if err != nil {
		return p, err
	}
	p.UUID = uuid
	p.VMessSecurity = cipher
	if aidStr := q.Get("alterId"); aidStr != "" {
		if aid, e := strconv.Atoi(aidStr); e == nil && aid >= 0 && aid <= 65535 {
			p.AlterID = aid
		}
	}

	obfs := strings.ToLower(strings.TrimSpace(q.Get("type")))
	if obfs == "" {
		obfs = strings.ToLower(strings.TrimSpace(q.Get("obfs")))
	}
	switch obfs {
	case "", "none", "tcp":
		p.Transport = "tcp"
	case "ws", "websocket":
		p.Transport = "ws"
	case "httpupgrade":
		p.Transport = "httpupgrade"
	case "http", "h2":
		p.Transport = "http"
	case "grpc":
		p.Transport = "grpc"
	case "quic":
		p.Transport = "quic"
	case "xhttp", "splithttp":
		return p, errors.New("unsupported_transport_xhttp")
	default:
		return p, errors.New("unsupported_transport")
	}

	sec := strings.ToLower(strings.TrimSpace(q.Get("security")))
	if sec == "tls" || q.Get("tls") == "1" || q.Get("tls") == "true" || p.Transport == "quic" {
		p.Security = "tls"
	} else {
		p.Security = "none"
	}
	applyTLS(&p, q)
	p.WSHost = q.Get("host")
	if p.WSHost == "" {
		p.WSHost = q.Get("obfsParam")
	}
	p.WSPath = q.Get("path")
	if p.WSPath == "" && (p.Transport == "ws" || p.Transport == "httpupgrade" || p.Transport == "http") {
		p.WSPath = "/"
	}
	if p.Security == "tls" && q.Get("sni") == "" && q.Get("peer") == "" && p.WSHost != "" {
		p.ServerName = p.WSHost
	}
	serviceName := q.Get("serviceName")
	if serviceName == "" {
		serviceName = q.Get("path")
	}
	return finalizeVMessRoute(p, "", serviceName)
}

func finalizeVMessRoute(p config.RouteConfig, headerType, serviceOrPath string) (config.RouteConfig, error) {
	needsDoc := p.Transport == "tcp" || p.Transport == "http" || p.Transport == "grpc" || p.Transport == "quic" ||
		headerType == "http" || (p.Transport == "ws" && strings.Contains(p.WSPath, "ed="))
	if !needsDoc {
		return p, nil
	}
	raw := config.DocumentForRoute(p)
	out, err := config.ParseDocument(raw)
	if err != nil {
		return p, err
	}
	switch {
	case p.Transport == "grpc":
		p.WSHost, p.WSPath = "", ""
		out["transport"] = map[string]any{"type": "grpc", "service_name": strings.TrimPrefix(serviceOrPath, "/")}
	case p.Transport == "http" || headerType == "http":
		path := p.WSPath
		if path == "" {
			path = "/"
		}
		tr := map[string]any{"type": "http", "path": path}
		if p.WSHost != "" {
			var hosts []string
			for _, h := range strings.Split(p.WSHost, ",") {
				if h = strings.TrimSpace(h); h != "" {
					hosts = append(hosts, h)
				}
			}
			if len(hosts) > 0 {
				tr["host"] = hosts
			}
		}
		out["transport"] = tr
	case p.Transport == "quic":
		out["transport"] = map[string]any{"type": "quic"}
	case p.Transport == "ws":
		if tr, ok := out["transport"].(map[string]any); ok {
			if p.WSHost == "" {
				delete(tr, "headers")
			}
			extractWSEarlyDataFromPath(tr, p.WSPath)
		}
	}
	return routeFromObject(out)
}
