package importers

import (
	"errors"
	"net/url"
	"pax-connect/daemon/internal/config"
	"strings"
)

// normalizeLegacyShadowsocksURI converts legacy `ss://BASE64(method:password@host:port)[?plugin=...]`
// into standard SIP002 `ss://BASE64(method:password)@host:port[?...]` before url.Parse.
func normalizeLegacyShadowsocksURI(withoutFrag string) (string, error) {
	scheme, rest, ok := strings.Cut(withoutFrag, "://")
	if !ok {
		return withoutFrag, nil
	}
	mainPart, rawQuery, hasQuery := strings.Cut(rest, "?")
	mainPart = strings.TrimSuffix(mainPart, "/")
	if strings.Contains(mainPart, "@") {
		return withoutFrag, nil
	}
	decoded, err := decodeBase64(mainPart)
	if err != nil {
		return "", errors.New("invalid_base64")
	}
	decodedStr := strings.TrimSpace(string(decoded))
	atIdx := strings.LastIndexByte(decodedStr, '@')
	if atIdx <= 0 || atIdx == len(decodedStr)-1 {
		return "", config.ErrRouteDocument
	}
	creds := decodedStr[:atIdx]
	hostPort := decodedStr[atIdx+1:]
	method, pass, hasColon := strings.Cut(creds, ":")
	if !hasColon {
		return "", config.ErrRouteDocument
	}
	rebuilt := scheme + "://" + url.UserPassword(method, pass).String() + "@" + hostPort
	if hasQuery {
		rebuilt += "?" + rawQuery
	}
	return rebuilt, nil
}

func parseShadowsocks(u *url.URL) (config.RouteConfig, error) {
	p, err := commonURI(u, "shadowsocks")
	if err != nil {
		return p, err
	}
	if u.Port() == "" || (u.Path != "" && u.Path != "/") {
		return p, config.ErrRouteDocument
	}
	rawUser := u.User.Username()
	password, plain := u.User.Password()
	var method string
	if plain {
		method = rawUser
	} else {
		decoded, err := decodeBase64(rawUser)
		if err != nil {
			return p, err
		}
		var ok bool
		method, password, ok = strings.Cut(string(decoded), ":")
		if !ok {
			return p, config.ErrRouteDocument
		}
	}
	switch strings.ToLower(strings.TrimSpace(method)) {
	case "chacha20-poly1305":
		method = "chacha20-ietf-poly1305"
	case "xchacha20-poly1305":
		method = "xchacha20-ietf-poly1305"
	case "dummy":
		method = "none"
	default:
		method = strings.ToLower(strings.TrimSpace(method))
	}

	p.Method = method
	p.Password = password
	p.Transport = "tcp"
	p.Security = "none"

	q := u.Query()
	rawPlugin := strings.TrimSpace(q.Get("plugin"))
	uotVal := strings.ToLower(strings.TrimSpace(q.Get("uot")))
	uotEnabled := uotVal == "1" || uotVal == "true"
	if rawPlugin == "" && !uotEnabled {
		return p, nil
	}

	out, err := config.ParseDocument(config.DocumentForRoute(p))
	if err != nil {
		return p, err
	}
	if rawPlugin != "" {
		pluginName, pluginOpts, _ := strings.Cut(rawPlugin, ";")
		mapped, opts, pErr := normalizeSIP003Plugin(pluginName, pluginOpts)
		if pErr != nil {
			return p, pErr
		}
		out["plugin"] = mapped
		if opts != "" {
			out["plugin_opts"] = opts
		}
	}
	if uotEnabled {
		out["udp_over_tcp"] = map[string]any{"enabled": true}
	}
	return routeFromObject(out)
}
