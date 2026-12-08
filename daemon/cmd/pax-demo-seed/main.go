package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/controller"
	"pax-connect/daemon/internal/historystore"
)

type demoApp struct {
	id, name, path string
}

type demoTarget struct {
	domain, ip string
	port       uint16
	routeID    string
	routeName  string
	direction  string
	rule       string
	ruleSource string
	latencyMS  uint64
	up, down   uint64
}

func main() {
	dir := flag.String("dir", "/private/tmp/pax-demo-data", "isolated PAX_DATA_DIR for Debug App demo experience")
	connections := flag.Int("connections", 1200, "number of realistic connections to seed")
	flag.Parse()

	if !filepath.IsAbs(*dir) || *dir == "/" || *dir == os.Getenv("HOME") {
		fmt.Fprintf(os.Stderr, "refusing unsafe demo dir: %q\n", *dir)
		os.Exit(1)
	}
	started := time.Now()
	if err := os.RemoveAll(*dir); err != nil {
		fatalf("clean dir: %v", err)
	}
	if err := os.MkdirAll(filepath.Join(*dir, "history"), 0o700); err != nil {
		fatalf("mkdir: %v", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	owner := uint32(os.Geteuid())
	historyDir := filepath.Join(*dir, "history")

	journal, err := historystore.OpenJournal(historyDir, owner)
	if err != nil {
		fatalf("open journal: %v", err)
	}
	if err := seedJournal(ctx, journal, *connections); err != nil {
		_ = journal.Close()
		fatalf("seed journal: %v", err)
	}
	if err := journal.Close(); err != nil {
		fatalf("close journal: %v", err)
	}

	c := controller.New("demo", "demo")
	if err := c.ConfigureHistoryConsumers(controller.HistoryConsumerLogs, controller.HistoryConsumerTraffic); err != nil {
		fatalf("configure consumers: %v", err)
	}
	if err := c.ConfigureHistoryLogs(ctx, *dir, owner); err != nil {
		fatalf("configure logs: %v", err)
	}
	if err := c.ConfigureHistoryTraffic(ctx, *dir, owner); err != nil {
		fatalf("configure traffic: %v", err)
	}
	if err := seedSystemEvents(ctx, c); err != nil {
		fatalf("seed system events: %v", err)
	}

	// Wait for historyLogs to consume all seeded connections into logs.db & column projections.
	deadline := time.Now().Add(20 * time.Second)
	var total uint64
	for time.Now().Before(deadline) {
		page, err := c.QueryLogs(ctx, &pb.LogQuery{View: "activity", IncludeDns: true, Limit: 1})
		if err == nil {
			total = page.Total
			if int(page.Total) >= *connections {
				break
			}
		}
		time.Sleep(30 * time.Millisecond)
	}

	_ = c.CloseHistoryLogs(ctx)
	_ = c.CloseHistoryTraffic(ctx)

	fmt.Printf("pax-demo-seed: seeded %d activity records into %s in %s\n", total, *dir, time.Since(started).Round(time.Millisecond))
}

func seedJournal(ctx context.Context, j *historystore.Journal, count int) error {
	apps := []demoApp{
		{"com.apple.Safari", "Safari", "/Applications/Safari.app/Contents/MacOS/Safari"},
		{"com.todesktop.230313mzl4w4u92", "Cursor", "/Applications/Cursor.app/Contents/MacOS/Cursor"},
		{"com.anthropic.claudefordesktop", "Claude", "/Applications/Claude.app/Contents/MacOS/Claude"},
		{"com.google.Chrome", "Google Chrome", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"},
		{"com.tinyspeck.slackmacgap", "Slack", "/Applications/Slack.app/Contents/MacOS/Slack"},
		{"com.apple.Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"},
		{"com.spotify.client", "Spotify", "/Applications/Spotify.app/Contents/MacOS/Spotify"},
		{"", "", ""}, // unknown app coverage
	}
	targets := []demoTarget{
		{"api.anthropic.com", "160.79.104.10", 443, "pax-node-jp1", "Tokyo 01", "proxy", "domain_suffix=anthropic.com", "Pax 包：AI 服务", 42, 18_400, 192_000},
		{"api.openai.com", "104.18.7.192", 443, "pax-node-us1", "US West 01", "proxy", "domain_suffix=openai.com", "Pax 包：AI 服务", 138, 24_200, 310_000},
		{"github.com", "140.82.114.4", 443, "pax-node-jp1", "Tokyo 01", "proxy", "domain_suffix=github.com", "Pax 包：开发工具", 58, 64_000, 512_000},
		{"generativelanguage.googleapis.com", "142.250.190.10", 443, "pax-node-sg2", "Singapore 02", "proxy", "domain_suffix=googleapis.com", "Pax 包：AI 服务", 76, 31_000, 420_000},
		{"www.youtube.com", "142.250.72.206", 443, "pax-node-jp1", "Tokyo 01", "proxy", "domain_suffix=youtube.com", "Pax 包：流媒体", 65, 45_000, 2_850_000},
		{"cdn.jsdelivr.net", "104.16.86.20", 443, "pax-node-sg2", "Singapore 02", "proxy", "geosite=geolocation-!cn", "内核规则", 84, 8_200, 640_000},
		{"www.baidu.com", "180.101.50.242", 443, "direct", "直连", "direct", "geosite=cn", "Pax 包：国内直连", 14, 4_100, 96_000},
		{"api.bilibili.com", "119.3.65.177", 443, "direct", "直连", "direct", "domain_suffix=bilibili.com", "Pax 包：国内直连", 19, 12_800, 880_000},
		{"metrics.adtracker.example", "198.51.100.22", 443, "", "", "blocked", "domain_suffix=adtracker.example", "Pax 包：广告拦截", 0, 0, 0},
		{"telemetry.doubleclick.net", "198.51.100.88", 443, "", "", "blocked", "geosite=category-ads-all", "Pax 包：广告拦截", 0, 0, 0},
	}

	now := time.Now().UTC()
	const session = "demo-session"
	var seq uint64

	// Distribute across 30m (55%), 6h (25%), and 24h (20%) to cover all time-range filters.
	batch := make([]historystore.Observation, 0, 1024)
	flush := func(at time.Time) error {
		if len(batch) == 0 {
			return nil
		}
		err := j.Append(ctx, at, batch, historystore.Cursor{Session: session, Seq: seq})
		batch = batch[:0]
		return err
	}

	// Build oldest -> newest so hour files rotate cleanly in chronological order.
	for idx := count - 1; idx >= 0; idx-- {
		var age time.Duration
		switch {
		case idx < count*55/100:
			age = time.Duration(idx) * (28 * time.Minute) / time.Duration(max(1, count*55/100))
		case idx < count*80/100:
			age = 35*time.Minute + time.Duration(idx-count*55/100)*(5*time.Hour)/time.Duration(max(1, count*25/100))
		default:
			age = 6*time.Hour + time.Duration(idx-count*80/100)*(17*time.Hour)/time.Duration(max(1, count*20/100))
		}
		at := now.Add(-age)
		app := apps[idx%len(apps)]
		target := targets[idx%len(targets)]
		key := fmt.Sprintf("%s/1/%d", session, count-idx)

		// Scenario A: DNS query (every 10th flow)
		if idx%10 == 3 {
			failedDNS := idx%50 == 3
			dnsFact := &config.DNSFact{
				QueryType: "A",
				Result:    "NOERROR",
				Answers:   []string{target.ip},
			}
			if failedDNS {
				dnsFact.Result = "SERVFAIL"
				dnsFact.Answers = nil
			}
			closed := at.Add(22 * time.Millisecond)
			flow := config.FlowFact{
				Key: key, ApplicationID: app.id, Application: app.name, Process: app.path, ProcessStatus: "identified",
				Domain: target.domain, Port: 53, Transport: "udp",
				Purpose: "dns", Direction: "dns", RouteName: "Pax DNS", Phase: "dns",
				Rule: "protocol=dns", RuleSource: "Pax 包：DNS 接管",
				DNS: dnsFact, StartedAt: at, ClosedAt: &closed,
				ResponseKnown: true, ResponseMS: 18, EstablishmentState: "response_ready", EstablishmentMS: 18, Evidence: "dns_response",
			}
			if failedDNS {
				flow.EstablishmentState = "failed"
				flow.Failure = "dns_query_failed"
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: at, Kind: "started", Flow: &flow}); err != nil {
				return err
			}
			seq++
			kind, level, raw := "ready", "info", ""
			if failedDNS {
				kind, level, raw = "failed", "error", "dns: exchange " + target.domain + ": i/o timeout"
			}
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: at.Add(18 * time.Millisecond), Kind: kind, Level: level, Raw: raw, Code: flow.Failure, Flow: &flow}); err != nil {
				return err
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: closed, Kind: "closed", Flow: &flow}); err != nil {
				return err
			}
		} else if target.direction == "blocked" {
			// Scenario B: Rejected / adblock rule (warning/error coverage)
			closed := at.Add(2 * time.Millisecond)
			flow := config.FlowFact{
				Key: key, ApplicationID: app.id, Application: app.name, Process: app.path, ProcessStatus: "identified",
				Domain: target.domain, IP: target.ip, IPSource: "destination", Port: target.port, Transport: "tcp",
				Purpose: "access", Direction: "blocked", Rule: target.rule, RuleSource: target.ruleSource,
				StartedAt: at, ClosedAt: &closed, EstablishmentState: "failed", Failure: "rule_rejected",
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: at, Kind: "rejected", Level: "warn", Code: "rule_rejected", Flow: &flow}); err != nil {
				return err
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: closed, Kind: "closed", Flow: &flow}); err != nil {
				return err
			}
		} else if idx%17 == 0 {
			// Scenario C: Failed connection with scrubbed raw diagnostic line
			closed := at.Add(350 * time.Millisecond)
			flow := config.FlowFact{
				Key: key, ApplicationID: app.id, Application: app.name, Process: app.path, ProcessStatus: "identified",
				Domain: target.domain, IP: target.ip, IPSource: "destination", Port: target.port, Transport: "tcp",
				Purpose: "access", Direction: target.direction, RouteID: target.routeID, RouteName: target.routeName,
				Rule: target.rule, RuleSource: target.ruleSource,
				StartedAt: at, ClosedAt: &closed, EstablishmentState: "failed", Failure: "connection_timeout",
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: at, Kind: "started", Flow: &flow}); err != nil {
				return err
			}
			seq++
			raw := fmt.Sprintf("dial tcp %s:%d: i/o timeout via %s", target.ip, target.port, target.routeName)
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: closed, Kind: "failed", Level: "error", Code: "connection_timeout", Raw: raw, Flow: &flow}); err != nil {
				return err
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: closed, Kind: "closed", Flow: &flow}); err != nil {
				return err
			}
		} else {
			// Scenario D: Healthy proxy/direct connection with realistic latency & traffic bytes
			lat := target.latencyMS + uint64(idx%35)
			closed := at.Add(time.Duration(lat+250) * time.Millisecond)
			status := "identified"
			if app.id == "" {
				status = "not_found"
			}
			flow := config.FlowFact{
				Key: key, ApplicationID: app.id, Application: app.name, Process: app.path, ProcessStatus: status,
				Domain: target.domain, IP: target.ip, IPSource: "destination", Port: target.port, Transport: "tcp",
				Purpose: "access", Direction: target.direction, RouteID: target.routeID, RouteName: target.routeName,
				Rule: target.rule, RuleSource: target.ruleSource,
				StartedAt: at, ClosedAt: &closed,
				ResponseKnown: true, ResponseMS: lat, EstablishmentState: "ready", EstablishmentMS: lat, Evidence: "native_tracker",
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: at, Kind: "started", Flow: &flow}); err != nil {
				return err
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: at.Add(time.Duration(lat) * time.Millisecond), Kind: "ready", Flow: &flow}); err != nil {
				return err
			}
			seq++
			if err := appendObs(&batch, config.Observation{Session: session, Sequence: seq, At: closed, Kind: "closed", Upload: target.up + uint64(idx*13), Download: target.down + uint64(idx*97), Flow: &flow}); err != nil {
				return err
			}
		}

		if len(batch) >= 768 {
			if err := flush(at); err != nil {
				return err
			}
		}
	}
	return flush(now)
}

func appendObs(dst *[]historystore.Observation, o config.Observation) error {
	body, err := json.Marshal(o)
	if err != nil {
		return err
	}
	flowKey := ""
	if o.Flow != nil {
		flowKey = o.Flow.Key
	}
	*dst = append(*dst, historystore.Observation{
		Session: o.Session,
		Seq:     o.Sequence,
		AtMs:    o.At.UnixMilli(),
		Kind:    o.Kind,
		FlowKey: flowKey,
		Body:    body,
	})
	return nil
}

func seedSystemEvents(ctx context.Context, c *controller.Controller) error {
	now := time.Now().UTC()
	events := []config.HistoryEvent{
		{ID: "demo-sys-1", At: now.Add(-25 * time.Minute), Kind: "operation", Title: "已开启代理（Demo 全场景数据集）", Level: "info", Source: "pax-connect", OperationID: "demo-op-1"},
		{ID: "demo-sys-2", At: now.Add(-12 * time.Minute), Kind: "operation", Title: "已切换默认线路至 Tokyo 01", Level: "info", Source: "pax-connect", OperationID: "demo-op-2"},
		{ID: "demo-sys-3", At: now.Add(-4 * time.Minute), Kind: "diagnostic", Title: "内核诊断：上游线路握手延迟偏高", Level: "warning", Source: "sing-box", Raw: []string{"outbound/trojan[pax-node-us1]: tls handshake took 412ms"}},
	}
	for _, e := range events {
		if err := c.RecordEvent(ctx, e); err != nil {
			return err
		}
	}
	return nil
}

func fatalf(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "pax-demo-seed: "+format+"\n", args...)
	os.Exit(1)
}
