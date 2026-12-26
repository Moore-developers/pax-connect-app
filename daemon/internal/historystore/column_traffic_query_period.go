package historystore

import (
	"context"
	"sort"
	"strings"
	"time"

	"pax-connect/daemon/internal/config"
)

// ColumnTrafficPeriodGroup is the SQL aggregate used by hour/day summaries.
// Only one representative connection and the bounded legacy chart are decoded.
type ColumnTrafficPeriodGroup struct {
	Object, Name, Kind, Route, Direction                                 string
	Representative                                                       config.LogConnectionSummary
	Connections, Failed, Valid, Missing, Earlier, Slowest, Establishment uint64
	EstablishmentKnown                                                   bool
	MatchesSearch                                                        bool
	MixedExit                                                            bool
	LastActive                                                           time.Time
	Latency                                                              []ColumnTrafficLatency
	Recent                                                               []ColumnTrafficRecent
	Bases                                                                []ColumnTrafficBasis
}
type ColumnTrafficLatency struct {
	At           time.Time
	Milliseconds uint64
}
type ColumnTrafficBasis struct {
	Rule, Source, RouteName string
	Connections             uint64
}

// TrafficPeriodGroups performs single-pass streaming grouping without TEMP
// tables, TEMP indexes, Go UDFs, or per-group queries.
func (s *ColumnSnapshot) TrafficPeriodGroups(ctx context.Context, f ColumnTrafficFilter) ([]ColumnTrafficPeriodGroup, error) {
	var out []ColumnTrafficPeriodGroup
	f.AnyExit, f.Overlap = true, true
	err := s.WithRead(ctx, func(q ColumnQuery) error {
		f.stale = s.staleViews()
		if f.Dimension == "dns" {
			var err error
			out, err = columnTrafficDNSPeriod(ctx, q, f)
			return err
		}
		cte, args := columnTrafficScope(f, false)
		fromNS := f.From.UnixNano()
		untilNS := f.Until.UnixNano()
		byObject := f.GroupApplications || f.Dimension == "dns" || f.Dimension == "unknown"
		searchLower := strings.ToLower(f.Search)

		type objectMeta struct {
			object, name, kind string
		}
		dim := f.Dimension
		if dim == "" {
			dim = "domain"
		}
		objMeta := make(map[int64]objectMeta, 64)
		objRows, err := q.QueryContext(ctx, `SELECT id,object_key,name,kind FROM snap_col_objects WHERE dimension=?`, dim)
		if err != nil {
			return err
		}
		for objRows.Next() {
			var id int64
			var m objectMeta
			if err = objRows.Scan(&id, &m.object, &m.name, &m.kind); err != nil {
				_ = objRows.Close()
				return err
			}
			objMeta[id] = m
		}
		err = objRows.Err()
		_ = objRows.Close()
		if err != nil {
			return err
		}

		// Omit ORDER BY (avoids SQLite temp B-tree sort of all columns) and skip
		// search-only TEXT columns when search is empty; sort per-group latencies in Go.
		selectCols := `flow_key,member_object_id,read_route_id,read_direction,read_route_name,read_rule,read_rule_source,start_ns,read_failure,read_establishment_state,read_future,read_latency_known,read_latency,establishment_ms,coalesce(closed_ns,0)`
		if searchLower != "" {
			selectCols += `,application,process,domain,ip`
		}
		rows, err := q.QueryContext(ctx, cte+`SELECT `+selectCols+` FROM traffic_selected`, args...)
		if err != nil {
			return err
		}

		type groupKey struct {
			object           string
			route, direction string
		}
		type basisKey struct {
			rule, source string
		}
		type rawLatency struct {
			ns  int64
			ms  uint64
			key string
		}
		type basisAcc struct {
			rule, source, routeName string
			connections             uint64
			bestStartNS             int64
			bestKey                 string
		}
		type groupAcc struct {
			g                    ColumnTrafficPeriodGroup
			repKey               string
			repStartNS           int64
			firstRoute, firstDir string
			exitsMixed           bool
			latencies            []rawLatency
			bases                map[basisKey]*basisAcc
		}

		accMap := make(map[groupKey]*groupAcc)
		var orderedKeys []groupKey

		for rows.Next() {
			var (
				flowKey, routeID, dir, routeName, rule, ruleSource string
				objID, startNS, closedNS                           int64
				failure, estState                                  string
				readFuture, latKnown                               int
				latMS, estMS                                       uint64
				app, proc, dom, ip                                 string
			)
			if searchLower != "" {
				err = rows.Scan(
					&flowKey, &objID, &routeID, &dir, &routeName, &rule, &ruleSource,
					&startNS, &failure, &estState, &readFuture, &latKnown, &latMS, &estMS, &closedNS,
					&app, &proc, &dom, &ip,
				)
			} else {
				err = rows.Scan(
					&flowKey, &objID, &routeID, &dir, &routeName, &rule, &ruleSource,
					&startNS, &failure, &estState, &readFuture, &latKnown, &latMS, &estMS, &closedNS,
				)
			}
			if err != nil {
				_ = rows.Close()
				return err
			}
			om := objMeta[objID]
			gk := groupKey{object: om.object}
			if !byObject {
				gk.route = routeID
				gk.direction = dir
			}
			acc := accMap[gk]
			if acc == nil {
				acc = &groupAcc{
					g: ColumnTrafficPeriodGroup{
						Object:    om.object,
						Name:      om.name,
						Kind:      om.kind,
						Route:     routeID,
						Direction: dir,
					},
					repKey:     flowKey,
					repStartNS: startNS,
					firstRoute: routeID,
					firstDir:   dir,
					bases:      make(map[basisKey]*basisAcc, 4),
				}
				accMap[gk] = acc
				orderedKeys = append(orderedKeys, gk)
			}
			// Representative matches ORDER BY start_ns DESC, flow_key ASC LIMIT 1.
			if startNS > acc.repStartNS || (startNS == acc.repStartNS && flowKey < acc.repKey) {
				acc.repStartNS = startNS
				acc.repKey = flowKey
			}
			if !acc.exitsMixed && (routeID != acc.firstRoute || dir != acc.firstDir) {
				acc.exitsMixed = true
				acc.g.MixedExit = true
			}
			acc.g.Connections++
			if startNS > fromNS {
				if failure != "" || estState == "failed" {
					acc.g.Failed++
				}
				if latKnown == 1 {
					acc.g.Valid++
					if latMS > acc.g.Slowest {
						acc.g.Slowest = latMS
					}
					acc.latencies = append(acc.latencies, rawLatency{ns: startNS, ms: latMS, key: flowKey})
				} else {
					acc.g.Missing++
				}
				if estState == "ready" {
					acc.g.EstablishmentKnown = true
					if estMS > acc.g.Establishment {
						acc.g.Establishment = estMS
					}
				}
			} else {
				acc.g.Earlier++
			}
			var activeNS int64
			if startNS > fromNS && startNS <= untilNS {
				activeNS = startNS
			}
			if readFuture == 0 && closedNS > fromNS && closedNS <= untilNS && closedNS > activeNS {
				activeNS = closedNS
			}
			if activeNS > 0 {
				t := time.Unix(0, activeNS)
				if t.After(acc.g.LastActive) {
					acc.g.LastActive = t
				}
			}
			if !acc.g.MatchesSearch {
				if searchLower == "" || matchesPeriodSearch(searchLower, acc.g.Name, acc.g.Object, app, proc, dom, ip, routeName, rule, ruleSource) {
					acc.g.MatchesSearch = true
				}
			}
			bkey := basisKey{rule: rule, source: ruleSource}
			b := acc.bases[bkey]
			if b == nil {
				b = &basisAcc{
					rule:        rule,
					source:      ruleSource,
					routeName:   routeName,
					bestStartNS: startNS,
					bestKey:     flowKey,
				}
				acc.bases[bkey] = b
			} else if startNS > b.bestStartNS || (startNS == b.bestStartNS && flowKey < b.bestKey) {
				b.bestStartNS = startNS
				b.bestKey = flowKey
				b.routeName = routeName
			}
			b.connections++
		}
		err = rows.Err()
		_ = rows.Close()
		if err != nil {
			return err
		}

		sort.Slice(orderedKeys, func(i, j int) bool {
			a, b := accMap[orderedKeys[i]].g, accMap[orderedKeys[j]].g
			if a.Object != b.Object {
				return a.Object < b.Object
			}
			if a.Route != b.Route {
				return a.Route < b.Route
			}
			return a.Direction < b.Direction
		})

		keys := make([]string, 0, len(orderedKeys))
		for _, gk := range orderedKeys {
			keys = append(keys, accMap[gk].repKey)
		}
		factsByKey := make(map[string]config.LogConnectionSummary, len(keys))
		for start := 0; start < len(keys); start += 128 {
			facts, err := columnTrafficFetchKeys(ctx, q, f, keys[start:min(start+128, len(keys))])
			if err != nil {
				return err
			}
			for _, fact := range facts {
				factsByKey[fact.Fact.Key] = fact
			}
		}

		out = make([]ColumnTrafficPeriodGroup, 0, len(orderedKeys))
		for _, gk := range orderedKeys {
			acc := accMap[gk]
			acc.g.Representative = factsByKey[acc.repKey]
			if len(acc.latencies) > 0 {
				sort.Slice(acc.latencies, func(i, j int) bool {
					if acc.latencies[i].ns != acc.latencies[j].ns {
						return acc.latencies[i].ns < acc.latencies[j].ns
					}
					return acc.latencies[i].key < acc.latencies[j].key
				})
				reducer := config.NewTrafficLatencyReducer(len(acc.latencies))
				for _, s := range acc.latencies {
					reducer.Observe(time.Unix(0, s.ns), s.ms)
				}
				reduced := reducer.Samples()
				acc.g.Latency = make([]ColumnTrafficLatency, 0, len(reduced))
				for _, s := range reduced {
					acc.g.Latency = append(acc.g.Latency, ColumnTrafficLatency{At: s.At, Milliseconds: s.Milliseconds})
				}
				// Extract up to 60 latest samples with ns <= untilNS in chronological order.
				end := len(acc.latencies)
				for end > 0 && acc.latencies[end-1].ns > untilNS {
					end--
				}
				if end > 0 {
					startIdx := max(0, end-60)
					recent := make([]ColumnTrafficRecent, end-startIdx)
					for i := startIdx; i < end; i++ {
						s := acc.latencies[i]
						recent[i-startIdx] = ColumnTrafficRecent{Key: s.key, At: time.Unix(0, s.ns), Milliseconds: s.ms}
					}
					acc.g.Recent = recent
				}
				acc.latencies = nil
			}
			if len(acc.bases) > 0 {
				bases := make([]ColumnTrafficBasis, 0, len(acc.bases))
				for _, b := range acc.bases {
					bases = append(bases, ColumnTrafficBasis{
						Rule:        b.rule,
						Source:      b.source,
						RouteName:   b.routeName,
						Connections: b.connections,
					})
				}
				sort.Slice(bases, func(i, j int) bool {
					return bases[i].Rule+bases[i].Source < bases[j].Rule+bases[j].Source
				})
				acc.g.Bases = bases
			}
			out = append(out, acc.g)
		}
		return nil
	})
	return out, err
}

func columnTrafficPeriodLatency(ctx context.Context, q ColumnQuery, cte string, args []any, total int) ([]ColumnTrafficLatency, error) {
	reducer := config.NewTrafficLatencyReducer(total)
	rows, err := q.QueryContext(ctx, cte+"SELECT start_ns,read_latency FROM traffic_selected WHERE start_ns>(SELECT from_ns FROM traffic_clock) AND read_latency_known=1 ORDER BY start_ns ASC,flow_key ASC", args...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var ns int64
		var ms uint64
		if err = rows.Scan(&ns, &ms); err != nil {
			return nil, err
		}
		reducer.Observe(time.Unix(0, ns), ms)
	}
	if err = rows.Err(); err != nil {
		return nil, err
	}
	samples := reducer.Samples()
	out := make([]ColumnTrafficLatency, 0, len(samples))
	for _, s := range samples {
		out = append(out, ColumnTrafficLatency{At: s.At, Milliseconds: s.Milliseconds})
	}
	return out, nil
}

func matchesPeriodSearch(needleLower string, fields ...string) bool {
	for _, field := range fields {
		if field == "" {
			continue
		}
		if strings.Contains(strings.ToLower(field), needleLower) {
			return true
		}
	}
	return false
}
