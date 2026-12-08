package controller

import (
	"context"
	"fmt"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
	"pax-connect/daemon/internal/stats"
)

const (
	trafficBucket5m = 5 * time.Minute
	trafficBucket1h = time.Hour
	trafficBucket1d = 24 * time.Hour
	trafficBucket5s = 5 * time.Second
	// coverageBytes holds the 300 one-second bits of a 5-minute bucket (5 little-endian words).
	coverageBytes = 40
)

// trafficBatch accumulates one transaction's merges in memory: each row is read from the database at
// most once, merged with every observation of the batch and written back once. All of it is
// discarded when the transaction fails.
type trafficBatch struct {
	receipts   []pendingEntry
	searches   [2]map[historystore.TrafficKey]*trafficSearchIndex
	tx         *historystore.TrafficTx
	rows       [4]map[historystore.TrafficKey]*aggregateBucket // traffic_5m, recent_cuts, traffic_1h, traffic_1d
	appDomains [2]map[historystore.AppDomainKey]*historystore.AppDomainRow
	marks      map[string]*markEntry
	coverage   map[int64][]byte
}

type markEntry struct {
	mark    flowMarks
	existed bool
}

func newTrafficBatch(tx *historystore.TrafficTx) *trafficBatch {
	return &trafficBatch{searches: [2]map[historystore.TrafficKey]*trafficSearchIndex{{}, {}}, tx: tx, marks: map[string]*markEntry{}, coverage: map[int64][]byte{},
		rows:       [4]map[historystore.TrafficKey]*aggregateBucket{{}, {}, {}, {}},
		appDomains: [2]map[historystore.AppDomainKey]*historystore.AppDomainRow{{}, {}}}
}

// mark returns the connection's counting mark, loading it on first use.
func (b *trafficBatch) mark(ctx context.Context, key string) (*markEntry, error) {
	if e := b.marks[key]; e != nil {
		return e, nil
	}
	m, ok, err := b.tx.FlowMark(ctx, key)
	if err != nil {
		return nil, err
	}
	e := &markEntry{existed: ok}
	if ok {
		e.mark = flowMarks{Started: m.Started, Failed: m.Failed, Responded: m.Responded, Closed: m.Closed, LastAt: time.UnixMilli(m.LastAtMs).UTC()}
	}
	b.marks[key] = e
	return e, nil
}

// merge applies one write to the row of traffic_5m (0), recent_cuts (1, 1s), traffic_1h (2), or traffic_1d (3).
func (b *trafficBatch) merge(ctx context.Context, table int, w trafficWrite, f config.FlowFact, o config.Observation) error {
	var at time.Time
	var name string
	switch table {
	case 0:
		name = "traffic_5m"
		at = o.At.UTC().Truncate(trafficBucket5m)
	case 1:
		name = "recent_cuts"
		at = o.At.UTC().Truncate(time.Second)
	case 2:
		name = "traffic_1h"
		at = o.At.UTC().Truncate(trafficBucket1h)
	case 3:
		name = "traffic_1d"
		at = o.At.UTC().Truncate(trafficBucket1d)
	default:
		return fmt.Errorf("history traffic: invalid table %d", table)
	}

	key := historystore.TrafficKey{BucketMs: at.UnixMilli(), Dimension: w.id.Dimension, Object: w.id.Object, Route: w.id.Route, Direction: w.id.Direction}
	v := b.rows[table][key]
	if v == nil {
		var row historystore.TrafficRow
		var ok bool
		var err error
		switch table {
		case 0:
			row, ok, err = b.tx.Traffic5m(ctx, key)
		case 1:
			row, ok, err = b.tx.RecentCut(ctx, key)
		case 2:
			row, ok, err = b.tx.Traffic1h(ctx, key)
		case 3:
			row, ok, err = b.tx.Traffic1d(ctx, key)
		}
		if err != nil {
			return err
		}
		v = &aggregateBucket{}
		if ok {
			if *v, err = decodeTrafficRow(row); err != nil {
				return fmt.Errorf("history traffic: decode %s: %w", name, err)
			}
		}
		b.rows[table][key] = v
	}
	if v.Identity.Dimension != "" {
		// The row key has no source kind: sources that reach one object merge into one row.
		w.id.Kind = betterSourceKind(v.Identity.Kind, w.id.Kind)
	}
	if table < 2 {
		index := b.searches[table][key]
		if index == nil {
			index = newTrafficSearchIndex(v.Identity.Search)
			b.searches[table][key] = index
		}
		index.add(w.id.Search)
	}
	v.Identity = w.id
	v.At = at
	if table >= 2 {
		if b5m := o.At.UTC().Truncate(trafficBucket5m).UnixMilli(); b5m > v.LastBucketMs {
			v.LastBucketMs = b5m
		}
	}
	v.Upload += w.up
	v.Download += w.down
	v.Connections += w.starts
	v.Failed += w.failures
	bases := flowAggregateBases(f, w.starts)
	if summarizesTrafficDimension(w.id.Dimension) {
		bases = observedRuleBasis(f, w, o)
	}
	mergeAggregateBases(v, bases)
	if w.withLatency {
		v.Latency.Add(w.latency)
		v.Maximum = max(v.Maximum, w.latency)
		if !o.At.Before(v.LatestAt) {
			v.Latest = w.latency
			v.LatestAt = o.At
		}
	}
	return nil
}

func appDomainTarget(f config.FlowFact) (id, name string) {
	if domain := config.MainDomain(f.Domain); domain != "" {
		return domain, domain
	}
	if f.IP != "" {
		return "ip:" + f.IP, f.IP
	}
	return config.TrafficTarget(f)
}

func appDomainKey(f config.FlowFact, at time.Time) (historystore.AppDomainKey, string, bool) {
	source := config.ClassifyTrafficSource(f)
	if source.Kind == "dns" {
		return historystore.AppDomainKey{}, "", false
	}
	route := f.RouteID
	if route == "" {
		route = "unattributed"
	}
	targetID, targetName := appDomainTarget(f)
	return historystore.AppDomainKey{
		BucketMs: at.UnixMilli(),
		Route:    route,
		Source:   source.Kind + ":" + source.ID,
		Target:   targetID,
	}, targetName, true
}

func (b *trafficBatch) mergeAppDomain(ctx context.Context, f config.FlowFact, o config.Observation) error {
	if o.Upload == 0 && o.Download == 0 {
		return nil
	}
	for table := range 2 {
		at := o.At.UTC().Truncate(trafficBucket5m)
		if table == 1 {
			at = o.At.UTC().Truncate(time.Second)
		}
		key, targetName, ok := appDomainKey(f, at)
		if !ok {
			return nil
		}
		v := b.appDomains[table][key]
		if v == nil {
			var row historystore.AppDomainRow
			var found bool
			var err error
			if table == 0 {
				row, found, err = b.tx.AppDomain5m(ctx, key)
			} else {
				row, found, err = b.tx.AppDomainCut(ctx, key)
			}
			if err != nil {
				return err
			}
			if !found {
				row = historystore.AppDomainRow{AppDomainKey: key}
			}
			v = &row
			b.appDomains[table][key] = v
		}
		v.TargetName = targetName
		v.UpBytes += int64(o.Upload)
		v.DownBytes += int64(o.Download)
	}
	return nil
}

// flush writes every merged row, mark and coverage word back.
func (b *trafficBatch) flush(ctx context.Context) error {
	for table, rows := range b.rows {
		for key, v := range rows {
			if table < 2 {
				for _, text := range b.searches[table][key].parts {
					if err := b.tx.PutSearchEvidence(ctx, table, key, text); err != nil {
						return err
					}
				}
			}
			// Keep the row's latest evidence for old readers; accumulated evidence is append-only.
			row, err := encodeTrafficRow(key, *v)
			if err != nil {
				return err
			}
			switch table {
			case 0:
				err = b.tx.PutTraffic5m(ctx, row)
			case 1:
				err = b.tx.PutRecentCut(ctx, row)
			case 2:
				err = b.tx.PutTraffic1h(ctx, row)
			case 3:
				err = b.tx.PutTraffic1d(ctx, row)
			}
			if err != nil {
				return err
			}
		}
	}
	for table, rows := range b.appDomains {
		for _, row := range rows {
			var err error
			if table == 0 {
				err = b.tx.PutAppDomain5m(ctx, *row)
			} else {
				err = b.tx.PutAppDomainCut(ctx, *row)
			}
			if err != nil {
				return err
			}
		}
	}
	for key, e := range b.marks {
		if !e.existed && !e.mark.active() && !e.mark.Closed {
			continue // nothing to deduplicate yet
		}
		m := historystore.FlowMark{FlowKey: key, Started: e.mark.Started, Failed: e.mark.Failed, Responded: e.mark.Responded,
			Closed: e.mark.Closed, LastAtMs: e.mark.LastAt.UnixMilli()}
		if err := b.tx.PutFlowMark(ctx, m); err != nil {
			return err
		}
	}
	for bucket, bits := range b.coverage {
		if err := b.tx.PutCoverage(ctx, historystore.Coverage{BucketMs: bucket, Bits: bits}); err != nil {
			return err
		}
	}
	if len(b.rows[2]) > 0 {
		if eligible, _, err := b.tx.Meta(ctx, "rollup_eligible"); err == nil && eligible == "1" {
			if err := b.tx.SetMeta(ctx, "rollup_1h_active", "1"); err != nil {
				return err
			}
		}
	}
	return nil
}

// markSeconds sets the one-second collection bits of [from, until) in their 5-minute buckets.
func (b *trafficBatch) markSeconds(ctx context.Context, from, until time.Time) error {
	for at := from.Truncate(time.Second); at.Before(until.Truncate(time.Second)); at = at.Add(time.Second) {
		base := at.Truncate(trafficBucket5m)
		bits, ok := b.coverage[base.UnixMilli()]
		if !ok {
			c, found, err := b.tx.Coverage(ctx, base.UnixMilli())
			if err != nil {
				return err
			}
			bits = make([]byte, coverageBytes)
			if found {
				copy(bits, c.Bits)
			}
			b.coverage[base.UnixMilli()] = bits
		}
		offset := int(at.Sub(base) / time.Second)
		bits[offset/8] |= 1 << uint(offset%8)
	}
	return nil
}

// sourceRank orders source kinds for a merged row: a concrete owner beats a guess.
var sourceRank = map[string]int{"app": 0, "tool": 1, "system": 2, "unknown": 3, "dns": 4}

func betterSourceKind(a, b string) string {
	ra, okA := sourceRank[a]
	rb, okB := sourceRank[b]
	if okA && (!okB || ra <= rb) {
		return a
	}
	return b
}

func unixMilliOrZero(t time.Time) int64 {
	if t.IsZero() {
		return 0
	}
	return t.UnixMilli()
}

func encodeTrafficRow(key historystore.TrafficKey, v aggregateBucket) (historystore.TrafficRow, error) {
	row := historystore.TrafficRow{TrafficKey: key, Name: v.Identity.Name, SourceKind: v.Identity.Kind, RouteName: v.Identity.RouteName,
		UpBytes: int64(v.Upload), DownBytes: int64(v.Download), NewConns: int64(v.Connections), Failures: int64(v.Failed),
		LatencyMs: int64(v.Latest), LatencyAtMs: unixMilliOrZero(v.LatestAt), MaxLatencyMs: int64(v.Maximum), Search: v.Identity.Search,
		LastBucketMs: v.LastBucketMs}
	if !v.Latency.IsEmpty() {
		row.LatencyHist = v.Latency.EncodeBinary()
	}
	if len(v.Bases) > 0 {
		row.RuleBasis = encodeRuleBases(v.Bases)
	}
	return row, nil
}

// decodeTrafficRow is the inverse of encodeTrafficRow, supporting both binary and legacy JSON payloads.
func decodeTrafficRow(r historystore.TrafficRow) (aggregateBucket, error) {
	v := aggregateBucket{LegacyGap: r.LegacyGap, At: time.UnixMilli(r.BucketMs).UTC(), LastBucketMs: r.LastBucketMs, Upload: uint64(r.UpBytes), Download: uint64(r.DownBytes),
		Connections: uint64(r.NewConns), Failed: uint64(r.Failures), Latest: uint64(r.LatencyMs), Maximum: uint64(r.MaxLatencyMs),
		Identity: aggregateIdentity{Dimension: r.Dimension, Object: r.Object, Name: r.Name, Kind: r.SourceKind, Route: r.Route,
			RouteName: r.RouteName, Direction: r.Direction, Search: r.Search}}
	if r.LatencyAtMs != 0 {
		v.LatestAt = time.UnixMilli(r.LatencyAtMs).UTC()
	}
	if len(r.LatencyHist) > 0 {
		h, err := stats.DecodeLogHistogram32(r.LatencyHist)
		if err != nil {
			return v, err
		}
		v.Latency = h
	}
	if len(r.RuleBasis) > 0 {
		bases, err := decodeRuleBases(r.RuleBasis)
		if err != nil {
			return v, err
		}
		v.Bases = bases
	}
	// Older stored decisions lack the outcome fields. The persisted bucket is
	// already scoped to one actual route and direction.
	for key, basis := range v.Bases {
		if basis.LatestMatch != nil && basis.LatestMatch.Direction == "" {
			basis.LatestMatch.Direction, basis.LatestMatch.RouteName = r.Direction, r.RouteName
			v.Bases[key] = basis
		}
	}
	trackLegacyMatches(&v)
	return v, nil
}

func unixMilliTime(ms int64) time.Time { return time.UnixMilli(ms).UTC() }
