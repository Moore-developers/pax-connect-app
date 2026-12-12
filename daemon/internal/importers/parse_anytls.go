package importers

import (
	"net/url"
	"pax-connect/daemon/internal/config"
	"strings"
)

func parseAnyTLS(u *url.URL) (config.RouteConfig, error) {
	p, err := commonURI(u, "anytls")
	if err != nil {
		return p, err
	}
	q := u.Query()
	if t := strings.ToLower(strings.TrimSpace(q.Get("type"))); t != "" && t != "tcp" {
		return p, config.ErrDocumentField
	}
	p.Password = userPassword(u)
	p.Security = "tls"
	p.Transport = "tcp"
	applyTLS(&p, q)
	if q.Has("udp") {
		switch strings.ToLower(strings.TrimSpace(q.Get("udp"))) {
		case "0", "false":
			out, err := config.ParseDocument(config.DocumentForRoute(p))
			if err != nil {
				return p, err
			}
			out["network"] = "tcp"
			return routeFromObject(out)
		case "1", "true":
		default:
			return p, config.ErrDocumentField
		}
	}
	return p, nil
}
