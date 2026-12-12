package controller

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func build1000MixedClashYAML() string {
	var b strings.Builder
	b.Grow(240 * 1024)
	b.WriteString("proxies:\n")
	for i := 0; i < 1000; i++ {
		switch i % 5 {
		case 0:
			fmt.Fprintf(&b, "  - {name: \"HK-VLESS-%04d\", type: vless, server: hk%d.example.test, port: 443, uuid: 11111111-1111-4111-8111-111111111111, tls: true, servername: www.microsoft.com, flow: xtls-rprx-vision, client-fingerprint: chrome, reality-opts: {public-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA, short-id: 0012}}\n", i, i)
		case 1:
			fmt.Fprintf(&b, "  - {name: \"JP-Trojan-%04d\", type: trojan, server: jp%d.example.test, port: 443, password: pw-%d, sni: jp%d.example.test, network: ws, ws-opts: {path: /ws, headers: {Host: cdn.example.test}}}\n", i, i, i, i)
		case 2:
			fmt.Fprintf(&b, "  - {name: \"SG-HY2-%04d\", type: hysteria2, server: sg%d.example.test, port: 8443, ports: 20000-30000, password: hy-%d, sni: sg%d.example.test, up: \"100 Mbps\", down: \"500 Mbps\"}\n", i, i, i, i)
		case 3:
			fmt.Fprintf(&b, "  - {name: \"US-TUIC-%04d\", type: tuic, server: us%d.example.test, port: 443, uuid: 11111111-1111-4111-8111-111111111111, password: tu-%d, congestion-controller: bbr, udp-relay-mode: native}\n", i, i, i)
		case 4:
			fmt.Fprintf(&b, "  - {name: \"TW-VMess-%04d\", type: vmess, server: tw%d.example.test, port: 443, uuid: 11111111-1111-4111-8111-111111111111, alterId: 0, cipher: auto, tls: true, servername: tw%d.example.test}\n", i, i, i)
		}
	}
	return b.String()
}

func build1000MixedShareLinks() string {
	var b strings.Builder
	b.Grow(180 * 1024)
	for i := 0; i < 1000; i++ {
		switch i % 4 {
		case 0:
			fmt.Fprintf(&b, "vless://11111111-1111-4111-8111-111111111111@hk%d.example.test:443?security=reality&sni=www.microsoft.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=0012&flow=xtls-rprx-vision&spx=%%2F#HK-%04d\n", i, i)
		case 1:
			fmt.Fprintf(&b, "trojan://pw-%d@jp%d.example.test:443?type=ws&security=tls&host=cdn.example.test&path=%%2Fws#JP-%04d\n", i, i, i)
		case 2:
			fmt.Fprintf(&b, "hy2://hy-%d@sg%d.example.test:8443?sni=sg%d.example.test&mport=20000-30000&upmbps=100&downmbps=500#SG-%04d\n", i, i, i, i)
		case 3:
			fmt.Fprintf(&b, "tuic://11111111-1111-4111-8111-111111111111:tu-%d@us%d.example.test:443?congestion_control=bbr&udp_relay_mode=native&alpn=h3#US-%04d\n", i, i, i)
		}
	}
	return b.String()
}

func awaitBenchOp(b *testing.B, results <-chan *pb.OperationResult, id string) {
	b.Helper()
	for {
		res := <-results
		if res.OperationId == id {
			if !res.Ok {
				b.Fatalf("operation %s failed: %v", id, res)
			}
			return
		}
	}
}

func runImport1000Benchmark(b *testing.B, payload string, diskStores bool) {
	ctx := context.Background()
	var totalElapsed time.Duration
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		b.StopTimer()
		lifeCtx, cancel := context.WithCancel(context.Background())
		c := New("bench", "")
		if diskStores {
			dir, err := filepath.EvalSymlinks(b.TempDir())
			if err != nil {
				b.Fatal(err)
			}
			if err := os.Chmod(dir, 0o700); err != nil {
				b.Fatal(err)
			}
			uid := uint32(os.Getuid())
			c.ConfigureTLS(config.NewTLSPolicyStore(filepath.Join(dir, "tls-policies.json"), uid))
			c.ConfigureCatalog(config.NewCatalogStore(filepath.Join(dir, "routes.json"), uid))
		} else {
			c.ConfigureCatalog(&memoryCatalog{catalog: config.NewCatalog(), exists: true})
		}
		c.ConfigureOperations(lifeCtx, func() (config.DebugProfile, error) {
			return config.DebugProfile{}, config.ErrProfileUnavailable
		})
		fetcher := &fakeFetcher{}
		fetcher.set(payload, nil)
		c.ConfigureSubscriptions(fetcher)
		results, stop := operationSink(c)
		b.StartTimer()

		started := time.Now()
		preview, err := c.PreviewRoutes(ctx, &pb.PreviewRoutesRequest{
			Source:         subURL,
			IsSubscription: true,
			SourceName:     "Bench1000",
		})
		if err != nil || len(preview.Items) != 1000 {
			b.Fatalf("preview failed: err=%v count=%d", err, len(preview.Items))
		}
		ack, err := c.ConfirmImportRoutes(ctx, &pb.ConfirmImportRoutesRequest{
			Token:                   preview.Token,
			ExpectedCatalogRevision: preview.CatalogRevision,
			Automatic:               true,
		})
		if err != nil {
			b.Fatalf("confirm failed: %v", err)
		}
		awaitBenchOp(b, results, ack.OperationId)
		totalElapsed += time.Since(started)

		b.StopTimer()
		stop()
		cancel()
		b.StartTimer()
	}
	b.ReportMetric(float64(totalElapsed.Microseconds())/1000.0/float64(b.N), "ms/1000-routes")
}

func BenchmarkImport1000ShareLinksEngine(b *testing.B) {
	runImport1000Benchmark(b, build1000MixedShareLinks(), false)
}

func BenchmarkImport1000MixedClashYAMLEngine(b *testing.B) {
	runImport1000Benchmark(b, build1000MixedClashYAML(), false)
}

func BenchmarkImport1000MixedRoutesWithDiskFsync(b *testing.B) {
	runImport1000Benchmark(b, build1000MixedShareLinks(), true)
}
