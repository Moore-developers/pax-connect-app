package importers

import (
	"fmt"
	"strconv"
	"strings"

	"pax-connect/daemon/internal/config"
)

func convertClashVLESS(out, fields map[string]any, server string, port int) error {
	uuid, err := optionalCoercedString(fields, "uuid")
	if err != nil || uuid == "" {
		return config.ErrRouteDocument
	}
	encryption, err := optionalCoercedString(fields, "encryption")
	if err != nil {
		return err
	}
	if encryption != "" && encryption != "none" {
		return config.ErrDocumentField
	}
	network, err := optionalCoercedString(fields, "network")
	if err != nil {
		return err
	}
	// Preserve Upgrade host vs WS Host header distinction for SNI fallback.
	identity, err := clashV2RayTransport(out, fields, network, server, port)
	if err != nil {
		return err
	}
	if transport, ok := out["transport"].(map[string]any); ok && transport["type"] == "httpupgrade" {
		if ws, okW := fields["ws-opts"].(map[string]any); okW {
			if hdrs, okH := ws["headers"].(map[string]any); okH {
				for k, v := range hdrs {
					if strings.EqualFold(k, "Host") {
						if hStr, okS := coerceString(v); okS && hStr != "" {
							identity = hStr
						}
					}
				}
			}
		}
	}

	tlsEnabled, tlsPresent, okT := optionalCoercedBool(fields, "tls")
	if tlsPresent && !okT {
		return config.ErrRouteDocument
	}
	_, hasReality := fields["reality-opts"]
	if tlsEnabled || hasReality || strings.EqualFold(network, "h2") || strings.EqualFold(network, "quic") {
		tls, err := clashTLS(fields, identity, "servername", "sni")
		if err != nil {
			return err
		}
		out["tls"] = tls
	}
	flow, err := optionalCoercedString(fields, "flow")
	if err != nil {
		return err
	}
	out["uuid"] = uuid
	if flow != "" {
		out["flow"] = flow
	}
	if err := applyClashMultiplex(out, fields); err != nil {
		return err
	}
	return clashPacketEncoding(out, fields)
}

func convertClashVMess(out, fields map[string]any, server string, port int) error {
	uuid, err := optionalCoercedString(fields, "uuid")
	if err != nil || uuid == "" {
		return config.ErrRouteDocument
	}
	aidStr, err := optionalCoercedString(fields, "alterId", "aid")
	if err != nil {
		return err
	}
	alterID := 0
	if aidStr != "" {
		alterID, err = strconv.Atoi(strings.TrimSpace(aidStr))
		if err != nil || alterID < 0 || alterID > 65535 {
			return config.ErrRouteDocument
		}
	}
	cipher, err := optionalCoercedString(fields, "cipher", "security")
	if err != nil {
		return err
	}
	switch strings.ToLower(cipher) {
	case "", "auto":
		cipher = "auto"
	case "aes-128-gcm", "chacha20-poly1305", "none", "zero":
		cipher = strings.ToLower(cipher)
	default:
		return config.ErrDocumentField
	}
	network, err := optionalCoercedString(fields, "network")
	if err != nil {
		return err
	}
	identity, err := clashV2RayTransport(out, fields, network, server, port)
	if err != nil {
		return err
	}
	tlsEnabled, tlsPresent, okT := optionalCoercedBool(fields, "tls")
	if tlsPresent && !okT {
		return config.ErrRouteDocument
	}
	if tlsEnabled || strings.EqualFold(network, "h2") || strings.EqualFold(network, "quic") {
		tls, err := clashTLS(fields, identity, "servername", "sni")
		if err != nil {
			return err
		}
		out["tls"] = tls
	}
	if gp, pres, okB := optionalCoercedBool(fields, "global-padding"); pres {
		if !okB {
			return config.ErrRouteDocument
		}
		if gp {
			out["global_padding"] = true
		}
	}
	if al, pres, okB := optionalCoercedBool(fields, "authenticated-length"); pres {
		if !okB {
			return config.ErrRouteDocument
		}
		out["authenticated_length"] = al
	}
	out["uuid"] = uuid
	out["alter_id"] = alterID
	out["security"] = cipher
	if err := applyClashMultiplex(out, fields); err != nil {
		return err
	}
	return clashPacketEncoding(out, fields)
}

func convertClashTrojan(out, fields map[string]any, server string, port int) error {
	password, err := optionalCoercedString(fields, "password")
	if err != nil || password == "" {
		return config.ErrRouteDocument
	}
	network, err := optionalCoercedString(fields, "network")
	if err != nil {
		return err
	}
	identity, err := clashV2RayTransport(out, fields, network, server, port)
	if err != nil {
		return err
	}
	tls, err := clashTLS(fields, identity, "sni", "servername")
	if err != nil {
		return err
	}
	out["password"] = password
	out["tls"] = tls
	return applyClashMultiplex(out, fields)
}

func convertClashShadowsocks(out, fields map[string]any) error {
	method, err := optionalCoercedString(fields, "cipher")
	if err != nil || method == "" {
		return config.ErrRouteDocument
	}
	switch strings.ToLower(strings.TrimSpace(method)) {
	case "chacha20-poly1305":
		method = "chacha20-ietf-poly1305"
	case "xchacha20-poly1305":
		method = "xchacha20-ietf-poly1305"
	case "dummy":
		method = "none"
	}
	password, err := optionalCoercedString(fields, "password")
	if err != nil {
		return err
	}
	out["method"] = method
	out["password"] = password

	if uot, pres, okB := optionalCoercedBool(fields, "udp-over-tcp"); pres {
		if !okB {
			return config.ErrRouteDocument
		}
		if uot {
			uotObj := map[string]any{"enabled": true}
			if verStr, e := optionalCoercedString(fields, "udp-over-tcp-version"); e == nil && verStr != "" {
				if v, e2 := strconv.Atoi(verStr); e2 == nil && (v == 1 || v == 2) {
					uotObj["version"] = v
				}
			}
			out["udp_over_tcp"] = uotObj
		}
	}

	plugin, err := optionalCoercedString(fields, "plugin")
	if err != nil {
		return err
	}
	if plugin != "" {
		mapped, optsStr, err := convertClashSSPlugin(plugin, fields["plugin-opts"])
		if err != nil {
			return err
		}
		out["plugin"] = mapped
		if optsStr != "" {
			out["plugin_opts"] = optsStr
		}
	}
	return applyClashMultiplex(out, fields)
}

func convertClashSSPlugin(plugin string, rawOpts any) (string, string, error) {
	var opts map[string]any
	if rawOpts != nil {
		switch typed := rawOpts.(type) {
		case map[string]any:
			opts = typed
		case string:
			return normalizeSIP003Plugin(plugin, typed)
		default:
			return "", "", config.ErrRouteDocument
		}
	}
	switch strings.ToLower(strings.TrimSpace(plugin)) {
	case "obfs", "obfs-local", "simple-obfs":
		mode, _ := optionalCoercedString(opts, "mode")
		if mode == "" {
			mode = "http"
		}
		if mode != "http" && mode != "tls" {
			return "", "", config.ErrDocumentField
		}
		parts := []string{"obfs=" + mode}
		if host, _ := optionalCoercedString(opts, "host"); host != "" {
			parts = append(parts, "obfs-host="+host)
		}
		return "obfs-local", strings.Join(parts, ";"), nil
	case "v2ray-plugin", "v2ray":
		mode, _ := optionalCoercedString(opts, "mode")
		if mode != "" && mode != "websocket" {
			return "", "", config.ErrDocumentField
		}
		var parts []string
		if tlsEn, pres, okB := optionalCoercedBool(opts, "tls"); pres && okB && tlsEn {
			parts = append(parts, "tls")
		}
		if host, _ := optionalCoercedString(opts, "host"); host != "" {
			parts = append(parts, "host="+host)
		}
		if path, _ := optionalCoercedString(opts, "path"); path != "" {
			parts = append(parts, "path="+path)
		}
		if muxEn, pres, okB := optionalCoercedBool(opts, "mux"); pres && okB {
			if !muxEn {
				parts = append(parts, "mux=0")
			}
		} else {
			parts = append(parts, "mux=0")
		}
		return "v2ray-plugin", strings.Join(parts, ";"), nil
	default:
		return "", "", config.ErrDocumentField
	}
}

func convertClashHY2(out, fields map[string]any, server string, portsRange []string) error {
	password, err := optionalCoercedString(fields, "password")
	if err != nil || password == "" {
		return config.ErrRouteDocument
	}
	tls, err := clashTLS(fields, server, "sni", "servername")
	if err != nil {
		return err
	}
	out["password"] = password
	out["tls"] = tls
	if len(portsRange) > 0 {
		out["server_ports"] = portsRange
	}
	if hopStr, err := optionalCoercedString(fields, "hop-interval"); err == nil && hopStr != "" {
		out["hop_interval"] = normalizeDurationSeconds(hopStr)
	}
	if up, ok := parseClashBandwidthMbps(fields["up"]); !ok {
		return config.ErrRouteDocument
	} else if up > 0 {
		out["up_mbps"] = up
	}
	if down, ok := parseClashBandwidthMbps(fields["down"]); !ok {
		return config.ErrRouteDocument
	} else if down > 0 {
		out["down_mbps"] = down
	}
	obfs, err := optionalCoercedString(fields, "obfs")
	if err != nil {
		return err
	}
	obfsPass, err := optionalCoercedString(fields, "obfs-password")
	if err != nil {
		return err
	}
	switch strings.ToLower(obfs) {
	case "", "none":
		if obfsPass != "" && obfs == "" {
			return config.ErrRouteDocument
		}
	case "salamander":
		if obfsPass == "" {
			return config.ErrRouteDocument
		}
		out["obfs"] = map[string]any{"type": "salamander", "password": obfsPass}
	default:
		return config.ErrDocumentField
	}
	return nil
}

func convertClashHysteriaV1(out, fields map[string]any, server string, portsRange []string) error {
	tls, err := clashTLS(fields, server, "sni", "servername")
	if err != nil {
		return err
	}
	out["tls"] = tls
	if authStr, err := optionalCoercedString(fields, "auth-str", "auth_str"); err != nil {
		return err
	} else if authStr != "" {
		out["auth_str"] = authStr
	}
	if len(portsRange) > 0 {
		out["server_ports"] = portsRange
	}
	if hopStr, err := optionalCoercedString(fields, "hop-interval"); err == nil && hopStr != "" {
		out["hop_interval"] = normalizeDurationSeconds(hopStr)
	}
	up, okUp := parseClashBandwidthMbps(fields["up"])
	down, okDown := parseClashBandwidthMbps(fields["down"])
	if !okUp || !okDown {
		return config.ErrRouteDocument
	}
	if up == 0 {
		up = 50
	}
	if down == 0 {
		down = 200
	}
	out["up_mbps"] = up
	out["down_mbps"] = down
	if obfs, err := optionalCoercedString(fields, "obfs"); err == nil && obfs != "" {
		out["obfs"] = obfs
	}
	return nil
}

func convertClashTUIC(out, fields map[string]any, server string) error {
	uuid, err := optionalCoercedString(fields, "uuid")
	if err != nil || uuid == "" {
		if tok, _ := optionalCoercedString(fields, "token"); tok != "" {
			return config.ErrDocumentField
		}
		return config.ErrRouteDocument
	}
	password, err := optionalCoercedString(fields, "password")
	if err != nil {
		return err
	}
	if ipOverride, err := optionalCoercedString(fields, "ip"); err == nil && ipOverride != "" {
		out["server"] = ipOverride
	}
	tls, err := clashTLS(fields, server, "sni", "servername")
	if err != nil {
		return err
	}
	if _, hasALPN := tls["alpn"]; !hasALPN {
		tls["alpn"] = []string{"h3"}
	}
	out["uuid"] = uuid
	out["password"] = password
	out["tls"] = tls

	if cc, err := optionalCoercedString(fields, "congestion-controller", "congestion_control"); err == nil && cc != "" {
		ccLower := strings.ToLower(cc)
		switch ccLower {
		case "bbr", "cubic", "new_reno":
			out["congestion_control"] = ccLower
		case "newreno":
			out["congestion_control"] = "new_reno"
		}
	}
	if relay, err := optionalCoercedString(fields, "udp-relay-mode", "udp_relay_mode"); err == nil && relay != "" {
		rLower := strings.ToLower(relay)
		if rLower == "native" || rLower == "quic" {
			out["udp_relay_mode"] = rLower
		}
	}
	if uos, pres, okB := optionalCoercedBool(fields, "udp-over-stream"); pres && okB && uos {
		out["udp_over_stream"] = true
	}
	if rtt, pres, okB := optionalCoercedBool(fields, "reduce-rtt"); pres && okB && rtt {
		out["zero_rtt_handshake"] = true
	}
	if hb, err := optionalCoercedString(fields, "heartbeat-interval"); err == nil && hb != "" {
		if ms, e := strconv.Atoi(hb); e == nil && ms > 0 {
			out["heartbeat"] = fmt.Sprintf("%dms", ms)
		} else {
			out["heartbeat"] = normalizeDurationSeconds(hb)
		}
	}
	return nil
}

func convertClashAnyTLS(out, fields map[string]any, server string) error {
	password, err := optionalCoercedString(fields, "password")
	if err != nil || password == "" {
		return config.ErrRouteDocument
	}
	if _, hasPadding := fields["padding-scheme"]; hasPadding && fields["padding-scheme"] != nil {
		if _, ok := fields["padding-scheme"].(string); !ok {
			if list, okL := fields["padding-scheme"].([]any); !okL || !isStringList(list) {
				return config.ErrRouteDocument
			}
		}
	}
	tls, err := clashTLS(fields, server, "sni", "servername")
	if err != nil {
		return err
	}
	out["password"] = password
	out["tls"] = tls
	for clashKey, sbKey := range map[string]string{
		"idle-session-check-interval": "idle_session_check_interval",
		"idle-session-timeout":        "idle_session_timeout",
	} {
		if v, e := optionalCoercedString(fields, clashKey); e == nil && v != "" {
			out[sbKey] = normalizeDurationSeconds(v)
		}
	}
	if minIdle, e := optionalCoercedString(fields, "min-idle-session"); e == nil && minIdle != "" {
		if n, e2 := strconv.Atoi(minIdle); e2 == nil && n > 0 {
			out["min_idle_session"] = n
		}
	}
	return nil
}

func convertClashShadowTLS(out, fields map[string]any, server string) error {
	password, err := optionalCoercedString(fields, "password")
	if err != nil || password == "" {
		return config.ErrRouteDocument
	}
	ver := 3
	if vStr, err := optionalCoercedString(fields, "version"); err == nil && vStr != "" {
		v, e := strconv.Atoi(vStr)
		if e != nil || v < 1 || v > 3 {
			return config.ErrRouteDocument
		}
		ver = v
	}
	tls, err := clashTLS(fields, server, "host", "sni", "servername")
	if err != nil {
		return err
	}
	out["version"] = ver
	out["password"] = password
	out["tls"] = tls
	return nil
}

func convertClashSOCKS(out, fields map[string]any) error {
	if tlsEn, pres, okB := optionalCoercedBool(fields, "tls"); pres {
		if !okB {
			return config.ErrRouteDocument
		}
		if tlsEn {
			return config.ErrDocumentField
		}
	}
	user, err := optionalCoercedString(fields, "username")
	if err != nil {
		return err
	}
	pass, err := optionalCoercedString(fields, "password")
	if err != nil {
		return err
	}
	out["version"] = "5"
	if user != "" || pass != "" {
		out["username"] = user
		out["password"] = pass
	}
	return nil
}

func convertClashHTTP(out, fields map[string]any, server string) error {
	user, err := optionalCoercedString(fields, "username")
	if err != nil {
		return err
	}
	pass, err := optionalCoercedString(fields, "password")
	if err != nil {
		return err
	}
	if user != "" || pass != "" {
		out["username"] = user
		out["password"] = pass
	}
	if tlsEn, pres, okB := optionalCoercedBool(fields, "tls"); pres {
		if !okB {
			return config.ErrRouteDocument
		}
		if tlsEn {
			tls, err := clashTLS(fields, server, "sni", "servername")
			if err != nil {
				return err
			}
			out["tls"] = tls
		}
	}
	return nil
}

func normalizeDurationSeconds(s string) string {
	s = strings.TrimSpace(s)
	if _, err := strconv.Atoi(s); err == nil {
		return s + "s"
	}
	return s
}
