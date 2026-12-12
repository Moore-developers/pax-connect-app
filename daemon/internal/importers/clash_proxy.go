package importers

import (
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net"
	"net/textproto"
	"net/url"
	"strconv"
	"strings"

	"pax-connect/daemon/internal/config"
)

func convertClashProxy(fields map[string]any, name, protocol string) (config.RouteConfig, error) {
	var zero config.RouteConfig
	switch protocol {
	case "ss":
		protocol = "shadowsocks"
	case "hy2":
		protocol = "hysteria2"
	case "hy":
		protocol = "hysteria"
	case "socks5":
		protocol = "socks"
	case "shadow-tls":
		protocol = "shadowtls"
	case "ssr", "snell", "wireguard":
		return zero, errors.New("unsupported_protocol")
	}

	if netVal, _ := optionalCoercedString(fields, "network"); strings.EqualFold(netVal, "xhttp") || strings.EqualFold(netVal, "splithttp") {
		return zero, errors.New("unsupported_transport_xhttp")
	}

	server, okServer := coerceString(fields["server"])
	if !okServer || strings.TrimSpace(server) == "" {
		return zero, config.ErrRouteDocument
	}
	server = strings.TrimSpace(server)
	port, hasPort := coercePort(fields["port"])
	portsRange, rangeErr := parseClashPortRanges(fields["ports"])
	if rangeErr != nil {
		return zero, rangeErr
	}
	if !hasPort {
		if len(portsRange) > 0 && (protocol == "hysteria2" || protocol == "hysteria") {
			startStr, _, _ := strings.Cut(portsRange[0], ":")
			port, _ = strconv.Atoi(startStr)
			hasPort = port >= 1 && port <= 65535
		}
		if !hasPort {
			return zero, config.ErrRouteDocument
		}
	}

	out := map[string]any{
		"type":        protocol,
		"tag":         name,
		"server":      server,
		"server_port": port,
	}

	var err error
	switch protocol {
	case "vless":
		err = convertClashVLESS(out, fields, server, port)
	case "vmess":
		err = convertClashVMess(out, fields, server, port)
	case "trojan":
		err = convertClashTrojan(out, fields, server, port)
	case "shadowsocks":
		err = convertClashShadowsocks(out, fields)
	case "hysteria2":
		err = convertClashHY2(out, fields, server, portsRange)
	case "hysteria":
		err = convertClashHysteriaV1(out, fields, server, portsRange)
	case "tuic":
		err = convertClashTUIC(out, fields, server)
	case "anytls":
		err = convertClashAnyTLS(out, fields, server)
	case "shadowtls":
		err = convertClashShadowTLS(out, fields, server)
	case "socks":
		err = convertClashSOCKS(out, fields)
	case "http":
		err = convertClashHTTP(out, fields, server)
	default:
		return zero, errors.New("unsupported_protocol")
	}
	if err != nil {
		return zero, err
	}

	if err := applyClashDialerAndNetwork(out, fields, protocol); err != nil {
		return zero, err
	}
	return routeFromObject(out)
}

func applyClashDialerAndNetwork(out, fields map[string]any, protocol string) error {
	if tfo, present, ok := optionalCoercedBool(fields, "tfo"); present {
		if !ok {
			return config.ErrRouteDocument
		}
		if tfo && protocol != "anytls" {
			out["tcp_fast_open"] = true
		}
	}
	if mptcp, present, ok := optionalCoercedBool(fields, "mptcp"); present {
		if !ok {
			return config.ErrRouteDocument
		}
		if mptcp {
			out["tcp_multi_path"] = true
		}
	}
	switch protocol {
	case "hysteria2", "hysteria", "tuic", "shadowtls", "http":
		return nil
	}
	udp, present, ok := optionalCoercedBool(fields, "udp")
	if present && !ok {
		return config.ErrRouteDocument
	}
	// Preserve Clash semantics: UDP is disabled unless `udp: true` was explicitly set
	// (except on QUIC-native protocols handled above).
	if !present || !udp {
		out["network"] = "tcp"
	}
	return nil
}

func coerceString(v any) (string, bool) {
	switch val := v.(type) {
	case nil:
		return "", true
	case string:
		return val, true
	case int64:
		return strconv.FormatInt(val, 10), true
	case int:
		return strconv.Itoa(val), true
	case float64:
		if val == math.Trunc(val) {
			return strconv.FormatInt(int64(val), 10), true
		}
		return strconv.FormatFloat(val, 'f', -1, 64), true
	case json.Number:
		return val.String(), true
	default:
		return "", false
	}
}

func optionalCoercedString(fields map[string]any, keys ...string) (string, error) {
	for _, k := range keys {
		raw, exists := fields[k]
		if !exists || raw == nil {
			continue
		}
		s, ok := coerceString(raw)
		if !ok {
			return "", config.ErrRouteDocument
		}
		return s, nil
	}
	return "", nil
}

func optionalCoercedBool(fields map[string]any, key string) (val bool, present bool, ok bool) {
	raw, exists := fields[key]
	if !exists || raw == nil {
		return false, false, true
	}
	switch typed := raw.(type) {
	case bool:
		return typed, true, true
	case int64:
		if typed == 0 || typed == 1 {
			return typed == 1, true, true
		}
	case string:
		switch strings.ToLower(strings.TrimSpace(typed)) {
		case "true", "1", "yes":
			return true, true, true
		case "false", "0", "no":
			return false, true, true
		}
	}
	return false, true, false
}

func coercePort(v any) (int, bool) {
	switch val := v.(type) {
	case int64:
		if val >= 1 && val <= 65535 {
			return int(val), true
		}
	case int:
		if val >= 1 && val <= 65535 {
			return val, true
		}
	case float64:
		if val == math.Trunc(val) && val >= 1 && val <= 65535 {
			return int(val), true
		}
	case json.Number:
		if n, err := val.Int64(); err == nil && n >= 1 && n <= 65535 {
			return int(n), true
		}
	case string:
		if n, err := strconv.Atoi(strings.TrimSpace(val)); err == nil && n >= 1 && n <= 65535 {
			return n, true
		}
	}
	return 0, false
}

func coerceStringList(v any) ([]string, bool) {
	switch typed := v.(type) {
	case nil:
		return nil, true
	case string:
		if strings.TrimSpace(typed) == "" {
			return nil, true
		}
		parts := strings.Split(typed, ",")
		out := make([]string, 0, len(parts))
		for _, p := range parts {
			if s := strings.TrimSpace(p); s != "" {
				out = append(out, s)
			}
		}
		return out, true
	case []any:
		out := make([]string, 0, len(typed))
		for _, item := range typed {
			s, ok := coerceString(item)
			if !ok {
				return nil, false
			}
			if s != "" {
				out = append(out, s)
			}
		}
		return out, true
	default:
		return nil, false
	}
}

func clashTLS(fields map[string]any, fallback string, sniKeys ...string) (map[string]any, error) {
	sni, err := optionalCoercedString(fields, sniKeys...)
	if err != nil {
		return nil, err
	}
	if sni == "" {
		sni = fallback
	}
	tls := map[string]any{"enabled": true, "server_name": sni}
	if insecure, present, ok := optionalCoercedBool(fields, "skip-cert-verify"); present {
		if !ok {
			return nil, config.ErrRouteDocument
		}
		tls["insecure"] = insecure
	}
	if disableSNI, present, ok := optionalCoercedBool(fields, "disable-sni"); present {
		if !ok {
			return nil, config.ErrRouteDocument
		}
		if disableSNI {
			tls["disable_sni"] = true
		}
	}
	if rawALPN, present := fields["alpn"]; present && rawALPN != nil {
		alpn, ok := coerceStringList(rawALPN)
		if !ok {
			return nil, config.ErrRouteDocument
		}
		if len(alpn) > 0 {
			tls["alpn"] = alpn
		}
	}
	fingerprint, err := optionalCoercedString(fields, "client-fingerprint", "fingerprint-utls")
	if err != nil {
		return nil, err
	}
	if fingerprint != "" {
		tls["utls"] = map[string]any{"enabled": true, "fingerprint": fingerprint}
	}
	if rawReality, exists := fields["reality-opts"]; exists && rawReality != nil {
		reality, ok := rawReality.(map[string]any)
		if !ok {
			return nil, config.ErrRouteDocument
		}
		pubKey, err := optionalCoercedString(reality, "public-key")
		if err != nil {
			return nil, err
		}
		shortID, err := optionalCoercedString(reality, "short-id")
		if err != nil {
			return nil, err
		}
		tls["reality"] = map[string]any{"enabled": true, "public_key": pubKey, "short_id": shortID}
		if _, hasUTLS := tls["utls"]; !hasUTLS {
			tls["utls"] = map[string]any{"enabled": true, "fingerprint": "chrome"}
		}
	}
	if rawECH, exists := fields["ech-opts"]; exists && rawECH != nil {
		if ech, ok := rawECH.(map[string]any); ok {
			if enabled, present, okB := optionalCoercedBool(ech, "enable"); present && okB && enabled {
				echOut := map[string]any{"enabled": true}
				if cfg, _ := optionalCoercedString(ech, "config"); cfg != "" {
					echOut["config"] = []string{cfg}
				}
				tls["ech"] = echOut
			}
		}
	}
	return tls, nil
}

func applyClashMultiplex(out, fields map[string]any) error {
	rawSmux, exists := fields["smux"]
	if !exists || rawSmux == nil {
		return nil
	}
	smux, ok := rawSmux.(map[string]any)
	if !ok {
		return config.ErrRouteDocument
	}
	enabled, present, okB := optionalCoercedBool(smux, "enabled")
	if !okB {
		return config.ErrRouteDocument
	}
	if !present || !enabled {
		return nil
	}
	mux := map[string]any{"enabled": true}
	proto, err := optionalCoercedString(smux, "protocol")
	if err != nil {
		return err
	}
	switch proto {
	case "", "smux", "yamux", "h2mux":
		if proto != "" {
			mux["protocol"] = proto
		}
	default:
		return config.ErrDocumentField
	}
	for clashKey, sbKey := range map[string]string{
		"max-connections": "max_connections",
		"min-streams":     "min_streams",
		"max-streams":     "max_streams",
	} {
		if v, exists := smux[clashKey]; exists && v != nil {
			s, ok := coerceString(v)
			if !ok {
				return config.ErrRouteDocument
			}
			n, err := strconv.Atoi(strings.TrimSpace(s))
			if err != nil || n < 0 {
				return config.ErrRouteDocument
			}
			if n > 0 {
				mux[sbKey] = n
			}
		}
	}
	if pad, present, okP := optionalCoercedBool(smux, "padding"); present {
		if !okP {
			return config.ErrRouteDocument
		}
		if pad {
			mux["padding"] = true
		}
	}
	if rawBrutal, exists := smux["brutal-opts"]; exists && rawBrutal != nil {
		if brutal, ok := rawBrutal.(map[string]any); ok {
			if bEn, bPres, bOk := optionalCoercedBool(brutal, "enabled"); bPres && bOk && bEn {
				up, _ := parseClashBandwidthMbps(brutal["up"])
				down, _ := parseClashBandwidthMbps(brutal["down"])
				if up > 0 && down > 0 {
					mux["brutal"] = map[string]any{"enabled": true, "up_mbps": up, "down_mbps": down}
				}
			}
		}
	}
	out["multiplex"] = mux
	return nil
}

func clashV2RayTransport(out, fields map[string]any, network, server string, port int) (string, error) {
	switch strings.ToLower(strings.TrimSpace(network)) {
	case "xhttp", "splithttp":
		return "", errors.New("unsupported_transport_xhttp")
	case "", "tcp":
		if _, hasWS := fields["ws-opts"]; hasWS {
			return "", config.ErrDocumentField
		}
		return server, nil
	case "ws":
		transport, host, err := clashWebsocket(fields, server, port)
		if err != nil {
			return "", err
		}
		out["transport"] = transport
		if host != "" {
			return host, nil
		}
		return server, nil
	case "grpc":
		transport, err := clashGRPC(fields)
		if err != nil {
			return "", err
		}
		out["transport"] = transport
		return server, nil
	case "http", "h2":
		transport, host, err := clashHTTPTransport(fields, network)
		if err != nil {
			return "", err
		}
		out["transport"] = transport
		if host != "" {
			return host, nil
		}
		return server, nil
	case "quic":
		out["transport"] = map[string]any{"type": "quic"}
		return server, nil
	default:
		return "", errors.New("unsupported_transport")
	}
}

func clashGRPC(fields map[string]any) (map[string]any, error) {
	var options map[string]any
	if raw, exists := fields["grpc-opts"]; exists && raw != nil {
		var ok bool
		options, ok = raw.(map[string]any)
		if !ok {
			return nil, config.ErrRouteDocument
		}
	}
	// Reject incompatible Xray gRPC options (`grpc-authority`, `mode: multi`, `path`) that
	// sing-box's lite gun transport does not speak.
	for k := range options {
		switch k {
		case "grpc-service-name":
		default:
			return nil, config.ErrDocumentField
		}
	}
	serviceName := ""
	if rawName, exists := options["grpc-service-name"]; exists && rawName != nil {
		var ok bool
		serviceName, ok = rawName.(string)
		if !ok {
			return nil, config.ErrRouteDocument
		}
	}
	if serviceName == "" {
		serviceName = "GunService"
	}
	return map[string]any{"type": "grpc", "service_name": serviceName}, nil
}

func clashWebsocket(fields map[string]any, server string, port int) (map[string]any, string, error) {
	var ws map[string]any
	if raw, exists := fields["ws-opts"]; exists && raw != nil {
		var ok bool
		ws, ok = raw.(map[string]any)
		if !ok {
			return nil, "", config.ErrRouteDocument
		}
	}
	path, err := optionalCoercedString(ws, "path")
	if err != nil {
		return nil, "", err
	}
	if path == "" {
		if legacyPath, e := optionalCoercedString(fields, "ws-path"); e == nil && legacyPath != "" {
			path = legacyPath
		}
	}
	if path != "" {
		if _, err := url.Parse(path); err != nil {
			return nil, "", config.ErrRouteDocument
		}
	}
	transport := map[string]any{"type": "ws", "path": path}
	if path != "" {
		extractWSEarlyDataFromPath(transport, path)
	}
	if maxEDRaw, exists := ws["max-early-data"]; exists && maxEDRaw != nil {
		if edStr, ok := coerceString(maxEDRaw); ok {
			if ed, e := strconv.ParseUint(strings.TrimSpace(edStr), 10, 32); e == nil && ed > 0 {
				transport["max_early_data"] = uint32(ed)
			}
		}
	}
	if edHdr, err := optionalCoercedString(ws, "early-data-header-name"); err == nil && edHdr != "" {
		transport["early_data_header_name"] = edHdr
	} else if _, hasED := transport["max_early_data"]; hasED {
		if _, hasHdr := transport["early_data_header_name"]; !hasHdr {
			transport["early_data_header_name"] = "Sec-WebSocket-Protocol"
		}
	}

	upgrade, presentUpgrade, okU := optionalCoercedBool(ws, "v2ray-http-upgrade")
	if presentUpgrade && !okU {
		return nil, "", config.ErrRouteDocument
	}
	normalized := map[string]string{}
	headersRaw := ws["headers"]
	if headersRaw == nil {
		headersRaw = fields["ws-headers"]
	}
	if headersRaw != nil {
		headers, ok := headersRaw.(map[string]any)
		if !ok {
			return nil, "", config.ErrRouteDocument
		}
		for key, value := range headers {
			name := textproto.CanonicalMIMEHeaderKey(key)
			header, ok := coerceString(value)
			if _, duplicate := normalized[name]; duplicate || !ok || strings.ContainsAny(header, "\r\n") {
				return nil, "", config.ErrRouteDocument
			}
			normalized[name] = header
		}
	}
	origHost := normalized["Host"]
	host := origHost
	if upgrade {
		delete(transport, "max_early_data")
		delete(transport, "early_data_header_name")
		transport["type"] = "httpupgrade"
		if host == "" {
			host = net.JoinHostPort(server, strconv.Itoa(port))
		}
		transport["host"] = host
		delete(normalized, "Host")
	}
	if len(normalized) > 0 {
		transport["headers"] = normalized
	}
	return transport, origHost, nil
}

func clashHTTPTransport(fields map[string]any, network string) (map[string]any, string, error) {
	transport := map[string]any{"type": "http"}
	var primaryHost string
	if strings.EqualFold(network, "h2") {
		if raw, exists := fields["h2-opts"]; exists && raw != nil {
			h2, ok := raw.(map[string]any)
			if !ok {
				return nil, "", config.ErrRouteDocument
			}
			if hosts, ok := coerceStringList(h2["host"]); ok && len(hosts) > 0 {
				transport["host"] = hosts
				primaryHost = hosts[0]
			}
			if p, err := optionalCoercedString(h2, "path"); err == nil && p != "" {
				transport["path"] = p
			}
		}
		return transport, primaryHost, nil
	}
	if raw, exists := fields["http-opts"]; exists && raw != nil {
		h, ok := raw.(map[string]any)
		if !ok {
			return nil, "", config.ErrRouteDocument
		}
		if method, err := optionalCoercedString(h, "method"); err == nil && method != "" {
			transport["method"] = method
		}
		if paths, ok := coerceStringList(h["path"]); ok && len(paths) > 0 {
			transport["path"] = paths[0]
		}
		if rawHeaders, exists := h["headers"]; exists && rawHeaders != nil {
			if hdrMap, ok := rawHeaders.(map[string]any); ok {
				outHdr := map[string][]string{}
				for k, v := range hdrMap {
					list, okL := coerceStringList(v)
					if !okL || len(list) == 0 {
						continue
					}
					canon := textproto.CanonicalMIMEHeaderKey(k)
					if canon == "Host" {
						transport["host"] = list
						primaryHost = list[0]
						continue
					}
					outHdr[canon] = list
				}
				if len(outHdr) > 0 {
					transport["headers"] = outHdr
				}
			}
		}
	}
	return transport, primaryHost, nil
}

func clashPacketEncoding(out, fields map[string]any) error {
	encoding, err := optionalCoercedString(fields, "packet-encoding")
	if err != nil {
		return err
	}
	packetAddr, _, okPA := optionalCoercedBool(fields, "packet-addr")
	if !okPA {
		return config.ErrRouteDocument
	}
	xudp, _, okX := optionalCoercedBool(fields, "xudp")
	if !okX {
		return config.ErrRouteDocument
	}
	switch encoding {
	case "packet", "packetaddr":
		out["packet_encoding"] = "packetaddr"
	case "", "xudp":
		if packetAddr && !xudp {
			out["packet_encoding"] = "packetaddr"
		} else if encoding != "" {
			out["packet_encoding"] = encoding
		}
	default:
		return config.ErrDocumentField
	}
	return nil
}

func parseClashPortRanges(v any) ([]string, error) {
	if v == nil {
		return nil, nil
	}
	list, ok := coerceStringList(v)
	if !ok {
		return nil, config.ErrRouteDocument
	}
	var out []string
	for _, entry := range list {
		for _, token := range strings.Split(entry, ",") {
			token = strings.TrimSpace(token)
			if token == "" {
				continue
			}
			var startStr, endStr string
			if strings.Contains(token, "-") {
				startStr, endStr, _ = strings.Cut(token, "-")
			} else if strings.Contains(token, ":") {
				startStr, endStr, _ = strings.Cut(token, ":")
			} else {
				startStr, endStr = token, token
			}
			sPort, errS := strconv.Atoi(strings.TrimSpace(startStr))
			ePort, errE := strconv.Atoi(strings.TrimSpace(endStr))
			if errS != nil || errE != nil || sPort < 1 || ePort > 65535 || sPort > ePort {
				return nil, config.ErrRouteDocument
			}
			out = append(out, fmt.Sprintf("%d:%d", sPort, ePort))
		}
	}
	return out, nil
}

func parseClashBandwidthMbps(v any) (int, bool) {
	if v == nil {
		return 0, true
	}
	s, ok := coerceString(v)
	if !ok {
		return 0, false
	}
	s = strings.ToLower(strings.TrimSpace(s))
	if s == "" {
		return 0, true
	}
	mult := 1.0
	switch {
	case strings.HasSuffix(s, "gbps") || strings.HasSuffix(s, "g"):
		mult = 1000.0
		s = strings.TrimRight(s, "gbps ")
	case strings.HasSuffix(s, "kbps") || strings.HasSuffix(s, "k"):
		mult = 0.001
		s = strings.TrimRight(s, "kbps ")
	default:
		s = strings.TrimRight(s, "mbps ")
	}
	val, err := strconv.ParseFloat(strings.TrimSpace(s), 64)
	if err != nil || val < 0 {
		return 0, false
	}
	if val == 0 {
		return 0, true
	}
	mbps := int(math.Round(val * mult))
	if mbps < 1 {
		mbps = 1
	}
	return mbps, true
}
