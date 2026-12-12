package importers

import (
	"errors"
	"net/url"
	"pax-connect/daemon/internal/config"
	"strings"
)

func parseHY2(u *url.URL) (config.RouteConfig, error) {
	p, err := commonURI(u, "hysteria2")
	if err != nil {
		return p, err
	}
	q := u.Query()
	p.Password = userPassword(u)
	if p.Password == "" {
		p.Password = q.Get("auth")
	}
	p.Transport = "quic"
	p.Security = "tls"
	applyTLS(&p, q)

	obfs := strings.ToLower(strings.TrimSpace(q.Get("obfs")))
	if obfs != "" && obfs != "none" && obfs != "salamander" {
		return p, errors.New("unsupported_field")
	}
	if obfs == "salamander" {
		p.ObfsPassword = q.Get("obfs-password")
		if p.ObfsPassword == "" {
			return p, config.ErrRouteDocument
		}
	} else if obfs == "" {
		p.ObfsPassword = q.Get("obfs-password")
	}

	mport := strings.TrimSpace(q.Get("mport"))
	if mport == "" {
		mport = strings.TrimSpace(q.Get("ports"))
	}
	upStr := firstNonEmpty(q.Get("upmbps"), q.Get("up"))
	downStr := firstNonEmpty(q.Get("downmbps"), q.Get("down"))
	if mport == "" && upStr == "" && downStr == "" {
		return p, nil
	}

	out, err := config.ParseDocument(config.DocumentForRoute(p))
	if err != nil {
		return p, err
	}
	if mport != "" {
		ranges, rErr := parseClashPortRanges(mport)
		if rErr != nil || len(ranges) == 0 {
			return p, config.ErrRouteDocument
		}
		out["server_ports"] = ranges
	}
	if upStr != "" {
		if up, ok := parseClashBandwidthMbps(upStr); !ok {
			return p, config.ErrRouteDocument
		} else if up > 0 {
			out["up_mbps"] = up
		}
	}
	if downStr != "" {
		if down, ok := parseClashBandwidthMbps(downStr); !ok {
			return p, config.ErrRouteDocument
		} else if down > 0 {
			out["down_mbps"] = down
		}
	}
	return routeFromObject(out)
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if s := strings.TrimSpace(v); s != "" {
			return s
		}
	}
	return ""
}
