package importers

import (
	"errors"
	"net/url"
	"pax-connect/daemon/internal/config"
	"strings"
)

func parseTrojan(u *url.URL) (config.RouteConfig, error) {
	p, err := commonURI(u, "trojan")
	if err != nil {
		return p, err
	}
	q := u.Query()
	rawType := strings.ToLower(strings.TrimSpace(q.Get("type")))
	switch rawType {
	case "", "tcp", "raw":
		p.Transport = "tcp"
	case "ws", "websocket":
		p.Transport = "ws"
	case "httpupgrade":
		p.Transport = "httpupgrade"
	case "grpc":
		p.Transport = "grpc"
	case "http", "h2":
		p.Transport = "http"
	case "quic":
		p.Transport = "quic"
	case "xhttp", "splithttp":
		return p, errors.New("unsupported_transport_xhttp")
	default:
		return p, config.ErrDocumentField
	}

	sec := strings.ToLower(strings.TrimSpace(q.Get("security")))
	switch sec {
	case "", "tls", "xtls":
		p.Security = "tls"
	case "reality":
		p.Security = "reality"
	default:
		return p, config.ErrDocumentField
	}

	p.Password = userPassword(u)
	applyTLS(&p, q)
	if p.Security == "reality" {
		p.RealityPublicKey = q.Get("pbk")
		p.RealityShortID = q.Get("sid")
		if p.Fingerprint == "" {
			p.Fingerprint = "chrome"
		}
	}

	if p.Transport == "grpc" {
		out, err := config.ParseDocument(config.DocumentForRoute(p))
		if err != nil {
			return p, err
		}
		serviceName := q.Get("serviceName")
		if serviceName == "" {
			serviceName = strings.TrimPrefix(q.Get("path"), "/")
		}
		out["transport"] = map[string]any{"type": "grpc", "service_name": serviceName}
		return routeFromObject(out)
	}

	p.WSHost = q.Get("host")
	p.WSPath = q.Get("path")
	if p.WSPath == "" {
		p.WSPath = "/"
	}
	if q.Get("sni") == "" && q.Get("peer") == "" && p.WSHost != "" && (p.Transport == "ws" || p.Transport == "httpupgrade" || p.Transport == "http") {
		p.ServerName = p.WSHost
	}

	needsDoc := p.Security == "reality" || p.Transport == "http" || p.Transport == "quic" ||
		(p.Transport == "ws" && strings.Contains(p.WSPath, "ed="))
	if !needsDoc {
		return p, nil
	}
	out, err := config.ParseDocument(config.DocumentForRoute(p))
	if err != nil {
		return p, err
	}
	switch p.Transport {
	case "http":
		tr := map[string]any{"type": "http", "path": p.WSPath}
		if p.WSHost != "" {
			tr["host"] = []string{p.WSHost}
		}
		out["transport"] = tr
	case "quic":
		out["transport"] = map[string]any{"type": "quic"}
	case "ws":
		if tr, ok := out["transport"].(map[string]any); ok {
			if p.WSHost == "" {
				delete(tr, "headers")
			}
			extractWSEarlyDataFromPath(tr, p.WSPath)
		}
	}
	return routeFromObject(out)
}
