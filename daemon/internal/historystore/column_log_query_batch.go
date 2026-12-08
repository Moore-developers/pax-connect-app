package historystore

import (
	"context"
	"strings"

	"pax-connect/daemon/internal/config"
)

func sqlPlaceholders(n int) string {
	if n <= 0 {
		return ""
	}
	var b strings.Builder
	b.Grow(n*2 - 1)
	for i := 0; i < n; i++ {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteByte('?')
	}
	return b.String()
}

// Groups loads a page of projected groups in one batched query instead of N+1 lookups.
func (s *ColumnLogSelection) Groups(ctx context.Context, keys []string) (map[string]ColumnGroup, error) {
	out := make(map[string]ColumnGroup, len(keys))
	if len(keys) == 0 {
		return out, nil
	}
	names := groupColumnNames + "," + stateColumnNames + "," + metricsColumnNames
	args := make([]any, 0, len(keys)+1)
	args = append(args, s.Window.View)
	for _, k := range keys {
		args = append(args, k)
	}
	groupsTable, identitiesTable, answersTable := "log_groups", "log_identities", "log_answers"
	if !s.hasDelta {
		groupsTable, identitiesTable, answersTable = "snap_col_groups", "snap_col_identities", "snap_col_answers"
	}
	query := "SELECT " + prefixedColumns("g", names) + "," + prefixedColumns("i", identityColumnNames) +
		" FROM " + groupsTable + " g JOIN " + identitiesTable + " i ON i.id=g.identity_id WHERE g.view=? AND g.group_key IN (" + sqlPlaceholders(len(keys)) + ")"
	rows, err := s.q.QueryContext(ctx, query, args...)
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
	err = rows.Err()
	closeErr := rows.Close()
	if err != nil {
		return nil, err
	}
	if closeErr != nil {
		return nil, closeErr
	}
	if len(dnsKeys) > 0 {
		aArgs := make([]any, 0, len(dnsKeys)+1)
		aArgs = append(aArgs, 2)
		for _, k := range dnsKeys {
			aArgs = append(aArgs, s.Window.View+"\x00"+k)
		}
		aRows, er := s.q.QueryContext(ctx, "SELECT owner_key,value FROM "+answersTable+" WHERE owner_kind=? AND owner_key IN ("+sqlPlaceholders(len(dnsKeys))+") ORDER BY owner_key,ordinal", aArgs...)
		if er != nil {
			return nil, er
		}
		prefix := s.Window.View + "\x00"
		for aRows.Next() {
			var ownerKey, val string
			if er = aRows.Scan(&ownerKey, &val); er != nil {
				_ = aRows.Close()
				return nil, er
			}
			key := strings.TrimPrefix(ownerKey, prefix)
			if g, ok := out[key]; ok && g.Flow != nil && g.Flow.Fact.DNS != nil {
				g.Flow.Fact.DNS.Answers = append(g.Flow.Fact.DNS.Answers, val)
				out[key] = g
			}
		}
		er = aRows.Err()
		closeErr = aRows.Close()
		if er != nil {
			return nil, er
		}
		if closeErr != nil {
			return nil, closeErr
		}
	}
	return out, nil
}

// Events loads a page of immutable events in one batched query instead of N+1 lookups.
func (s *ColumnLogSelection) Events(ctx context.Context, ids []string, raw bool) (map[string]config.HistoryEvent, error) {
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
	r := columnLogRewrite{q: s.q}
	rows, err := r.QueryContext(ctx, columnEventSelect()+" WHERE e.event_id IN ("+sqlPlaceholders(len(unique))+")", args...)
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
		if !raw {
			e.Raw = nil
		}
		batch = append(batch, e)
	}
	err = rows.Err()
	closeErr := rows.Close()
	if err != nil {
		return nil, err
	}
	if closeErr != nil {
		return nil, closeErr
	}
	if err = columnEventsChildrenBatch(ctx, r, batch); err != nil {
		return nil, err
	}
	for _, e := range batch {
		out[e.ID] = e
	}
	return out, nil
}

// columnEventsChildrenBatch loads col_answers and col_texts for a slice of events in two batched
// IN queries instead of 2N per-row queries, falling back to per-row only for rare raw/section rows.
func columnEventsChildrenBatch(ctx context.Context, q columnQueryer, events []config.HistoryEvent) error {
	if len(events) == 0 {
		return nil
	}
	byID := make(map[string]int, len(events))
	var answerIDs, textIDs []any
	for i := range events {
		e := &events[i]
		if e.Raw != nil || (e.System != nil && e.System.Sections != nil) {
			if err := columnEventChildren(ctx, q, e); err != nil {
				return err
			}
			continue
		}
		byID[e.ID] = i
		textIDs = append(textIDs, e.ID)
		if e.Flow != nil && e.Flow.DNS != nil && e.Flow.DNS.Answers != nil {
			answerIDs = append(answerIDs, e.ID)
		}
	}
	if len(answerIDs) > 0 {
		args := make([]any, 0, len(answerIDs)+1)
		args = append(args, 0)
		args = append(args, answerIDs...)
		rows, err := q.QueryContext(ctx, "SELECT owner_key,value FROM col_answers WHERE owner_kind=? AND owner_key IN ("+sqlPlaceholders(len(answerIDs))+") ORDER BY owner_key,ordinal", args...)
		if err != nil {
			return err
		}
		for rows.Next() {
			var ownerKey, val string
			if err = rows.Scan(&ownerKey, &val); err != nil {
				_ = rows.Close()
				return err
			}
			if idx, ok := byID[ownerKey]; ok && events[idx].Flow != nil && events[idx].Flow.DNS != nil {
				events[idx].Flow.DNS.Answers = append(events[idx].Flow.DNS.Answers, val)
			}
		}
		err = rows.Err()
		closeErr := rows.Close()
		if err != nil {
			return err
		}
		if closeErr != nil {
			return closeErr
		}
	}
	if len(textIDs) > 0 {
		rows, err := q.QueryContext(ctx, "SELECT event_id,body FROM col_texts WHERE event_id IN ("+sqlPlaceholders(len(textIDs))+")", textIDs...)
		if err != nil {
			return err
		}
		for rows.Next() {
			var id string
			var raw []byte
			if err = rows.Scan(&id, &raw); err != nil {
				_ = rows.Close()
				return err
			}
			if idx, ok := byID[id]; ok {
				if err = applyEventTexts(&events[idx], raw); err != nil {
					_ = rows.Close()
					return err
				}
			}
		}
		err = rows.Err()
		closeErr := rows.Close()
		if err != nil {
			return err
		}
		if closeErr != nil {
			return closeErr
		}
	}
	return nil
}
