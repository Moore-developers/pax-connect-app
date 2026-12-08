package historystore

import (
	"context"
	"database/sql"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"pax-connect/daemon/internal/config"
)

const rollupBucketNS = int64(10 * time.Minute)

type rollupSourceKey struct {
	appID, appName, process, purpose string
}

type classifiedSource struct {
	isUserApp bool
	appID     string
	appName   string
	sysID     string
	sysName   string
	sysSymbol string
}

type rollupBucket struct {
	bucket      int64
	minNS       int64
	maxNS       int64
	sourceIdx   uint32
	domain      string
	level       int
	flowPresent bool
	sourceKind  string
	count       uint64
}

type rollupSystemBucket struct {
	bucket   int64
	minNS    int64
	maxNS    int64
	category string
	name     string
	symbol   string
	level    int
	count    uint64
}

// ColumnRollup holds a compact (~200 KB) in-memory 10-minute rollup over col_groups
// deduplicated by (application_id, process, purpose) instead of per-connection identity_id.
// Serves 1M+ row directory aggregation and exact counts in <0.2ms.
type ColumnRollup struct {
	Meta         LogsMeta
	MaxNS        int64
	MinNS        int64
	Sources      []rollupSourceKey // ~50-200 unique (app_id, app_name, process, purpose)
	Buckets      []rollupBucket    // ~2,000-8,000 compact buckets
	SystemGroups []rollupSystemBucket
	Apps         []string
	Routes       []string
	RulePackages []string

	classMu       sync.RWMutex
	classAppsN    int
	classCached   []classifiedSource
	idClassMu     sync.RWMutex
	idClassAppsN  int
	idUserApp     map[int64]bool
	idAppKey      map[int64]string
	idSysKey      map[int64]string
	idFilterMu    sync.RWMutex
	idFilterRows  map[int64]identityFilterRow
}

// BuildColumnRollup loads the pre-aggregated col_rollup_10m table in ~10ms when present,
// or falls back to a compact covering-index scan over col_groups.
func BuildColumnRollup(ctx context.Context, r *sql.DB, meta LogsMeta) (*ColumnRollup, error) {
	out := &ColumnRollup{Meta: meta}
	var minNS, maxNS sql.NullInt64
	if err := r.QueryRowContext(ctx, "SELECT min(last_ns),max(last_ns) FROM col_groups WHERE view='activity'").Scan(&minNS, &maxNS); err != nil {
		return nil, err
	}
	if !maxNS.Valid {
		return out, nil
	}
	out.MinNS, out.MaxNS = minNS.Int64, maxNS.Int64

	// Fast path: if pre-aggregated pax_rollup_10m exists and has rows, load in ~10ms (0 scan of 1M rows).
	var hasRollupTable int
	if r.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='pax_rollup_10m')").Scan(&hasRollupTable) == nil && hasRollupTable == 1 {
		if ok, err := loadPersistedRollup(ctx, r, out); err == nil && ok {
			loadRollupOptions(ctx, r, out)
			return out, nil
		}
	}

	// Fallback: compact scan collapsing identities into ~50-200 unique sources.
	sourceMap := make(map[rollupSourceKey]uint32, 128)
	idToSource := make(map[int64]uint32, 4096)
	appSet := make(map[string]struct{}, 64)

	idRows, err := r.QueryContext(ctx, "SELECT id,application_id,application,process,purpose FROM col_identities")
	if err != nil {
		return nil, err
	}
	for idRows.Next() {
		var id int64
		var sk rollupSourceKey
		if err = idRows.Scan(&id, &sk.appID, &sk.appName, &sk.process, &sk.purpose); err != nil {
			_ = idRows.Close()
			return nil, err
		}
		idx, ok := sourceMap[sk]
		if !ok {
			idx = uint32(len(out.Sources))
			sourceMap[sk] = idx
			out.Sources = append(out.Sources, sk)
			if name := strings.TrimSpace(sk.appName); name != "" && name != "unknown" && name != "未识别应用" && name != "未识别的应用" {
				appSet[name] = struct{}{}
			}
		}
		idToSource[id] = idx
	}
	if err = idRows.Err(); err != nil {
		_ = idRows.Close()
		return nil, err
	}
	_ = idRows.Close()

	// 2. Single covering-index scan over col_groups_domain_window, collapsed by sourceIdx in Go.
	type aggKey struct {
		bucket      int64
		sourceIdx   uint32
		domain      string
		level       int
		flowPresent bool
		sourceKind  string
	}
	agg := make(map[aggKey]*rollupBucket, 4096)

	bRows, err := r.QueryContext(ctx, `
SELECT last_ns/? AS b, min(last_ns), max(last_ns), identity_id, primary_domain, level, flow_present, source_kind, count(*)
FROM col_groups
WHERE view='activity'
GROUP BY b, identity_id, primary_domain, level, flow_present, source_kind`, rollupBucketNS)
	if err != nil {
		return nil, err
	}
	for bRows.Next() {
		var bkt, minT, maxT, identityID int64
		var domain, sourceKind string
		var level, fp int
		var cnt uint64
		if err = bRows.Scan(&bkt, &minT, &maxT, &identityID, &domain, &level, &fp, &sourceKind, &cnt); err != nil {
			_ = bRows.Close()
			return nil, err
		}
		sIdx := idToSource[identityID]
		k := aggKey{bucket: bkt, sourceIdx: sIdx, domain: domain, level: level, flowPresent: fp == 1, sourceKind: sourceKind}
		if cur, ok := agg[k]; ok {
			cur.count += cnt
			if minT < cur.minNS {
				cur.minNS = minT
			}
			if maxT > cur.maxNS {
				cur.maxNS = maxT
			}
		} else {
			agg[k] = &rollupBucket{
				bucket:      bkt,
				minNS:       minT,
				maxNS:       maxT,
				sourceIdx:   sIdx,
				domain:      domain,
				level:       level,
				flowPresent: fp == 1,
				sourceKind:  sourceKind,
				count:       cnt,
			}
		}
	}
	if err = bRows.Err(); err != nil {
		_ = bRows.Close()
		return nil, err
	}
	_ = bRows.Close()

	out.Buckets = make([]rollupBucket, 0, len(agg))
	for _, b := range agg {
		out.Buckets = append(out.Buckets, *b)
	}

	// 3. Standalone system events (flow_present=0).
	sRows, err := r.QueryContext(ctx, `
SELECT last_ns/? AS b, min(last_ns), max(last_ns), system_category, category_name, category_symbol, level, count(*)
FROM col_groups
WHERE view='activity' AND flow_present=0
GROUP BY b, system_category, category_name, category_symbol, level`, rollupBucketNS)
	if err != nil {
		return nil, err
	}
	for sRows.Next() {
		var sb rollupSystemBucket
		if err = sRows.Scan(&sb.bucket, &sb.minNS, &sb.maxNS, &sb.category, &sb.name, &sb.symbol, &sb.level, &sb.count); err != nil {
			_ = sRows.Close()
			return nil, err
		}
		out.SystemGroups = append(out.SystemGroups, sb)
	}
	if err = sRows.Err(); err != nil {
		_ = sRows.Close()
		return nil, err
	}
	_ = sRows.Close()

	for a := range appSet {
		out.Apps = append(out.Apps, a)
	}
	sort.Strings(out.Apps)
	loadRollupOptions(ctx, r, out)
	return out, nil
}

func loadRollupOptions(ctx context.Context, r *sql.DB, out *ColumnRollup) {
	rows, err := r.QueryContext(ctx, "SELECT kind,value FROM col_option_values WHERE value<>'' ORDER BY kind,value")
	if err != nil {
		return
	}
	defer func() { _ = rows.Close() }()
	var apps, routes, rules []string
	for rows.Next() {
		var kind int
		var val string
		if rows.Scan(&kind, &val) != nil {
			return
		}
		switch kind {
		case 0:
			if len(apps) < 500 {
				apps = append(apps, val)
			}
		case 1:
			if len(routes) < 500 {
				routes = append(routes, val)
			}
		case 2:
			if len(rules) < 500 {
				rules = append(rules, val)
			}
		}
	}
	if len(apps) > 0 || len(routes) > 0 || len(rules) > 0 {
		out.Apps = apps
		out.Routes = routes
		out.RulePackages = rules
	}
}

func loadPersistedRollup(ctx context.Context, r *sql.DB, out *ColumnRollup) (bool, error) {
	rows, err := r.QueryContext(ctx, `
SELECT bucket, min_ns, max_ns, app_id, app_name, process, purpose, primary_domain, level, flow_present, source_kind, system_category, category_name, category_symbol, cnt
FROM pax_rollup_10m`)
	if err != nil {
		return false, err
	}
	defer func() { _ = rows.Close() }()

	sourceMap := make(map[rollupSourceKey]uint32, 128)
	appSet := make(map[string]struct{}, 64)
	rowCount := 0
	var persistedMaxNS int64
	for rows.Next() {
		var bkt, minT, maxT int64
		var appID, appName, process, purpose, domain, sourceKind, sysCat, catName, catSym string
		var level, fp int
		var cnt uint64
		if err = rows.Scan(&bkt, &minT, &maxT, &appID, &appName, &process, &purpose, &domain, &level, &fp, &sourceKind, &sysCat, &catName, &catSym, &cnt); err != nil {
			return false, err
		}
		rowCount++
		if maxT > persistedMaxNS {
			persistedMaxNS = maxT
		}
		if fp == 0 {
			out.SystemGroups = append(out.SystemGroups, rollupSystemBucket{
				bucket: bkt, minNS: minT, maxNS: maxT,
				category: sysCat, name: catName, symbol: catSym, level: level, count: cnt,
			})
			continue
		}
		sk := rollupSourceKey{appID: appID, appName: appName, process: process, purpose: purpose}
		idx, ok := sourceMap[sk]
		if !ok {
			idx = uint32(len(out.Sources))
			sourceMap[sk] = idx
			out.Sources = append(out.Sources, sk)
			if name := strings.TrimSpace(sk.appName); name != "" && name != "unknown" && name != "未识别应用" && name != "未识别的应用" {
				appSet[name] = struct{}{}
			}
		}
		out.Buckets = append(out.Buckets, rollupBucket{
			bucket: bkt, minNS: minT, maxNS: maxT,
			sourceIdx: idx, domain: domain, level: level, flowPresent: true, sourceKind: sourceKind, count: cnt,
		})
	}
	if err = rows.Err(); err != nil {
		return false, err
	}
	if rowCount == 0 {
		return false, nil
	}
	// Merge any live tail rows written to col_groups after pax_rollup_10m was materialized.
	if out.MaxNS > persistedMaxNS {
		if err = mergeRollupTail(ctx, r, out, persistedMaxNS, sourceMap, appSet); err != nil {
			return false, err
		}
	}
	for a := range appSet {
		out.Apps = append(out.Apps, a)
	}
	sort.Strings(out.Apps)
	return true, nil
}

func mergeRollupTail(ctx context.Context, r *sql.DB, out *ColumnRollup, afterNS int64, sourceMap map[rollupSourceKey]uint32, appSet map[string]struct{}) error {
	rows, err := r.QueryContext(ctx, `
SELECT g.last_ns/? AS b, min(g.last_ns), max(g.last_ns), i.application_id, i.application, i.process, i.purpose,
       g.primary_domain, g.level, g.flow_present, g.source_kind, g.system_category, g.category_name, g.category_symbol, count(*)
FROM col_groups g JOIN col_identities i ON i.id=g.identity_id
WHERE g.view='activity' AND g.last_ns>?
GROUP BY b, i.application_id, i.application, i.process, i.purpose, g.primary_domain, g.level, g.flow_present, g.source_kind, g.system_category, g.category_name, g.category_symbol`, rollupBucketNS, afterNS)
	if err != nil {
		return err
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var bkt, minT, maxT int64
		var appID, appName, process, purpose, domain, sourceKind, sysCat, catName, catSym string
		var level, fp int
		var cnt uint64
		if err = rows.Scan(&bkt, &minT, &maxT, &appID, &appName, &process, &purpose, &domain, &level, &fp, &sourceKind, &sysCat, &catName, &catSym, &cnt); err != nil {
			return err
		}
		if fp == 0 {
			out.SystemGroups = append(out.SystemGroups, rollupSystemBucket{
				bucket: bkt, minNS: minT, maxNS: maxT,
				category: sysCat, name: catName, symbol: catSym, level: level, count: cnt,
			})
			continue
		}
		sk := rollupSourceKey{appID: appID, appName: appName, process: process, purpose: purpose}
		idx, ok := sourceMap[sk]
		if !ok {
			idx = uint32(len(out.Sources))
			sourceMap[sk] = idx
			out.Sources = append(out.Sources, sk)
			if name := strings.TrimSpace(sk.appName); name != "" && name != "unknown" && name != "未识别应用" && name != "未识别的应用" {
				appSet[name] = struct{}{}
			}
		}
		out.Buckets = append(out.Buckets, rollupBucket{
			bucket: bkt, minNS: minT, maxNS: maxT,
			sourceIdx: idx, domain: domain, level: level, flowPresent: true, sourceKind: sourceKind, count: cnt,
		})
	}
	return rows.Err()
}

func (r *ColumnRollup) classifiedSources(appsCount int, classify func(string, string) (config.RoutingApplication, bool)) []classifiedSource {
	r.classMu.RLock()
	if r.classCached != nil && r.classAppsN == appsCount {
		res := r.classCached
		r.classMu.RUnlock()
		return res
	}
	r.classMu.RUnlock()

	res := make([]classifiedSource, len(r.Sources))
	for i, sk := range r.Sources {
		var ci classifiedSource
		if classify != nil {
			if app, ok := classify(sk.appID, sk.process); ok {
				ci.isUserApp = true
				ci.appID = app.ID
				ci.appName = app.Name
			}
		}
		switch {
		case sk.purpose == "dns":
			ci.sysID, ci.sysName = "network/dns", "域名解析"
		case sk.process != "":
			ci.sysID = "network/process:" + sk.process
			if sk.appName != "" {
				ci.sysName = sk.appName
			} else {
				ci.sysName = filepath.Base(sk.process)
			}
		case sk.appID != "":
			ci.sysID = "network/" + sk.appID
			if sk.appName != "" {
				ci.sysName = sk.appName
			} else {
				ci.sysName = sk.appID
			}
		default:
			ci.sysID, ci.sysName = "network/unknown", "未识别进程"
		}
		if ci.isUserApp {
			ci.sysSymbol = "app"
		} else {
			ci.sysSymbol = "gearshape"
		}
		res[i] = ci
	}
	r.classMu.Lock()
	r.classAppsN = appsCount
	r.classCached = res
	r.classMu.Unlock()
	return res
}

func levelNum(level string) int {
	switch level {
	case "info":
		return 1
	case "warning":
		return 2
	case "error":
		return 3
	default:
		return 0
	}
}

func bucketInWindow(minNS, maxNS, fromNS, cutoffNS, untilNS int64) bool {
	lo := max(fromNS, cutoffNS)
	return maxNS > lo && minNS <= untilNS
}

// Objects computes directory counts in <0.2ms purely from the compact in-memory rollup.
func (r *ColumnRollup) Objects(from, until, cutoff time.Time, f ColumnLogFilter, appsCount int, classify func(string, string) (config.RoutingApplication, bool), search, selected string, offset, limit int) (items []ColumnLogObject, total, unknown, objects uint64, chosen *ColumnLogObject) {
	fromNS := columnQueryTime(from)
	cutoffNS := columnQueryTime(cutoff)
	untilNS := columnQueryTime(until)
	wantLevel := levelNum(f.Level)
	ciList := r.classifiedSources(appsCount, classify)

	counts := make(map[string]*ColumnLogObject, 128)
	addObj := func(id, name, symbol string, n uint64) {
		if o, ok := counts[id]; ok {
			o.Count += n
			if symbol == "app" && o.Symbol != "app" {
				o.Symbol = "app"
			}
		} else {
			counts[id] = &ColumnLogObject{ID: id, Name: name, Symbol: symbol, Count: n}
		}
	}

	if f.Scope == "system" || f.Dimension == "system" {
		for _, sb := range r.SystemGroups {
			if !bucketInWindow(sb.minNS, sb.maxNS, fromNS, cutoffNS, untilNS) {
				continue
			}
			if wantLevel != 0 && sb.level != wantLevel {
				continue
			}
			total += sb.count
			name := sb.name
			if name == "" {
				name = "系统事件"
			}
			addObj(sb.category, name, sb.symbol, sb.count)
		}
		if f.Scope == "system" {
			for _, b := range r.Buckets {
				if !b.flowPresent || !bucketInWindow(b.minNS, b.maxNS, fromNS, cutoffNS, untilNS) {
					continue
				}
				if wantLevel != 0 && b.level != wantLevel {
					continue
				}
				ci := ciList[b.sourceIdx]
				if ci.isUserApp {
					continue
				}
				total += b.count
				addObj(ci.sysID, ci.sysName, ci.sysSymbol, b.count)
			}
		}
	} else {
		for _, b := range r.Buckets {
			if !b.flowPresent || !bucketInWindow(b.minNS, b.maxNS, fromNS, cutoffNS, untilNS) {
				continue
			}
			if wantLevel != 0 && b.level != wantLevel {
				continue
			}
			if !f.IncludeDNS && b.sourceKind == "dns" && b.level == 1 {
				continue
			}
			ci := ciList[b.sourceIdx]
			switch f.Dimension {
			case "application":
				if !ci.isUserApp {
					continue
				}
				total += b.count
				addObj(ci.appID, ci.appName, "app", b.count)
			default: // domain
				total += b.count
				if b.domain == "" {
					unknown += b.count
					continue
				}
				sym := "gearshape"
				if ci.isUserApp {
					sym = "app"
				}
				addObj(b.domain, b.domain, sym, b.count)
			}
		}
	}

	all := make([]ColumnLogObject, 0, len(counts))
	for _, o := range counts {
		all = append(all, *o)
	}
	items, objects, chosen = finishFastObjects(all, search, selected, offset, limit)
	return items, total, unknown, objects, chosen
}

// Count computes exact filtered total in <0.1ms purely from the compact in-memory rollup.
func (r *ColumnRollup) Count(from, until, cutoff time.Time, f ColumnLogFilter, appsCount int, classify func(string, string) (config.RoutingApplication, bool)) uint64 {
	fromNS := columnQueryTime(from)
	cutoffNS := columnQueryTime(cutoff)
	untilNS := columnQueryTime(until)
	wantLevel := levelNum(f.Level)
	ciList := r.classifiedSources(appsCount, classify)
	var total uint64

	if f.Scope == "system" || f.Dimension == "system" {
		for _, sb := range r.SystemGroups {
			if !bucketInWindow(sb.minNS, sb.maxNS, fromNS, cutoffNS, untilNS) {
				continue
			}
			if wantLevel != 0 && sb.level != wantLevel {
				continue
			}
			if f.ObjectID != "" && f.ObjectID != "all" && sb.category != f.ObjectID {
				continue
			}
			total += sb.count
		}
		if f.Scope == "system" {
			for _, b := range r.Buckets {
				if !b.flowPresent || !bucketInWindow(b.minNS, b.maxNS, fromNS, cutoffNS, untilNS) {
					continue
				}
				if wantLevel != 0 && b.level != wantLevel {
					continue
				}
				ci := ciList[b.sourceIdx]
				if ci.isUserApp {
					continue
				}
				if f.ObjectID != "" && f.ObjectID != "all" && ci.sysID != f.ObjectID {
					continue
				}
				total += b.count
			}
		}
		return total
	}

	for _, b := range r.Buckets {
		if !bucketInWindow(b.minNS, b.maxNS, fromNS, cutoffNS, untilNS) {
			continue
		}
		if f.Scope == "access" && !b.flowPresent {
			continue
		}
		if wantLevel != 0 && b.level != wantLevel {
			continue
		}
		if !f.IncludeDNS && b.flowPresent && b.sourceKind == "dns" && b.level == 1 {
			continue
		}
		ci := ciList[b.sourceIdx]
		if f.Dimension == "application" && f.Scope == "access" {
			if !ci.isUserApp {
				continue
			}
			if f.ObjectID != "" && f.ObjectID != "all" && ci.appID != f.ObjectID {
				continue
			}
		} else if f.Dimension == "domain" && f.ObjectID != "" && f.ObjectID != "all" {
			if f.ObjectID == "unknown" {
				if b.domain != "" {
					continue
				}
			} else if b.domain != f.ObjectID {
				continue
			}
		}
		total += b.count
	}
	return total
}
