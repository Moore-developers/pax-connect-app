package historystore

import (
	"context"
	"database/sql"
	"sort"
	"strings"
	"time"

	"pax-connect/daemon/internal/config"
)

// HasBoundaryCut returns true if any activity group crosses the [from, until] window boundary.
func HasBoundaryCut(ctx context.Context, db *sql.DB, from, until, cutoff time.Time) (bool, error) {
	fromNS := max(columnQueryTime(from), columnCutoffLower(cutoff))
	untilNS := columnQueryTime(until)
	var exists int
	err := db.QueryRowContext(
		ctx,
		"SELECT EXISTS(SELECT 1 FROM col_groups WHERE view='activity' AND last_ns>? AND first_ns<=? AND (first_ns<=? OR last_ns>? OR until_ns>?))",
		columnQueryTime(from), untilNS, fromNS, untilNS, untilNS,
	).Scan(&exists)
	return exists != 0, err
}

// DirectActivitySearchPage streams col_groups without TEMP tables or SQLite UDFs,
// applying full LogCriteria/Quick/IP/history filtering in Go and returning total + page.
func (r *ColumnRollup) DirectActivitySearchPage(
	ctx context.Context,
	db *sql.DB,
	from, until, cutoff time.Time,
	f ColumnLogFilter,
	collection string,
	appsCount int,
	classify func(string, string) (config.RoutingApplication, bool),
	after *ActivityPageKey,
	offset, limit int,
	countTotal bool,
) (uint64, []ActivityPageKey, map[string]ColumnGroup, map[string]config.HistoryEvent, error) {
	matcher, err := newDirectActivityMatcher(ctx, db, r, f, collection, appsCount, classify)
	if err != nil {
		return 0, nil, nil, nil, err
	}
	if matcher.flowIdentityOnly && len(matcher.allowedFlowIDs) == 0 {
		return 0, nil, nil, nil, nil
	}
	if f.DNSAnswerIP != "" && len(matcher.dnsKeys) == 0 {
		return 0, nil, nil, nil, nil
	}

	clauses := []string{
		"g.view='activity'",
		"g.last_ns>?",
		"g.last_ns<=?",
		"g.first_ns>?",
		"g.first_ns>=?",
		"g.until_ns<=?",
	}
	args := []any{
		columnQueryTime(from),
		columnQueryTime(until),
		columnQueryTime(from),
		columnQueryTime(cutoff),
		columnQueryTime(until),
	}
	if matcher.levelNum != 0 {
		clauses = append(clauses, "g.level=?")
		args = append(args, matcher.levelNum)
	}
	if f.Scope == "access" || f.Quick == "blocked" || f.RulePackage != "" {
		clauses = append(clauses, "g.flow_present=1")
	}
	if f.RulePackage != "" {
		clauses = append(clauses, "g.rule_package=?")
		args = append(args, f.RulePackage)
	}
	if minLat := max(f.MinLatency, matcher.slowMin); minLat > 0 && minLat <= 1<<62 {
		clauses = append(clauses, "g.latency_known=1 AND g.latency>=?")
		args = append(args, int64(minLat))
	}
	if f.Quick == "problems" {
		if collection == "collecting" {
			clauses = append(clauses, "(g.level IN(2,3) OR (g.flow_present=1 AND g.state_unknown=1))")
		} else {
			clauses = append(clauses, "(g.level IN(2,3) OR (g.flow_present=1 AND (g.state_unknown=1 OR (g.closed_at IS NULL AND g.metrics_present=1 AND g.as_of<>'0001-01-01T00:00:00Z'))))")
		}
	}
	if f.Dimension == "domain" && f.ObjectID != "" && f.ObjectID != "all" {
		if f.ObjectID == "unknown" {
			clauses = append(clauses, "g.primary_domain=''")
		} else {
			clauses = append(clauses, "g.primary_domain=?")
			args = append(args, f.ObjectID)
		}
	}
	if !countTotal && after != nil {
		clauses = append(clauses, "(g.last_ns,g.group_key)<(?,?)")
		args = append(args, after.LastNS, after.Key)
	}

	selectCols := "g.group_key,g.last_ns,g.flow_present,g.identity_id,g.level,g.primary_domain"
	if matcher.needsExtraCols {
		selectCols += ",g.record_kind,g.system_category,g.category_name,g.category_symbol,g.rule_package,g.latency_known,g.latency,coalesce(g.state_unknown,0),g.closed_at,g.metrics_present,coalesce(g.as_of,''),coalesce(g.failure,'')"
	}
	sqlStr := "SELECT " + selectCols + " FROM col_groups g WHERE " + strings.Join(clauses, " AND ") + " ORDER BY g.last_ns DESC,g.group_key DESC"
	rows, err := db.QueryContext(ctx, sqlStr, args...)
	if err != nil {
		return 0, nil, nil, nil, err
	}

	var total uint64
	var keys []ActivityPageKey
	keyStrings := make([]string, 0, limit)
	skipped := 0
	var scan directScanRow
	var closedAt sql.NullString

	for rows.Next() {
		if matcher.needsExtraCols {
			err = rows.Scan(
				&scan.key, &scan.lastNS, &scan.flowPresent, &scan.identityID, &scan.level, &scan.primaryDomain,
				&scan.recordKind, &scan.systemCategory, &scan.categoryName, &scan.categorySymbol,
				&scan.rulePackage, &scan.latencyKnown, &scan.latency, &scan.stateUnknown,
				&closedAt, &scan.metricsPresent, &scan.asOf, &scan.failure,
			)
			scan.closedAtValid = closedAt.Valid
		} else {
			err = rows.Scan(&scan.key, &scan.lastNS, &scan.flowPresent, &scan.identityID, &scan.level, &scan.primaryDomain)
		}
		if err != nil {
			_ = rows.Close()
			return 0, nil, nil, nil, err
		}
		if !matcher.matchRow(&scan) {
			continue
		}
		total++
		if after != nil && countTotal {
			if scan.lastNS > after.LastNS || (scan.lastNS == after.LastNS && scan.key >= after.Key) {
				continue
			}
		}
		if skipped < offset {
			skipped++
			continue
		}
		if len(keys) < limit {
			keys = append(keys, ActivityPageKey{Key: scan.key, LastNS: scan.lastNS})
			keyStrings = append(keyStrings, scan.key)
			if !countTotal && len(keys) >= limit {
				break
			}
		}
	}
	if err = rows.Err(); err != nil {
		_ = rows.Close()
		return 0, nil, nil, nil, err
	}
	_ = rows.Close()

	if len(keyStrings) == 0 {
		return total, keys, nil, nil, nil
	}
	groups, err := directLoadGroups(ctx, db, keyStrings)
	if err != nil {
		return 0, nil, nil, nil, err
	}
	eventIDs := make([]string, 0, len(keyStrings))
	for _, k := range keyStrings {
		if g, ok := groups[k]; ok {
			eventIDs = append(eventIDs, g.EventID)
		}
	}
	events, err := directLoadEvents(ctx, db, eventIDs)
	if err != nil {
		return 0, nil, nil, nil, err
	}
	return total, keys, groups, events, nil
}

// DirectActivitySearchObjects aggregates directory objects in a single Go streaming pass
// without TEMP tables or SQLite UDFs.
func (r *ColumnRollup) DirectActivitySearchObjects(
	ctx context.Context,
	db *sql.DB,
	from, until, cutoff time.Time,
	f ColumnLogFilter,
	collection string,
	appsCount int,
	classify func(string, string) (config.RoutingApplication, bool),
	search, selected string,
	offset, limit int,
) ([]ColumnLogObject, uint64, uint64, uint64, *ColumnLogObject, error) {
	f.ObjectID = ""
	matcher, err := newDirectActivityMatcher(ctx, db, r, f, collection, appsCount, classify)
	if err != nil {
		return nil, 0, 0, 0, nil, err
	}
	if matcher.flowIdentityOnly && len(matcher.allowedFlowIDs) == 0 {
		return nil, 0, 0, 0, nil, nil
	}
	if f.DNSAnswerIP != "" && len(matcher.dnsKeys) == 0 {
		return nil, 0, 0, 0, nil, nil
	}

	clauses := []string{
		"g.view='activity'",
		"g.last_ns>?",
		"g.last_ns<=?",
		"g.first_ns>?",
		"g.first_ns>=?",
		"g.until_ns<=?",
	}
	args := []any{
		columnQueryTime(from),
		columnQueryTime(until),
		columnQueryTime(from),
		columnQueryTime(cutoff),
		columnQueryTime(until),
	}
	if matcher.levelNum != 0 {
		clauses = append(clauses, "g.level=?")
		args = append(args, matcher.levelNum)
	}
	if f.Scope == "access" || f.Quick == "blocked" || f.RulePackage != "" {
		clauses = append(clauses, "g.flow_present=1")
	}
	if f.RulePackage != "" {
		clauses = append(clauses, "g.rule_package=?")
		args = append(args, f.RulePackage)
	}
	if minLat := max(f.MinLatency, matcher.slowMin); minLat > 0 && minLat <= 1<<62 {
		clauses = append(clauses, "g.latency_known=1 AND g.latency>=?")
		args = append(args, int64(minLat))
	}
	if f.Quick == "problems" {
		if collection == "collecting" {
			clauses = append(clauses, "(g.level IN(2,3) OR (g.flow_present=1 AND g.state_unknown=1))")
		} else {
			clauses = append(clauses, "(g.level IN(2,3) OR (g.flow_present=1 AND (g.state_unknown=1 OR (g.closed_at IS NULL AND g.metrics_present=1 AND g.as_of<>'0001-01-01T00:00:00Z'))))")
		}
	}

	selectCols := "g.group_key,g.last_ns,g.flow_present,g.identity_id,g.level,g.primary_domain"
	if matcher.needsExtraCols {
		selectCols += ",g.record_kind,g.system_category,g.category_name,g.category_symbol,g.rule_package,g.latency_known,g.latency,coalesce(g.state_unknown,0),g.closed_at,g.metrics_present,coalesce(g.as_of,''),coalesce(g.failure,'')"
	}
	sqlStr := "SELECT " + selectCols + " FROM col_groups g WHERE " + strings.Join(clauses, " AND ")
	rows, err := db.QueryContext(ctx, sqlStr, args...)
	if err != nil {
		return nil, 0, 0, 0, nil, err
	}

	counts := make(map[string]*ColumnLogObject, 128)
	var total, unknown uint64
	var scan directScanRow
	var closedAt sql.NullString

	for rows.Next() {
		if matcher.needsExtraCols {
			err = rows.Scan(
				&scan.key, &scan.lastNS, &scan.flowPresent, &scan.identityID, &scan.level, &scan.primaryDomain,
				&scan.recordKind, &scan.systemCategory, &scan.categoryName, &scan.categorySymbol,
				&scan.rulePackage, &scan.latencyKnown, &scan.latency, &scan.stateUnknown,
				&closedAt, &scan.metricsPresent, &scan.asOf, &scan.failure,
			)
			scan.closedAtValid = closedAt.Valid
		} else {
			err = rows.Scan(&scan.key, &scan.lastNS, &scan.flowPresent, &scan.identityID, &scan.level, &scan.primaryDomain)
		}
		if err != nil {
			_ = rows.Close()
			return nil, 0, 0, 0, nil, err
		}
		if !matcher.matchRow(&scan) {
			continue
		}
		total++
		idRow := matcher.idRows[scan.identityID]
		objID, objName, objSym := matcher.objectIdentity(&scan, idRow)
		if objID == "unknown" {
			unknown++
			continue
		}
		if cur, ok := counts[objID]; ok {
			cur.Count++
		} else {
			counts[objID] = &ColumnLogObject{ID: objID, Name: objName, Symbol: objSym, Count: 1}
		}
	}
	if err = rows.Err(); err != nil {
		_ = rows.Close()
		return nil, 0, 0, 0, nil, err
	}
	_ = rows.Close()

	var chosen *ColumnLogObject
	if selected != "" && selected != "all" {
		if selected == "unknown" && unknown > 0 {
			chosen = &ColumnLogObject{ID: "unknown", Name: "未记录", Count: unknown}
		} else if c, ok := counts[selected]; ok {
			cp := *c
			chosen = &cp
		}
	}

	needle := strings.ToLower(strings.TrimSpace(search))
	list := make([]ColumnLogObject, 0, len(counts))
	for _, v := range counts {
		if needle != "" && !strings.Contains(strings.ToLower(v.Name), needle) && !strings.Contains(strings.ToLower(v.ID), needle) {
			continue
		}
		list = append(list, *v)
	}
	sort.Slice(list, func(i, j int) bool {
		if list[i].Count != list[j].Count {
			return list[i].Count > list[j].Count
		}
		if list[i].Name != list[j].Name {
			return list[i].Name < list[j].Name
		}
		return list[i].ID < list[j].ID
	})
	objects := uint64(len(list))
	if offset >= len(list) {
		return nil, total, unknown, objects, chosen, nil
	}
	end := min(len(list), offset+limit)
	return list[offset:end], total, unknown, objects, chosen, nil
}
