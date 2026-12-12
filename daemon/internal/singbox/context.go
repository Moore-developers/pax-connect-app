package singbox

import (
	"context"
	"sync"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/adapter/certificate"
	"github.com/sagernet/sing-box/adapter/endpoint"
	"github.com/sagernet/sing-box/adapter/inbound"
	"github.com/sagernet/sing-box/adapter/outbound"
	boxservice "github.com/sagernet/sing-box/adapter/service"
	"github.com/sagernet/sing-box/dns"
	boxdns "github.com/sagernet/sing-box/dns"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"
)

var (
	registryOnce    sync.Once
	sharedInbounds  *inbound.Registry
	sharedOutbounds *outbound.Registry
	sharedEndpoints *endpoint.Registry
	sharedDNS       *dns.TransportRegistry
	sharedServices  *boxservice.Registry
	sharedCerts     *certificate.Registry

	coreRegistryOnce    sync.Once
	coreSharedInbounds  *inbound.Registry
	coreSharedOutbounds *outbound.Registry
	coreSharedEndpoints *endpoint.Registry
	coreSharedDNS       *dns.TransportRegistry
	coreSharedServices  *boxservice.Registry
	coreSharedCerts     *certificate.Registry
)

// runtimeContext attaches the immutable singleton sing-box registries to ctx without
// rebuilding 60+ protocol factories on every route validation or runtime probe.
func runtimeContext(ctx context.Context) context.Context {
	registryOnce.Do(func() {
		base := include.Context(context.Background())
		sharedInbounds = service.FromContext[adapter.InboundRegistry](base).(*inbound.Registry)
		sharedOutbounds = service.FromContext[adapter.OutboundRegistry](base).(*outbound.Registry)
		sharedEndpoints = service.FromContext[adapter.EndpointRegistry](base).(*endpoint.Registry)
		sharedDNS = service.FromContext[adapter.DNSTransportRegistry](base).(*boxdns.TransportRegistry)
		boxdns.RegisterTransport[option.RemoteHTTPSDNSServerOptions](sharedDNS, "https", newEncryptedPool)
		sharedServices = service.FromContext[adapter.ServiceRegistry](base).(*boxservice.Registry)
		sharedCerts = service.FromContext[adapter.CertificateProviderRegistry](base).(*certificate.Registry)
	})
	ctx = box.Context(ctx, sharedInbounds, sharedOutbounds, sharedEndpoints, sharedDNS, sharedServices, sharedCerts)
	return service.ContextWithDefaultRegistry(ctx)
}

func coreRegistryContext(ctx context.Context) context.Context {
	coreRegistryOnce.Do(func() {
		base := include.Context(context.Background())
		coreSharedInbounds = service.FromContext[adapter.InboundRegistry](base).(*inbound.Registry)
		coreSharedOutbounds = service.FromContext[adapter.OutboundRegistry](base).(*outbound.Registry)
		coreSharedEndpoints = service.FromContext[adapter.EndpointRegistry](base).(*endpoint.Registry)
		coreSharedDNS = service.FromContext[adapter.DNSTransportRegistry](base).(*boxdns.TransportRegistry)
		coreSharedServices = service.FromContext[adapter.ServiceRegistry](base).(*boxservice.Registry)
		coreSharedCerts = service.FromContext[adapter.CertificateProviderRegistry](base).(*certificate.Registry)
	})
	ctx = box.Context(ctx, coreSharedInbounds, coreSharedOutbounds, coreSharedEndpoints, coreSharedDNS, coreSharedServices, coreSharedCerts)
	return service.ContextWithDefaultRegistry(ctx)
}
