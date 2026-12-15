package controller

import (
	"context"
	"errors"
	"sort"
	"strconv"
	"time"

	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/siteicon"
	"pax-connect/daemon/internal/stats"
)

func (c *Controller) trafficRead(ctx context.Context, q *pb.TrafficQuery) (*historyRead, string, error) {
	if (!validDimension(q.Dimension) && q.Dimension != "system" && q.Dimension != "network") || len(q.Search) > 200 || q.Direction != "" && q.Direction != "all" && q.Direction != "direct" && q.Direction != "proxy" {
		return nil, "", errors.New("invalid_filter")
	}
	if q.GroupApplications && q.Dimension != "application" {
		return nil, "", errors.New("invalid_filter")
	}
	if q.Cursor != "" && q.ReadToken == "" {
		return nil, "", errors.New("history_cursor_expired")
	}

	if q.Window == "hour" || q.Window == "day" {
		return c.periodTrafficRead(ctx, q)
	}
	if q.Window == "today" || q.Window == "yesterday" || q.Window == "week" || q.Window == "month" {
		return c.aggregateTrafficRead(ctx, q)
	}
	if q.Window != "" && q.Window != "minute" || (!validDimension(q.Dimension) && q.Dimension != "system") || len(q.Search) > 200 || q.Direction != "" && q.Direction != "all" && q.Direction != "proxy" && q.Direction != "direct" {
		return nil, "", errors.New("invalid_filter")
	}
	sig := querySignature([]string{q.Dimension, q.Direction, q.Window, q.Search, strconv.FormatBool(q.GroupApplications)})
	if q.ReadToken != "" {
		r, e := c.readTokens.read(q.ReadToken, "traffic", sig)
		return r, q.ReadToken, e
	}
	if q.Cursor != "" {
		return nil, "", errors.New("history_cursor_expired")
	}
	live := c.liveView.Load()
	if live == nil {
		return nil, "", errors.New("history_unavailable")
	}
	at := time.Now().UTC().Truncate(5 * time.Second)
	from := at.Add(-time.Minute)
	r := &historyRead{at: at, from: from, kind: "traffic", signature: sig, dimension: q.Dimension, groupApplications: q.GroupApplications, window: q.Window, meta: c.publishedTrafficMeta(), flows: map[string][]*pb.FlowRecord{}}
	var values []stats.FlowWindow
	points := map[int64]*pb.TrafficPoint{}
	windows := map[string][liveWindowPoints]livePoint{}
	for _, v := range live.Flows(at) {
		if err := ctx.Err(); err != nil {
			return nil, "", err
		}
		f := v.Fact
		c.mapHistoryRoute(&f)
		identifyHistoryApplicationContext(ctx, &f)
		if f.StartedAt.After(at) || f.ClosedAt != nil && !f.ClosedAt.After(from) {
			continue
		}
		w := stats.FlowWindow{Fact: f}
		for i, p := range v.Window {
			end := from.Add(time.Duration(i+1) * 5 * time.Second)
			w.Upload += p.Upload
			w.Download += p.Download
			if p.Upload+p.Download > 0 {
				w.LastTransfer = end
			}
		}
		values = append(values, w)
		windows[f.Key] = v.Window
	}
	if err := c.projectTrafficRead(ctx, r, q, values); err != nil {
		return nil, "", err
	}
	for _, row := range r.rows {
		if q.Dimension == "application" && row.SourceKind == "tool" {
			continue
		}
		for _, flow := range r.flows[row.Id] {
			for i, p := range windows[flow.Key] {
				at := from.Add(time.Duration(i) * 5 * time.Second)
				point := points[at.Unix()]
				if point == nil {
					point = &pb.TrafficPoint{At: timestamppb.New(at), Seconds: 5}
					points[at.Unix()] = point
				}
				point.Upload += p.Upload
				point.Download += p.Download
			}
		}
	}

	for t := from; t.Before(at); t = t.Add(5 * time.Second) {
		p := points[t.Unix()]
		if p == nil {
			p = &pb.TrafficPoint{At: timestamppb.New(t), Seconds: 5}
		}
		r.trend = append(r.trend, p)
	}
	token, err := c.readTokens.save(r)
	return r, token, err
}

// QueryTraffic returns complete frozen aggregates and a bounded ranked page.
func (c *Controller) QueryTraffic(ctx context.Context, q *pb.TrafficQuery) (*pb.TrafficPage, error) {
	if _, hasDeadline := ctx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
	}
	if err := c.waitTrafficReady(ctx); err != nil {
		return nil, historyError(err)
	}
	if err := c.waitLogsReady(ctx); err != nil {
		return nil, historyError(err)
	}
	// Fresh cursorless queries retry up to 2 times if a concurrent rolling retention prune
	// revokes an in-flight snapshot mid-query; paginated cursor queries stay strictly fail-fast.
	maxAttempts := 1
	if q.ReadToken == "" && q.Cursor == "" {
		maxAttempts = 3
	}
	var out *pb.TrafficPage
	var err error
	for attempt := 0; attempt < maxAttempts; attempt++ {
		if cached, hit, cerr := c.queryTrafficFromCube(ctx, q); hit {
			if cerr == nil {
				if e := c.readTokens.ensureLive(ctx, cached.ReadToken); e == nil {
					c.prefetchTrafficPageIcons(cached)
					return cached, nil
				}
			}
			// Stale/evicted cube token: fall through to a fresh read instead of failing a cursorless query.
		}
		out = &pb.TrafficPage{}
		err = func() error {
			r, token, e := c.trafficRead(ctx, q)
			if e != nil {
				return e
			}
			start, end, e := historyBoundPage(q.Cursor, len(r.rows), int(q.Limit), 100, r.signature)
			if e != nil {
				return e
			}
			items := make([]*pb.TrafficRow, 0, end-start)
			for _, row := range r.rows[start:end] {
				item, err := r.columnTrafficOutputRow(ctx, row)
				if err != nil {
					return err
				}
				items = append(items, item)
			}
			unknown, err := r.columnTrafficOutputRow(ctx, r.unknown)
			if err != nil {
				return err
			}
			dns, err := r.columnTrafficOutputRow(ctx, r.dns)
			if err != nil {
				return err
			}
			out = &pb.TrafficPage{UnknownSource: unknown, DnsSummary: dns, Items: items, ReadToken: token, NextCursor: historyBoundNext(end, len(r.rows), r.signature), AsOf: timestamppb.New(r.at), From: timestamppb.New(r.from), Upload: r.upload, Download: r.download, Connections: r.connections, SystemUpload: r.systemUpload, SystemDownload: r.systemDownload, OtherProcessUpload: r.otherProcessUpload, OtherProcessDownload: r.otherProcessDownload, OtherProcessConnections: r.otherProcessConnections, Trend: r.trend, History: aggregateHistoryState(r), Window: r.window, TotalRows: uint64(len(r.rows))}
			c.publishTrafficCubeWindow(q, r, items, unknown, dns)
			return nil
		}()
		if err != nil {
			if attempt+1 < maxAttempts && err.Error() == "history_cursor_expired" {
				continue
			}
			return nil, historyError(err)
		}
		if q.ReadToken != "" {
			if err := c.ensureTrafficListToken(ctx, q.ReadToken); err != nil {
				return nil, historyError(err)
			}
		}
		if err := c.readTokens.ensureLive(ctx, out.ReadToken); err != nil {
			if attempt+1 < maxAttempts && err.Error() == "history_cursor_expired" {
				continue
			}
			return nil, historyError(err)
		}
		break
	}
	c.prefetchTrafficPageIcons(out)
	c.maybeRefreshTrafficWarmAsync(q)
	return out, nil
}

func (c *Controller) prefetchTrafficPageIcons(page *pb.TrafficPage) {
	icons := c.iconStore()
	if icons == nil || page == nil || len(page.Items) == 0 {
		return
	}
	seen := make(map[string]struct{}, 12)
	var hosts []string
	for _, item := range page.Items {
		if item == nil || item.GetKind() != "domain" {
			continue
		}
		if name := item.GetName(); name != "" {
			canonical, err := siteicon.CanonicalHost(name)
			if err != nil {
				continue
			}
			if _, dup := seen[canonical]; dup {
				continue
			}
			seen[canonical] = struct{}{}
			hosts = append(hosts, canonical)
			if len(hosts) >= 12 {
				break
			}
		}
	}
	if len(hosts) == 0 {
		return
	}
	c.mu.Lock()
	gen := c.current.GetHistory().GetLogDeletionGeneration()
	c.mu.Unlock()
	icons.Prefetch(hosts, gen)
}

// Direct maintenance calls and the owner observer share the same generation
// contract. Recheck the committed metadata before every list page so a clear or
// retention prune cannot leave a list cursor alive merely because no publisher
// wake was delivered.
func (c *Controller) ensureTrafficListToken(ctx context.Context, token string) error {
	c.readTokens.mu.Lock()
	r := c.readTokens.reads[token]
	c.readTokens.mu.Unlock()
	if r == nil || r.kind != "traffic" {
		return errors.New("history_cursor_expired")
	}
	if r.columnSnapshot == nil {
		if r.logEvidence {
			if meta, ok := c.logStateSnapshot(); ok {
				if meta.LogDeletionGeneration != r.deletionGeneration || meta.ClearGeneration != r.meta.ClearGeneration || meta.SummaryGeneration != r.summaryGeneration {
					c.readTokens.invalidate("traffic")
					return errors.New("history_cursor_expired")
				}
			}
		}
		return nil
	}
	store, err := c.logStore(ctx)
	if err != nil {
		return err
	}
	if !r.columnSnapshot.ListValid(r.from.UnixMilli()) {
		c.readTokens.invalidate("traffic")
		return errors.New("history_cursor_expired")
	}

	meta, err := store.SnapshotMeta(ctx)
	if err != nil {
		return err
	}
	safePrefix := meta.LogRemovalBeforeMs > 0 && r.from.UnixMilli() >= meta.LogRemovalBeforeMs
	if (meta.LogDeletionGeneration != r.deletionGeneration && !safePrefix) || meta.ClearGeneration != r.meta.ClearGeneration || meta.SummaryGeneration != r.summaryGeneration {
		c.readTokens.invalidate("traffic")
		return errors.New("history_cursor_expired")
	}
	return nil
}

// QueryTrafficDetail keeps summary values fixed while connection pages are loaded.
func (c *Controller) QueryTrafficDetail(ctx context.Context, q *pb.TrafficDetailRequest) (*pb.TrafficDetail, error) {
	if len(q.DnsGroupId) > 128 || len(q.TargetGroupId) > 512 || len(q.ConnectionSearch) > 512 || len(q.ConnectionExit) > 2048 || len(q.ConnectionRule) > 4096 || len(q.RelatedId) > 512 {

		return nil, historyError(errors.New("invalid_filter"))
	}
	timeout := 2 * time.Second
	if q.FallbackQuery != nil {
		timeout = 8 * time.Second
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	if err := c.waitTrafficReady(ctx); err != nil {
		return nil, historyError(err)
	}
	if err := c.waitLogsReady(ctx); err != nil {
		return nil, historyError(err)
	}
	out := &pb.TrafficDetail{}
	original := q
	var frozen *historyRead
	if q.GroupConnections {
		q = proto.Clone(q).(*pb.TrafficDetailRequest)
		q.Cursor = ""
	}
	err := func() error {
		token := q.ReadToken
		var r *historyRead
		if token != "" {
			var e error
			if r, e = c.readTokens.take(token, "traffic", trafficDetailReadKind); e != nil {
				if q.FallbackQuery == nil {
					return e
				}
				r = nil
			}
		} else if q.ConnectionKey != "" {
			var e error
			r, token, e = c.connectionTrafficRead(ctx, q.ConnectionKey)
			if e != nil {
				return e
			}
		}
		// Stateless identity-first fallback: when list read_token is empty or expired,
		// build a fresh snapshot in-process via QueryTraffic (RCU TrafficCube) and freeze it for this detail.
		if r == nil && q.FallbackQuery != nil {
			fb := proto.Clone(q.FallbackQuery).(*pb.TrafficQuery)
			fb.ReadToken = ""
			fb.Cursor = ""
			if fb.Limit < 200 {
				fb.Limit = 200
			}
			page, e := c.QueryTraffic(ctx, fb)
			if e != nil {
				return e
			}
			if page.ReadToken != "" {
				if r, e = c.readTokens.take(page.ReadToken, "traffic", trafficDetailReadKind); e != nil {
					return e
				}
				token = page.ReadToken
			}
		}
		if r == nil {
			return errors.New("history_cursor_expired")
		}
		if r.kind != trafficDetailReadKind {
			var err error
			r, token, err = c.readTokens.freezeTrafficDetail(r)
			if err != nil {
				return err
			}
		}
		frozen = r
		if r.columnSnapshot != nil && !r.aggregate && q.ConnectionKey != "" {
			local := *r
			local.flows = map[string][]*pb.FlowRecord{}
			for id := range r.aggregateMemberKeys {
				filter := r.columnTrafficFilter(id)
				filter.ConnectionKey = q.ConnectionKey
				page, err := r.columnSnapshot.TrafficConnections(ctx, filter, 0, 1)
				if err != nil {
					return err
				}
				if len(page.Items) > 0 {
					local.flows[id] = []*pb.FlowRecord{columnTrafficFlow(page.Items[0])}
					break
				}
			}
			// The direct no-token lookup already carries its one frozen fact.
			if len(r.aggregateMemberKeys) == 0 {
				local.flows = r.flows
			}
			r = &local
		}
		if r.aggregate {
			if r.columnSnapshot == nil && r.dimension != "network" {
				if err := c.freezeTrafficConnections(ctx, r, ""); err != nil {
					r.recentResponsesState, r.recentResponsesError = "failed", trafficLogEvidenceError(err)
					r.meta.Partial, r.meta.Error = true, r.recentResponsesError
				}
			}
			var err error
			out, err = aggregateDetail(ctx, r, token, q)
			return err
		}
		if r.columnSnapshot != nil && q.ConnectionKey == "" {
			var err error
			out, err = r.columnPeriodDetail(ctx, token, q)
			return err
		}
		if r.dns != nil && q.RowId == r.dns.Id && q.ConnectionKey == "" {
			var e error
			out, e = dnsTrafficDetail(ctx, r, token, q)
			return e
		}
		var summary *pb.TrafficRow
		var flows []*pb.FlowRecord
		detailRows := append([]*pb.TrafficRow(nil), r.rows...)
		if r.unknown != nil {
			detailRows = append(detailRows, r.unknown)
		}
		if r.dns != nil {
			detailRows = append(detailRows, r.dns)
		}
		for _, row := range detailRows {
			if err := ctx.Err(); err != nil {
				return err
			}
			if row.Id == q.RowId {
				summary = row
				flows = r.flows[row.Id]
				break
			}
			if q.ConnectionKey != "" {
				for _, f := range r.flows[row.Id] {
					if err := ctx.Err(); err != nil {
						return err
					}
					if f.Key == q.ConnectionKey {
						summary = &pb.TrafficRow{SourceKind: f.SourceKind, SourceLabel: f.SourceLabel, SourceEvidence: f.SourceEvidence, Kind: row.Kind, BytesKnown: row.BytesKnown, Id: f.Key, Name: f.Domain, RouteId: f.RouteId, RouteName: f.RouteName, Direction: f.Direction, Upload: f.Upload, Download: f.Download, Connections: 1, EstablishmentKnown: f.EstablishmentState == "ready" && f.StartedAt.AsTime().After(r.from), SlowestMs: f.EstablishmentMs}
						latency, known := trafficProtoLatency(f)
						summary.LatencyKnown = known && f.StartedAt.AsTime().After(r.from)

						if !f.StartedAt.AsTime().After(r.from) {
							summary.EarlierCount = 1
						} else {
							if known {
								summary.ValidLatencyCount = 1
							} else {
								summary.MissingLatencyCount = 1
							}
							if f.Failure != "" || f.EstablishmentState == "failed" {
								summary.FailedCount = 1
							}
						}
						if summary.LatencyKnown {
							summary.SlowestLatencyMs = latency
							summary.LatestLatencyMs = latency
							summary.LatestLatencyAt = f.StartedAt
							summary.LatencySamples = []*pb.TrafficLatencySample{{At: f.StartedAt, Milliseconds: latency, Known: true}}
							summary.RecentResponses = []*pb.TrafficResponsePoint{{ConnectionKey: f.Key, StartedAt: f.StartedAt, Milliseconds: latency}}
							summary.RecentResponsesState, summary.RecentResponsesError = r.recentResponsesState, r.recentResponsesError
						}
						flows = []*pb.FlowRecord{f}
						break
					}
				}
			}
		}
		if summary == nil {
			return errors.New("history_expired")
		}
		start, end, e := historyBoundPage(q.Cursor, len(flows), trafficDetailLimit(q.Limit), 200, querySignature([]string{q.RowId, q.ConnectionKey}))
		if e != nil {
			return e
		}
		basis := map[string]*pb.TrafficBasis{}
		for _, f := range flows {
			if err := ctx.Err(); err != nil {
				return err
			}
			key := f.Rule + "\x00" + f.RuleSource + "\x00" + f.Direction + "\x00" + f.RouteId
			if basis[key] == nil {
				basis[key] = &pb.TrafficBasis{Rule: f.Rule, Source: f.RuleSource, Target: trafficProtoTrigger(f), RouteName: f.RouteName}
			}
			if basis[key].Target != trafficProtoTrigger(f) {
				basis[key].Target = "多个目标，见连接明细"
			}
			basis[key].Connections++
		}
		var ordered []*pb.TrafficBasis
		for _, v := range basis {
			if err := ctx.Err(); err != nil {
				return err
			}
			ordered = append(ordered, v)
		}
		sort.Slice(ordered, func(i, j int) bool {
			a, b := ordered[i], ordered[j]
			if a.Source == b.Source {
				if a.Rule == b.Rule {
					return a.RouteName < b.RouteName
				}
				return a.Rule < b.Rule
			}
			return a.Source < b.Source
		})
		out = &pb.TrafficDetail{RetainedConnectionCount: uint64(len(flows)), Successful: summary.ValidLatencyCount, Failed: summary.FailedCount, Unmeasurable: summary.MissingLatencyCount, Window: r.window, Earlier: summary.EarlierCount, Summary: summary, Items: flows[start:end], Basis: ordered, ReadToken: token, NextCursor: historyBoundNext(end, len(flows), querySignature([]string{q.RowId, q.ConnectionKey})), AsOf: timestamppb.New(r.at), From: timestamppb.New(r.from), History: historyState(r.meta)}
		r.setRecentDetail(out)
		if q.ConnectionKey != "" {
			out.RecentResponses = cloneRecentResponses(summary.RecentResponses)
		}
		related := map[string]*pb.TrafficRelated{}
		for _, f := range flows {
			if err := ctx.Err(); err != nil {
				return err
			}
			key, name := f.ApplicationId, f.Application
			if r.dimension == "application" {
				key = config.MainDomain(f.Domain)
				name = key
			}
			if key == "" {
				key = "unknown"
				name = "未识别"
			}
			if related[key] == nil {
				related[key] = &pb.TrafficRelated{Id: key, Name: name}
			}
			v := related[key]
			v.ConnectionKeys = append(v.ConnectionKeys, f.Key)
			v.Download += f.Download
			v.Connections++
			if f.StartedAt.AsTime().After(r.from) {
				if _, known := trafficProtoLatency(f); known {
					if len(out.Timings) < 256 {
						out.Timings = append(out.Timings, f)
					} else {
						out.TimingsTruncated = true
					}
				}
			}
		}
		for _, v := range related {
			if err := ctx.Err(); err != nil {
				return err
			}
			out.Related = append(out.Related, v)
		}
		sort.Slice(out.Related, func(i, j int) bool {
			if out.Related[i].Download == out.Related[j].Download {
				return out.Related[i].Id < out.Related[j].Id
			}
			return out.Related[i].Download > out.Related[j].Download
		})

		return nil
	}()
	if err != nil {
		return nil, historyError(err)
	}
	if original.GroupConnections && out.Summary.Kind != "dns" {
		if err := frozen.targetConnectionDetail(ctx, original, out); err != nil {
			return nil, historyError(err)
		}
	}
	if err := c.readTokens.ensureLive(ctx, out.ReadToken); err != nil {
		return nil, historyError(err)
	}
	return out, nil
}

func trafficProtoTrigger(f *pb.FlowRecord) string {
	return config.TrafficTrigger(config.FlowFact{Application: f.Application, Domain: f.Domain, IP: f.Ip, Rule: f.Rule})
}

func trafficProtoLatency(f *pb.FlowRecord) (uint64, bool) {
	return config.FlowLatency(config.FlowFact{ResponseKnown: f.ResponseKnown, ResponseMS: f.ResponseMs, EstablishmentState: f.EstablishmentState, EstablishmentMS: f.EstablishmentMs, Evidence: f.Evidence})
}
