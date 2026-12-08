package historystore

import (
	"context"
	"database/sql"
	"strings"
	"time"

	"pax-connect/daemon/internal/config"
)

// WarmIdentityLookup pre-populates the memoized col_identities classification maps
// asynchronously on startup so the first Application / System page read skips the scan.
func (r *ColumnRollup) WarmIdentityLookup(
	ctx context.Context,
	db *sql.DB,
	appsCount int,
	classify func(string, string) (config.RoutingApplication, bool),
) {
	_, _, _, _ = r.identityLookup(ctx, db, appsCount, classify)
}

func (r *ColumnRollup) identityLookup(
	ctx context.Context,
	db *sql.DB,
	appsCount int,
	classify func(string, string) (config.RoutingApplication, bool),
) (map[int64]bool, map[int64]string, map[int64]string, error) {
	r.idClassMu.RLock()
	if r.idUserApp != nil && r.idClassAppsN == appsCount {
		u, a, s := r.idUserApp, r.idAppKey, r.idSysKey
		r.idClassMu.RUnlock()
		return u, a, s, nil
	}
	r.idClassMu.RUnlock()

	rows, err := db.QueryContext(ctx, "SELECT id,application_id,application,process,purpose FROM col_identities")
	if err != nil {
		return nil, nil, nil, err
	}
	defer func() { _ = rows.Close() }()
	userMap := make(map[int64]bool, 4096)
	appMap := make(map[int64]string, 4096)
	sysMap := make(map[int64]string, 4096)
	// Memoize by (appID, process, purpose) so classify runs only ~50 times instead of 43,000 times.
	type memoKey struct{ appID, process, purpose string }
	type memoVal struct {
		isUser bool
		appID  string
		sysID  string
	}
	memo := make(map[memoKey]memoVal, 128)
	for rows.Next() {
		var id int64
		var appID, appName, process, purpose string
		if err = rows.Scan(&id, &appID, &appName, &process, &purpose); err != nil {
			return nil, nil, nil, err
		}
		mk := memoKey{appID: appID, process: process, purpose: purpose}
		mv, ok := memo[mk]
		if !ok {
			if classify != nil {
				if app, matched := classify(appID, process); matched {
					mv.isUser = true
					mv.appID = app.ID
				}
			}
			switch {
			case purpose == "dns":
				mv.sysID = "network/dns"
			case process != "":
				mv.sysID = "network/process:" + process
			case appID != "":
				mv.sysID = "network/" + appID
			default:
				mv.sysID = "network/unknown"
			}
			memo[mk] = mv
		}
		if mv.isUser {
			userMap[id] = true
			appMap[id] = mv.appID
		} else {
			sysMap[id] = mv.sysID
		}
	}
	if err = rows.Err(); err != nil {
		return nil, nil, nil, err
	}
	r.idClassMu.Lock()
	r.idClassAppsN = appsCount
	r.idUserApp = userMap
	r.idAppKey = appMap
	r.idSysKey = sysMap
	r.idClassMu.Unlock()
	return userMap, appMap, sysMap, nil
}

// DirectActivityPage reads one page of activity groups & events directly from col_groups
// via covering index LIMIT without creating any TEMP tables, views, or identity subqueries (<5ms on 1M rows).
func (r *ColumnRollup) DirectActivityPage(
	ctx context.Context,
	db *sql.DB,
	from, until, cutoff time.Time,
	f ColumnLogFilter,
	appsCount int,
	classify func(string, string) (config.RoutingApplication, bool),
	after *ActivityPageKey,
	offset, limit int,
) ([]ActivityPageKey, map[string]ColumnGroup, map[string]config.HistoryEvent, error) {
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
	if lvl := levelNum(f.Level); lvl != 0 {
		clauses = append(clauses, "g.level=?")
		args = append(args, lvl)
	}

	var goFilter func(flowPresent int, identityID int64, sysCat string) bool
	if f.Scope == "access" {
		clauses = append(clauses, "g.flow_present=1")
		if !f.IncludeDNS {
			clauses = append(clauses, "NOT(g.source_kind='dns' AND g.level=1)")
		}
		if f.Dimension == "application" {
			userMap, appMap, _, err := r.identityLookup(ctx, db, appsCount, classify)
			if err != nil {
				return nil, nil, nil, err
			}
			wantObj := f.ObjectID
			if wantObj == "" || wantObj == "all" {
				goFilter = func(_ int, id int64, _ string) bool { return userMap[id] }
			} else {
				goFilter = func(_ int, id int64, _ string) bool { return userMap[id] && appMap[id] == wantObj }
			}
		} else if f.Dimension == "domain" && f.ObjectID != "" && f.ObjectID != "all" {
			if f.ObjectID == "unknown" {
				clauses = append(clauses, "g.primary_domain=''")
			} else {
				clauses = append(clauses, "g.primary_domain=?")
				args = append(args, f.ObjectID)
			}
		}
	} else if f.Scope == "system" || f.Dimension == "system" {
		if f.Scope == "" {
			clauses = append(clauses, "g.flow_present=0")
			if f.ObjectID != "" && f.ObjectID != "all" {
				clauses = append(clauses, "g.system_category=?")
				args = append(args, f.ObjectID)
			}
		} else {
			userMap, _, sysMap, err := r.identityLookup(ctx, db, appsCount, classify)
			if err != nil {
				return nil, nil, nil, err
			}
			wantObj := f.ObjectID
			if wantObj == "" || wantObj == "all" {
				goFilter = func(fp int, id int64, _ string) bool { return fp == 0 || !userMap[id] }
			} else {
				goFilter = func(fp int, id int64, sysCat string) bool {
					if fp == 0 {
						return sysCat == wantObj
					}
					return !userMap[id] && sysMap[id] == wantObj
				}
			}
		}
	} else if !f.IncludeDNS {
		clauses = append(clauses, "NOT(g.flow_present=1 AND g.source_kind='dns' AND g.level=1)")
	}
	if after != nil {
		clauses = append(clauses, "(g.last_ns,g.group_key)<(?,?)")
		args = append(args, after.LastNS, after.Key)
	}

	var keys []ActivityPageKey
	keyStrings := make([]string, 0, limit)
	if goFilter == nil {
		sqlStr := "SELECT g.group_key,g.last_ns FROM col_groups g WHERE " + strings.Join(clauses, " AND ") + " ORDER BY g.last_ns DESC,g.group_key DESC LIMIT ? OFFSET ?"
		rows, err := db.QueryContext(ctx, sqlStr, append(args, limit, offset)...)
		if err != nil {
			return nil, nil, nil, err
		}
		for rows.Next() {
			var k ActivityPageKey
			if err = rows.Scan(&k.Key, &k.LastNS); err != nil {
				_ = rows.Close()
				return nil, nil, nil, err
			}
			keys = append(keys, k)
			keyStrings = append(keyStrings, k.Key)
		}
		if err = rows.Err(); err != nil {
			_ = rows.Close()
			return nil, nil, nil, err
		}
		_ = rows.Close()
	} else {
		// Stream directly from col_groups_window covering index and filter in O(1) Go map;
		// stops immediately once offset+limit matching rows are collected (0 SQLite subqueries!).
		selectCols := "g.group_key,g.last_ns,g.flow_present,g.identity_id"
		needsSysCat := (f.Scope == "system" || f.Dimension == "system") && f.ObjectID != "" && f.ObjectID != "all"
		if needsSysCat {
			selectCols += ",g.system_category"
		}
		sqlStr := "SELECT " + selectCols + " FROM col_groups g WHERE " + strings.Join(clauses, " AND ") + " ORDER BY g.last_ns DESC,g.group_key DESC"
		rows, err := db.QueryContext(ctx, sqlStr, args...)
		if err != nil {
			return nil, nil, nil, err
		}
		skipped := 0
		for rows.Next() {
			var k ActivityPageKey
			var fp int
			var id int64
			var sysCat string
			if needsSysCat {
				err = rows.Scan(&k.Key, &k.LastNS, &fp, &id, &sysCat)
			} else {
				err = rows.Scan(&k.Key, &k.LastNS, &fp, &id)
			}
			if err != nil {
				_ = rows.Close()
				return nil, nil, nil, err
			}
			if !goFilter(fp, id, sysCat) {
				continue
			}
			if skipped < offset {
				skipped++
				continue
			}
			keys = append(keys, k)
			keyStrings = append(keyStrings, k.Key)
			if len(keys) >= limit {
				break
			}
		}
		_ = rows.Close()
	}

	if len(keyStrings) == 0 {
		return keys, nil, nil, nil
	}

	groups, err := directLoadGroups(ctx, db, keyStrings)
	if err != nil {
		return nil, nil, nil, err
	}
	eventIDs := make([]string, 0, len(keyStrings))
	for _, k := range keyStrings {
		if g, ok := groups[k]; ok {
			eventIDs = append(eventIDs, g.EventID)
		}
	}
	events, err := directLoadEvents(ctx, db, eventIDs)
	if err != nil {
		return nil, nil, nil, err
	}
	return keys, groups, events, nil
}

func directLoadGroups(ctx context.Context, db *sql.DB, keys []string) (map[string]ColumnGroup, error) {
	out := make(map[string]ColumnGroup, len(keys))
	names := groupColumnNames + "," + stateColumnNames + "," + metricsColumnNames
	args := make([]any, 0, len(keys))
	for _, k := range keys {
		args = append(args, k)
	}
	q := "SELECT " + prefixedColumns("g", names) + "," + prefixedColumns("i", identityColumnNames) +
		" FROM col_groups g JOIN col_identities i ON i.id=g.identity_id WHERE g.view='activity' AND g.group_key IN (" + sqlPlaceholders(len(keys)) + ")"
	rows, err := db.QueryContext(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	var dnsKeys []string
	for rows.Next() {
		g, er := scanColumnGroup(rows)
		if er != nil {
			_ = rows.Close()
			return nil, er
		}
		out[g.Key] = g
		if g.Flow != nil && g.Flow.Fact.DNS != nil && g.Flow.Fact.DNS.Answers != nil {
			dnsKeys = append(dnsKeys, g.Key)
		}
	}
	if err = rows.Err(); err != nil {
		_ = rows.Close()
		return nil, err
	}
	_ = rows.Close()
	if len(dnsKeys) > 0 {
		aArgs := make([]any, 0, len(dnsKeys)+1)
		aArgs = append(aArgs, 2)
		for _, k := range dnsKeys {
			aArgs = append(aArgs, "activity\x00"+k)
		}
		aRows, er := db.QueryContext(ctx, "SELECT owner_key,value FROM col_answers WHERE owner_kind=? AND owner_key IN ("+sqlPlaceholders(len(dnsKeys))+") ORDER BY owner_key,ordinal", aArgs...)
		if er != nil {
			return nil, er
		}
		for aRows.Next() {
			var ownerKey, val string
			if er = aRows.Scan(&ownerKey, &val); er != nil {
				_ = aRows.Close()
				return nil, er
			}
			key := strings.TrimPrefix(ownerKey, "activity\x00")
			if g, ok := out[key]; ok && g.Flow != nil && g.Flow.Fact.DNS != nil {
				g.Flow.Fact.DNS.Answers = append(g.Flow.Fact.DNS.Answers, val)
				out[key] = g
			}
		}
		_ = aRows.Close()
	}
	return out, nil
}

func directLoadEvents(ctx context.Context, db *sql.DB, ids []string) (map[string]config.HistoryEvent, error) {
	out := make(map[string]config.HistoryEvent, len(ids))
	if len(ids) == 0 {
		return out, nil
	}
	unique := make([]string, 0, len(ids))
	seen := make(map[string]struct{}, len(ids))
	for _, id := range ids {
		if _, ok := seen[id]; !ok {
			seen[id] = struct{}{}
			unique = append(unique, id)
		}
	}
	args := make([]any, len(unique))
	for i, id := range unique {
		args[i] = id
	}
	rows, err := db.QueryContext(ctx, columnEventSelect()+" WHERE e.event_id IN ("+sqlPlaceholders(len(unique))+")", args...)
	if err != nil {
		return nil, err
	}
	batch := make([]config.HistoryEvent, 0, len(unique))
	for rows.Next() {
		e, er := scanColumnEvent(rows)
		if er != nil {
			_ = rows.Close()
			return nil, er
		}
		e.Raw = nil
		batch = append(batch, e)
	}
	if err = rows.Err(); err != nil {
		_ = rows.Close()
		return nil, err
	}
	_ = rows.Close()
	if err = columnEventsChildrenBatch(ctx, db, batch); err != nil {
		return nil, err
	}
	for _, e := range batch {
		out[e.ID] = e
	}
	return out, nil
}
