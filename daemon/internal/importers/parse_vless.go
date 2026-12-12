package importers

import (
	"errors"
	"net/url"
	"strings"
	"unicode/utf8"

	"pax-connect/daemon/internal/config"
)

func parseVLESS(u *url.URL) (config.RouteConfig, error) {
	p, err := commonURI(u, "vless")
	if err != nil {
		return p, err
	}
	q := u.Query()
	rawType := strings.ToLower(strings.TrimSpace(q.Get("type")))
	switch rawType {
	case "", "tcp", "raw":
		p.Transport = "tcp"
	case "h2", "http":
		p.Transport = "http"
	case "ws", "websocket":
		p.Transport = "ws"
	case "httpupgrade":
		p.Transport = "httpupgrade"
	case "grpc":
		p.Transport = "grpc"
	case "quic":
		p.Transport = "quic"
	case "xhttp", "splithttp":
		return p, errors.New("unsupported_transport_xhttp")
	default:
		return p, errors.New("unsupported_transport")
	}

	mode := q.Get("mode")
	if p.Transport == "grpc" {
		if (q.Has("mode") && mode != "gun") || (u.Path != "" && u.Path != "/") ||
			q.Get("authority") != "" || q.Get("host") != "" || q.Get("path") != "" {
			return p, config.ErrDocumentField
		}
	} else if mode != "" {
		if (p.Transport != "ws" && p.Transport != "httpupgrade") || (mode != "multi" && mode != "gun") {
			return p, config.ErrDocumentField
		}
	}

	if enc := q.Get("encryption"); enc != "" && enc != "none" {
		return p, config.ErrDocumentField
	}
	headerType := strings.ToLower(strings.TrimSpace(q.Get("headerType")))
	if headerType != "" && headerType != "none" && !(headerType == "http" && p.Transport == "tcp") {
		return p, config.ErrDocumentField
	}

	p.UUID = u.User.Username()
	p.Security = strings.ToLower(strings.TrimSpace(q.Get("security")))
	switch p.Security {
	case "", "none":
		p.Security = "none"
	case "tls", "xtls":
		p.Security = "tls"
	case "reality":
	default:
		return p, config.ErrDocumentField
	}
	if p.Transport == "quic" && p.Security == "none" {
		p.Security = "tls"
	}

	applyTLS(&p, q)
	p.Flow = q.Get("flow")
	p.RealityPublicKey = q.Get("pbk")
	p.RealityShortID = q.Get("sid")
	if p.Security == "reality" && p.Fingerprint == "" {
		p.Fingerprint = "chrome"
	}

	if p.Transport == "grpc" {
		serviceName := q.Get("serviceName")
		if !utf8.ValidString(serviceName) {
			return p, config.ErrRouteDocument
		}
		out, err := config.ParseDocument(config.DocumentForRoute(p))
		if err != nil {
			return p, err
		}
		out["transport"] = map[string]any{"type": "grpc", "service_name": serviceName}
		return routeFromObject(out)
	}

	p.WSPath = q.Get("path")
	if p.WSPath == "" {
		p.WSPath = "/"
	}
	p.WSHost = q.Get("host")
	if p.Security != "none" && q.Get("sni") == "" && q.Get("peer") == "" && p.WSHost != "" && (p.Transport == "ws" || p.Transport == "http" || p.Transport == "httpupgrade") {
		p.ServerName = p.WSHost
	}

	pktEnc := strings.ToLower(strings.TrimSpace(q.Get("packetEncoding")))
	if pktEnc != "" && pktEnc != "none" && pktEnc != "xudp" && pktEnc != "packet" && pktEnc != "packetaddr" {
		return p, config.ErrDocumentField
	}

	needsDoc := p.Transport == "http" || p.Transport == "quic" || headerType == "http" ||
		(pktEnc != "" && pktEnc != "none") || (p.Transport == "ws" && strings.Contains(p.WSPath, "ed="))
	if !needsDoc {
		return p, nil
	}

	out, err := config.ParseDocument(config.DocumentForRoute(p))
	if err != nil {
		return p, err
	}
	switch {
	case p.Transport == "http" || headerType == "http":
		tr := map[string]any{"type": "http", "path": p.WSPath}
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
	switch pktEnc {
	case "xudp":
		out["packet_encoding"] = "xudp"
	case "packet", "packetaddr":
		out["packet_encoding"] = "packetaddr"
	}
	return routeFromObject(out)
}
