package config

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

const MaxDocumentBytes = 64 * 1024

// ParseDocument accepts one bounded private outbound, rejecting ambiguous keys and unsafe ownership.
// Kernel-specific unknown fields are rejected separately by the singbox adapter.
func ParseDocument(raw []byte) (map[string]any, error) {
	if len(raw) == 0 || len(raw) > MaxDocumentBytes || !utf8.Valid(raw) {
		return nil, ErrRouteDocument
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	value, err := documentValue(decoder, 0)
	if err != nil {
		return nil, ErrRouteDocument
	}
	if _, err = decoder.Token(); err != io.EOF {
		return nil, ErrRouteDocument
	}
	object, ok := value.(map[string]any)
	if !ok {
		return nil, ErrRouteDocument
	}
	if err = checkDocumentScope(object); err != nil {
		return nil, err
	}
	return object, nil
}
func documentValue(d *json.Decoder, depth int) (any, error) {
	if depth > 32 {
		return nil, errors.New("depth")
	}
	token, err := d.Token()
	if err != nil {
		return nil, err
	}
	delim, container := token.(json.Delim)
	if !container {
		return token, nil
	}
	switch delim {
	case '{':
		object := map[string]any{}
		for d.More() {
			key, err := d.Token()
			if err != nil {
				return nil, err
			}
			name, ok := key.(string)
			if !ok {
				return nil, errors.New("key")
			}
			if _, exists := object[name]; exists {
				return nil, errors.New("duplicate")
			}
			value, err := documentValue(d, depth+1)
			if err != nil {
				return nil, err
			}
			object[name] = value
		}
		_, err = d.Token()
		return object, err
	case '[':
		values := []any{}
		for d.More() {
			value, err := documentValue(d, depth+1)
			if err != nil {
				return nil, err
			}
			values = append(values, value)
		}
		_, err = d.Token()
		return values, err
	default:
		return nil, errors.New("delimiter")
	}
}
func isForbiddenDocumentKey(key string) bool {
	switch key {
	case "netns", "realm", "detour", "bind_interface", "inet4_bind_address", "inet6_bind_address",
		"routing_mark", "reuse_addr", "domain_resolver", "network_strategy", "network_type",
		"fallback_network_type", "certificate_path", "key_path", "certificate", "key",
		"client_certificate_path", "client_key_path", "client_certificate", "client_key":
		return true
	}
	return strings.HasSuffix(key, "_path") && key != "ws_path"
}

func checkDocumentScope(object map[string]any) error {
	// Only the product-owned single outbound may be supplied; recursive path fields can read host secrets.
	// Built-in pure-Go SIP003 plugins (obfs-local, v2ray-plugin) on shadowsocks never touch the filesystem or exec.
	isSS := stringField(object, "type") == "shadowsocks"
	var walk func(any, bool) error
	walk = func(value any, root bool) error {
		switch v := value.(type) {
		case map[string]any:
			for key, child := range v {
				if key == "plugin" || key == "plugin_opts" {
					if !root || !isSS {
						return ErrDocumentField
					}
					if key == "plugin" {
						pName, ok := child.(string)
						if !ok || (pName != "" && pName != "obfs-local" && pName != "simple-obfs" && pName != "v2ray-plugin") {
							return ErrDocumentField
						}
					} else if _, ok := child.(string); !ok {
						return ErrRouteDocument
					}
					continue
				}
				if isForbiddenDocumentKey(key) {
					return ErrDocumentField
				}
				if err := walk(child, false); err != nil {
					return err
				}
			}
		case []any:
			for _, child := range v {
				if err := walk(child, false); err != nil {
					return err
				}
			}
		}
		return nil
	}
	return walk(object, true)
}
func stringField(m map[string]any, key string) string { value, _ := m[key].(string); return value }
func objectField(m map[string]any, key string) map[string]any {
	value, _ := m[key].(map[string]any)
	return value
}
func boolField(m map[string]any, key string) bool { value, _ := m[key].(bool); return value }

func truncateDisplayName(name string) (string, bool) {
	if strings.ContainsFunc(name, unicode.IsControl) || !utf8.ValidString(name) {
		return "", false
	}
	if len(name) <= 128 {
		return name, true
	}
	end := 128
	for end > 0 && !utf8.RuneStart(name[end]) {
		end--
	}
	return strings.TrimSpace(name[:end]), end > 0
}

func extractDocumentPort(object map[string]any) (int64, error) {
	if number, ok := object["server_port"].(json.Number); ok {
		port, err := number.Int64()
		if err == nil && port >= 1 && port <= 65535 {
			return port, nil
		}
		if err != nil || port != 0 {
			return 0, ErrRouteDocument
		}
	} else if _, exists := object["server_port"]; exists {
		return 0, ErrRouteDocument
	}
	if rawPorts, exists := object["server_ports"]; exists {
		var first string
		switch typed := rawPorts.(type) {
		case string:
			first = typed
		case []any:
			if len(typed) > 0 {
				first, _ = typed[0].(string)
			}
		}
		if first != "" {
			startStr, _, _ := strings.Cut(first, ":")
			startStr, _, _ = strings.Cut(startStr, "-")
			if p, err := strconv.ParseInt(strings.TrimSpace(startStr), 10, 64); err == nil && p >= 1 && p <= 65535 {
				return p, nil
			}
		}
	}
	return 0, ErrRouteDocument
}

// RouteFromDocument derives the UI summary projection; Document remains authoritative and private.
func RouteFromDocument(raw []byte, id, name string) (RouteConfig, error) {
	object, err := ParseDocument(raw)
	if err != nil {
		return RouteConfig{}, err
	}
	port, err := extractDocumentPort(object)
	if err != nil {
		return RouteConfig{}, err
	}
	if name == "" {
		name = stringField(object, "tag")
	}
	if name == "" {
		name = stringField(object, "server")
	}
	var okName bool
	name, okName = truncateDisplayName(name)
	if !okName || name == "" {
		return RouteConfig{}, ErrRouteDocument
	}
	p := RouteConfig{NodeProfile: NodeProfile{ID: id, Name: name, ProtocolName: stringField(object, "type"), Server: stringField(object, "server"), Port: uint16(port)}, SchemaVersion: 1, Method: stringField(object, "method"), UUID: stringField(object, "uuid"), Username: stringField(object, "username"), Password: stringField(object, "password"), VMessSecurity: stringField(object, "security"), Flow: stringField(object, "flow"), Security: "none", Transport: "tcp"}
	switch p.ProtocolName {
	case "hysteria2", "hysteria", "tuic":
		p.Transport = "quic"
	}
	if n, ok := object["alter_id"].(json.Number); ok {
		v, e := n.Int64()
		if e != nil || v < 0 || v > 65535 {
			return p, ErrRouteDocument
		}
		p.AlterID = int(v)
	}
	tls := objectField(object, "tls")
	transport := objectField(object, "transport")
	if p.ProtocolName == "vless" && stringField(transport, "type") == "grpc" {
		if err := normalizeVLESSGRPC(object, transport, tls); err != nil {
			return p, err
		}
	}
	if boolField(tls, "enabled") {
		p.Security = "tls"
		p.ServerName = stringField(tls, "server_name")
		p.TLSSkipSuggested = boolField(tls, "insecure")
		if values, ok := tls["alpn"].([]any); ok {
			for _, v := range values {
				s, ok := v.(string)
				if !ok {
					return p, ErrRouteDocument
				}
				p.ALPN = append(p.ALPN, s)
			}
		}
		p.Fingerprint = stringField(objectField(tls, "utls"), "fingerprint")
		reality := objectField(tls, "reality")
		if boolField(reality, "enabled") {
			p.Security = "reality"
			p.RealityPublicKey = stringField(reality, "public_key")
			p.RealityShortID = stringField(reality, "short_id")
		}
	}
	if transport != nil {
		p.Transport = stringField(transport, "type")
		p.WSPath = stringField(transport, "path")
		p.WSHost = stringField(objectField(transport, "headers"), "Host")
		if p.Transport == "httpupgrade" {
			p.WSHost = stringField(transport, "host")
		}
	}
	p.ObfsPassword = stringField(objectField(object, "obfs"), "password")
	if p.ProtocolName == "shadowsocks" && stringField(object, "plugin") == "simple-obfs" {
		object["plugin"] = "obfs-local"
	}
	if p.ProtocolName == "socks" {
		version, valid := object["version"].(string)
		if _, exists := object["version"]; exists && !valid {
			return p, ErrDocumentField
		}
		if version != "" && version != "5" {
			return p, ErrDocumentField
		}
		object["version"] = "5"
	}
	if p.ProtocolName == "http" && p.Security == "tls" && p.ServerName == "" {
		if _, exists := tls["server_name"]; exists {
			if _, valid := tls["server_name"].(string); !valid {
				return p, ErrDocumentField
			}
		}
		p.ServerName = p.Server
		tls["server_name"] = p.Server
	}
	if err = ValidateRoute(p); err != nil {
		return p, err
	}
	delete(object, "tag")
	noTag, _ := json.Marshal(object)
	object["tag"] = name
	p.Document, _ = json.Marshal(object)
	p.docNoTag = noTag
	p.docStampedTag = name
	p.docStampedLen = len(p.Document)
	p.docStampedServer = p.Server
	p.docStampedPort = p.Port
	p.docStampedUUID = p.UUID
	p.docStampedPass = p.Password
	return p, nil
}

// DocumentForRoute converts schema1 fixed fields once, retaining supported optional fields on later edits.
func DocumentForRoute(p RouteConfig) json.RawMessage {
	if len(p.Document) > 0 {
		if p.docStampedTag != "" && p.docStampedTag == p.Name && p.docStampedLen == len(p.Document) {
			return bytes.Clone(p.Document)
		}
		object, err := ParseDocument(p.Document)
		if err != nil {
			return bytes.Clone(p.Document)
		}
		object["tag"] = p.Name
		raw, _ := json.Marshal(object)
		return raw
	}
	object := map[string]any{"type": p.ProtocolName, "tag": p.Name, "server": p.Server, "server_port": p.Port}
	switch p.ProtocolName {
	case "socks", "http":
		if p.ProtocolName == "shadowsocks" && stringField(object, "plugin") == "simple-obfs" {
			object["plugin"] = "obfs-local"
		}
		if p.ProtocolName == "socks" {
			object["version"] = "5"
		}
		if p.Username != "" {
			object["username"] = p.Username
			object["password"] = p.Password
		}
	case "trojan", "anytls":
		object["password"] = p.Password
	case "shadowsocks":
		object["method"] = p.Method
		object["password"] = p.Password
	case "hysteria2":
		object["password"] = p.Password
		if p.ObfsPassword != "" {
			object["obfs"] = map[string]any{"type": "salamander", "password": p.ObfsPassword}
		}
	case "vmess":
		object["uuid"] = p.UUID
		object["alter_id"] = p.AlterID
		security := p.VMessSecurity
		if security == "" {
			security = "auto"
		}
		object["security"] = security
	case "vless":
		object["uuid"] = p.UUID
		if p.Flow != "" {
			object["flow"] = p.Flow
		}
	}
	if p.Security == "tls" || p.Security == "reality" {
		tls := map[string]any{"enabled": true, "server_name": p.ServerName}
		if p.TLSSkipSuggested {
			tls["insecure"] = true
		}
		if len(p.ALPN) > 0 {
			tls["alpn"] = p.ALPN
		}
		if p.Fingerprint != "" {
			tls["utls"] = map[string]any{"enabled": true, "fingerprint": p.Fingerprint}
		}
		if p.Security == "reality" {
			tls["reality"] = map[string]any{"enabled": true, "public_key": p.RealityPublicKey, "short_id": p.RealityShortID}
		}
		object["tls"] = tls
	}
	if p.Transport == "httpupgrade" {
		object["transport"] = map[string]any{"type": "httpupgrade", "path": p.WSPath, "host": p.WSHost}
	}
	if p.Transport == "ws" {
		object["transport"] = map[string]any{"type": "ws", "path": p.WSPath, "headers": map[string]string{"Host": p.WSHost}}
	}
	if p.Transport == "grpc" {
		object["transport"] = map[string]any{"type": "grpc", "service_name": ""}
	}
	raw, _ := json.Marshal(object)
	return raw
}
