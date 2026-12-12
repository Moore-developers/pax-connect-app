package importers

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"strconv"
	"strings"

	"pax-connect/daemon/internal/config"
)

type subscriptionJSONField struct {
	value json.RawMessage
	start int
}

// Read only the members of this object. RouteFromDocument checks nested node
// fields, while containers like dns and route never become product data.
func subscriptionJSONObject(text string) (map[string]subscriptionJSONField, error) {
	d := json.NewDecoder(strings.NewReader(text))
	if token, err := d.Token(); err != nil || token != json.Delim('{') {
		return nil, errImportFormat
	}
	fields := map[string]subscriptionJSONField{}
	for d.More() {
		token, err := d.Token()
		key, ok := token.(string)
		if err != nil || !ok {
			return nil, errImportFormat
		}
		if _, duplicate := fields[key]; duplicate {
			return nil, errImportFormat
		}
		var value json.RawMessage
		if err = d.Decode(&value); err != nil {
			return nil, errImportFormat
		}
		fields[key] = subscriptionJSONField{value: value, start: int(d.InputOffset()) - len(value)}
	}
	if token, err := d.Token(); err != nil || token != json.Delim('}') {
		return nil, errImportFormat
	}
	if _, err := d.Token(); err != io.EOF {
		return nil, errImportFormat
	}
	return fields, nil
}

func parseSingboxSubscription(text string) (ParsedBatch, error) {
	trimmedLeft := strings.TrimLeft(text, " \t\r\n")
	if strings.HasPrefix(trimmedLeft, "[") {
		baseLine := 1 + strings.Count(text[:len(text)-len(trimmedLeft)], "\n")
		return parseJSONOutboundArray([]byte(strings.TrimSpace(trimmedLeft)), baseLine, false)
	}
	fields, err := subscriptionJSONObject(text)
	if err != nil {
		return ParsedBatch{}, err
	}
	if outbounds, hasOutbounds := fields["outbounds"]; hasOutbounds {
		baseLine := 1 + strings.Count(text[:outbounds.start], "\n")
		return parseJSONOutboundArray(outbounds.value, baseLine, false)
	}
	// SIP008 Shadowsocks standard JSON subscription: {"version": 1, "servers": [...]}.
	if servers, hasServers := fields["servers"]; hasServers {
		baseLine := 1 + strings.Count(text[:servers.start], "\n")
		return parseJSONOutboundArray(servers.value, baseLine, true)
	}
	if _, clash := fields["proxies"]; clash {
		return parseClashSubscription(text)
	}
	if _, providers := fields["proxy-providers"]; providers {
		return parseClashSubscription(text)
	}
	if _, hasType := fields["type"]; !hasType {
		// Single SIP008 server object without "type".
		if _, hasMethod := fields["method"]; hasMethod {
			if _, hasServer := fields["server"]; hasServer {
				item := parseSIP008Server([]byte(strings.TrimSpace(trimmedLeft)), 1+strings.Count(text[:len(text)-len(trimmedLeft)], "\n"))
				return ParsedBatch{Items: []ParsedItem{item}}, nil
			}
		}
		return ParsedBatch{}, errImportFormat
	}
	item, skip := parseSingboxOutbound([]byte(strings.TrimSpace(trimmedLeft)), 1+strings.Count(text[:len(text)-len(trimmedLeft)], "\n"))
	if skip {
		return ParsedBatch{}, errImportEmpty
	}
	return ParsedBatch{Items: []ParsedItem{item}}, nil
}

func parseJSONOutboundArray(arrayBytes []byte, baseLine int, sip008 bool) (ParsedBatch, error) {
	d := json.NewDecoder(bytes.NewReader(arrayBytes))
	if token, err := d.Token(); err != nil || token != json.Delim('[') {
		return ParsedBatch{}, errImportFormat
	}
	var batch ParsedBatch
	line := baseLine
	previous := 0
	for count := 0; d.More(); count++ {
		if count >= maxSubscriptionItems {
			return ParsedBatch{}, errImportTooLarge
		}
		var raw json.RawMessage
		if err := d.Decode(&raw); err != nil {
			return ParsedBatch{}, errImportFormat
		}
		start := int(d.InputOffset()) - len(raw)
		line += bytes.Count(arrayBytes[previous:start], []byte{'\n'})
		previous = start
		if sip008 {
			batch.Items = append(batch.Items, parseSIP008Server(raw, line))
			continue
		}
		item, skip := parseJSONArrayElement(raw, line)
		if !skip {
			batch.Items = append(batch.Items, item)
		}
	}
	if token, err := d.Token(); err != nil || token != json.Delim(']') {
		return ParsedBatch{}, errImportFormat
	}
	if len(batch.Items) == 0 {
		return ParsedBatch{}, errImportEmpty
	}
	return batch, nil
}

func parseJSONArrayElement(raw []byte, line int) (ParsedItem, bool) {
	fields, err := subscriptionJSONObject(string(raw))
	if err == nil {
		if _, hasType := fields["type"]; !hasType {
			if _, hasMethod := fields["method"]; hasMethod {
				return parseSIP008Server(raw, line), false
			}
		}
		// Clash JSON array element: has "name" and "port" instead of "tag" and "server_port".
		if _, hasPort := fields["port"]; hasPort {
			if _, hasServerPort := fields["server_port"]; !hasServerPort {
				if batch, cErr := parseClashSubscription(string(raw)); cErr == nil && len(batch.Items) == 1 {
					it := batch.Items[0]
					it.Line = line
					return it, false
				}
			}
		}
	}
	return parseSingboxOutbound(raw, line)
}

func parseSIP008Server(raw []byte, line int) ParsedItem {
	item := ParsedItem{Line: line, Protocol: "shadowsocks"}
	if len(raw) > config.MaxDocumentBytes {
		item.Error = errImportTooLarge.Error()
		return item
	}
	object, err := config.ParseDocument(raw)
	if err != nil {
		var generic map[string]any
		if json.Unmarshal(raw, &generic) != nil {
			item.Error = config.ErrRouteDocument.Error()
			return item
		}
		object = generic
	}
	name, _ := object["remarks"].(string)
	if name == "" {
		name, _ = object["tag"].(string)
	}
	server, _ := object["server"].(string)
	if name == "" {
		name = server
	}
	item.Name, _ = itemDisplay(name, "shadowsocks")
	port, ok := coercePort(object["server_port"])
	if !ok {
		port, ok = coercePort(object["port"])
	}
	method, _ := object["method"].(string)
	password, _ := coerceString(object["password"])
	if !ok || server == "" || method == "" {
		item.Error = config.ErrRouteDocument.Error()
		return item
	}
	out := map[string]any{
		"type":        "shadowsocks",
		"tag":         item.Name,
		"server":      server,
		"server_port": port,
		"method":      method,
		"password":    password,
	}
	if plugin, _ := object["plugin"].(string); plugin != "" {
		mapped, opts, pErr := normalizeSIP003Plugin(plugin, stringOrEmpty(object["plugin_opts"]))
		if pErr != nil {
			item.Error = pErr.Error()
			return item
		}
		out["plugin"] = mapped
		if opts != "" {
			out["plugin_opts"] = opts
		}
	}
	route, rErr := routeFromObject(out)
	if rErr != nil {
		item.Error = rErr.Error()
		return item
	}
	item.Route = &route
	item.Name = route.Name
	return item
}

func parseSingboxOutbound(raw []byte, line int) (ParsedItem, bool) {
	item := ParsedItem{Line: line}
	if len(raw) > config.MaxDocumentBytes {
		item.Error = errImportTooLarge.Error()
		return item, false
	}
	fields, err := subscriptionJSONObject(string(raw))
	if err != nil {
		item.Error = config.ErrRouteDocument.Error()
		return item, false
	}
	var name, protocol string
	if tag, ok := fields["tag"]; ok {
		if len(tag.value) == 0 || tag.value[0] != '"' || json.Unmarshal(tag.value, &name) != nil {
			item.Error = config.ErrRouteDocument.Error()
			return item, false
		}
	}
	typeField, hasType := fields["type"]
	if !hasType || json.Unmarshal(typeField.value, &protocol) != nil || protocol == "" {
		item.Error = config.ErrRouteDocument.Error()
		return item, false
	}
	item.Name, item.Protocol = itemDisplay(name, protocol)
	switch protocol {
	case "direct", "block", "dns", "selector", "urltest":
		return item, true
	case "vless", "vmess", "trojan", "shadowsocks", "hysteria2", "hysteria", "tuic", "anytls", "shadowtls", "socks", "http":
	default:
		item.Error = "unsupported_protocol"
		return item, false
	}
	object, err := config.ParseDocument(raw)
	if err == nil && name != "" && item.Name == "" {
		err = config.ErrRouteDocument
	}
	if err == nil {
		if item.Name != "" {
			object["tag"] = item.Name
		}
		err = normalizeSingboxOutbound(object, protocol)
	}
	if err == nil {
		var route config.RouteConfig
		route, err = routeFromObject(object)
		if err == nil {
			item.Route = &route
			item.Name = route.Name
		}
	}
	if err != nil {
		item.Error = err.Error()
	}
	return item, false
}

func normalizeSingboxOutbound(out map[string]any, protocol string) error {
	if portVal, exists := out["server_port"]; exists {
		if s, isStr := portVal.(string); isStr {
			if p, err := strconv.Atoi(strings.TrimSpace(s)); err == nil && p >= 1 && p <= 65535 {
				out["server_port"] = p
			}
		}
	}
	if network, present := out["network"]; present {
		mode, err := normalizedNetwork(network)
		if err != nil {
			return err
		}
		if mode == "" {
			delete(out, "network")
		} else {
			out["network"] = mode
		}
	}
	if tls, ok := out["tls"].(map[string]any); ok && tls["enabled"] == true {
		name, exists := tls["server_name"]
		if !exists || name == "" {
			tls["server_name"] = out["server"]
		}
		if alpn, ok := tls["alpn"].(string); ok {
			tls["alpn"] = []string{alpn}
		}
	}
	if transport, ok := out["transport"].(map[string]any); ok {
		if transport["type"] == "xhttp" || transport["type"] == "splithttp" {
			return errors.New("unsupported_transport_xhttp")
		}
		if path, ok := transport["path"].(string); ok {
			if _, err := url.Parse(path); err != nil {
				return config.ErrRouteDocument
			}
			if transport["type"] == "ws" {
				extractWSEarlyDataFromPath(transport, path)
			}
		}
	}
	switch protocol {
	case "vless":
		if value, ok := out["packet_encoding"]; ok && value != nil &&
			value != "" && value != "xudp" && value != "packetaddr" {
			return config.ErrDocumentField
		}
	case "shadowsocks":
		if plugin, ok := out["plugin"].(string); ok && plugin != "" {
			mapped, opts, err := normalizeSIP003Plugin(plugin, stringOrEmpty(out["plugin_opts"]))
			if err != nil {
				return err
			}
			out["plugin"] = mapped
			if opts != "" {
				out["plugin_opts"] = opts
			}
		}
	case "anytls":
		if padding, exists := out["padding_scheme"]; exists {
			switch padding := padding.(type) {
			case string:
			case []any:
				if !isStringList(padding) {
					return config.ErrRouteDocument
				}
			default:
				return config.ErrRouteDocument
			}
			delete(out, "padding_scheme")
		}
	case "hysteria2":
		if obfs, ok := out["obfs"].(map[string]any); ok {
			if obfs["type"] != "salamander" {
				return config.ErrDocumentField
			}
			password, ok := obfs["password"].(string)
			if !ok || password == "" {
				return config.ErrRouteDocument
			}
		}
	}
	return nil
}

func extractWSEarlyDataFromPath(transport map[string]any, rawPath string) {
	u, err := url.Parse(rawPath)
	if err != nil || !u.Query().Has("ed") {
		return
	}
	edStr := u.Query().Get("ed")
	ed, err := strconv.ParseUint(edStr, 10, 32)
	if err != nil || ed == 0 {
		return
	}
	q := u.Query()
	q.Del("ed")
	u.RawQuery = q.Encode()
	cleanPath := u.String()
	if cleanPath == "" {
		cleanPath = "/"
	}
	transport["path"] = cleanPath
	if _, hasMax := transport["max_early_data"]; !hasMax {
		transport["max_early_data"] = uint32(ed)
	}
	if _, hasHdr := transport["early_data_header_name"]; !hasHdr {
		transport["early_data_header_name"] = "Sec-WebSocket-Protocol"
	}
}

func normalizeSIP003Plugin(plugin, opts string) (string, string, error) {
	switch strings.ToLower(strings.TrimSpace(plugin)) {
	case "obfs", "obfs-local", "simple-obfs":
		return "obfs-local", opts, nil
	case "v2ray", "v2ray-plugin":
		return "v2ray-plugin", opts, nil
	default:
		return "", "", config.ErrDocumentField
	}
}

func normalizedNetwork(value any) (string, error) {
	switch network := value.(type) {
	case nil:
		return "", nil
	case string:
		if network == "tcp" || network == "udp" {
			return network, nil
		}
	case []any:
		switch len(network) {
		case 0:
			return "", nil
		case 1:
			if entry, ok := network[0].(string); ok {
				return normalizedNetwork(entry)
			}
		case 2:
			if network[0] == "tcp" && network[1] == "udp" || network[0] == "udp" && network[1] == "tcp" {
				return "", nil
			}
		}
	}
	return "", config.ErrDocumentField
}

func routeFromObject(out map[string]any) (config.RouteConfig, error) {
	raw, err := json.Marshal(out)
	if err != nil {
		return config.RouteConfig{}, config.ErrRouteDocument
	}
	route, err := config.RouteFromDocument(raw, "", "")
	if err == nil {
		if name, _ := itemDisplay(route.Name, ""); name == "" {
			return config.RouteConfig{}, config.ErrRouteDocument
		}
	}
	return route, err
}

func isStringList(list []any) bool {
	for _, entry := range list {
		if _, ok := entry.(string); !ok {
			return false
		}
	}
	return true
}

func stringOrEmpty(v any) string {
	s, _ := v.(string)
	return s
}
