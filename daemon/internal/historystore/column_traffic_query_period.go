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

		query := cte + `SELECT flow_key,member_object,member_name,member_kind,read_route_id,read_direction,read_route_name,read_rule,read_rule_source,start_ns,read_failure,read_establishment_state,read_future,read_latency_known,read_latency,establishment_ms,coalesce(closed_ns,0),application,process,domain,ip FROM traffic_selected ORDER BY start_ns ASC,flow_key ASC`
		rows, err := q.QueryContext(ctx, query, args...)
		if err != nil {
			return err
		}

		type groupKey struct {
			object, route, direction string
		}
		type basisAcc struct {
			rule, source, routeName string
			connections             uint64
			bestStartNS             int64
			bestKey                 string
		}
		type groupAcc struct {
			g             ColumnTrafficPeriodGroup
			repKey        string
			repStartNS    int64
			firstExit     string
			exitsMixed    bool
			latencies     []ColumnTrafficLatency
			bases         map[string]*basisAcc
		}

		accMap := make(map[groupKey]*groupAcc)
		var orderedKeys []groupKey

		for rows.Next() {
			var (
				flowKey, obj, name, kind, routeID, dir, routeName, rule, ruleSource string
				startNS, closedNS                                                   int64
				failure, estState                                                   string
				readFuture, latKnown                                                int
				latMS, estMS                                                        uint64
				app, proc, dom, ip                                                  string
			)
			if err = rows.Scan(
				&flowKey, &obj, &name, &kind, &routeID, &dir, &routeName, &rule, &ruleSource,
				&startNS, &failure, &estState, &readFuture, &latKnown, &latMS, &estMS, &closedNS,
				&app, &proc, &dom, &ip,
			); err != nil {
				_ = rows.Close()
				return err
			}
			gk := groupKey{object: obj}
			if !byObject {
				gk.route = routeID
				gk.direction = dir
			}
			acc := accMap[gk]
			if acc == nil {
				acc = &groupAcc{
					g: ColumnTrafficPeriodGroup{
						Object:    obj,
						Name:      name,
						Kind:      kind,
						Route:     routeID,
						Direction: dir,
					},
					repKey:     flowKey,
					repStartNS: startNS,
					firstExit:  routeID + "\x00" + dir,
					bases:      make(map[string]*basisAcc),
				}
				accMap[gk] = acc
				orderedKeys = append(orderedKeys, gk)
			}
			// Representative matches ORDER BY start_ns DESC, flow_key ASC LIMIT 1.
			if startNS > acc.repStartNS || (startNS == acc.repStartNS && flowKey < acc.repKey) {
				acc.repStartNS = startNS
				acc.repKey = flowKey
			}
			if !acc.exitsMixed && routeID+"\x00"+dir != acc.firstExit {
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
					acc.latencies = append(acc.latencies, ColumnTrafficLatency{
						At:           time.Unix(0, startNS),
						Milliseconds: latMS,
					})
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
				if searchLower == "" {
					acc.g.MatchesSearch = true
				} else {
					haystack := strings.ToLower(name + " " + obj + " " + app + " " + proc + " " + dom + " " + ip + " " + routeName + " " + rule + " " + ruleSource)
					if strings.Contains(haystack, searchLower) {
						acc.g.MatchesSearch = true
					}
				}
			}
			bkey := rule + "\x00" + ruleSource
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
			a, b := orderedKeys[i], orderedKeys[j]
			if a.object != b.object {
				return a.object < b.object
			}
			if a.route != b.route {
				return a.route < b.route
			}
			return a.direction < b.direction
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
				reducer := config.NewTrafficLatencyReducer(len(acc.latencies))
				for _, s := range acc.latencies {
					reducer.Observe(s.At, s.Milliseconds)
				}
				reduced := reducer.Samples()
				acc.g.Latency = make([]ColumnTrafficLatency, 0, len(reduced))
				for _, s := range reduced {
					acc.g.Latency = append(acc.g.Latency, ColumnTrafficLatency{At: s.At, Milliseconds: s.Milliseconds})
				}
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
