package singbox

import (
	"context"
	"github.com/sagernet/sing-box/adapter"
	M "github.com/sagernet/sing/common/metadata"
	"net"
	"net/http"
	"time"
)

// A transport belongs to one frozen measurement task. HTTP/2 + keep-alive reuse
// avoids repeating TCP/TLS handshakes across consecutive steady-state samples;
// callers close idle connections before returning so transports never cross routes.
func measurementHTTPTransport(outbound adapter.Outbound) *http.Transport {
	return &http.Transport{
		Proxy:                 nil,
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          32,
		MaxIdleConnsPerHost:   4,
		IdleConnTimeout:       30 * time.Second,
		TLSHandshakeTimeout:   4 * time.Second,
		ResponseHeaderTimeout: 4 * time.Second,
		DialContext: func(ctx context.Context, kind, address string) (net.Conn, error) {
			connection, err := outbound.DialContext(ctx, kind, M.ParseSocksaddr(address))
			if err != nil {
				return nil, nodeMeasurementFailure(err)
			}
			return connection, nil
		},
	}
}
