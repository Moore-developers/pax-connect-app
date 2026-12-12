package singbox

import (
	"context"
	"encoding/json"
	"reflect"
	"runtime"
	"sync"

	"github.com/sagernet/sing-box/common/mux"
	boxtls "github.com/sagernet/sing-box/common/tls"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing-box/transport/sip003"
	shadowsocks "github.com/sagernet/sing-shadowsocks2"
	"github.com/sagernet/sing/common/logger"
	"pax-connect/daemon/internal/config"
)

// ValidateRouteDocument uses the pinned kernel decoder without starting a kernel or touching network.
func ValidateRouteDocument(ctx context.Context, raw []byte) error {
	document, outbound, err := decodeRouteDocument(ctx, raw)
	if err != nil {
		return err
	}
	if vless, ok := outbound.Options.(*option.VLESSOutboundOptions); ok && vless.Transport != nil && vless.Transport.Type == "grpc" {
		return validateRouteOptions(ctx, document, outbound, nil)
	}
	return nil
}

// ValidateImportedRouteDocument also checks the fields admitted by the root core.
func ValidateImportedRouteDocument(ctx context.Context, raw []byte) error {
	document, outbound, err := decodeRouteDocument(ctx, raw)
	if err != nil {
		return err
	}
	return validateRouteOptions(ctx, document, outbound, nil)
}

// ValidateImportedRouteBatch validates N route documents concurrently across CPU cores,
// sharing the singleton sing-box registry and memoizing identical TLS configuration checks.
func ValidateImportedRouteBatch(ctx context.Context, rawDocs [][]byte) []error {
	n := len(rawDocs)
	results := make([]error, n)
	if n == 0 {
		return results
	}
	rctx := runtimeContext(ctx)
	tlsCache := &sync.Map{}

	if n < 8 {
		for i, raw := range rawDocs {
			if ctx.Err() != nil {
				results[i] = ctx.Err()
				continue
			}
			if len(raw) == 0 {
				continue
			}
			doc, out, err := decodeRouteDocumentWithRegistry(rctx, raw)
			if err != nil {
				results[i] = err
			} else {
				results[i] = validateRouteOptions(rctx, doc, out, tlsCache)
			}
		}
		return results
	}

	workers := min(max(runtime.GOMAXPROCS(0), 2), (n+7)/8)
	var nextIdx uint64
	var mu sync.Mutex
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		go func() {
			defer wg.Done()
			for {
				mu.Lock()
				idx := int(nextIdx)
				if idx >= n {
					mu.Unlock()
					return
				}
				nextIdx++
				mu.Unlock()

				if ctx.Err() != nil {
					results[idx] = ctx.Err()
					continue
				}
				raw := rawDocs[idx]
				if len(raw) == 0 {
					continue
				}
				doc, out, err := decodeRouteDocumentWithRegistry(rctx, raw)
				if err != nil {
					results[idx] = err
				} else {
					results[idx] = validateRouteOptions(rctx, doc, out, tlsCache)
				}
			}
		}()
	}
	wg.Wait()
	return results
}

func allowedShadowsocksCipher(method string) bool {
	switch method {
	case "none",
		"aes-128-gcm", "aes-192-gcm", "aes-256-gcm",
		"chacha20-ietf-poly1305", "xchacha20-ietf-poly1305",
		"2022-blake3-aes-128-gcm", "2022-blake3-aes-256-gcm", "2022-blake3-chacha20-poly1305":
		return true
	default:
		return false
	}
}

func validateRouteOptions(ctx context.Context, document map[string]any, outbound option.Outbound, tlsCache *sync.Map) error {
	typed := reflect.ValueOf(outbound)
	if !coreExactKeys(document, typed) || !coreAllowedValue(typed) {
		return config.ErrDocumentField
	}
	if anyTLS, ok := outbound.Options.(*option.AnyTLSOutboundOptions); ok && anyTLS.TCPFastOpen {
		return config.ErrDocumentField
	}
	var multiplex *option.OutboundMultiplexOptions
	switch options := outbound.Options.(type) {
	case *option.VLESSOutboundOptions:
		multiplex = options.Multiplex
	case *option.VMessOutboundOptions:
		multiplex = options.Multiplex
	case *option.TrojanOutboundOptions:
		multiplex = options.Multiplex
	case *option.ShadowsocksOutboundOptions:
		if !allowedShadowsocksCipher(options.Method) {
			return config.ErrDocumentField
		}
		if options.Plugin != "" {
			if options.Plugin != "obfs-local" && options.Plugin != "v2ray-plugin" {
				return config.ErrDocumentField
			}
			if _, err := sip003.ParsePluginOptions(options.PluginOptions); err != nil {
				return config.ErrRouteDocument
			}
		}
		if options.UDPOverTCP == nil || !options.UDPOverTCP.Enabled {
			multiplex = options.Multiplex
		}
	}
	if multiplex != nil && multiplex.Enabled {
		client, err := mux.NewClientWithOptions(nil, logger.NOP(), *multiplex)
		if err != nil {
			return config.ErrDocumentField
		}
		_ = client.Close()
	}
	if withTLS, ok := outbound.Options.(option.OutboundTLSOptionsWrapper); ok {
		if settings := withTLS.TakeOutboundTLSOptions(); settings != nil && settings.Enabled {
			server, _ := document["server"].(string)
			if tlsCache != nil {
				keySettings := *settings
				if keySettings.ServerName != "" || server != "" {
					keySettings.ServerName = "sni.example"
				}
				keyBytes, keyErr := json.Marshal(keySettings)
				if keyErr == nil {
					cacheKey := string(keyBytes)
					if cached, hit := tlsCache.Load(cacheKey); hit {
						if cached == nil {
							return nil
						}
						return cached.(error)
					}
					_, err := boxtls.NewClient(ctx, logger.NOP(), "sni.example", *settings)
					var outcome error
					if err != nil {
						outcome = config.ErrDocumentField
					}
					tlsCache.Store(cacheKey, outcome)
					return outcome
				}
			}
			if _, err := boxtls.NewClient(ctx, logger.NOP(), server, *settings); err != nil {
				return config.ErrDocumentField
			}
		}
	}
	return nil
}

func decodeRouteDocument(ctx context.Context, raw []byte) (map[string]any, option.Outbound, error) {
	return decodeRouteDocumentWithRegistry(runtimeContext(ctx), raw)
}

func decodeRouteDocumentWithRegistry(rctx context.Context, raw []byte) (map[string]any, option.Outbound, error) {
	var outbound option.Outbound
	document, err := config.ParseDocument(raw)
	if err != nil {
		return nil, outbound, err
	}
	if err := outbound.UnmarshalJSONContext(rctx, raw); err != nil {
		return nil, outbound, config.ErrDocumentField
	}
	if fields, ok := outbound.Options.(*option.ShadowsocksOutboundOptions); ok {
		if !allowedShadowsocksCipher(fields.Method) {
			return nil, outbound, config.ErrDocumentField
		}
		if _, err := shadowsocks.CreateMethod(rctx, fields.Method, shadowsocks.MethodOptions{Password: fields.Password}); err != nil {
			return nil, outbound, config.ErrRouteDocument
		}
	}
	return document, outbound, nil
}

func documentOutbound(p config.RouteConfig, tag string) (map[string]any, error) {
	var object map[string]any
	if json.Unmarshal(p.Document, &object) != nil {
		return nil, ErrConfig
	}
	object["tag"] = tag
	object["domain_resolver"] = map[string]any{"server": "dns-local"}
	if typ, _ := object["type"].(string); typ == "anytls" {
		if _, ok := object["min_idle_session"]; !ok {
			object["min_idle_session"] = 2
		}
		if _, ok := object["idle_session_check_interval"]; !ok {
			object["idle_session_check_interval"] = "30s"
		}
		if _, ok := object["idle_session_timeout"]; !ok {
			object["idle_session_timeout"] = "30s"
		}
	}
	if transport, ok := object["transport"].(map[string]any); ok {
		switch typ, _ := transport["type"].(string); typ {
		case "grpc":
			if _, ok := transport["idle_timeout"]; !ok {
				transport["idle_timeout"] = "15s"
			}
			if _, ok := transport["ping_timeout"]; !ok {
				transport["ping_timeout"] = "15s"
			}
			if _, ok := transport["permit_without_stream"]; !ok {
				transport["permit_without_stream"] = true
			}
		case "http":
			if _, ok := transport["idle_timeout"]; !ok {
				transport["idle_timeout"] = "15s"
			}
			if _, ok := transport["ping_timeout"]; !ok {
				transport["ping_timeout"] = "15s"
			}
		}
	}
	if tls, ok := object["tls"].(map[string]any); ok {
		tls["insecure"] = p.Security == "tls" && p.TLSResolved.Mode == config.TLSSkip
	}
	return object, nil
}
